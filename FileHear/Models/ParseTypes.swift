import Foundation

// MARK: - 解析中间结构

/// 解析器输出的逻辑块：一个块对应未来的一个章节候选。
struct ParsedBlock: Sendable {
    /// 解析器已经确定的标题（EPUB 目录、DOCX 标题样式、Markdown #），可为空。
    var title: String?
    var text: String
    /// PDF 物理页码（1 起）；非 PDF 为 nil。
    var pageIndex: Int?
}

/// 解析器的完整输出。
struct ParsedDocument: Sendable {
    var title: String
    var author: String?
    var blocks: [ParsedBlock]
    var warnings: [String]
}

// MARK: - 错误

enum ParseError: LocalizedError {
    case unsupportedFormat(String)
    case fileTooLarge(Int)
    case unreadableFile(String)
    case corruptedArchive(String)
    case emptyText
    case emptyDocument
    case zipUnsupported(String)
    case formatRequiresOCR

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            return L("error.unsupportedFormat", ext)
        case .fileTooLarge(let mb):
            return L("error.fileTooLarge", mb)
        case .unreadableFile(let name):
            return L("error.unreadableFile", name)
        case .corruptedArchive(let detail):
            return L("error.corruptedArchive", detail)
        case .emptyText:
            return L("error.emptyText")
        case .emptyDocument:
            return L("error.emptyDocument")
        case .zipUnsupported(let detail):
            return L("error.zipUnsupported", detail)
        case .formatRequiresOCR:
            return L("error.requiresOCR")
        }
    }
}

// MARK: - 导入限制

enum ImportLimits {
    /// 单文档上限 50 MB（PRD 2.2 验收标准）。
    static let maxBytes = 50 * 1024 * 1024
}