import AVFoundation
import Foundation

// MARK: - 音色性别

/// AVFoundation *不* 提供音色性别字段，这里只能按 Apple 内置音色名做保守推断：
/// 认识的才标注，认不出的一律 `.unknown`，界面上不显示任何标注。
/// 因此列表里始终保留「试听」，让用户按耳朵选，而不是按标签猜。
enum VoiceGender: String, Codable {
    case female
    case male
    case unknown

    var labelKey: String? {
        switch self {
        case .female: return "voice.gender.female"
        case .male: return "voice.gender.male"
        case .unknown: return nil
        }
    }
}

// MARK: - 朗读语言

/// App 明确支持的朗读语言。系统语音库里没装的，会在选择页显示「未安装」并给出下载路径。
struct FHLanguageOption: Identifiable, Hashable {
    let code: String
    let titleKey: String
    let flag: String

    var id: String { code }
    var title: String { L(titleKey) }

    /// 顺序即选择页顺序：中文（普通话 / 粤语）在最前，其余按用户量排序。
    static let all: [FHLanguageOption] = [
        FHLanguageOption(code: "zh-CN", titleKey: "lang.zhCN", flag: "🇨🇳"),
        FHLanguageOption(code: "zh-HK", titleKey: "lang.yue", flag: "🇭🇰"),
        FHLanguageOption(code: "en-US", titleKey: "lang.en", flag: "🇺🇸"),
        FHLanguageOption(code: "ja-JP", titleKey: "lang.ja", flag: "🇯🇵"),
        FHLanguageOption(code: "ko-KR", titleKey: "lang.ko", flag: "🇰🇷"),
        FHLanguageOption(code: "hi-IN", titleKey: "lang.hi", flag: "🇮🇳"),
        FHLanguageOption(code: "es-ES", titleKey: "lang.es", flag: "🇪🇸"),
        FHLanguageOption(code: "fr-FR", titleKey: "lang.fr", flag: "🇫🇷"),
        FHLanguageOption(code: "bn-IN", titleKey: "lang.bn", flag: "🇧🇩"),
        FHLanguageOption(code: "pt-BR", titleKey: "lang.pt", flag: "🇧🇷"),
        FHLanguageOption(code: "id-ID", titleKey: "lang.id", flag: "🇮🇩")
    ]

    static func option(forNormalized code: String) -> FHLanguageOption? {
        all.first { $0.code.lowercased() == code.lowercased() }
    }
}

// MARK: - 音色

struct FHVoice: Identifiable, Hashable {
    let id: String
    let name: String
    /// 系统原始语言码，如 "zh-CN"、"zh-HK"、"en-GB"。
    let language: String
    let quality: Int
    let gender: VoiceGender

    var normalizedLanguage: String { VoiceCatalog.normalizedLanguageCode(language) }
    var languageLabel: String { VoiceCatalog.localizedLanguageName(language) }

    var qualityLabel: String? {
        switch quality {
        case 3: return L("voice.quality.premium")
        case 2: return L("voice.quality.enhanced")
        default: return nil
        }
    }

    var genderLabel: String? {
        guard let key = gender.labelKey else { return nil }
        return L(key)
    }

    /// 副标题：语言 · 男声/女声 · 音质
    var subtitle: String {
        var parts: [String] = [languageLabel]
        if let gender = genderLabel { parts.append(gender) }
        if let quality = qualityLabel { parts.append(quality) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 目录

/// 系统端侧音色目录：只列设备上**已安装**的音色，全部在本地合成，不产生任何网络请求。
enum VoiceCatalog {

    /// 把系统语言码归一化到 App 支持的语言分组。
    static func normalizedLanguageCode(_ raw: String) -> String {
        let code = raw.lowercased()
        if code.hasPrefix("yue") || code.hasPrefix("zh-hk") || code.hasPrefix("zh-mo") { return "zh-HK" }
        if code.hasPrefix("zh") { return "zh-CN" }
        if code.hasPrefix("en") { return "en-US" }
        if code.hasPrefix("ja") { return "ja-JP" }
        if code.hasPrefix("ko") { return "ko-KR" }
        if code.hasPrefix("hi") { return "hi-IN" }
        if code.hasPrefix("es") { return "es-ES" }
        if code.hasPrefix("fr") { return "fr-FR" }
        if code.hasPrefix("bn") { return "bn-IN" }
        if code.hasPrefix("pt") { return "pt-BR" }
        if code.hasPrefix("id") || code.hasPrefix("in-") { return "id-ID" }
        return raw
    }

    static func allVoices() -> [FHVoice] {
        AVSpeechSynthesisVoice.speechVoices().map { voice in
            FHVoice(
                id: voice.identifier,
                name: voice.name,
                language: voice.language,
                quality: voice.quality.rawValue,
                gender: inferredGender(voice.name)
            )
        }
    }

    /// 指定语言分组下的音色：男声在前、音质高的在前、再按名字。
    static func voices(forLanguage code: String) -> [FHVoice] {
        let target = normalizedLanguageCode(code)
        return allVoices()
            .filter { $0.normalizedLanguage == target }
            .sorted { left, right in
                if left.gender != right.gender {
                    if left.gender == .male { return true }
                    if right.gender == .male { return false }
                }
                if left.quality != right.quality { return left.quality > right.quality }
                return left.name.localizedStandardCompare(right.name) == .orderedAscending
            }
    }

    /// 支持语言之外、设备上还装了的其它音色（德语、意大利语等），单独成组，不强推。
    static func otherVoices() -> [FHVoice] {
        let supported = Set(FHLanguageOption.all.map { $0.code.lowercased() })
        return allVoices()
            .filter { !supported.contains($0.normalizedLanguage.lowercased()) }
            .sorted { left, right in
                if left.language != right.language { return left.language < right.language }
                return left.name < right.name
            }
    }

    static func voice(for identifier: String?) -> AVSpeechSynthesisVoice? {
        guard let identifier = identifier, !identifier.isEmpty else { return nil }
        return AVSpeechSynthesisVoice(identifier: identifier)
    }

    static func voice(with identifier: String?) -> FHVoice? {
        guard let identifier = identifier, !identifier.isEmpty else { return nil }
        return allVoices().first { $0.id == identifier }
    }

    // MARK: 自动选音色

    /// 按「用户指定语言 → 文本脚本探测 → 兜底中文/英文」的顺序挑一个本地音色。
    static func automaticVoice(for text: String, preferredLanguage: String? = nil) -> AVSpeechSynthesisVoice? {
        if let preferred = preferredLanguage, !preferred.isEmpty,
           let match = bestInstalledVoice(forLanguage: preferred) {
            return match
        }
        let detected = detectedLanguage(for: text)
        if let match = bestInstalledVoice(forLanguage: detected) {
            return match
        }
        return bestInstalledVoice(forLanguage: "zh-CN") ?? bestInstalledVoice(forLanguage: "en-US")
    }

    static func automaticVoiceName(forText text: String, preferredLanguage: String?) -> String {
        automaticVoice(for: text, preferredLanguage: preferredLanguage)?.name ?? L("voice.automatic")
    }

    static func bestInstalledVoice(forLanguage code: String) -> AVSpeechSynthesisVoice? {
        let target = normalizedLanguageCode(code)
        let matched = AVSpeechSynthesisVoice.speechVoices().filter {
            normalizedLanguageCode($0.language) == target
        }
        guard !matched.isEmpty else { return nil }
        // 音质优先；同音质优先该语言的「主」区域（en-US 而非 en-AU）。
        return matched.max { left, right in
            let leftScore = score(voice: left, target: target)
            let rightScore = score(voice: right, target: target)
            return leftScore < rightScore
        }
    }

    private static func score(voice: AVSpeechSynthesisVoice, target: String) -> Int {
        var value = voice.quality.rawValue * 100
        if voice.language.lowercased() == target.lowercased() { value += 20 }
        // 系统里还躺着一批「趣味音色」（Bells、Boing、Jester…），朗读长文会明显出戏。
        if isNoveltyVoice(voice.name) { value -= 500 }
        return value
    }

    private static let noveltyVoiceNames: Set<String> = [
        "albert", "bad news", "bahh", "bells", "boing", "bubbles", "cellos",
        "good news", "jester", "organ", "superstar", "trinoids", "whisper",
        "wobble", "zarvox", "grandma", "grandpa", "rocko", "shelley", "sandy",
        "flo", "eddy", "reed", "junior", "ralph", "kathy", "fred"
    ]

    private static func isNoveltyVoice(_ name: String) -> Bool {
        let base = name.lowercased().split(separator: "(").first.map(String.init) ?? name.lowercased()
        return noveltyVoiceNames.contains(base.trimmingCharacters(in: .whitespaces))
    }

    /// 某种语言在设备上能拿到的最高音质档位：3 = 优质，2 = 增强，1 = 标准，0 = 未安装。
    /// 用来在界面上明确告诉用户「还能更好听」，而不是含糊地说「音质不佳」。
    static func bestQuality(forLanguage code: String) -> Int {
        let target = normalizedLanguageCode(code)
        var best = 0
        for voice in AVSpeechSynthesisVoice.speechVoices()
        where normalizedLanguageCode(voice.language) == target {
            best = max(best, voice.quality.rawValue)
        }
        return best
    }

    /// 粗略的语言探测：脚本优先（假名 / 谚文 / 天城文 / 孟加拉文 / 汉字），否则英文。
    /// 不联网、不引入 NLP 框架，纯 Unicode 区间计数，够用来挑音色。
    static func detectedLanguage(for text: String) -> String {
        var kana = 0
        var hangul = 0
        var devanagari = 0
        var bengali = 0
        var han = 0
        var latin = 0

        for scalar in text.unicodeScalars.prefix(4000) {
            let value = scalar.value
            switch value {
            case 0x3040...0x30FF: kana += 1
            case 0xAC00...0xD7AF, 0x1100...0x11FF: hangul += 1
            case 0x0900...0x097F: devanagari += 1
            case 0x0980...0x09FF: bengali += 1
            case 0x4E00...0x9FFF, 0x3400...0x4DBF: han += 1
            case 0x41...0x5A, 0x61...0x7A: latin += 1
            default: break
            }
        }

        // 取「字种计数最多者」，而不是按顺序短路返回。
        // 旧写法一旦看到拉丁字符就直接判英文——PDF 常把书名、页眉、页码放在最前面，
        // 于是一整篇中文被英文音色朗读，引擎把汉字当无意义符号跳过，
        // 听感就是「跳跃、漏读、不知道在读什么」。这里改成按占比判定。
        var bestLanguage = "en-US"
        var bestScore = latin
        if han > bestScore {
            bestLanguage = "zh-CN"
            bestScore = han
        }
        if devanagari > bestScore {
            bestLanguage = "hi-IN"
            bestScore = devanagari
        }
        if bengali > bestScore {
            bestLanguage = "bn-IN"
            bestScore = bengali
        }
        if hangul > bestScore {
            bestLanguage = "ko-KR"
            bestScore = hangul
        }
        // 日文是假名 + 汉字混排，汉字往往比假名还多，所以假名按 3 倍权重比，
        // 否则日文会被判成中文。
        if kana * 3 > bestScore {
            bestLanguage = "ja-JP"
        }
        return bestLanguage
    }

    /// 两个语言代码是否同一语种（只比主语言标签：zh-CN / zh-TW / zh-HK 都算中文）。
    /// 用在「手选音色是否适合这篇文档」的校验上。
    static func sameLanguageFamily(_ lhs: String, _ rhs: String) -> Bool {
        primaryLanguageSubtag(lhs) == primaryLanguageSubtag(rhs)
    }

    private static func primaryLanguageSubtag(_ code: String) -> String {
        let lowered = code.lowercased().replacingOccurrences(of: "_", with: "-")
        return lowered.split(separator: "-").first.map(String.init) ?? lowered
    }

    // MARK: 展示

    /// 试听句子：用**被选中音色的语言**来读，否则日语人声读中文只会得到一串怪音节。
    /// 这些是示例内容，不进本地化表。
    static func previewText(forLanguage code: String) -> String {
        switch normalizedLanguageCode(code) {
        case "zh-CN": return "这是离线朗读的试听片段，全部声音都在本机合成。"
        case "zh-HK": return "呢段係離線朗讀嘅試聽片段，把聲全部喺部機度合成。"
        case "ja-JP": return "これはオフライン試聴です。音声はすべてこの端末で合成されます。"
        case "ko-KR": return "이것은 오프라인 미리듣기입니다. 음성은 모두 이 기기에서 합성됩니다."
        case "hi-IN": return "यह ऑफ़लाइन पूर्वावलोकन है। आवाज़ पूरी तरह इसी डिवाइस पर बनती है।"
        case "es-ES": return "Esta es una vista previa sin conexión. La voz se genera en este dispositivo."
        case "fr-FR": return "Ceci est un aperçu hors ligne. La voix est synthétisée sur cet appareil."
        case "bn-IN": return "এটি একটি অফলাইন প্রিভিউ। কণ্ঠস্বর এই ডিভাইসেই তৈরি হয়।"
        case "pt-BR": return "Esta é uma prévia offline. A voz é sintetizada neste aparelho."
        case "id-ID": return "Ini pratinjau offline. Suara dibuat sepenuhnya di perangkat ini."
        default: return "This is an offline preview. The voice is synthesized on this device."
        }
    }

    static func localizedLanguageName(_ code: String) -> String {
        if let option = FHLanguageOption.option(forNormalized: normalizedLanguageCode(code)) {
            return option.title
        }
        let locale = Locale(identifier: LanguageManager.shared.effectiveLocalizationName)
        if let name = locale.localizedString(forIdentifier: code) {
            return name
        }
        return code
    }

    // MARK: 性别推断

    private static let femaleNames: Set<String> = [
        "samantha", "karen", "moira", "tessa", "serena", "allison", "ava", "susan",
        "zoe", "nicky", "joelle", "noelle", "kate", "fiona", "veena", "paulina",
        "monica", "amelie", "audrey", "thomasina", "kyoko", "o-ren", "yuna", "sora",
        "tingting", "ting-ting", "meijia", "sinji", "li-mu", "yu-shu", "flo",
        "grandma", "sandy", "shelley", "damayanti", "andika", "mariska", "lisa"
    ]

    private static let maleNames: Set<String> = [
        "alex", "aaron", "daniel", "fred", "tom", "oliver", "rishi", "evan",
        "nathan", "eddy", "grandpa", "rocko", "jorge", "diego", "juan", "luca",
        "yuri", "otoya", "minsu", "min-su", "bo-lin", "kangkang", "liang", "hao"
    ]

    private static func inferredGender(_ name: String) -> VoiceGender {
        let lowered = name.lowercased()
        // 系统音色名可能带括号后缀，如 "Samantha (Enhanced)"，取主名匹配。
        let base = lowered.split(separator: "(").first.map(String.init) ?? lowered
        let trimmed = base.trimmingCharacters(in: .whitespaces)
        if femaleNames.contains(trimmed) { return .female }
        if maleNames.contains(trimmed) { return .male }
        return .unknown
    }

    // MARK: 兼容旧调用点

    static func voices(isChinese: Bool) -> [FHVoice] {
        allVoices().filter { $0.normalizedLanguage == (isChinese ? "zh-CN" : "en-US") }
    }

    static func automaticVoiceName(forText text: String) -> String {
        automaticVoiceName(forText: text, preferredLanguage: AppSettings.shared.speechLanguage)
    }
}