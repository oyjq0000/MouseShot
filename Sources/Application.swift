import AppKit
import SwiftUI
import ScreenCaptureKit

@MainActor
final class Application: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    var item: NSStatusItem!
    var orb: Orb!
    let hotKeys = HotKeys()
    let blanking = ScreenBlanking()
    var preferences: NSWindow?
    var editors: [NSWindow] = []
    var hidden: [NSWindow] = []
    var selection: Selection?
    var session: UUID?
    var ballVisible: Bool { !UserDefaults.standard.bool(forKey: "hideOrb") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "MouseShot 截图")
        item.button?.toolTip = "MouseShot"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        orb = Orb { [weak self] in self?.begin(.region) }
        let orbMenu = NSMenu()
        orbMenu.delegate = self
        orb.panel.contentView?.menu = orbMenu
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(restoreBacklight),
            name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(restoreBacklight),
            name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        refreshScreenAccess()
        if ballVisible { orb.panel.orderFrontRegardless() }
        hotKeys.action = { [weak self] mode in self?.begin(mode) }
        NotificationCenter.default.addObserver(self, selector: #selector(layoutChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }
    func applicationDidBecomeActive(_ notification: Notification) { refreshScreenAccess() }

    private func refreshScreenAccess() {
        guard let view = orb?.panel.contentView as? OrbView else { return }
        view.needsScreenAccess = !CGPreflightScreenCaptureAccess()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshScreenAccess()
        menu.removeAllItems()
        func entry(_ title: String, _ action: Selector, in targetMenu: NSMenu) -> NSMenuItem {
            let row = targetMenu.addItem(withTitle: title, action: action, keyEquivalent: "")
            row.target = self
            return row
        }
        func addBacklightAction() {
            blanking.checkBrightness()
            let title = blanking.isBlanked ? "恢复内建屏幕亮度" : "内建屏熄屏（不锁屏）"
            let toggle = entry(title, #selector(toggleBacklight), in: menu)
            toggle.image = NSImage(systemSymbolName: blanking.isBlanked ? "sun.max" : "moon", accessibilityDescription: nil)
            toggle.toolTip = "再次点击此项恢复亮度，也可以按 Mac 键盘的调亮键。"
        }
        if menu === orb.panel.contentView?.menu {
            addBacklightAction()
            return
        }
        _ = entry("区域截图", #selector(regionClick), in: menu)
        _ = entry("窗口截图", #selector(windowClick), in: menu)
        if NSScreen.screens.count > 1 {
            let parent = NSMenuItem(title: "全屏截图", action: nil, keyEquivalent: "")
            menu.addItem(parent)
            let displays = NSMenu()
            for screen in NSScreen.screens {
                let row = entry(screen.localizedName, #selector(screenClick(_:)), in: displays)
                row.representedObject = screen.displayID
            }
            menu.setSubmenu(displays, for: parent)
        } else { _ = entry("全屏截图", #selector(screenClick(_:)), in: menu) }
        menu.addItem(.separator())
        addBacklightAction()
        _ = entry(ballVisible ? "隐藏悬浮球" : "显示悬浮球", #selector(toggleBall), in: menu)
        if PinBoard.shared.hasPins {
            _ = entry("关闭所有贴图", #selector(closePins), in: menu)
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        _ = entry("MouseShot " + version + " 设置…", #selector(showSettings), in: menu)
        if (orb.panel.contentView as? OrbView)?.needsScreenAccess == true {
            _ = entry("屏幕录制权限帮助…", #selector(permissionHelp), in: menu)
        }
        menu.addItem(.separator())
        _ = entry("退出 MouseShot", #selector(quit), in: menu)
    }
    @objc func toggleBacklight() {
        do { try blanking.toggle() }
        catch {
            let alert = NSAlert()
            alert.messageText = "内建屏幕亮度"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
    @objc func restoreBacklight() { try? blanking.restore() }
    func applicationWillTerminate(_ notification: Notification) { restoreBacklight() }

    @objc func regionClick() { begin(.region) }
    @objc func windowClick() { begin(.window) }
    @objc func screenClick(_ sender: NSMenuItem) { begin(.screen, id: sender.representedObject as? UInt32) }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func closePins() { guard session == nil else { return }; PinBoard.shared.closeAll() }
    @objc func toggleBall() {
        guard session == nil else { return }
        UserDefaults.standard.set(ballVisible, forKey: "hideOrb")
        if ballVisible { orb.panel.orderFrontRegardless() } else { orb.panel.orderOut(nil) }
    }
    @objc func showSettings() {
        guard session == nil else { return }
        if preferences == nil {
            let win = NSWindow(contentViewController: NSHostingController(rootView: PreferencesView(hotKeys: hotKeys)))
            win.title = "MouseShot 设置"
            win.styleMask = [.titled, .closable]
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.center()
            preferences = win
        }
        NSApp.activate(ignoringOtherApps: true)
        preferences?.makeKeyAndOrderFront(nil)
    }

    @objc func layoutChanged() {
        if let session { finish(session, .success(nil)) }
        if !NSScreen.screens.contains(where: { screen in
            guard let id = screen.displayID else { return false }
            return CGDisplayIsBuiltin(id) != 0
        }) { restoreBacklight() }
        orb?.restore()
    }

    func begin(_ mode: CaptureMode, id: UInt32? = nil) {
        guard session == nil, NSApp.modalWindow == nil, !editors.contains(where: { $0.attachedSheet != nil }) else { return }
        let token = UUID()
        session = token
        let point = NSEvent.mouseLocation
        let chosen = NSScreen.screens.first { id != nil ? $0.displayID == id : $0.frame.contains(point) } ?? NSScreen.main
        // orderedWindows omits nonactivating panels, including pinned screenshots.
        hidden = NSApp.windows.filter { window in
            window.isVisible && (window === preferences || editors.contains(window) || PinBoard.shared.contains(window))
        }.sorted { $0.orderedIndex < $1.orderedIndex }
        hidden.forEach { $0.orderOut(nil) }
        orb.panel.orderOut(nil)
        Task { [self] in
            do {
                // Allow the status menu and window server's order-out transaction to settle.
                try await Task.sleep(nanoseconds: 180_000_000)
                guard session == token else { return }
                guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                    finish(token, .success(nil))
                    permissionHelp()
                    return
                }
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard session == token else { return }
                if mode == .screen {
                    guard let chosen else { throw ShotError("找不到显示器。") }
                    let frames = try await CaptureEngine.tiles(content, screens: [chosen])
                    guard let image = frames.first?.image else { throw ShotError("未获取到屏幕图像。") }
                    finish(token, .success(image))
                } else {
                    let tiles = try await CaptureEngine.tiles(content, screens: NSScreen.screens)
                    guard session == token else { return }
                    guard !tiles.isEmpty else { throw ShotError("找不到显示器。") }
                    let targets = mode == .window ? CaptureEngine.windows(content) : []
                    if mode == .window && targets.isEmpty { throw ShotError("当前桌面没有可选窗口。") }
                    let picker = Selection(mode: mode, tiles: tiles, targets: targets) { [weak self] result in
                        self?.finish(token, result)
                    }
                    selection = picker
                    picker.show()
                }
            } catch { finish(token, .failure(error)) }
        }
    }
    func finish(_ token: UUID, _ result: Result<CGImage?, Error>) {
        guard session == token else { return }
        selection?.hide()
        selection = nil
        session = nil
        for win in hidden.reversed() { win.orderFront(nil) }
        hidden.removeAll()
        if ballVisible { orb.panel.orderFrontRegardless() }
        switch result {
        case .success(let image):
            if let image {
                let win = makeEditor(image)
                win.delegate = self
                editors.append(win)
                NSApp.activate(ignoringOtherApps: true)
                win.makeKeyAndOrderFront(nil)
            }
        case .failure(let error):
            let alert = NSAlert(error: error)
            alert.messageText = "截图失败"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc func permissionHelp() {
        let alert = NSAlert()
        alert.messageText = "允许 MouseShot 录制屏幕"
        alert.informativeText = "请在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中允许 MouseShot。如已开启仍无法截图，请用减号移除旧条目，再用加号选择当前运行的应用，允许后重新打开。\n\n当前位置：\n" + Bundle.main.bundleURL.path
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        if win === preferences { preferences = nil }
        editors.removeAll { $0 === win }
        hidden.removeAll { $0 === win }
    }
}
