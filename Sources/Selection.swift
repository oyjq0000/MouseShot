import AppKit
import ScreenCaptureKit

final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class Selection {
    let mode: CaptureMode
    let tiles: [Tile]
    let targets: [WindowTarget]
    let completion: (Result<CGImage?, Error>) -> Void
    var panels: [PickerPanel] = []
    var anchor: CGPoint?
    var cursor = NSEvent.mouseLocation
    var finished = false
    var target: WindowTarget? { targets.first { $0.frame.contains(cursor) } }
    var highlight: CGRect? {
        mode == .window ? target?.frame : anchor.map { box($0, cursor) }
    }

    init(mode: CaptureMode, tiles: [Tile], targets: [WindowTarget],
         completion: @escaping (Result<CGImage?, Error>) -> Void) {
        self.mode = mode
        self.tiles = tiles
        self.targets = targets
        self.completion = completion
    }

    func show() {
        for tile in tiles {
            let panel = PickerPanel(contentRect: tile.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            panel.setFrame(tile.frame, display: false)
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.hidesOnDeactivate = false
            panel.hasShadow = false
            panel.animationBehavior = .none
            panel.acceptsMouseMovedEvents = true
            panel.contentView = PickerView(tile: tile, selection: self)
            panels.append(panel)
            panel.orderFrontRegardless()
        }
        NSApp.activate(ignoringOtherApps: true)
        (panels.first { $0.frame.contains(cursor) } ?? panels.first)?.makeKey()
    }

    func update(_ point: CGPoint) {
        cursor = point
        for panel in panels { panel.contentView?.needsDisplay = true }
    }

    func hide() {
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        hide()
        completion(.success(nil))
    }

    func select() {
        guard !finished else { return }
        if mode == .window {
            guard let target else { return }
            finished = true
            hide()
            Task {
                do { completion(.success(try await CaptureEngine.image(SCContentFilter(desktopIndependentWindow: target.window)))) }
                catch { completion(.failure(error)) }
            }
        } else if let rect = highlight, rect.width >= 2, rect.height >= 2 {
            finished = true
            hide()
            completion(Result { try crop(rect, from: tiles) })
        } else {
            anchor = nil
            update(cursor)
        }
    }
}

@MainActor
private final class PickerView: NSView {
    let tile: Tile
    weak var selection: Selection?
    init(tile: Tile, selection: Selection) {
        self.tile = tile
        self.selection = selection
        super.init(frame: CGRect(origin: .zero, size: tile.frame.size))
        let cancel = NSButton(title: "取消截图", target: self, action: #selector(cancelPick))
        cancel.bezelStyle = .rounded
        cancel.sizeToFit()
        cancel.frame.origin = CGPoint(x: 20, y: 20)
        addSubview(cancel)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func cancelPick() { selection?.cancel() }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var hoverArea: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    private let outline = NSColor(srgbRed: 0.15, green: 0.94, blue: 0.95, alpha: 1)
    private func drawBadge(_ message: String, near p: CGPoint) {
        let label = message as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.white
        ]
        let size = label.size(withAttributes: attrs)
        let w = ceil(size.width) + 18, h = ceil(size.height) + 10
        let x = max(5, min(bounds.maxX-w-5, p.x + 16))
        let y = max(5, min(bounds.maxY-h-5, p.y - h - 12))
        let badge = CGRect(x: x, y: y, width: w, height: h)
        NSColor.black.withAlphaComponent(0.88).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 5, yRadius: 5).fill()
        label.draw(at: CGPoint(x: x+9, y: y+5), withAttributes: attrs)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let selection else { return }
        ctx.draw(tile.image, in: bounds)
        ctx.setFillColor(gray: 0, alpha: 0.35)
        ctx.fill(bounds)
        if let highlight = selection.highlight {
            let rect = highlight.offsetBy(dx: -tile.frame.minX, dy: -tile.frame.minY)
            ctx.saveGState()
            ctx.clip(to: rect)
            ctx.draw(tile.image, in: bounds)
            ctx.restoreGState()
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.stroke(rect, width: 5)
            ctx.setStrokeColor(outline.cgColor)
            ctx.stroke(rect, width: 3)
            for x in [rect.minX, rect.maxX] {
                for y in [rect.minY, rect.maxY] {
                    let handle = CGRect(x: x-3.5, y: y-3.5, width: 7, height: 7)
                    ctx.setFillColor(NSColor.white.cgColor)
                    ctx.fill(handle)
                    ctx.setStrokeColor(NSColor.black.cgColor)
                    ctx.stroke(handle, width: 1)
                }
            }
        }
        guard tile.frame.contains(selection.cursor) else { return }
        let cursor = CGPoint(x: selection.cursor.x-tile.frame.minX, y: selection.cursor.y-tile.frame.minY)
        if selection.mode == .region, let rect = selection.highlight, rect.width >= 1, rect.height >= 1 {
            let scale = selection.tiles.filter { $0.frame.intersects(rect) }
                .map { CGFloat($0.image.width)/$0.frame.width }.max() ?? 1
            drawBadge("\(Int(ceil(rect.width*scale))) × \(Int(ceil(rect.height*scale))) px · 松开截图", near: cursor)
        } else if selection.mode == .region {
            let lines = CGMutablePath()
            lines.move(to: CGPoint(x: bounds.minX, y: cursor.y))
            lines.addLine(to: CGPoint(x: bounds.maxX, y: cursor.y))
            lines.move(to: CGPoint(x: cursor.x, y: bounds.minY))
            lines.addLine(to: CGPoint(x: cursor.x, y: bounds.maxY))
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(3)
            ctx.addPath(lines)
            ctx.strokePath()
            ctx.setStrokeColor(outline.cgColor)
            ctx.setLineWidth(1)
            ctx.addPath(lines)
            ctx.strokePath()
            drawBadge("按住左键，拖动框选", near: cursor)
        } else {
            drawBadge("单击高亮窗口截图", near: cursor)
        }
    }
    private func point(_ event: NSEvent) -> CGPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }
    override func mouseDown(with event: NSEvent) {
        selection?.anchor = point(event)
        selection?.update(point(event))
    }
    override func mouseDragged(with event: NSEvent) { selection?.update(point(event)) }
    override func mouseMoved(with event: NSEvent) { selection?.update(point(event)) }
    override func mouseUp(with event: NSEvent) {
        selection?.update(point(event))
        selection?.select()
    }
    override func rightMouseDown(with event: NSEvent) { cancelPick() }
    override func cancelOperation(_ sender: Any?) { cancelPick() }
}
