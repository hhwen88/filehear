import Foundation

// MARK: - 句级切分

/// 把段落切成 60–180 字的可朗读片段。
///
/// 切分点只影响「从哪开始读」的粒度，不影响文本本身：
/// 所有片段按顺序拼接后必须与原文逐字相等，否则逐词高亮的偏移会错位。
enum SentenceSplitter {
    struct RawSentence {
        var text: String
        /// 相对于输入段落的 UTF-16 偏移。
        var offset: Int
    }

    private static let hardTerminators: Set<Character> = ["。", "！", "？", "!", "?", "…"]
    private static let softTerminators: Set<Character> = ["；", ";", "：", ":"]
    private static let commaTerminators: Set<Character> = ["，", ","]

    static let minimumLength = 8

    static func splitParagraph(_ paragraph: String, maxLength: Int = 180) -> [RawSentence] {
        let characters = Array(paragraph)
        guard !characters.isEmpty else { return [] }

        var sentences: [RawSentence] = []
        var current = ""
        var consumed = 0
        var currentOffset = 0

        func flush() {
            guard !current.isEmpty else { return }
            guard !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                // 纯空白片段：并入偏移但不产出片段
                consumed += current.utf16.count
                current = ""
                currentOffset = consumed
                return
            }
            sentences.append(RawSentence(text: current, offset: currentOffset))
            consumed += current.utf16.count
            current = ""
            currentOffset = consumed
        }

        for (index, character) in characters.enumerated() {
            if current.isEmpty { currentOffset = consumed }
            current.append(character)

            let next: Character? = index + 1 < characters.count ? characters[index + 1] : nil
            var shouldFlush = false

            if hardTerminators.contains(character) {
                shouldFlush = current.count >= minimumLength
            } else if softTerminators.contains(character) {
                shouldFlush = current.count >= minimumLength
            } else if commaTerminators.contains(character) {
                // 只在长句里用逗号断句，避免把正常句子切得太碎
                shouldFlush = current.count >= maxLength / 2
            } else if character == "." || character == "!" || character == "?" {
                let followedByBreak = (next == nil) || (next == " ") || (next == "\n")
                shouldFlush = followedByBreak && current.count >= minimumLength
            }

            if !shouldFlush && current.count >= maxLength {
                shouldFlush = true
            }

            if shouldFlush { flush() }
        }
        if !current.isEmpty { flush() }

        return mergeTiny(sentences, maxLength: maxLength)
    }

    /// 过短的片段（如单独一个引号、省略号残片）合并进前一段，减少朗读断点。
    private static func mergeTiny(_ input: [RawSentence], maxLength: Int) -> [RawSentence] {
        var output: [RawSentence] = []
        for sentence in input {
            guard var previous = output.last else {
                output.append(sentence)
                continue
            }
            let isTiny = sentence.text.count < minimumLength
            let fits = previous.text.count + sentence.text.count <= maxLength + 40
            if isTiny && fits {
                previous.text += sentence.text
                output[output.count - 1] = previous
            } else {
                output.append(sentence)
            }
        }
        return output
    }

    /// 供阅读页显示用：把一段文本切成不超过 maxLength 的短块（不改变字符）。
    static func chunks(_ paragraph: String, maxLength: Int = 180) -> [String] {
        splitParagraph(paragraph, maxLength: maxLength).map { $0.text }
    }
}