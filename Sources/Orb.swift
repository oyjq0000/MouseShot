import AppKit

final class OrbView: NSView {
    var click: (() -> Void)?
    var moved: ((CGPoint) -> Void)?
    var anchor = CGPoint.zero
    var origin = CGPoint.zero
    var needsScreenAccess = false {
        didSet {
            needsDisplay = true
            toolTip = needsScreenAccess ? "截图需要屏幕录制权限，右键可熄屏或恢复" : "单击区域截图，拖动移动，右键熄屏或恢复"
            setAccessibilityLabel(needsScreenAccess ? "MouseShot 区域截图，需要屏幕录制权限" : "MouseShot 区域截图")
        }
    }
    var dragged = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2))
        NSColor(srgbRed: 0.05, green: 0.27, blue: 0.31, alpha: 0.96).setFill()
        circle.fill()
        NSColor.white.withAlphaComponent(0.85).setStroke()
        circle.lineWidth = 1.25
        circle.stroke()
        let config = NSImage.SymbolConfiguration(pointSize: 21, weight: .semibold)
            .applying(.init(paletteColors: [.white]))
        NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "区域截图")?
            .withSymbolConfiguration(config)?.draw(in: bounds.insetBy(dx: 11, dy: 11))
        if needsScreenAccess {
            let dot = NSBezierPath(ovalIn: CGRect(x: bounds.maxX-15, y: bounds.maxY-15, width: 11, height: 11))
            NSColor.systemOrange.setFill()
            dot.fill()
            NSColor.white.setStroke()
            dot.stroke()
        }
    }
    private func screenPoint(_ event: NSEvent) -> CGPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }
    override func mouseDown(with event: NSEvent) {
        anchor = screenPoint(event)
        origin = window?.frame.origin ?? .zero
        dragged = false
    }
    override func mouseDragged(with event: NSEvent) {
        let point = screenPoint(event)
        if hypot(point.x-anchor.x, point.y-anchor.y) > 4 { dragged = true }
        if dragged { window?.setFrameOrigin(CGPoint(x: origin.x+point.x-anchor.x, y: origin.y+point.y-anchor.y)) }
    }
    override func mouseUp(with event: NSEvent) {
        if dragged { moved?(window?.frame.origin ?? origin) } else { click?() }
    }
}

@MainActor
final class Orb {
    let panel: NSPanel
    let size: CGFloat = 46
    let defaults: UserDefaults
    init(defaults: UserDefaults = .standard, click: @escaping () -> Void) {
        self.defaults = defaults
        panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: size, height: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        let view = OrbView(frame: CGRect(x: 0, y: 0, width: size, height: size))
        view.click = click
        view.moved = { [weak self] p in self?.place(p, remember: true) }
        view.toolTip = "单击区域截图，拖动移动，右键熄屏或恢复"
        view.setAccessibilityElement(true)
        view.setAccessibilityLabel("MouseShot 区域截图")
        panel.contentView = view
        restore()
    }
    func restore() {
        guard let visible = NSScreen.main?.visibleFrame else { return }
        let fallback = NSPoint(x: visible.maxX-size-20, y: visible.midY)
        let saved = defaults.string(forKey: "orbOrigin").map(NSPointFromString) ?? fallback
        place(saved, remember: false)
    }
    private func place(_ proposed: CGPoint, remember: Bool) {
        let center = CGPoint(x: proposed.x+size/2, y: proposed.y+size/2)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main else { return }
        let rect = screen.visibleFrame
        let p = CGPoint(x: min(max(proposed.x, rect.minX), rect.maxX-size),
                        y: min(max(proposed.y, rect.minY), rect.maxY-size))
        panel.setFrameOrigin(p)
        if remember { defaults.set(NSStringFromPoint(p), forKey: "orbOrigin") }
    }
}
