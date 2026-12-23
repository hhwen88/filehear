import Foundation

// MARK: - 文本编码探测

/// 纯文本编码探测。
///
/// 中文 Windows 导出的 .txt 常见 GBK / GB18030，直接按 UTF-8 读会得到 nil 或乱码，
/// 因此必须按 BOM → UTF-8 → GB18030 → UTF-16 → Latin-1 的顺序逐级回退。
enum TextDecoding {
    static let gb18030: String.Encoding = {
        let cfEncoding = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        return String.Encoding(rawValue: cfEncoding)
    }()

    static func decode(_ data: Data) -> String? {
        guard !data.isEmpty else { return "" }

        let head = [UInt8](data.prefix(4))
        if head.count >= 3 && head[0] == 0xEF && head[1] == 0xBB && head[2] == 0xBF {
            if let text = String(data: data.dropFirst(3), encoding: .utf8) { return text }
        }
        if head.count >= 2 && head[0] == 0xFF && head[1] == 0xFE {
            if let text = String(data: data, encoding: .utf16LittleEndian) { return text }
        }
        if head.count >= 2 && head[0] == 0xFE && head[1] == 0xFF {
            if let text = String(data: data, encoding: .utf16BigEndian) { return text }
        }

        let candidates: [String.Encoding] = [.utf8, gb18030, .utf16LittleEndian, .isoLatin1]
        for encoding in candidates {
            if let text = String(data: data, encoding: encoding), isPlausible(text) {
                return text
            }
        }
        // Latin-1 不会失败，但内容可能是乱码；到这里说明所有编码都不像人话。
        return String(data: data, encoding: .isoLatin1)
    }

    /// 用替换字符与不可打印控制字符的比例判断解码是否失败。
    private static func isPlausible(_ text: String) -> Bool {
        guard !text.isEmpty else { return true }
        var bad = 0
        var total = 0
        for scalar in text.unicodeScalars.prefix(4000) {
            total += 1
            if scalar == "\u{FFFD}" { bad += 1 }
            if scalar.value < 0x09 { bad += 1 }
        }
        guard total > 0 else { return true }
        return Double(bad) / Double(total) < 0.05
    }
}