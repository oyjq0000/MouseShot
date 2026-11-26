import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

enum InkTool: String, CaseIterable {
    case rectangle = "矩形", arrow = "箭头", text = "文字", mosaic = "马赛克"
    var symbol: String {
        switch self {
        case .rectangle: return "rectangle"
        case .arrow: return "arrow.up.right"
        case .text: return "textformat"
        case .mosaic: return "square.grid.3x3.fill"
        }
    }
}

struct Mark {
    let tool: InkTool
    let start: CGPoint
    let end: CGPoint
    let unit: CGFloat
    var text = ""

    func draw(in ctx: CGContext, source: CGImage) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let rect = box(start, end)
        let ink = NSColor.systemRed
        ctx.setStrokeColor(ink.cgColor)
        ctx.setFillColor(ink.cgColor)
        ctx.setLineWidth(3 * unit)
        ctx.setLineCap(.round)
        switch tool {
        case .rectangle:
            ctx.stroke(rect)
        case .arrow:
            let angle = atan2(end.y-start.y, end.x-start.x)
            let head = min(16*unit, hypot(end.x-start.x, end.y-start.y)*0.45)
            ctx.move(to: start)
            ctx.addLine(to: end)
            ctx.strokePath()
            for sign: CGFloat in [-1, 1] {
                ctx.move(to: end)
                ctx.addLine(to: CGPoint(x: end.x-head*cos(angle+sign*0.53), y: end.y-head*sin(angle+sign*0.53)))
            }
            ctx.strokePath()
        case .text:
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 20*unit, weight: .semibold),
                                                         .foregroundColor: ink, .backgroundColor: NSColor.white.withAlphaComponent(0.88)]
            let label = text as NSString
            let size = label.size(withAttributes: attrs)
            label.draw(at: CGPoint(x: max(0, min(start.x, CGFloat(source.width)-size.width)),
                                   y: max(0, min(start.y-size.height, CGFloat(source.height)-size.height))), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        case .mosaic:
            let region = rect.integral.intersection(CGRect(x: 0, y: 0, width: source.width, height: source.height))
            guard !region.isEmpty else { return }
            let topDown = CGRect(x: region.minX, y: CGFloat(source.height)-region.maxY, width: region.width, height: region.height)
            let block = max(10, 14*unit)
            // Fill first so a failed allocation cannot expose the selected pixels.
            ctx.setFillColor(gray: 0.2, alpha: 1)
            ctx.fill(region)
            guard let patch = source.cropping(to: topDown),
                  let small = try? bitmap(max(1, Int(region.width/block)), max(1, Int(region.height/block))) else { return }
            small.interpolationQuality = .high
            small.draw(patch, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
            if let blocks = small.makeImage() {
                ctx.interpolationQuality = .none
                ctx.draw(blocks, in: region)
            }
        }
    }
}

final class ShotDocument: ObservableObject {
    let image: CGImage
    @Published var tool = InkTool.rectangle
    @Published var marks: [Mark] = []
    @Published var feedback = ""
    @Published private(set) var savedURL: URL?
    init(_ image: CGImage) { self.image = image }
    func render() throws -> CGImage {
        if marks.isEmpty { return image }
        let ctx = try bitmap(image.width, image.height)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        for mark in marks { mark.draw(in: ctx, source: image) }
        guard let result = ctx.makeImage() else { throw ShotError("无法生成标注图像。") }
        return result
    }
    func png() throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw ShotError("无法创建 PNG。")
        }
        CGImageDestinationAddImage(dest, try render(), nil)
        guard CGImageDestinationFinalize(dest) else { throw ShotError("PNG 编码失败。") }
        return data as Data
    }
    func save(to url: URL) throws {
        try png().write(to: url, options: .atomic)
        savedURL = url
        feedback = "已保存 " + url.lastPathComponent
    }

    func copySavedPath(to board: NSPasteboard) throws {
        guard let savedURL else { throw ShotError("请先保存 PNG。") }
        board.clearContents()
        guard board.setString(savedURL.path, forType: .string) else { throw ShotError("文件路径复制失败。") }
        feedback = "已复制 Mac 文件路径"
    }

    func copy(to board: NSPasteboard) throws {
        let data = try png()
        let item = NSPasteboardItem()
        item.setData(data, forType: .png)
        if let tiff = NSBitmapImageRep(data: data)?.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        board.clearContents()
        guard board.writeObjects([item]) else { throw ShotError("剪贴板写入失败。") }
    }
}

@MainActor
final class InkCanvas: NSView {
    let doc: ShotDocument
    var draft: Mark?
    init(_ doc: ShotDocument) { self.doc = doc; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    var zoom: CGFloat {
        max(0.001, min((bounds.width-24)/CGFloat(doc.image.width), (bounds.height-24)/CGFloat(doc.image.height)))
    }
    var imageRect: CGRect {
        let size = CGSize(width: CGFloat(doc.image.width)*zoom, height: CGFloat(doc.image.height)*zoom)
        return CGRect(x: bounds.midX-size.width/2, y: bounds.midY-size.height/2, width: size.width, height: size.height)
    }
    override func resetCursorRects() { addCursorRect(imageRect, cursor: .crosshair) }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: imageRect)
        ctx.translateBy(x: imageRect.minX, y: imageRect.minY)
        ctx.scaleBy(x: zoom, y: zoom)
        ctx.draw(doc.image, in: CGRect(x: 0, y: 0, width: doc.image.width, height: doc.image.height))
        for mark in doc.marks { mark.draw(in: ctx, source: doc.image) }
        draft?.draw(in: ctx, source: doc.image)
    }
    func imagePoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: max(0, min(CGFloat(doc.image.width), (p.x-imageRect.minX)/zoom)),
                       y: max(0, min(CGFloat(doc.image.height), (p.y-imageRect.minY)/zoom)))
    }
    override func mouseDown(with event: NSEvent) {
        guard imageRect.contains(convert(event.locationInWindow, from: nil)) else { return }
        let p = imagePoint(event)
        let mark = Mark(tool: doc.tool, start: p, end: p, unit: 1/zoom)
        doc.feedback = ""
        if doc.tool == .text, let window {
            let alert = NSAlert()
            alert.messageText = "添加文字"
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            field.placeholderString = "输入标注文字"
            alert.accessoryView = field
            alert.addButton(withTitle: "添加")
            alert.addButton(withTitle: "取消")
            alert.window.initialFirstResponder = field
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn, !field.stringValue.isEmpty else { return }
                var completed = mark
                completed.text = field.stringValue
                self?.doc.marks.append(completed)
            }
        } else {
            draft = mark
        }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let mark = draft else { return }
        draft = Mark(tool: mark.tool, start: mark.start, end: imagePoint(event), unit: mark.unit)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        if let draft, hypot(draft.end.x-draft.start.x, draft.end.y-draft.start.y)*zoom >= 2 {
            doc.marks.append(draft)
        }
        draft = nil
        needsDisplay = true
    }
}

struct CanvasHost: NSViewRepresentable {
    @ObservedObject var doc: ShotDocument
    func makeNSView(context: Context) -> InkCanvas { InkCanvas(doc) }
    func updateNSView(_ nsView: InkCanvas, context: Context) { nsView.needsDisplay = true }
}

struct EditorView: View {
    @ObservedObject var doc: ShotDocument
    let save: () -> Void
    @State private var copyConfirmation: UUID?
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("标注", selection: $doc.tool) {
                    ForEach(InkTool.allCases, id: \.self) { tool in
                        Label(tool.rawValue, systemImage: tool.symbol).tag(tool)
                    }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Button("撤销") {
                    _ = doc.marks.popLast()
                    doc.feedback = ""
                }.disabled(doc.marks.isEmpty)
                Spacer()
                Button {
                    do {
                        try doc.copy(to: .general)
                        doc.feedback = "已复制到 Mac 剪贴板"
                        copyConfirmation = UUID()
                    } catch {
                        copyConfirmation = nil
                        doc.feedback = error.localizedDescription
                    }
                } label: {
                    if copyConfirmation != nil && doc.feedback == "已复制到 Mac 剪贴板" {
                        Label("已复制", systemImage: "checkmark")
                    } else { Text("复制图片") }
                }
                .task(id: copyConfirmation) {
                    guard copyConfirmation != nil else { return }
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    copyConfirmation = nil
                }
                Button("保存 PNG…", action: save).buttonStyle(.borderedProminent)
            }.padding(10)
            Divider()
            CanvasHost(doc: doc)
            Divider()
            HStack {
                Text(doc.feedback.isEmpty ? (doc.tool == .text ? "单击图片放置文字" : "在图片上拖动以添加" + doc.tool.rawValue) : doc.feedback)
                Spacer()
                if doc.savedURL != nil {
                    Button("复制文件路径") {
                        do { try doc.copySavedPath(to: .general) }
                        catch { doc.feedback = error.localizedDescription }
                    }
                    .help(doc.savedURL?.path ?? "")
                }
                Text("\(doc.image.width) × \(doc.image.height) px").monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary).padding(8)
        }.frame(minWidth: 560, minHeight: 300)
    }
}

@MainActor
func makeEditor(_ image: CGImage) -> NSWindow {
    let doc = ShotDocument(image)
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 530),
                       styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    win.title = "MouseShot · 截图"
    win.isReleasedWhenClosed = false
    win.contentView = NSHostingView(rootView: EditorView(doc: doc) { [weak win] in
        guard let win else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        let date = DateFormatter()
        date.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        panel.nameFieldStringValue = "截图_" + date.string(from: Date()) + ".png"
        panel.beginSheetModal(for: win) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try doc.save(to: url)
            } catch { doc.feedback = error.localizedDescription }
        }
    })
    win.minSize = NSSize(width: 600, height: 340)
    win.center()
    return win
}
