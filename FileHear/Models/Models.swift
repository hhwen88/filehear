import Foundation
import UniformTypeIdentifiers

// MARK: - 文档格式

enum FHDocumentFormat: String, Codable, CaseIterable, Sendable {
    case pdf
    case epub
    case docx
    /// Word 97–2003 的二进制 .doc（CFB 容器 + piece table），不是 .docx 的旧扩展名。
    case doc
    case txt
    case markdown
    case html
    /// JPG / JPEG / PNG / HEIC 等位图：走端侧 Vision OCR，读之前先认字。
    case image

    /// 从文件扩展名推断格式。
    static func from(fileExtension ext: String) -> FHDocumentFormat? {
        switch ext.lowercased() {
        case "pdf": return .pdf
        case "epub": return .epub
        case "docx": return .docx
        case "doc": return .doc
        case "txt", "text": return .txt
        case "md", "markdown": return .markdown
        case "html", "htm": return .html
        case "jpg", "jpeg", "png", "heic", "heif": return .image
        default: return nil
        }
    }

    /// 文件选择器与「用其他应用打开」共用的扩展名清单，界面提示也用它。
    static let supportedExtensions: [String] = [
        "pdf", "epub", "docx", "doc", "txt", "md", "markdown", "html", "htm",
        "jpg", "jpeg", "png", "heic", "heif"
    ]

    /// 文件选择器允许的类型：与 `supportedExtensions` 完全对齐，
    /// 避免用户选中 .pages / .rtf / .zip 之后才在解析阶段失败。
    /// 放在格式枚举上，是因为「书库页」和「导入面板」两处都要弹文件选择器，
    /// 各写一份迟早会走偏。
    static var importableContentTypes: [UTType] {
        var types: [UTType] = [.pdf, .plainText, .html, .jpeg, .png]
        if let heic = UTType(filenameExtension: "heic") { types.append(heic) }
        if let heif = UTType(filenameExtension: "heif") { types.append(heif) }
        for ext in supportedExtensions {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        // Word 97 的 UTI 在部分系统上不会由扩展名自动推断出来，这里显式补一条。
        if let legacyDoc = UTType("com.microsoft.word.doc") { types.append(legacyDoc) }

        var seen = Set<String>()
        return types.filter { seen.insert($0.identifier).inserted }
    }

    var displayName: String {
        switch self {
        case .pdf: return "PDF"
        case .epub: return "EPUB"
        case .docx: return "DOCX"
        case .doc: return "DOC"
        case .txt: return L("format.txt")
        case .markdown: return "Markdown"
        case .html: return "HTML"
        case .image: return L("format.image")
        }
    }

    /// 书库列表左侧色块用。
    var badgeColorHex: String {
        switch self {
        case .pdf: return "D9534F"
        case .epub: return "2F855A"
        case .docx: return "2B6CB0"
        case .doc: return "1F4E79"
        case .txt: return "6B7280"
        case .markdown: return "805AD5"
        case .html: return "C05621"
        case .image: return "0E9384"
        }
    }
}

// MARK: - 段落级时间轴

/// 句级切分后的一段可朗读文本。
///
/// `charStart` / `charLength` 是**章节全文的 UTF-16 偏移**（与 NSAttributedString 的
/// NSRange 同一坐标系），这样朗读回调的逐词 range 可以直接映射到正文高亮，
/// 不需要二次查表。
struct FHSegment: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var chapterIndex: Int
    var index: Int
    var text: String
    var charStart: Int
    var charLength: Int
    var paragraphIndex: Int

    var range: NSRange { NSRange(location: charStart, length: charLength) }

    /// 预估朗读秒数（按当前语速会在 UI 层再折算）。
    var estimatedSeconds: Double { SpeechEstimator.seconds(for: text, speed: 1.0) }
}

// MARK: - 章节

struct FHChapter: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var index: Int
    var title: String
    /// 章节全文（段落之间用单个 "\n" 连接）。所有段落的偏移都以它为基准。
    var text: String
    var paragraphs: [String]
    var segments: [FHSegment]
    /// PDF 的物理页码（1 起），其它格式为 nil。
    var pageIndex: Int?

    var characterCount: Int { text.utf16.count }

    var estimatedSeconds: Double {
        segments.reduce(0) { $0 + $1.estimatedSeconds }
    }

    /// 命中测试：字符偏移 → 所属段落。
    func segment(containingCharacter index: Int) -> FHSegment? {
        guard !segments.isEmpty else { return nil }
        var low = 0
        var high = segments.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let segment = segments[mid]
            if index < segment.charStart {
                high = mid - 1
            } else if index >= segment.charStart + segment.charLength {
                low = mid + 1
            } else {
                return segment
            }
        }
        // 点在段落间隙（换行）上时落到最近的一段，避免点击无响应。
        if index < 0 { return segments.first }
        return segments.last
    }

    func segment(at index: Int) -> FHSegment? {
        guard index >= 0 && index < segments.count else { return nil }
        return segments[index]
    }
}

// MARK: - 文档

struct FHDocument: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var author: String?
    var format: FHDocumentFormat
    /// 用户看到的原始文件名（含扩展名）。
    var fileName: String
    /// 沙盒内 files/ 目录下的实际文件名。
    var storedFileName: String
    var byteSize: Int
    var characterCount: Int
    var createdAt: Date
    var chapters: [FHChapter]
    /// 导入时发现的问题（如扫描版 PDF 无文字层），朗读前如实告知用户。
    var warnings: [String]
    /// 所属分类（书库可自建分类）；nil 表示未分类。
    var collectionID: String? = nil

    var segmentCount: Int {
        chapters.reduce(0) { $0 + $1.segments.count }
    }

    var estimatedSeconds: Double {
        chapters.reduce(0) { $0 + $1.estimatedSeconds }
    }

    func chapter(at index: Int) -> FHChapter? {
        guard index >= 0 && index < chapters.count else { return nil }
        return chapters[index]
    }

    /// 汇总成书库列表用的摘要。
    func summary() -> FHDocumentSummary {
        FHDocumentSummary(
            id: id,
            title: title,
            author: author,
            format: format,
            storedFileName: storedFileName,
            characterCount: characterCount,
            byteSize: byteSize,
            chapterCount: chapters.count,
            segmentCount: segmentCount,
            createdAt: createdAt,
            estimatedSeconds: estimatedSeconds,
            warningsCount: warnings.count,
            collectionID: collectionID
        )
    }
}

// MARK: - 书库摘要（列表用，不含正文）

struct FHDocumentSummary: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var author: String?
    var format: FHDocumentFormat
    /// 沙盒 files/ 下保存的原文件副本名；删除文档时据此清理磁盘。
    var storedFileName: String
    var characterCount: Int
    var byteSize: Int
    var chapterCount: Int
    var segmentCount: Int
    var createdAt: Date
    var estimatedSeconds: Double
    var warningsCount: Int
    /// 所属分类；nil 表示未分类（兼容旧 index：缺键即 nil）。
    var collectionID: String? = nil
}

// MARK: - 分类

struct FHCollection: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var createdAt: Date
    /// SF Symbols 名称，用于分类图标。
    var symbol: String

    init(id: String = UUID().uuidString,
         name: String,
         createdAt: Date = Date(),
         symbol: String = "folder") {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.symbol = symbol
    }
}

// MARK: - 播放进度

struct FHProgress: Codable, Hashable, Sendable {
    var chapterIndex: Int
    var segmentIndex: Int
    var charOffsetInChapter: Int
    var updatedAt: Date

    static func empty() -> FHProgress {
        FHProgress(chapterIndex: 0, segmentIndex: 0, charOffsetInChapter: 0, updatedAt: Date())
    }
}

// MARK: - 章节标题生成

enum FHChapterTitle {
    /// 从正文首行提炼章节标题：太短且不像正文的短行才算标题，
    /// 否则回落到「第 N 章 / 第 N 页」。
    static func derive(fromFirstParagraph paragraph: String?, ordinal: Int, isPDFPage: Bool) -> String {
        if let raw = paragraph {
            let line = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: "\n")
                .first ?? ""
            let candidate = line.trimmingCharacters(in: .whitespaces)
            if candidate.count >= 2 && candidate.count <= 40 {
                let hasSentenceEnd = candidate.contains("。")
                    || candidate.contains("！")
                    || candidate.contains("？")
                    || candidate.hasSuffix(".")
                if !hasSentenceEnd {
                    return candidate
                }
            }
        }
        if isPDFPage {
            return L("chapter.page", ordinal)
        }
        return L("chapter.ordinal", ordinal)
    }
}