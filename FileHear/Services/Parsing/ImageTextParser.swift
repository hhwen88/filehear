import CoreGraphics
import Foundation
import ImageIO
import Vision

// MARK: - 图片文字识别（离线 OCR）

/// JPG / JPEG / PNG / HEIC 这类图片没有文字层，先在本机用 Vision 认字，再走统一的朗读流水线。
///
/// 全程离线：`VNRecognizeTextRequest` 是系统端侧模型，不联网、不上传图片，
/// 也不需要相机权限（相册/文件里的图片由用户主动选择）。
enum ImageTextParser {

    static func parse(url: URL, fallbackTitle: String) throws -> ParsedDocument {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ParseError.unreadableFile(url.lastPathComponent)
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        // iOS 16+ 才会自动判断中/日/韩/英混排，部署目标是 iOS 18，这里只做防御性判断。
        if #available(iOS 16.0, *) {
            request.automaticallyDetectsLanguage = true
        }

        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation(of: source), options: [:])
        do {
            try handler.perform([request])
        } catch {
            throw ParseError.unreadableFile(url.lastPathComponent)
        }

        let observations = (request.results ?? []).compactMap { observation -> TextLine? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return TextLine(text: text, box: observation.boundingBox, confidence: candidate.confidence)
        }

        let paragraphs = group(observations)
        guard !paragraphs.isEmpty else {
            // 与「没有文字层」同一类问题：这张图里没有可朗读的文字。
            throw ParseError.emptyText
        }

        let body = paragraphs.joined(separator: "\n\n")
        return ParsedDocument(
            title: fallbackTitle,
            author: nil,
            blocks: [ParsedBlock(title: nil, text: body, pageIndex: nil)],
            warnings: []
        )
    }

    // MARK: 行 → 段

    private struct TextLine {
        var text: String
        var box: CGRect
        var confidence: Float
    }

    /// Vision 给的是「视觉行」，直接逐行朗读会把一句话读碎。
    /// 这里按纵向间距把相邻行并成段落，段与段之间留空行交给 `Reflow` 切段。
    private static func group(_ lines: [TextLine]) -> [String] {
        let sorted = lines
            .filter { $0.confidence > 0.2 }
            .sorted { left, right in
                if abs(left.box.maxY - right.box.maxY) > 0.008 {
                    return left.box.maxY > right.box.maxY
                }
                return left.box.minX < right.box.minX
            }
        guard !sorted.isEmpty else { return [] }

        var paragraphs: [[TextLine]] = []
        var current: [TextLine] = []

        for line in sorted {
            guard let previous = current.last else {
                current = [line]
                continue
            }
            let gap = previous.box.minY - line.box.maxY
            let reference = max(previous.box.height, line.box.height)
            // 行距小于 0.8 倍字高视为同一段；超过则换段（标题、列表、分栏之间通常有明显空隙）。
            if gap <= reference * 0.8 || gap < 0 {
                current.append(line)
            } else {
                paragraphs.append(current)
                current = [line]
            }
        }
        if !current.isEmpty { paragraphs.append(current) }

        return paragraphs.compactMap { group in
            let text = group.map(\.text).joined(separator: "\n")
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        }
    }

    private static func orientation(of source: CGImageSource) -> CGImagePropertyOrientation {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let raw = properties[kCGImagePropertyOrientation] as? UInt32,
              let value = CGImagePropertyOrientation(rawValue: raw) else {
            return .up
        }
        return value
    }
}