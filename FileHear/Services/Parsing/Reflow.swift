import Foundation

// MARK: - 段落重排

/// 把原始抽取文本整理成干净段落。
///
/// PDF / EPUB 抽出来的文本是「视觉行」，一句话常被硬换行切成几段。
/// 直接按行朗读会把句子读碎，所以这里做 reflow：
/// 上一行没有句末标点、下一行也不是标题时，把两行接回同一段。
/// 中文相邻行不加空格，英文相邻行补一个空格。
enum Reflow {
    private static let sentenceEndings: Set<Character> = ["。", "！", "？", "!", "?", "…", "；", ";", "：", ":"]
    private static let closingPunctuation: Set<Character> = ["」", "』", "”", "\"", "’", "》", "）", ")"]

    static func isCJK(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        let value = scalar.value
        return (0x4E00...0x9FFF).contains(value)
            || (0x3400...0x4DBF).contains(value)
            || (0x3000...0x303F).contains(value)
            || (0xFF00...0xFFEF).contains(value)
            || (0xF900...0xFAFF).contains(value)
    }

    // MARK: 归一化

    static func normalize(_ raw: String) -> String {
        var text = raw
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
        text = text.replacingOccurrences(of: "\r", with: "\n")
        text = text.replacingOccurrences(of: "\u{00A0}", with: " ")
        text = text.replacingOccurrences(of: "\u{3000}", with: " ")
        text = text.replacingOccurrences(of: "\t", with: " ")
        text = text.replacingOccurrences(of: "\u{000C}", with: "\n")
        text = text.replacingOccurrences(of: "\u{000B}", with: "\n")
        text = text.replacingOccurrences(of: "\u{200B}", with: "")
        text = text.replacingOccurrences(of: "\u{200C}", with: "")
        text = text.replacingOccurrences(of: "\u{200D}", with: "")
        text = text.replacingOccurrences(of: "\u{FEFF}", with: "")

        var result = ""
        result.reserveCapacity(text.count)
        var lastWasSpace = false
        var newlineRun = 0

        for character in text {
            if character == "\n" {
                if result.hasSuffix(" ") { result.removeLast() }
                if newlineRun < 2 {
                    result.append("\n")
                    newlineRun += 1
                }
                lastWasSpace = false
            } else if character == " " {
                if newlineRun > 0 { continue }   // 行首空格无意义
                if !lastWasSpace {
                    result.append(" ")
                    lastWasSpace = true
                }
            } else {
                newlineRun = 0
                lastWasSpace = false
                result.append(character)
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: 段落

    static func paragraphs(from raw: String, maxParagraphLength: Int = 600) -> [String] {
        let normalized = normalize(raw)
        guard !normalized.isEmpty else { return [] }

        let lines = normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }

        var merged: [String] = []
        var current = ""

        for line in lines {
            if line.isEmpty {
                if !current.isEmpty {
                    merged.append(current)
                    current = ""
                }
                continue
            }
            if current.isEmpty {
                current = line
                continue
            }
            if shouldBreak(after: current, before: line) {
                merged.append(current)
                current = line
            } else {
                current = join(current, line)
            }
        }
        if !current.isEmpty { merged.append(current) }

        // 超长段落再按句切开，避免单段上千字（屏幕上无法滚动定位，朗读也不便跳转）。
        var result: [String] = []
        for paragraph in merged {
            if paragraph.count <= maxParagraphLength {
                result.append(paragraph)
                continue
            }
            var buffer = ""
            for sentence in SentenceSplitter.splitParagraph(paragraph, maxLength: 180) {
                if !buffer.isEmpty && buffer.count + sentence.text.count > maxParagraphLength {
                    result.append(buffer)
                    buffer = ""
                }
                buffer += sentence.text
            }
            if !buffer.isEmpty { result.append(buffer) }
        }
        return result.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    // MARK: 判断

    private static func shouldBreak(after current: String, before next: String) -> Bool {
        guard let last = current.last else { return false }
        if sentenceEndings.contains(last) { return true }
        if closingPunctuation.contains(last) { return true }
        if current.count >= 500 { return true }
        if next.count <= 30 && looksLikeHeading(next) && current.count >= 12 { return true }
        return false
    }

    /// 短、无句末标点、标点密度低的行按标题处理。
    private static func looksLikeHeading(_ line: String) -> Bool {
        guard let last = line.last else { return false }
        if sentenceEndings.contains(last) { return false }
        if line.contains("，") || line.contains(",") { return false }
        return true
    }

    private static func join(_ current: String, _ next: String) -> String {
        // 英文连字符断词：exam-\nple → example
        if current.hasSuffix("-"), let first = next.first, first.isLowercase, !isCJK(first) {
            return String(current.dropLast()) + next
        }
        if let last = current.last, isCJK(last) { return current + next }
        if let first = next.first, isCJK(first) { return current + next }
        return current + " " + next
    }
}