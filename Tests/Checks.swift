import AppKit
import Carbon.HIToolbox
import ImageIO
import ScreenCaptureKit

func check(_ condition: Bool, _ note: String) throws {
    guard condition else { throw ShotError("FAIL " + note) }
    print("PASS " + note)
}

func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
    let r = CGRect(x: x, y: image.height-y-1, width: 1, height: 1)
    let ctx = try bitmap(1, 1)
    ctx.draw(image.cropping(to: r)!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
    return Array(UnsafeBufferPointer(start: p, count: 4))
}

func sampleImage() throws -> CGImage {
    let ctx = try bitmap(120, 80)
    for x in 0..<120 {
        for y in 0..<80 {
            ctx.setFillColor(red: x % 2 == 0 ? 1 : 0, green: y < 40 ? 1 : 0, blue: y >= 40 ? 1 : 0, alpha: 1)
            ctx.fill(CGRect(x: x, y: y, width: 1, height: 1))
        }
    }
    return ctx.makeImage()!
}

@main
struct Checks {
    @MainActor static func main() async {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if CommandLine.arguments.contains("--fixture") { LiveFlows.serveFixture(); return }
        do {
            try await run()
            print("CHECKS COMPLETE")
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
    @MainActor static func run() async throws {
        let image = try sampleImage()
        let retina = Tile(frame: CGRect(x: -60, y: -12, width: 60, height: 40), image: image)
        let standard = Tile(frame: CGRect(x: 0, y: 0, width: 120, height: 80), image: image)
        let cropImage = try crop(CGRect(x: -58, y: -10, width: 4, height: 6), from: [retina])
        try check(cropImage.width == 8 && cropImage.height == 12, "Retina crop keeps native pixels")
        try check(try pixel(cropImage, 0, 0) == pixel(image, 4, 4), "negative desktop origin and vertical orientation")
        let wide = try crop(CGRect(x: -3, y: -4, width: 8, height: 12), from: [retina, standard])
        try check(wide.width == 16 && wide.height == 24, "mixed-DPI cross-display output size")
        try check(try pixel(wide, 9, 1) == [0,0,0,255], "display gap uses black")
        try check(try pixel(wide, 1, 1)[1] == 255 && pixel(wide, 10, 16)[1] == 255, "both display tiles present")
        let doc = ShotDocument(image)
        let a = CGPoint(x: 12, y: 8), b = CGPoint(x: 50, y: 28)
        for tool in InkTool.allCases {
            doc.marks = [Mark(tool: tool, start: a, end: b, unit: 1, text: "示例")]
            let result = try doc.render()
            try check(result.width == 120 && result.height == 80, tool.rawValue + " export dimensions")
            let original = try bitmap(120, 80)
            let annotated = try bitmap(120, 80)
            let rect = CGRect(x: 0, y: 0, width: 120, height: 80)
            original.draw(image, in: rect)
            annotated.draw(result, in: rect)
            try check(memcmp(original.data!, annotated.data!, original.bytesPerRow*80) != 0, tool.rawValue + " changes exported pixels")
            if tool == .mosaic {
                try check(try pixel(result, 15, 11) == pixel(result, 16, 11), "mosaic removes adjacent stripe detail")
                try check(try pixel(result, 15, 11)[1] == 255 && pixel(result, 15, 60) == pixel(image, 15, 60), "mosaic affects intended vertical region")
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".png")
        defer { try? FileManager.default.removeItem(at: url) }
        try check(doc.savedURL == nil, "path action requires a successful save")
        let originalClipboard = NSPasteboard.general.changeCount
        try doc.save(to: url)
        try check(doc.savedURL == url && NSPasteboard.general.changeCount == originalClipboard, "saving remembers file without changing clipboard")
        let invalid = url.appendingPathComponent("unwritable.png")
        do { try doc.save(to: invalid) } catch {}
        try check(doc.savedURL == url, "failed save preserves last successful path")
        let saved = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        try check(saved?.width == image.width, "saved PNG decodes")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try doc.copy(to: board)
        try check(board.data(forType: .png) != nil && board.data(forType: .tiff) != nil, "PNG and TIFF on isolated pasteboard")
        try doc.copySavedPath(to: board)
        try check(board.string(forType: .string) == url.path, "explicit path copy uses last successful save")
        doc.marks.removeLast()
        try check(try doc.render() === image, "undo restores unmodified source")
        let edits = ShotDocument(image)
        let first = Mark(tool: .number, start: a, end: a, unit: 1, number: edits.nextNumber)
        edits.add(first)
        edits.add(Mark(tool: .number, start: b, end: b, unit: 1, number: edits.nextNumber))
        try check(edits.marks.map(\.number) == [1, 2], "click numbering increments")
        edits.undo()
        try check(edits.nextNumber == 2 && edits.undone.count == 1, "undo restores next sequence number")
        edits.redo()
        try check(edits.marks.map(\.number) == [1, 2] && edits.undone.isEmpty, "redo restores sequence")
        edits.undo()
        edits.add(Mark(tool: .pen, start: a, end: b, unit: 1, color: .blue, width: 6, points: [a, b]))
        try check(edits.undone.isEmpty && edits.marks.last?.color == .blue, "new edit clears redo and preserves style")
        let masked = ShotDocument(image)
        masked.add(Mark(tool: .redact, start: a, end: b, unit: 1))
        masked.add(Mark(tool: .mosaic, start: a, end: b, unit: 1))
        try check(try pixel(masked.render(), 20, 15) == [0,0,0,255], "opaque redaction cannot be covered by a later mosaic")
        let textBitmap = try bitmap(640, 160)
        textBitmap.setFillColor(gray: 1, alpha: 1)
        textBitmap.fill(CGRect(x: 0, y: 0, width: 640, height: 160))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: textBitmap, flipped: false)
        ("HELLO WORLD 1234" as NSString).draw(at: CGPoint(x: 20, y: 52), withAttributes: [
            .font: NSFont.systemFont(ofSize: 44, weight: .semibold),
            .foregroundColor: NSColor.black
        ])
        NSGraphicsContext.restoreGraphicsState()
        let textImage = textBitmap.makeImage()!
        let recognized = try LocalOCR.recognize(textImage)
        try check(recognized.uppercased().contains("HELLO WORLD") && recognized.contains("1234"), "native OCR reads fixture text")
        let redacted = ShotDocument(textImage)
        redacted.add(Mark(tool: .redact, start: .zero, end: CGPoint(x: 640, y: 160), unit: 1))
        try check(try LocalOCR.recognize(redacted.render()).isEmpty, "OCR of rendered redaction does not recover original text")
        let editor = makeEditor(image)
        editor.contentView?.layoutSubtreeIfNeeded()
        try check(editor.contentView != nil, "native editor created")

        let domain = "local.mouseshot.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let keys = HotKeys(defaults: defaults)
        let f19 = Shortcut(code: 80, modifiers: 0)
        try keys.set(f19, for: .region)
        try check(keys.values[.region] == f19, "register single F19")
        do { try keys.set(f19, for: .window) } catch { }
        try check(keys.values[.window] == nil && keys.values[.region] == f19, "hotkey conflict preserves original registration")
        try keys.set(Shortcut(code: 0, modifiers: UInt32(cmdKey | shiftKey | optionKey | controlKey)), for: .region)
        try keys.set(nil, for: .region)
        try check(keys.values.isEmpty, "replace and clear hotkey")
        let settings = NSHostingFixture.settings(keys)
        try check(settings.fittingSize.width > 300, "settings controls laid out")

        var brightness: Float = 0.65
        var canWrite = true
        let blanking = ScreenBlanking(backlight: Backlight(read: { _ in brightness }, write: { _, value in
            guard canWrite else { return false }
            brightness = value
            return true
        }))
        try blanking.blank(1)
        try blanking.blank(1)
        try check(brightness == 0 && blanking.isBlanked, "blank built-in display and retain original brightness")
        try blanking.restore()
        try check(brightness == 0.65 && !blanking.isBlanked, "restore the previous brightness")
        try blanking.blank(1)
        brightness = 0.35
        blanking.checkBrightness()
        try blanking.restore()
        try check(brightness == 0.35 && !blanking.isBlanked, "honor manual brightness changes")
        canWrite = false
        do { try blanking.blank(1) } catch {}
        try check(!blanking.isBlanked && brightness == 0.35, "failed write leaves screen unchanged")
        let unavailable = ScreenBlanking(backlight: nil)
        do { try unavailable.blank(1) } catch {}
        try check(!unavailable.isBlanked, "missing display API is handled safely")

        let orb = Orb(defaults: defaults) { }
        try check(orb.panel.level == .statusBar && orb.panel.styleMask.contains(.nonactivatingPanel), "floating nonactivating panel")
        guard let screen = NSScreen.main else { throw ShotError("no active screen") }
        let pin = try PinBoard.shared.pin(image)
        try check(pin.isVisible && pin.level == .floating && PinBoard.shared.contains(pin), "screenshot pin opens as a floating panel")
        PinBoard.shared.closeAll()
        try check(!PinBoard.shared.hasPins && !pin.isVisible, "closing pins releases their board entries")
        let tile = Tile(frame: screen.frame, image: image)
        var ended = false
        let picker = Selection(mode: .region, tiles: [tile], targets: []) { result in
            if case .success(nil) = result { ended = true }
        }
        picker.show()
        try check(picker.panels.count == 1 && picker.panels[0].isVisible, "native region overlay opens")
        let cancel = picker.panels[0].contentView?.subviews.compactMap { $0 as? NSButton }.first
        cancel?.performClick(nil)
        try check(ended && picker.panels.isEmpty, "mouse cancel dismisses overlay")
        if CGPreflightScreenCaptureAccess() {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let session = CGSessionCopyCurrentDictionary() as NSDictionary?
            if content.displays.isEmpty && session?["CGSSessionScreenIsLocked"] as? Bool == true {
                print("SKIP live capture: macOS session is locked")
                return
            }
            let frames = try await CaptureEngine.tiles(content, screens: [screen])
            let expected = Int((screen.frame.width * screen.backingScaleFactor).rounded())
            try check(frames.first?.image.width == expected, "live display capture at backing resolution (memory only)")
            try await LiveFlows.exercise(screen)
        } else {
            print("SKIP live capture: test process has no screen recording permission")
        }
    }
}

import SwiftUI

@MainActor
private enum NSHostingFixture {
    static func settings(_ keys: HotKeys) -> NSView { NSHostingView(rootView: PreferencesView(hotKeys: keys)) }
}
