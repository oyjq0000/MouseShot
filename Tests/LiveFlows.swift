import AppKit
import ScreenCaptureKit

@MainActor
enum LiveFlows {
    static let fixtureColor = NSColor(srgbRed: 0.12, green: 0.81, blue: 0.29, alpha: 1)
    static func serveFixture() {
        let rect = NSScreen.main!.visibleFrame
        let frame = CGRect(x: rect.midX-95, y: rect.midY-55, width: 190, height: 110)
        let win = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        win.backgroundColor = fixtureColor
        win.hasShadow = false
        win.title = "MouseShot test fixture"
        win.orderFrontRegardless()
        withExtendedLifetime(win) { NSApp.run() }
    }

    static func waitFor(_ name: String, _ done: () -> Bool) async throws {
        for _ in 0..<120 {
            if done() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw ShotError("Timed out: " + name)
    }

    static func mouse(_ type: NSEvent.EventType, _ point: CGPoint, in win: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    static func exercise(_ screen: NSScreen) async throws {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        helper.arguments = ["--fixture"]
        try helper.run()
        defer { if helper.isRunning { helper.terminate(); helper.waitUntilExit() } }

        var fixture: WindowTarget?
        for _ in 0..<40 {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            fixture = CaptureEngine.windows(content).first { $0.window.owningApplication?.processID == helper.processIdentifier }
            if fixture != nil { break }
            try await Task.sleep(nanoseconds: 75_000_000)
        }
        guard let fixture else { throw ShotError("Fixture absent from window picker") }
        let shot = try await CaptureEngine.image(SCContentFilter(desktopIndependentWindow: fixture.window))
        let color = try pixel(shot, shot.width/2, shot.height/2)
        try check(color[1] > 170 && color[0] < 60 && color[2] < 100, "live window captures test window content")
        try check(shot.width == Int(fixture.frame.width*screen.backingScaleFactor), "live window retains native width")

        let model = Application()
        model.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer {
            model.orb.panel.orderOut(nil)
            for editor in Array(model.editors) { editor.close() }
            NSStatusBar.system.removeStatusItem(model.item)
        }
        let orb = model.orb.panel
        let view = orb.contentView as! OrbView
        let savedOrigin = orb.frame.origin
        let start = CGPoint(x: 22, y: 22)
        view.mouseDown(with: mouse(.leftMouseDown, start, in: orb))
        view.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 8, y: 14), in: orb))
        view.mouseUp(with: mouse(.leftMouseUp, start, in: orb))
        try check(orb.frame.origin != savedOrigin && model.session == nil, "dragging orb moves it without capture")
        let pinImage = try bitmap(360, 200)
        pinImage.setFillColor(NSColor.magenta.cgColor)
        pinImage.fill(CGRect(x: 0, y: 0, width: 360, height: 200))
        let pin = try PinBoard.shared.pin(pinImage.makeImage()!)
        defer { PinBoard.shared.closeAll() }
        pin.setFrameOrigin(CGPoint(x: fixture.frame.midX-pin.frame.width/2, y: fixture.frame.midY-pin.frame.height/2))
        let originalSize = pin.frame.size
        guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                  wheel1: 12, wheel2: 0, wheel3: 0),
              let scroll = NSEvent(cgEvent: wheel) else { throw ShotError("Cannot create scroll event") }
        pin.contentView?.scrollWheel(with: scroll)
        try check(pin.frame.width > originalSize.width && pin.frame.height > originalSize.height, "scrolling enlarges the pinned screenshot")
        orb.setFrameOrigin(CGPoint(x: fixture.frame.midX-23, y: fixture.frame.midY-23))
        view.mouseDown(with: mouse(.leftMouseDown, start, in: orb))
        view.mouseUp(with: mouse(.leftMouseUp, start, in: orb))
        try check(!orb.isVisible, "clicking orb hides it before capture")
        try check(!pin.isVisible, "pinned screenshot hidden during capture")
        try await waitFor("region overlay") { model.selection != nil }
        guard let region = model.selection,
              let panel = region.panels.first(where: { $0.frame.contains(fixture.frame.origin) }),
              let pickerView = panel.contentView else { throw ShotError("region overlay missing") }
        let tile = region.tiles.first { $0.frame == panel.frame }!
        let center = try crop(CGRect(x: fixture.frame.midX-2, y: fixture.frame.midY-2, width: 4, height: 4), from: [tile])
        let exposed = try pixel(center, 1, 1)
        try check(exposed[1] > 170 && exposed[0] < 60 && exposed[2] < 100, "snapshot excludes orb and pin over test window")
        let from = panel.convertPoint(fromScreen: CGPoint(x: fixture.frame.minX+3, y: fixture.frame.minY+3))
        let to = CGPoint(x: from.x+50, y: from.y+24)
        pickerView.mouseDown(with: mouse(.leftMouseDown, from, in: panel))
        pickerView.mouseDragged(with: mouse(.leftMouseDragged, to, in: panel))
        try check(panel.sharingType != .none && orb.sharingType != .none, "orb and picker allow remote window sharing")
        panel.displayIfNeeded()
        let readback = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let overlayWindow = readback.windows.first(where: { $0.windowID == UInt32(panel.windowNumber) }) else {
            throw ShotError("Picker missing from shareable windows")
        }
        let overlayImage = try await CaptureEngine.image(SCContentFilter(desktopIndependentWindow: overlayWindow))
        let overlayScale = CGFloat(overlayImage.width)/panel.frame.width
        let edges = [CGPoint(x: (from.x+to.x)/2, y: from.y), CGPoint(x: (from.x+to.x)/2, y: to.y),
                     CGPoint(x: from.x, y: (from.y+to.y)/2), CGPoint(x: to.x, y: (from.y+to.y)/2)]
        for edge in edges {
            let rgba = try pixel(overlayImage, Int(edge.x*overlayScale), Int(edge.y*overlayScale))
            try check(rgba[0] < 120 && rgba[1] > 170 && rgba[2] > 170, "selection edge visible during drag")
        }
        pickerView.mouseUp(with: mouse(.leftMouseUp, to, in: panel))
        try await waitFor("region editor") { model.editors.count == 1 }
        try check(model.editors[0].isVisible && orb.isVisible, "region drag opens editor and restores orb")
        try check(pin.isVisible, "region capture restores pinned screenshot")
        model.closePins()
        try check(!pin.isVisible && !PinBoard.shared.hasPins, "menu action closes pins")

        model.windowClick()
        try check(!model.editors[0].isVisible, "previous editor hidden during next shot")
        try await waitFor("window overlay") { model.selection != nil }
        guard let picker = model.selection, let windowPanel = picker.panels.first(where: { $0.frame.contains(fixture.frame.origin) }),
              let windowView = windowPanel.contentView else { throw ShotError("window overlay missing") }
        let pt = windowPanel.convertPoint(fromScreen: CGPoint(x: fixture.frame.midX, y: fixture.frame.midY))
        windowView.mouseMoved(with: mouse(.mouseMoved, pt, in: windowPanel))
        try check(picker.target?.window.windowID == fixture.window.windowID, "hover resolves frontmost external window")
        windowView.mouseDown(with: mouse(.leftMouseDown, pt, in: windowPanel))
        windowView.mouseUp(with: mouse(.leftMouseUp, pt, in: windowPanel))
        try await waitFor("window editor") { model.editors.count == 2 }
        model.begin(.screen, id: screen.displayID)
        try await waitFor("full screen editor") { model.editors.count == 3 }
        try check(model.editors.allSatisfy { $0.isVisible }, "full screen opens editor and restores previous editors")
    }
}
