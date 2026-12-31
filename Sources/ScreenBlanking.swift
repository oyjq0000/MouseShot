import AppKit
import IOKit.pwr_mgt

// Only change the built-in backlight. A window covering the screen may also
// obscure the remote stream, and display sleep can trigger the lock screen.
struct Backlight {
    let read: (CGDirectDisplayID) -> Float?
    let write: (CGDirectDisplayID, Float) -> Bool

    static let system: Backlight? = {
        typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
        typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        guard let library = dlopen(path, RTLD_LAZY | RTLD_LOCAL),
              let getter = dlsym(library, "DisplayServicesGetBrightness"),
              let setter = dlsym(library, "DisplayServicesSetBrightness") else { return nil }
        let get = unsafeBitCast(getter, to: Get.self)
        let set = unsafeBitCast(setter, to: Set.self)
        return Backlight(read: { id in
            var level: Float = 0
            guard get(id, &level) == 0, (0...1).contains(level) else { return nil }
            return level
        }, write: { id, level in set(id, level) == 0 })
    }()
}

@MainActor
final class ScreenBlanking {
    private let backlight: Backlight?
    private var saved: (id: CGDirectDisplayID, level: Float)?
    private var assertion: IOPMAssertionID = 0
    private var monitor: Timer?
    var isBlanked: Bool { saved != nil }

    init(backlight: Backlight? = .system) {
        self.backlight = backlight
    }

    func toggle() throws {
        if isBlanked {
            try restore()
            return
        }
        guard let display = NSScreen.screens.compactMap({ $0.displayID }).first(where: { CGDisplayIsBuiltin($0) != 0 }) else {
            throw ShotError("未检测到正在使用的内建屏幕。外接显示器请使用显示器上的电源键。")
        }
        try blank(display)
    }

    func blank(_ display: CGDirectDisplayID) throws {
        guard !isBlanked else { return }
        guard let backlight, let level = backlight.read(display) else {
            throw ShotError("当前系统无法调节内建屏幕的背光。")
        }
        guard level > 0 else { throw ShotError("内建屏幕亮度已为零。可按调亮键恢复。") }
        let status = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                "MouseShot: keep remote desktop active" as CFString, &assertion)
        guard status == kIOReturnSuccess else { throw ShotError("系统无法暂停空闲休眠，已取消熄屏。") }
        guard backlight.write(display, 0) else {
            releaseAssertion()
            throw ShotError("调节内建屏幕背光失败。")
        }
        saved = (display, level)
        let timer = Timer(timeInterval: 2, target: self, selector: #selector(checkBrightness),
                          userInfo: nil, repeats: true)
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .common)
        monitor = timer
    }

    // Let the hardware brightness keys and Control Center override us.
    @objc func checkBrightness() {
        guard let saved, let level = backlight?.read(saved.id), level > 0 else { return }
        finish()
    }

    func restore() throws {
        guard let saved, let backlight else { return }
        if let level = backlight.read(saved.id), level > 0 {
            finish()
            return
        }
        guard backlight.write(saved.id, saved.level) else {
            releaseAssertion()
            throw ShotError("亮度恢复失败，请按 Mac 键盘的调亮键或从控制中心调亮。")
        }
        finish()
    }

    private func finish() {
        saved = nil
        monitor?.invalidate()
        monitor = nil
        releaseAssertion()
    }

    private func releaseAssertion() {
        if assertion != 0 {
            IOPMAssertionRelease(assertion)
            assertion = 0
        }
    }
}
