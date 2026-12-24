import Foundation

// MARK: - 文本流水线

/// 解析结果 → 可朗读文档模型。
///
/// 顺序：去页眉页脚（仅 PDF）→ 段落重排 → 句级切分 → 计算 UTF-16 偏移。
/// 偏移一定在「最终写入的章节全文」上计算，保证高亮、点读、续播三者坐标一致。
enum TextPipeline {
    /// 单章字符预算：超过就按段落切开，避免一个章节几十万字导致滚动与定位都很吃力。
    static let chapterCharacterBudget = 6000

    static func build(parsed: ParsedDocument, format: FHDocumentFormat) throws -> (chapters: [FHChapter], warnings: [String]) {
        var blocks = parsed.blocks
        if format == .pdf {
            blocks = stripRunningHeads(blocks)
        }

        var chapters: [FHChapter] = []
        var warnings = parsed.warnings
        var emptyBlocks = 0

        for block in blocks {
            let paragraphs = Reflow.paragraphs(from: block.text)
            if paragraphs.isEmpty {
                emptyBlocks += 1
                continue
            }
            let isPDFPage = (format == .pdf)
            let ordinal = block.pageIndex ?? (chapters.count + 1)
            let trimmedTitle = (block.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = trimmedTitle.isEmpty
                ? FHChapterTitle.derive(
                    fromFirstParagraph: paragraphs.first,
                    ordinal: ordinal,
                    isPDFPage: isPDFPage
                )
                : trimmedTitle

            let pieces = splitOversized(paragraphs)
            for (pieceIndex, piece) in pieces.enumerated() {
                let chapterTitle: String
                if pieces.count == 1 || pieceIndex == 0 {
                    chapterTitle = title
                } else {
                    chapterTitle = L("chapter.continued", title, pieceIndex + 1)
                }
                let chapter = makeChapter(
                    index: chapters.count,
                    title: chapterTitle,
                    paragraphs: piece,
                    pageIndex: block.pageIndex
                )
                if !chapter.segments.isEmpty {
                    chapters.append(chapter)
                }
            }
        }

        if emptyBlocks > 0 && !chapters.isEmpty {
            warnings.append(L("import.warning.emptyBlocks", emptyBlocks))
        }
        guard !chapters.isEmpty else { throw ParseError.emptyDocument }

        // 章节序号必须连续，索引越界会导致续播定位错位。
        for index in chapters.indices {
            chapters[index].index = index
            chapters[index].id = "c\(index)"
            for segmentIndex in chapters[index].segments.indices {
                chapters[index].segments[segmentIndex].chapterIndex = index
                chapters[index].segments[segmentIndex].id = "c\(index)-s\(segmentIndex)"
            }
        }

        return (chapters, warnings)
    }

    // MARK: 章节构造

    static func makeChapter(index: Int, title: String, paragraphs rawParagraphs: [String], pageIndex: Int?) -> FHChapter {
        // 建章节的这一刻就整形：字间空格、零宽字符、行末连字符会让合成器断词断句甚至跳过整段，
        // 而且整形后显示文本与朗读文本仍是同一份，偏移不需要换算。
        let paragraphs = rawParagraphs
            .map { SpeechTextCleaner.clean($0) }
            .filter { !$0.isEmpty }

        var text = ""
        var segments: [FHSegment] = []

        for (paragraphIndex, paragraph) in paragraphs.enumerated() {
            if paragraphIndex > 0 { text += "\n" }
            let paragraphStart = text.utf16.count
            text += paragraph

            for sentence in SentenceSplitter.splitParagraph(paragraph, maxLength: 180) {
                let start = paragraphStart + sentence.offset
                let length = sentence.text.utf16.count
                guard start >= 0, length > 0, start + length <= text.utf16.count else { continue }
                segments.append(
                    FHSegment(
                        id: "c\(index)-s\(segments.count)",
                        chapterIndex: index,
                        index: segments.count,
                        text: sentence.text,
                        charStart: start,
                        charLength: length,
                        paragraphIndex: paragraphIndex
                    )
                )
            }
        }

        return FHChapter(
            id: "c\(index)",
            index: index,
            title: title,
            text: text,
            paragraphs: paragraphs,
            segments: segments,
            pageIndex: pageIndex
        )
    }

    /// 按字符预算把超长章节切成若干块（在段落边界切，绝不在句子中间切）。
    static func splitOversized(_ paragraphs: [String]) -> [[String]] {
        let total = paragraphs.reduce(0) { $0 + $1.count }
        guard total > chapterCharacterBudget else { return [paragraphs] }

        var pieces: [[String]] = []
        var current: [String] = []
        var currentLength = 0

        for paragraph in paragraphs {
            if currentLength > 0 && currentLength + paragraph.count > chapterCharacterBudget {
                pieces.append(current)
                current = []
                currentLength = 0
            }
            current.append(paragraph)
            currentLength += paragraph.count + 1
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces.isEmpty ? [paragraphs] : pieces
    }

    // MARK: PDF 页眉页脚

    /// 去掉在多数页面重复出现的第一/最后两行（出版社页眉、页码）。
    static func stripRunningHeads(_ blocks: [ParsedBlock]) -> [ParsedBlock] {
        guard blocks.count >= 4 else { return blocks }

        func normalize(_ line: String) -> String {
            var value = line.trimmingCharacters(in: .whitespaces)
            value = value.replacingOccurrences(of: "\\d+", with: "#", options: .regularExpression)
            return value
        }

        var counts: [String: Int] = [:]

        for block in blocks {
            let lines = block.text
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let head = lines.prefix(2)
            let tail = lines.suffix(2)
            for line in Array(head) + Array(tail) {
                let key = normalize(line)
                guard key.count >= 2 else { continue }
                if key.allSatisfy({ $0 == "#" }) { continue }
                counts[key, default: 0] += 1
            }
        }

        let threshold = max(3, Int(Double(blocks.count) * 0.4))
        let repeated = Set(counts.filter { $0.value >= threshold }.map { $0.key })
        guard !repeated.isEmpty else { return blocks }

        var result: [ParsedBlock] = []
        for block in blocks {
            var lines = block.text.components(separatedBy: "\n")
            // 只在首尾各两行范围内删除，正文中间同样文字不动。
            var removed = 0
            var index = 0
            while index < lines.count && removed < 2 {
                let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    index += 1
                    continue
                }
                if repeated.contains(normalize(trimmed)) {
                    lines.remove(at: index)
                    removed += 1
                } else {
                    break
                }
            }
            var tailRemoved = 0
            index = lines.count - 1
            while index >= 0 && tailRemoved < 2 {
                let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    index -= 1
                    continue
                }
                if repeated.contains(normalize(trimmed)) {
                    lines.remove(at: index)
                    tailRemoved += 1
                } else {
                    break
                }
                index -= 1
            }
            result.append(ParsedBlock(title: block.title, text: lines.joined(separator: "\n"), pageIndex: block.pageIndex))
        }
        return result
    }
}