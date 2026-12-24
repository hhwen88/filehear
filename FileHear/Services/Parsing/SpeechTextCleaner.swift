import Foundation

// MARK: - 朗读文本整形

/// 把解析出来的段落整理成「适合合成器朗读、并且和屏幕上显示完全一致」的文本。
///
/// 这一步不是美化，是修正确实存在的朗读事故：
/// - PDF 抽出来的文本常带「一 个 字 一 个 空 格」的字间空格（按字形坐标拼字的后遗症），
///   合成器遇到空格会断词，听起来就是一顿一顿、词组不连贯；
/// - 软连字符、零宽字符、BOM 会被引擎当成生字，读出来是杂音或者直接跳过（漏读）；
/// - 行末连字符（infor-\nmation）会让单词被读成两半；
/// - 不换行空格（U+00A0）与各种窄空格不是常规空白，部分引擎不认，直接吞字。
///
/// 整形放在建章节的时候做（`TextPipeline.makeChapter`），所以「看到的文字」和「读出来的文字」
/// 永远是同一份，逐词高亮的字符偏移也不需要任何换算。
enum SpeechTextCleaner {

    static func clean(_ input: String) -> String {
        guard !input.isEmpty else { return "" }

        var text = ""
        text.reserveCapacity(input.count)

        for scalar in input.unicodeScalars {
            switch scalar.value {
            case 0x0009:
                text.unicodeScalars.append(" ")
            case 0x000A:
                text.unicodeScalars.append("\n")
            case 0x000D:
                // CRLF 的 CR 丢掉：LF 已经占了换行位，否则会变成双换行。
                continue
            case 0x0000...0x0008, 0x000B, 0x000C, 0x000E...0x001F, 0x007F...0x009F:
                // 控制字符：合成器会读出「beep」式杂音。
                continue
            case 0x00A0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000:
                // 各种「假空格」统一成半角空格，后面再按语种规则收掉。
                text.unicodeScalars.append(" ")
            case 0x00AD, 0x180E, 0x200B...0x200D, 0x2060, 0xFEFF:
                // 软连字符、零宽连接/断字符、词连接符、BOM：全是不可读的隐形字符。
                continue
            default:
                text.unicodeScalars.append(scalar)
            }
        }

        // 行末连字符：保留连字符本身（well-\nknown → well-known），让引擎当成一个词读完。
        text = text.replacingOccurrences(
            of: "-[ \\t]*\\n",
            with: "-",
            options: .regularExpression
        )
        // 连续空格压成一个。
        text = text.replacingOccurrences(
            of: "[ \\t]{2,}",
            with: " ",
            options: .regularExpression
        )
        // 汉字 / 全角标点之间的空格一律收掉（这是 PDF 断词断句的头号原因）。
        text = collapseSpacesBetweenCJK(text)

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: 汉字间空格

    private static func collapseSpacesBetweenCJK(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        guard scalars.contains(" ") else { return text }

        var output = ""
        output.unicodeScalars.reserveCapacity(scalars.count)
        var previousVisible: Unicode.Scalar?

        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]

            if scalar == " " {
                var next = index
                while next < scalars.count, scalars[next] == " " { next += 1 }
                if let previous = previousVisible,
                   next < scalars.count,
                   isCJK(previous),
                   isCJK(scalars[next]) {
                    // 两侧都是汉字/全角标点：整段空格不要。
                    index = next
                    continue
                }
            }

            output.unicodeScalars.append(scalar)
            if scalar != " " && scalar != "\n" {
                previousVisible = scalar
            }
            index += 1
        }

        return output
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF: return true      // 假名（日文同样不用空格分词）
        case 0x3000...0x303F: return true      // CJK 标点
        case 0x3400...0x4DBF: return true      // 扩展 A
        case 0x4E00...0x9FFF: return true      // 基本区
        case 0xF900...0xFAFF: return true      // 兼容汉字
        case 0xFE30...0xFE4F: return true      // 兼容竖排标点
        case 0xFF00...0xFFEF: return true      // 全角字符与标点
        case 0x20000...0x2FA1F: return true    // 扩展 B 及以后
        default: return false
        }
    }
}