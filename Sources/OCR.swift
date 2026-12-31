import AppKit
import SwiftUI
import Vision

enum LocalOCR {
    static func recognize(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let supported = try request.supportedRecognitionLanguages()
        let preferred = ["zh-Hans", "en-US"].filter { supported.contains($0) }
        if !preferred.isEmpty { request.recognitionLanguages = preferred }
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

struct OCRInput: Identifiable {
    let id = UUID()
    let image: CGImage
}

struct OCRPanel: View {
    let image: CGImage
    @Environment(\.dismiss) private var dismiss
    @State private var result: String?
    @State private var errorMessage: String?
    @State private var feedback = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("截图文字识别").font(.headline)
            Text("仅在本机识别当前标注后的图片，不上传内容。")
                .font(.caption).foregroundStyle(.secondary)
            if let result {
                if result.isEmpty {
                    ContentUnavailableView("未识别到文字", systemImage: "text.magnifyingglass")
                } else {
                    ScrollView {
                        Text(result).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }.background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }
            } else if let errorMessage {
                Text(errorMessage).foregroundStyle(.secondary)
            } else {
                ProgressView("正在识别…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Text(feedback).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("复制全文") {
                    guard let result, !result.isEmpty else { return }
                    let board = NSPasteboard.general
                    board.clearContents()
                    feedback = board.setString(result, forType: .string) ? "已复制" : "复制失败"
                }.disabled(result?.isEmpty != false).buttonStyle(.borderedProminent)
                Button("关闭") { dismiss() }
            }
        }
        .padding(16).frame(width: 520, height: 340)
        .task {
            do {
                let recognized = try await Task.detached(priority: .userInitiated) {
                    try LocalOCR.recognize(image)
                }.value
                guard !Task.isCancelled else { return }
                result = recognized
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = "识别失败：" + error.localizedDescription
            }
        }
    }
}
