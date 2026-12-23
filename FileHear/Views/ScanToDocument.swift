import SwiftUI
import UIKit
import Vision
import VisionKit

// MARK: - 端侧 OCR

/// 拍照朗读用的文字识别：全部走 Vision 端侧模型，不联网、不上传。
enum TextRecognizer {

    /// OCR 语言：跟随当前界面语言给一个合理集合，中文/英文必备，
    /// 其余语言在设备支持时追加（Vision 支持的语言随系统版本变化，传不支持的会抛错，所以先求交集）。
    private static var recognitionLanguages: [String] {
        var wanted: [String] = ["zh-Hans", "en-US"]
        let code = LanguageManager.shared.contentLanguageCode
        switch code {
        case "zh-CN": wanted.insert("zh-Hant", at: 1)
        case "en-US": break
        default: wanted.append(code)
        }
        let supported = (try? VNRecognizeTextRequest.supportedRecognitionLanguages(
            for: .accurate,
            revision: VNRecognizeTextRequestRevision3
        )) ?? []
        let filtered = wanted.filter { supported.contains($0) }
        return filtered.isEmpty ? ["en-US"] : filtered
    }

    /// 识别单张图片。`completion` 一定在主线程回调。
    static func recognize(image: UIImage, completion: @escaping (String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let text = recognizeSync(image: image)
            DispatchQueue.main.async { completion(text) }
        }
    }

    static func recognizeSync(image: UIImage) -> String {
        guard let cgImage = image.cgImage else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = recognitionLanguages

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: exifOrientation(image.imageOrientation))
        do {
            try handler.perform([request])
        } catch {
            return ""
        }
        let observations = request.results ?? []
        // Vision 不保证顺序，按纵向位置重排成自然阅读顺序（从上到下、从左到右）。
        let lines = observations.compactMap { observation -> (CGFloat, CGFloat, String)? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            return (1 - box.midY, box.minX, candidate.string)
        }
        .sorted { left, right in
            if abs(left.0 - right.0) > 0.012 { return left.0 < right.0 }
            return left.1 < right.1
        }
        .map { $0.2 }

        return joinLines(lines)
    }

    /// 合并断行：英文行之间补空格，中文行直接接上；空行保留为段落分隔。
    private static func joinLines(_ lines: [String]) -> String {
        var result = ""
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else {
                if !result.isEmpty { result.append("\n") }
                continue
            }
            if let last = result.last, last != "\n", last.isASCII, last.isLetter || last.isNumber {
                result.append(" ")
            }
            result.append(trimmed)
            result.append("\n")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// UIImage 的拍摄方向 → EXIF 方向。单独写成自由函数，避免和系统同名初始化器冲突。
private func exifOrientation(_ orientation: UIImage.Orientation) -> CGImagePropertyOrientation {
    switch orientation {
    case .up: return .up
    case .down: return .down
    case .left: return .left
    case .right: return .right
    case .upMirrored: return .upMirrored
    case .downMirrored: return .downMirrored
    case .leftMirrored: return .leftMirrored
    case .rightMirrored: return .rightMirrored
    @unknown default: return .up
    }
}

// MARK: - 相机扫描

/// 系统文档相机（自动裁边、多页）。识别完成后把合并文本交给上层确认再入库。
struct DocumentCameraView: UIViewControllerRepresentable {
    var onRecognized: (String) -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onRecognized: onRecognized, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        private let onRecognized: (String) -> Void
        private let onCancel: () -> Void
        /// 二次确认：避免 UIViewRepresentable 被重建导致重复回调。
        private var finished = false

        init(onRecognized: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
            self.onRecognized = onRecognized
            self.onCancel = onCancel
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            guard !finished else { return }
            finished = true
            onCancel()
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                          didFailWithError error: Error) {
            guard !finished else { return }
            finished = true
            onCancel()
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                          didFinishWith scan: VNDocumentCameraScan) {
            guard !finished else { return }
            finished = true
            let pages = (0..<scan.pageCount).map { scan.imageOfPage(at: $0) }
            let combined = pages.map { TextRecognizer.recognizeSync(image: $0) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
            DispatchQueue.main.async {
                if combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.onRecognized("")
                } else {
                    self.onRecognized(combined)
                }
            }
        }
    }
}

// MARK: - 识别结果确认

/// 识别只是起点：OCR 难免错字，让用户在入库前扫一眼、改标题，
/// 比直接把错字喂给朗读要好得多。
struct ScanReviewView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: AppSettings

    @State private var title: String
    @State private var body_: String
    @State private var isSaving = false

    init(recognizedText: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        _title = State(initialValue: L("scan.autoTitle", formatter.string(from: Date())))
        _body_ = State(initialValue: recognizedText)
    }

    private var canSave: Bool {
        body_.trimmingCharacters(in: .whitespacesAndNewlines).count >= 20 && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L("scan.titlePlaceholder"), text: $title)
                } header: {
                    Text(L("scan.title"))
                }

                Section {
                    TextEditor(text: $body_)
                        .frame(minHeight: 220)
                        .font(.body)
                } header: {
                    Text(L("scan.text"))
                } footer: {
                    Text(L("scan.text.footer"))
                }
            }
            .navigationTitle(L("scan.review.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L("common.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("common.save")) {
                        save()
                    }
                    .disabled(!canSave)
                }
            }
        }
    }

    private func save() {
        isSaving = true
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            let summary = await library.importText(body_, title: name.isEmpty ? L("scan.defaultTitle") : name)
            isSaving = false
            if summary != nil {
                settings.selectionHaptic()
                dismiss()
            }
        }
    }
}