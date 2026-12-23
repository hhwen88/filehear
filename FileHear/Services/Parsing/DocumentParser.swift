import Foundation
import PDFKit

// MARK: - 文档解析入口

/// 所有格式的统一入口。解析全程在调用方指定的后台任务里跑，绝不触碰网络。
enum DocumentParser {

    static func parse(url: URL, suggestedTitle: String) throws -> ParsedDocument {
        let ext = url.pathExtension.lowercased()
        guard let format = FHDocumentFormat.from(fileExtension: ext) else {
            throw ParseError.unsupportedFormat(ext.isEmpty ? url.lastPathComponent : ext)
        }

        switch format {
        case .pdf:
            return try parsePDF(url: url, fallbackTitle: suggestedTitle)
        case .epub:
            return try parseEPUB(url: url, fallbackTitle: suggestedTitle)
        case .docx:
            return try parseDOCX(url: url, fallbackTitle: suggestedTitle)
        case .doc:
            return try DocLegacyParser.parse(url: url, fallbackTitle: suggestedTitle)
        case .markdown:
            return try parseMarkdown(url: url, fallbackTitle: suggestedTitle)
        case .html:
            return try parseHTML(url: url, fallbackTitle: suggestedTitle)
        case .txt:
            return try parsePlainText(url: url, fallbackTitle: suggestedTitle)
        case .image:
            return try ImageTextParser.parse(url: url, fallbackTitle: suggestedTitle)
        }
    }

    // MARK: 纯文本

    private static func parsePlainText(url: URL, fallbackTitle: String) throws -> ParsedDocument {
        let data = try Data(contentsOf: url)
        guard let text = TextDecoding.decode(data) else {
            throw ParseError.unreadableFile(url.lastPathComponent)
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ParseError.emptyText
        }
        return ParsedDocument(
            title: fallbackTitle,
            author: nil,
            blocks: [ParsedBlock(title: nil, text: text, pageIndex: nil)],
            warnings: []
        )
    }

    // MARK: Markdown

    private static func parseMarkdown(url: URL, fallbackTitle: String) throws -> ParsedDocument {
        let data = try Data(contentsOf: url)
        guard let text = TextDecoding.decode(data) else {
            throw ParseError.unreadableFile(url.lastPathComponent)
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ParseError.emptyText
        }

        var blocks: [ParsedBlock] = []
        var currentTitle: String?
        var buffer: [String] = []

        func flush() {
            let joined = buffer.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(ParsedBlock(title: currentTitle, text: joined, pageIndex: nil))
            }
            buffer.removeAll()
        }

        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix(while: { $0 == "#" })
                if hashes.count >= 1 && hashes.count <= 6 {
                    let heading = trimmed.dropFirst(hashes.count).trimmingCharacters(in: .whitespaces)
                    flush()
                    currentTitle = heading.isEmpty ? nil : heading
                    continue
                }
            }
            buffer.append(line)
        }
        flush()

        if blocks.isEmpty {
            blocks = [ParsedBlock(title: nil, text: text, pageIndex: nil)]
        }
        return ParsedDocument(title: fallbackTitle, author: nil, blocks: blocks, warnings: [])
    }

    // MARK: HTML

    private static func parseHTML(url: URL, fallbackTitle: String) throws -> ParsedDocument {
        let data = try Data(contentsOf: url)
        guard let html = TextDecoding.decode(data) else {
            throw ParseError.unreadableFile(url.lastPathComponent)
        }
        let extracted = HTMLTextExtractor.blocks(fromHTML: html)
        guard !extracted.isEmpty else { throw ParseError.emptyText }
        let blocks = extracted.map { ParsedBlock(title: $0.title, text: $0.text, pageIndex: nil) }
        return ParsedDocument(title: fallbackTitle, author: nil, blocks: blocks, warnings: [])
    }

    // MARK: PDF

    private static func parsePDF(url: URL, fallbackTitle: String) throws -> ParsedDocument {
        guard let pdf = PDFDocument(url: url) else {
            throw ParseError.corruptedArchive("PDF")
        }
        guard pdf.pageCount > 0 else { throw ParseError.emptyText }

        var blocks: [ParsedBlock] = []
        var emptyPages = 0

        for index in 0..<pdf.pageCount {
            let pageText = pdf.page(at: index)?.string ?? ""
            if pageText.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 {
                emptyPages += 1
            }
            blocks.append(ParsedBlock(title: nil, text: pageText, pageIndex: index + 1))
        }

        let metaTitle = (pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String) ?? ""
        let metaAuthor = (pdf.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String) ?? ""

        var warnings: [String] = []
        if emptyPages > 0 {
            warnings.append(L("import.warning.scannedPages", emptyPages, pdf.pageCount))
        }

        let title = metaTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? fallbackTitle
            : metaTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        let totalText = blocks.reduce(0) { $0 + $1.text.trimmingCharacters(in: .whitespacesAndNewlines).count }
        if totalText == 0 {
            throw ParseError.formatRequiresOCR
        }

        return ParsedDocument(
            title: title,
            author: metaAuthor.isEmpty ? nil : metaAuthor,
            blocks: blocks,
            warnings: warnings
        )
    }

    // MARK: EPUB

    private static func parseEPUB(url: URL, fallbackTitle: String) throws -> ParsedDocument {
        let archive = try ZipArchive(url: url)

        guard let containerXML = try archive.readText("META-INF/container.xml") else {
            throw ParseError.corruptedArchive("META-INF/container.xml")
        }
        guard let opfPath = firstMatch(in: containerXML, pattern: "<rootfile[^>]*full-path\\s*=\\s*\"([^\"]+)\"") else {
            throw ParseError.corruptedArchive("rootfile")
        }
        guard let opfXML = try archive.readText(opfPath) else {
            throw ParseError.corruptedArchive(opfPath)
        }

        let baseDirectory = directoryPart(of: opfPath)

        // manifest: id -> href / media-type
        var manifest: [String: (href: String, mediaType: String)] = [:]
        for groups in allMatches(in: opfXML, pattern: "<item\\b([^>]*)>") {
            guard let attributes = groups.first else { continue }
            let parsed = parseAttributes(attributes)
            guard let id = parsed["id"], let href = parsed["href"] else { continue }
            manifest[id] = (href, parsed["media-type"] ?? "")
        }

        var spineOrder: [String] = []
        for groups in allMatches(in: opfXML, pattern: "<itemref\\b([^>]*)>") {
            guard let attributes = groups.first else { continue }
            let parsed = parseAttributes(attributes)
            if let idref = parsed["idref"], manifest[idref] != nil {
                spineOrder.append(idref)
            }
        }

        // 没有 spine 时退化为 manifest 里所有 HTML 条目
        if spineOrder.isEmpty {
            spineOrder = manifest
                .filter { $0.value.mediaType.contains("html") || $0.value.href.lowercased().hasSuffix(".xhtml") || $0.value.href.lowercased().hasSuffix(".html") }
                .keys
                .sorted()
        }

        let bookTitle = decodeBasicEntities(
            firstMatch(in: opfXML, pattern: "<dc:title[^>]*>([^<]*)</dc:title>") ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let bookAuthor = decodeBasicEntities(
            firstMatch(in: opfXML, pattern: "<dc:creator[^>]*>([^<]*)</dc:creator>") ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        var blocks: [ParsedBlock] = []
        var unreadableItems = 0

        for idref in spineOrder {
            guard let item = manifest[idref] else { continue }
            let path = resolvePath(baseDirectory: baseDirectory, relative: item.href)
            // readText 返回 String?，Swift 5 的 try? 会把它压平成 String?，只需绑定一次。
            guard let content = try? archive.readText(path), !content.isEmpty else {
                unreadableItems += 1
                continue
            }
            let extracted = HTMLTextExtractor.blocks(fromHTML: content)
            for block in extracted {
                let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { continue }
                blocks.append(ParsedBlock(title: block.title, text: text, pageIndex: nil))
            }
        }

        guard !blocks.isEmpty else { throw ParseError.emptyDocument }

        var warnings: [String] = []
        if unreadableItems > 0 {
            warnings.append(L("import.warning.unreadableSections", unreadableItems))
        }

        return ParsedDocument(
            title: bookTitle.isEmpty ? fallbackTitle : bookTitle,
            author: bookAuthor.isEmpty ? nil : bookAuthor,
            blocks: blocks,
            warnings: warnings
        )
    }

    // MARK: DOCX

    private static func parseDOCX(url: URL, fallbackTitle: String) throws -> ParsedDocument {
        let archive = try ZipArchive(url: url)
        guard let documentXML = try archive.read("word/document.xml") else {
            throw ParseError.corruptedArchive("word/document.xml")
        }

        let reader = DocxXMLReader()
        let parser = XMLParser(data: documentXML)
        parser.delegate = reader
        parser.shouldProcessNamespaces = false
        guard parser.parse() else {
            throw ParseError.corruptedArchive("word/document.xml 解析失败")
        }

        var blocks: [ParsedBlock] = []
        var currentTitle: String?
        var buffer: [String] = []

        func flush() {
            let joined = buffer.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(ParsedBlock(title: currentTitle, text: joined, pageIndex: nil))
            }
            buffer.removeAll()
        }

        for paragraph in reader.paragraphs {
            if paragraph.isHeading {
                flush()
                currentTitle = paragraph.text
            } else {
                buffer.append(paragraph.text)
            }
        }
        flush()

        guard !blocks.isEmpty else { throw ParseError.emptyDocument }

        let derivedTitle = reader.paragraphs.first(where: { $0.isHeading })?.text ?? fallbackTitle

        return ParsedDocument(
            title: derivedTitle.isEmpty ? fallbackTitle : derivedTitle,
            author: nil,
            blocks: blocks,
            warnings: []
        )
    }

    // MARK: 正则与属性

    static func firstMatch(in text: String, pattern: String, group: Int = 1) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return nil
        }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: fullRange),
              match.numberOfRanges > group,
              let range = Range(match.range(at: group), in: text) else {
            return nil
        }
        return String(text[range])
    }

    static func allMatches(in text: String, pattern: String, group: Int = 1) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var results: [[String]] = []
        regex.enumerateMatches(in: text, options: [], range: fullRange) { match, _, _ in
            guard let match = match, match.numberOfRanges > group,
                  let range = Range(match.range(at: group), in: text) else { return }
            results.append([String(text[range])])
        }
        return results
    }

    /// 解析 `id="x" href="y"` 这类属性串。
    static func parseAttributes(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        let pattern = "([A-Za-z_:][-A-Za-z0-9_:.]*)\\s*=\\s*\"([^\"]*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return result }
        let fullRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        regex.enumerateMatches(in: raw, options: [], range: fullRange) { match, _, _ in
            guard let match = match, match.numberOfRanges >= 3,
                  let keyRange = Range(match.range(at: 1), in: raw),
                  let valueRange = Range(match.range(at: 2), in: raw) else { return }
            result[String(raw[keyRange]).lowercased()] = String(raw[valueRange])
        }
        return result
    }

    static func decodeBasicEntities(_ text: String) -> String {
        var value = text
        value = value.replacingOccurrences(of: "&amp;", with: "&")
        value = value.replacingOccurrences(of: "&lt;", with: "<")
        value = value.replacingOccurrences(of: "&gt;", with: ">")
        value = value.replacingOccurrences(of: "&quot;", with: "\"")
        value = value.replacingOccurrences(of: "&apos;", with: "'")
        value = value.replacingOccurrences(of: "&#39;", with: "'")
        return value
    }

    static func directoryPart(of path: String) -> String {
        let components = path.split(separator: "/").map(String.init)
        guard components.count > 1 else { return "" }
        return components.dropLast().joined(separator: "/")
    }

    /// 解析 EPUB 内的相对路径（处理 ../、./、百分号编码与 #fragment）。
    static func resolvePath(baseDirectory: String, relative: String) -> String {
        var relativePath = relative
        if let hashIndex = relativePath.firstIndex(of: "#") {
            relativePath = String(relativePath[relativePath.startIndex..<hashIndex])
        }
        if let queryIndex = relativePath.firstIndex(of: "?") {
            relativePath = String(relativePath[relativePath.startIndex..<queryIndex])
        }
        if let decoded = relativePath.removingPercentEncoding {
            relativePath = decoded
        }
        while relativePath.hasPrefix("/") { relativePath.removeFirst() }

        var parts = baseDirectory.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        for component in relativePath.split(separator: "/") {
            let value = String(component)
            if value == ".." {
                if !parts.isEmpty { parts.removeLast() }
            } else if value == "." || value.isEmpty {
                continue
            } else {
                parts.append(value)
            }
        }
        return parts.joined(separator: "/")
    }
}

// MARK: - DOCX XML 读取器

/// 只认识 `w:p` / `w:t` / `w:pStyle` / `w:tbl` / `w:tr`。
///
/// 表格按行拼接成一句话（单元格之间用「，」），避免逐格断句读起来像电报。
private final class DocxXMLReader: NSObject, XMLParserDelegate {
    struct Paragraph {
        var text: String
        var isHeading: Bool
    }

    private(set) var paragraphs: [Paragraph] = []

    private var inParagraph = false
    private var inText = false
    private var buffer = ""
    private var paragraphStyle = ""
    private var tableDepth = 0
    private var rowCells: [String] = []

    func parser(_ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let name = elementName.lowercased()
        switch name {
        case "w:p":
            inParagraph = true
            buffer = ""
            paragraphStyle = ""
        case "w:pstyle":
            paragraphStyle = attributeDict["w:val"] ?? attributeDict["val"] ?? ""
        case "w:t":
            inText = true
        case "w:tab":
            if inParagraph { buffer.append(" ") }
        case "w:br", "w:cr":
            if inParagraph { buffer.append("\n") }
        case "w:tbl":
            tableDepth += 1
        case "w:tr":
            rowCells = []
        case "w:tc":
            break
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { buffer.append(string) }
    }

    func parser(_ parser: XMLParser,
                didEndElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?) {
        let name = elementName.lowercased()
        switch name {
        case "w:t":
            inText = false
        case "w:p":
            inParagraph = false
            let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                if tableDepth > 0 {
                    rowCells.append(text)
                } else {
                    paragraphs.append(Paragraph(text: text, isHeading: isHeadingStyle(paragraphStyle)))
                }
            }
            buffer = ""
        case "w:tr":
            if !rowCells.isEmpty {
                paragraphs.append(Paragraph(text: rowCells.joined(separator: "，"), isHeading: false))
            }
            rowCells = []
        case "w:tbl":
            tableDepth = max(0, tableDepth - 1)
        default:
            break
        }
    }

    private func isHeadingStyle(_ style: String) -> Bool {
        let lowered = style.lowercased()
        return lowered.contains("heading") || lowered.contains("title") || style.contains("标题")
    }
}