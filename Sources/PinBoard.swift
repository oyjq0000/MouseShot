import AppKit

@MainActor
final class PinBoard: NSObject, NSWindowDelegate {
    static let shared = PinBoard()
    private var panels: [NSPanel] = []
    private var costs: [ObjectIdentifier: Int] = [:]
    private let maximumCount = 8
    private let maximumBytes = 128 * 1024 * 1024

    var hasPins: Bool { !panels.isEmpty }
    func contains(_ window: NSWindow) -> Bool { panels.contains { $0 === window } }
    func closeAll() { for panel in Array(panels) { panel.close() } }

    @discardableResult
    func pin(_ image: CGImage) throws -> NSPanel {
        let cost = image.bytesPerRow * image.height
        guard panels.count < maximumCount, cost <= maximumBytes - costs.values.reduce(0, +) else {
            throw ShotError("贴图数量或内存已达上限，请先关闭部分贴图。")
        }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else {
            throw ShotError("未找到显示器。")
        }
        let area = screen.visibleFrame
        let scale = min(1 / max(screen.backingScaleFactor, 1),
                        min(min(700, area.width*0.8)/CGFloat(image.width),
                            min(480, area.height*0.75)/CGFloat(image.height)))
        let size = NSSize(width: max(140, CGFloat(image.width)*scale),
                          height: max(80, CGFloat(image.height)*scale))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = "MouseShot · 贴图"
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.minSize = NSSize(width: 140, height: 100)
        panel.contentView = PinImageView(image)
        panel.delegate = self
        let offset = CGFloat(panels.count * 20)
        panel.setFrameOrigin(NSPoint(x: max(area.minX, min(area.maxX-panel.frame.width, area.midX-panel.frame.width/2+offset)),
                                      y: max(area.minY, min(area.maxY-panel.frame.height, area.midY-panel.frame.height/2-offset))))
        panels.append(panel)
        costs[ObjectIdentifier(panel)] = cost
        panel.orderFrontRegardless()
        return panel
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel else { return }
        panels.removeAll { $0 === panel }
        costs.removeValue(forKey: ObjectIdentifier(panel))
    }
}

@MainActor
private final class PinImageView: NSImageView {
    init(_ cgImage: CGImage) {
        super.init(frame: .zero)
        image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        imageScaling = .scaleProportionallyUpOrDown
        imageAlignment = .alignCenter
        toolTip = "拖动图片移动贴图，滚轮缩放；也可拖动窗口边缘调整大小"
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    override func scrollWheel(with event: NSEvent) {
        guard let window, let area = window.screen?.visibleFrame, event.scrollingDeltaY != 0 else { return }
        let old = window.frame
        let factor = exp(max(-0.2, min(0.2, event.scrollingDeltaY*0.025)))
        let width = min(area.width, max(window.minSize.width, old.width*factor))
        let height = min(area.height, max(window.minSize.height, old.height*factor))
        let origin = CGPoint(x: max(area.minX, min(area.maxX-width, old.midX-width/2)),
                             y: max(area.minY, min(area.maxY-height, old.midY-height/2)))
        window.setFrame(CGRect(origin: origin, size: CGSize(width: width, height: height)), display: true)
    }
}
