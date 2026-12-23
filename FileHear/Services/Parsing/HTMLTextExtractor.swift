import Foundation

// MARK: - HTML / XHTML 正文抽取

/// 把 EPUB 的 XHTML 与网页正文转成纯文本块。
///
/// 手写扫描而不是用 XMLParser：EPUB 里 XHTML 常带未声明的实体与不闭合标签，
/// XMLParser 遇到会直接失败；扫描器只关心块级标签划分段落，容错性更好。
enum HTMLTextExtractor {
    struct Block {
        var title: String?
        var text: String
    }

    private static let headingTags: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]
    private static let blockTags: Set<String> = [
        "p", "div", "br", "tr", "table", "ul", "ol", "section", "article",
        "blockquote", "pre", "hr", "figure", "figcaption", "header", "footer",
        "aside", "main", "nav", "dd", "dt", "dl", "body", "html", "td"
    ]
    private static let headingMarker = "\u{1}H\u{1}"

    static func blocks(fromHTML html: String) -> [Block] {
        let visible = stripHiddenSections(html)
        let marked = markBlockBoundaries(visible)
        let decoded = decodeEntities(marked)

        // 按换行整理成段落，遇到标题标记就切块。
        var blocks: [Block] = []
        var buffer: [String] = []
        var pendingTitle: String?

        func flush() {
            guard !buffer.isEmpty else { return }
            blocks.append(Block(title: pendingTitle, text: buffer.joined(separator: "\n")))
            buffer.removeAll()
            pendingTitle = nil
        }

        for rawLine in decoded.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix(headingMarker) {
                flush()
                let title = line.dropFirst(headingMarker.count).trimmingCharacters(in: .whitespaces)
                pendingTitle = title.isEmpty ? nil : title
            } else {
                buffer.append(line)
            }
        }
        flush()
        return blocks
    }

    static func plainText(fromHTML html: String) -> String {
        blocks(fromHTML: html).map { $0.text }.joined(separator: "\n")
    }

    // MARK: 内部

    /// 去掉 script / style / head / 注释。
    private static func stripHiddenSections(_ input: String) -> String {
        var text = input
        for tag in ["script", "style", "head", "noscript"] {
            text = removeTagPair(in: text, tag: tag)
        }
        text = removeComments(in: text)
        return text
    }

    private static func removeTagPair(in input: String, tag: String) -> String {
        var text = input
        var guardCount = 0
        while guardCount < 500 {
            guardCount += 1
            guard let openRange = text.range(of: "<" + tag, options: .caseInsensitive) else { break }
            guard let closeRange = text.range(of: "</" + tag + ">", options: .caseInsensitive,
                                             range: openRange.lowerBound..<text.endIndex) else {
                // 只有开标签没有闭标签：丢掉后面全部内容风险太大，仅删除标签本身。
                text.removeSubrange(openRange)
                continue
            }
            text.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
        }
        return text
    }

    private static func removeComments(in input: String) -> String {
        var text = input
        var guardCount = 0
        while guardCount < 500 {
            guardCount += 1
            guard let start = text.range(of: "<!--") else { break }
            if let end = text.range(of: "-->", range: start.upperBound..<text.endIndex) {
                text.removeSubrange(start.lowerBound..<end.upperBound)
            } else {
                text.removeSubrange(start.lowerBound..<text.endIndex)
            }
        }
        return text
    }

    /// 把块级标签替换成换行 / 标题标记，其余标签直接丢弃。
    private static func markBlockBoundaries(_ html: String) -> String {
        let characters = Array(html)
        var result = ""
        result.reserveCapacity(characters.count)
        var index = 0

        while index < characters.count {
            let character = characters[index]
            if character != "<" {
                result.append(character)
                index += 1
                continue
            }
            // 读到 ">" 为止
            var cursor = index + 1
            while cursor < characters.count && characters[cursor] != ">" {
                cursor += 1
            }
            let tagBody = String(characters[(index + 1)..<min(cursor, characters.count)])
            index = min(cursor + 1, characters.count)

            let isClosing = tagBody.hasPrefix("/")
            let namePart = tagBody
                .replacingOccurrences(of: "/", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
            let tagName = (namePart.split(separator: " ").first.map(String.init) ?? "").lowercased()

            if tagName.isEmpty { continue }
            if headingTags.contains(tagName) {
                result += "\n\n" + (isClosing ? "" : headingMarker)
            } else if tagName == "li" {
                result += "\n\n• "
            } else if blockTags.contains(tagName) {
                result += "\n\n"
            }
        }
        return result
    }

    // MARK: 实体

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": " ", "mdash": "—", "ndash": "–", "hellip": "…",
        "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’",
        "middot": "·", "bull": "•", "copy": "©", "reg": "®",
        "times": "×", "divide": "÷", "deg": "°", "laquo": "«", "raquo": "»"
    ]

    private static func decodeEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        let characters = Array(input)
        var result = ""
        result.reserveCapacity(characters.count)
        var index = 0

        while index < characters.count {
            let character = characters[index]
            guard character == "&" else {
                result.append(character)
                index += 1
                continue
            }
            var cursor = index + 1
            var entity = ""
            while cursor < characters.count && characters[cursor] != ";" && entity.count < 10 {
                entity.append(characters[cursor])
                cursor += 1
            }
            guard cursor < characters.count, characters[cursor] == ";" else {
                result.append(character)
                index += 1
                continue
            }

            if entity.hasPrefix("#") {
                let numeric = String(entity.dropFirst())
                var scalarValue: UInt32?
                if numeric.hasPrefix("x") || numeric.hasPrefix("X") {
                    scalarValue = UInt32(numeric.dropFirst(), radix: 16)
                } else {
                    scalarValue = UInt32(numeric)
                }
                if let value = scalarValue, let scalar = Unicode.Scalar(value) {
                    result.append(contentsOf: String(scalar))
                    index = cursor + 1
                    continue
                }
            } else if let replacement = namedEntities[entity.lowercased()] {
                result += replacement
                index = cursor + 1
                continue
            }

            result.append(character)
            index += 1
        }
        return result
    }
}