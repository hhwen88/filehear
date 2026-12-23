import AVFoundation
import Foundation

// MARK: - 音色目录

struct FHVoice: Identifiable, Hashable {
    let id: String
    let name: String
    let language: String
    let quality: Int

    var isChinese: Bool { language.lowercased().hasPrefix("zh") }

    var languageLabel: String {
        VoiceCatalog.localizedLanguageName(language)
    }

    var qualityLabel: String? {
        switch quality {
        case 3: return L("voice.quality.premium")
        case 2: return L("voice.quality.enhanced")
        default: return nil
        }
    }
}

/// 系统端侧音色目录。
///
/// 这里列出的音色全部是设备本地已安装的神经网络音色（Tingting / Yu-shu / Samantha 等），
/// 合成过程不产生任何网络请求。用户可在系统「设置 → 辅助功能 → 朗读内容」里
/// 下载更多高清音色，下载后会立即出现在本列表。
enum VoiceCatalog {

    static func allVoices() -> [FHVoice] {
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { voice in
                let language = voice.language.lowercased()
                return language.hasPrefix("zh") || language.hasPrefix("en")
            }
            .map { voice in
                FHVoice(
                    id: voice.identifier,
                    name: voice.name,
                    language: voice.language,
                    quality: voice.quality.rawValue
                )
            }

        return voices.sorted { left, right in
            if left.isChinese != right.isChinese { return left.isChinese }
            if left.quality != right.quality { return left.quality > right.quality }
            if left.language != right.language { return left.language < right.language }
            return left.name < right.name
        }
    }

    static func voices(isChinese: Bool) -> [FHVoice] {
        allVoices().filter { $0.isChinese == isChinese }
    }

    static func voice(for identifier: String?) -> AVSpeechSynthesisVoice? {
        guard let identifier = identifier, !identifier.isEmpty else { return nil }
        return AVSpeechSynthesisVoice(identifier: identifier)
    }

    /// 未手动选音色时，按当前章节文本的中文占比自动挑一个最合适的本地音色。
    static func automaticVoice(for text: String) -> AVSpeechSynthesisVoice? {
        let chinese = SpeechEstimator.cjkRatio(text) >= 0.25
        if chinese {
            return bestVoice(languagePrefixes: ["zh-cn", "zh-hans", "zh"]) 
        }
        return bestVoice(languagePrefixes: ["en-us", "en-gb", "en"])
    }

    private static func bestVoice(languagePrefixes: [String]) -> AVSpeechSynthesisVoice? {
        let voices = AVSpeechSynthesisVoice.speechVoices()
        for prefix in languagePrefixes {
            let matched = voices.filter { $0.language.lowercased().hasPrefix(prefix) }
            if let best = matched.max(by: { qualityRank($0) < qualityRank($1) }) {
                return best
            }
        }
        return nil
    }

    private static func qualityRank(_ voice: AVSpeechSynthesisVoice) -> Int {
        // 中文音色优先 zh-CN，其次按系统标注的音质等级。
        var rank = voice.quality.rawValue * 10
        if voice.language.lowercased().hasPrefix("zh-cn") { rank += 3 }
        if voice.language.lowercased().hasPrefix("en-us") { rank += 2 }
        return rank
    }

    static func localizedLanguageName(_ code: String) -> String {
        let lowered = code.lowercased()
        if lowered.hasPrefix("zh-cn") || lowered.hasPrefix("zh-hans") { return L("voice.language.zhCN") }
        if lowered.hasPrefix("zh-tw") || lowered.hasPrefix("zh-hant") { return L("voice.language.zhTW") }
        if lowered.hasPrefix("zh-hk") { return L("voice.language.zhHK") }
        if lowered.hasPrefix("en-us") { return L("voice.language.enUS") }
        if lowered.hasPrefix("en-gb") { return L("voice.language.enGB") }
        if lowered.hasPrefix("en-au") { return L("voice.language.enAU") }
        if lowered.hasPrefix("en") { return L("voice.language.en") }
        if lowered.hasPrefix("zh") { return L("voice.language.zh") }
        return code
    }

    /// 默认音色的展示名（未手动选择时用）。
    static func automaticVoiceName(forText text: String) -> String {
        automaticVoice(for: text)?.name ?? L("voice.automatic")
    }
}