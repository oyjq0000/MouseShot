import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

enum InkTool: String, CaseIterable {
    case rectangle = "矩形", ellipse = "椭圆", arrow = "箭头", curvedArrow = "曲线箭头"
    case pen = "画笔", highlight = "高亮", number = "序号", text = "文字", mosaic = "马赛克", redact = "遮挡"

    var isPointTool: Bool { self == .text || self == .number }
    var isFreehand: Bool { self == .pen || self == .highlight }
    var symbol: String {
        switch self {
        case .rectangle: return "rectangle"
        case .ellipse: return "oval"
        case .arrow: return "arrow.up.right"
        case .curvedArrow: return "arrow.turn.up.right"
        case .pen: return "pencil"
        case .highlight: return "highlighter"
        case .number: return "number.circle"
        case .text: return "textformat"
        case .mosaic: return "square.grid.3x3.fill"
        case .redact: return "rectangle.fill"
        }
    }
}

enum InkColor: String, CaseIterable {
    case red = "红", orange = "橙", yellow = "黄", green = "绿", blue = "蓝", white = "白", black = "黑"
    var nsColor: NSColor {
        switch self {
        case .red: return NSColor(srgbRed: 0.94, green: 0.18, blue: 0.20, alpha: 1)
        case .orange: return NSColor(srgbRed: 1, green: 0.49, blue: 0.10, alpha: 1)
        case .yellow: return NSColor(srgbRed: 1, green: 0.85, blue: 0.12, alpha: 1)
        case .green: return NSColor(srgbRed: 0.12, green: 0.65, blue: 0.31, alpha: 1)
        case .blue: return NSColor(srgbRed: 0.12, green: 0.43, blue: 0.95, alpha: 1)
        case .white: return .white
        case .black: return .black
        }
    }
    var contrastingColor: NSColor {
        switch self {
        case .white, .yellow, .orange: return .black
        default: return .white
        }
    }
}

struct Mark {
    let tool: InkTool
    let start: CGPoint
    var end: CGPoint
    let unit: CGFloat
    var text = ""
    var color: InkColor = .red
    var width: CGFloat = 3
    var number = 1
    var points: [CGPoint] = []

    func draw(in ctx: CGContext, source: CGImage) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let rect = box(start, end)
        let ink = color.nsColor
        ctx.setStrokeColor(ink.cgColor)
        ctx.setFillColor(ink.cgColor)
        ctx.setLineWidth(width * unit)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch tool {
        case .rectangle:
            ctx.stroke(rect)
        case .ellipse:
            ctx.strokeEllipse(in: rect)
        case .arrow, .curvedArrow:
            let dx = end.x - start.x, dy = end.y - start.y
            let length = hypot(dx, dy)
            guard length > 0 else { return }
            var tangent = start
            ctx.move(to: start)
            if tool == .curvedArrow {
                let control = CGPoint(x: (start.x + end.x)/2 - dy*0.28,
                                      y: (start.y + end.y)/2 + dx*0.28)
                ctx.addQuadCurve(to: end, control: control)
                tangent = control
            } else {
                ctx.addLine(to: end)
            }
            let angle = atan2(end.y-tangent.y, end.x-tangent.x)
            let head = min(max(16, width*4)*unit, length*0.45)
            ctx.strokePath()
            for sign: CGFloat in [-1, 1] {
                ctx.move(to: end)
                ctx.addLine(to: CGPoint(x: end.x-head*cos(angle+sign*0.53), y: end.y-head*sin(angle+sign*0.53)))
            }
            ctx.strokePath()
        case .pen, .highlight:
            let path = points.isEmpty ? [start, end] : points
            guard path.count > 1 else { return }
            if tool == .highlight {
                ctx.setStrokeColor(ink.withAlphaComponent(0.32).cgColor)
                ctx.setLineWidth(max(12, width*5) * unit)
            }
            ctx.addLines(between: path)
            ctx.strokePath()
        case .number:
            let diameter = max(26, width*7) * unit
            let x = max(0, min(start.x-diameter/2, CGFloat(source.width)-diameter))
            let y = max(0, min(start.y-diameter/2, CGFloat(source.height)-diameter))
            let circle = CGRect(x: x, y: y, width: diameter, height: diameter)
            ctx.fillEllipse(in: circle)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            let label = String(number) as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: diameter*0.55, weight: .bold),
                .foregroundColor: color.contrastingColor
            ]
            let size = label.size(withAttributes: attrs)
            label.draw(at: CGPoint(x: circle.midX-size.width/2, y: circle.midY-size.height/2), withAttributes: attrs)
        case .redact:
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(rect.integral)
        case .text:
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: max(14, width*5+5)*unit, weight: .semibold),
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
    @Published var color = InkColor.red
    @Published var width: CGFloat = 3
    @Published var marks: [Mark] = []
    @Published private(set) var undone: [Mark] = []

    var nextNumber: Int { marks.filter { $0.tool == .number }.count + 1 }
    func add(_ mark: Mark) {
        marks.append(mark)
        undone.removeAll()
        feedback = ""
    }
    func undo() {
        guard let mark = marks.popLast() else { return }
        undone.append(mark)
        feedback = ""
    }
    func redo() {
        guard let mark = undone.popLast() else { return }
        marks.append(mark)
        feedback = ""
    }
    func drawMarks(in ctx: CGContext, draft: Mark? = nil) {
        let all = marks + (draft.map { [$0] } ?? [])
        for mark in all where mark.tool != .redact { mark.draw(in: ctx, source: image) }
        for mark in all where mark.tool == .redact { mark.draw(in: ctx, source: image) }
    }
    @Published var feedback = ""
    @Published private(set) var savedURL: URL?
    init(_ image: CGImage) { self.image = image }
    func render() throws -> CGImage {
        if marks.isEmpty { return image }
        let ctx = try bitmap(image.width, image.height)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        drawMarks(in: ctx)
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
        doc.drawMarks(in: ctx, draft: draft)
    }
    func imagePoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: max(0, min(CGFloat(doc.image.width), (p.x-imageRect.minX)/zoom)),
                       y: max(0, min(CGFloat(doc.image.height), (p.y-imageRect.minY)/zoom)))
    }
    override func mouseDown(with event: NSEvent) {
        guard imageRect.contains(convert(event.locationInWindow, from: nil)) else { return }
        let p = imagePoint(event)
        let mark = Mark(tool: doc.tool, start: p, end: p, unit: 1/zoom,
                        color: doc.color, width: doc.width, number: doc.nextNumber,
                        points: doc.tool.isFreehand ? [p] : [])
        doc.feedback = ""
        if doc.tool == .number {
            doc.add(mark)
            needsDisplay = true
        } else if doc.tool == .text, let window {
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
                self?.doc.add(completed)
            }
        } else {
            draft = mark
        }
    }
    override func mouseDragged(with event: NSEvent) {
        guard var mark = draft else { return }
        let p = imagePoint(event)
        mark.end = p
        if mark.tool.isFreehand, let last = mark.points.last,
           hypot(p.x-last.x, p.y-last.y)*zoom >= 0.8 { mark.points.append(p) }
        draft = mark
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        if let draft,
           (draft.tool.isFreehand ? draft.points.count > 1 : hypot(draft.end.x-draft.start.x, draft.end.y-draft.start.y)*zoom >= 2) {
            doc.add(draft)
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
    @State private var ocrInput: OCRInput?
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("标注", selection: $doc.tool) {
                    ForEach(InkTool.allCases, id: \.self) { tool in
                        Text(tool.rawValue).tag(tool)
                    }
                }.pickerStyle(.segmented).labelsHidden()
            }.padding([.top, .horizontal], 10)
            HStack(spacing: 8) {
                Picker("颜色", selection: $doc.color) {
                    ForEach(InkColor.allCases, id: \.self) { color in
                        Label(color.rawValue, systemImage: "circle.fill").foregroundStyle(Color(nsColor: color.nsColor)).tag(color)
                    }
                }.labelsHidden().frame(width: 68).help("标注颜色")
                Picker("粗细", selection: $doc.width) {
                    Text("细").tag(CGFloat(2))
                    Text("中").tag(CGFloat(3))
                    Text("粗").tag(CGFloat(6))
                }.labelsHidden().frame(width: 60).help("标注粗细")
                Button { doc.undo() } label: { Label("撤销", systemImage: "arrow.uturn.backward") }
                    .disabled(doc.marks.isEmpty)
                Button { doc.redo() } label: { Label("重做", systemImage: "arrow.uturn.forward") }
                    .disabled(doc.undone.isEmpty)
                Spacer(minLength: 4)
                Button("OCR") {
                    do {
                        ocrInput = OCRInput(image: try doc.render())
                    } catch { doc.feedback = error.localizedDescription }
                }.help("本机识别当前标注后的截图文字")
                Button("贴屏") {
                    do {
                        try PinBoard.shared.pin(try doc.render())
                        doc.feedback = "已贴屏，可拖动、缩放或关闭贴图"
                    } catch { doc.feedback = error.localizedDescription }
                }.help("将当前截图固定在桌面")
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
                Text(doc.feedback.isEmpty ? (doc.tool.isPointTool ? "单击图片放置" + doc.tool.rawValue : "在图片上拖动以添加" + doc.tool.rawValue) : doc.feedback)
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
        }.frame(minWidth: 740, minHeight: 350)
            .sheet(item: $ocrInput) { input in OCRPanel(image: input.image) }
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
    win.minSize = NSSize(width: 740, height: 390)
    win.center()
    return win
}
