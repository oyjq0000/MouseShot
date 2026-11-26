import AppKit
import ScreenCaptureKit

enum CaptureMode: Int, CaseIterable, Codable {
    case region = 1, window, screen
    var title: String {
        switch self {
        case .region: return "区域截图"
        case .window: return "窗口截图"
        case .screen: return "全屏截图"
        }
    }
}

struct ShotError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

func box(_ a: CGPoint, _ b: CGPoint) -> CGRect {
    CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x-b.x), height: abs(a.y-b.y))
}

func bitmap(_ width: Int, _ height: Int) throws -> CGContext {
    guard width > 0, height > 0, Double(width) * Double(height) <= 100_000_000,
          let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw ShotError("图像太大或内存不足，请缩小选区。")
    }
    return ctx
}

struct Tile {
    let frame: CGRect   // AppKit desktop points, bottom-left origin
    let image: CGImage
}

func crop(_ selection: CGRect, from tiles: [Tile]) throws -> CGImage {
    let parts = tiles.filter { !$0.frame.intersection(selection).isEmpty }
    guard let scale = parts.map({ CGFloat($0.image.width) / $0.frame.width }).max() else {
        throw ShotError("选区未覆盖显示器。")
    }
    if parts.count == 1, let part = parts.first, part.frame.contains(selection) {
        let sy = CGFloat(part.image.height) / part.frame.height
        let pixels = CGRect(x: (selection.minX-part.frame.minX)*scale,
                            y: (part.frame.maxY-selection.maxY)*sy,
                            width: selection.width*scale, height: selection.height*sy).integral
        if let result = part.image.cropping(to: pixels) { return result }
    }
    let ctx = try bitmap(Int(ceil(selection.width*scale)), Int(ceil(selection.height*scale)))
    ctx.setFillColor(gray: 0, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: -selection.minX, y: -selection.minY)
    for part in parts { ctx.draw(part.image, in: part.frame) }
    guard let result = ctx.makeImage() else { throw ShotError("无法生成选区图像。") }
    return result
}

struct WindowTarget {
    let frame: CGRect
    let window: SCWindow
}

@MainActor
enum CaptureEngine {
    static func image(_ filter: SCContentFilter) async throws -> CGImage {
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = max(1, Int((filter.contentRect.width * scale).rounded()))
        config.height = max(1, Int((filter.contentRect.height * scale).rounded()))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    static func tiles(_ content: SCShareableContent, screens: [NSScreen]) async throws -> [Tile] {
        var result: [Tile] = []
        let ownPID = ProcessInfo.processInfo.processIdentifier
        // Sunlogin paints a black surface on the physical monitor in privacy mode.
        // Omit only its named curtain from the image, leaving the shield in place on the Mac.
        let curtains = content.windows.filter {
            $0.owningApplication?.bundleIdentifier == "com.oray.sunlogin.macclient.agent"
                && $0.title == "oray_privacy_win" && $0.windowLayer >= NSWindow.Level.screenSaver.rawValue
                && !$0.frame.isEmpty
        }
        for screen in screens {
            guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else {
                throw ShotError("显示器布局已变化，请重新截图。")
            }
            let shields = curtains.filter { $0.frame.intersects(display.frame) }
            let filter: SCContentFilter
            if shields.isEmpty {
                let ownApps = content.applications.filter { $0.processID == ownPID }
                filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            } else {
                let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownPID }
                filter = SCContentFilter(display: display, excludingWindows: ownWindows + shields)
            }
            if #available(macOS 14.2, *) { filter.includeMenuBar = true }
            result.append(Tile(frame: screen.frame, image: try await image(filter)))
        }
        return result
    }

    static func windows(_ content: SCShareableContent) -> [WindowTarget] {
        // Both WindowServer APIs use top-left coordinates relative to the primary screen.
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let byID = Dictionary(uniqueKeysWithValues: content.windows.map { ($0.windowID, $0) })
        return rows.compactMap { row in
            guard let id = row[kCGWindowNumber as String] as? UInt32, let win = byID[id],
                  win.windowLayer == 0, win.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier,
                  !win.frame.isEmpty else { return nil }
            var frame = win.frame
            frame.origin.y = primaryTop - frame.maxY
            return WindowTarget(frame: frame, window: win)
        }
    }
}
