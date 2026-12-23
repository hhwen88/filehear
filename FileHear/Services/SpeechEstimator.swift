import Foundation

// MARK: - 时长估算

/// 端侧朗读时长估算。
///
/// AVSpeechSynthesizer 不提供句级时长预排，进度条与「约 X 分钟」都用这里的中位值：
/// 中文约 5.2 字/秒、英文约 14 字符/秒（1.0× 语速）。误差只在展示层，
/// 不参与播放定位，因此不会影响「点哪读哪」的准确性。
enum SpeechEstimator {
    static let cjkCharsPerSecond: Double = 5.2
    static let latinCharsPerSecond: Double = 14.0

    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (0x4E00...0x9FFF).contains(value)        // 基本汉字
            || (0x3400...0x4DBF).contains(value)        // 扩展 A
            || (0x3000...0x303F).contains(value)        // 中文标点
            || (0xFF00...0xFFEF).contains(value)        // 全角符号
            || (0xF900...0xFAFF).contains(value)        // 兼容汉字
    }

    /// 中文字符占比（0 – 1），用于判断该文档该用中文音色还是英文音色。
    static func cjkRatio(_ text: String) -> Double {
        var total = 0
        var cjk = 0
        for character in text {
            if character.isWhitespace || character.isNewline { continue }
            total += 1
            if let scalar = character.unicodeScalars.first, isCJK(scalar) {
                cjk += 1
            }
        }
        guard total > 0 else { return 0 }
        return Double(cjk) / Double(total)
    }

    /// 一段文本在给定语速下的预估秒数。
    static func seconds(for text: String, speed: Double) -> Double {
        let rate = max(0.6, min(2.0, speed))
        var total = 0
        var cjk = 0
        for character in text {
            if character.isWhitespace || character.isNewline { continue }
            total += 1
            if let scalar = character.unicodeScalars.first, isCJK(scalar) {
                cjk += 1
            }
        }
        guard total > 0 else { return 0 }
        let latin = total - cjk
        let seconds = Double(cjk) / (cjkCharsPerSecond * rate) + Double(latin) / (latinCharsPerSecond * rate)
        return max(0.6, seconds)
    }

    /// 把秒数格式化成「1 小时 12 分 / 12 分 / 45 秒」。
    static func humanDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return L("duration.seconds", total) }
        let minutes = total / 60
        if minutes < 60 { return L("duration.minutes", minutes) }
        let hours = minutes / 60
        let rest = minutes % 60
        if rest == 0 { return L("duration.hours", hours) }
        return L("duration.hoursMinutes", hours, rest)
    }
}