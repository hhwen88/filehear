import Combine
import Foundation

// MARK: - 语言

/// 界面语言。
///
/// 这里列出的是 FileHear 计划支持的全部界面语言；**实际上架哪些，取决于 bundle 里真的有几个 `.lproj`**。
/// 下拉框只展示「包里确实有整份文案」的语言（见 `availableCases`），
/// 因此永远不会出现「一半中文一半英文」这种半翻译界面：
/// 少一个语言包，那个选项就根本不出现；补上整包，它自动出现。
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zhHans
    case english
    case japanese
    case korean
    case hindi
    case spanish
    case french
    case bengali
    case portuguese
    case indonesian

    var id: String { rawValue }

    /// 用各自语言的自称，避免用户在纯英文列表里找不到自己的语言。
    var displayName: String {
        switch self {
        case .system:
            return L("settings.language.system")
        case .zhHans:
            return "简体中文"
        case .english:
            return "English"
        case .japanese:
            return "日本語"
        case .korean:
            return "한국어"
        case .hindi:
            return "हिन्दी"
        case .spanish:
            return "Español"
        case .french:
            return "Français"
        case .bengali:
            return "বাংলা"
        case .portuguese:
            return "Português"
        case .indonesian:
            return "Bahasa Indonesia"
        }
    }

    /// 该选项对应的 lproj 目录名；`.system` 需要按系统首选语言实时解析。
    var localizationName: String {
        switch self {
        case .zhHans:
            return "zh-Hans"
        case .english:
            return "en"
        case .japanese:
            return "ja"
        case .korean:
            return "ko"
        case .hindi:
            return "hi"
        case .spanish:
            return "es"
        case .french:
            return "fr"
        case .bengali:
            return "bn"
        case .portuguese:
            return "pt"
        case .indonesian:
            return "id"
        case .system:
            return AppLanguage.systemResolvedName
        }
    }

    /// 系统首选语言 → 已安装的 lproj。
    private static var systemResolvedName: String {
        let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
        let primary = preferred.split(separator: "-").first.map(String.init) ?? preferred
        let candidates: [String: String] = [
            "zh": "zh-Hans",
            "en": "en",
            "ja": "ja",
            "ko": "ko",
            "hi": "hi",
            "es": "es",
            "fr": "fr",
            "bn": "bn",
            "pt": "pt",
            "id": "id",
            "in": "id"
        ]
        if let name = candidates[primary], Bundle.main.path(forResource: name, ofType: "lproj") != nil {
            return name
        }
        return "en"
    }

    /// 只有 bundle 内存在完整 `.lproj` 的语言才会出现在设置里。
    static var availableCases: [AppLanguage] {
        allCases.filter { item in
            if item == .system { return true }
            return Bundle.main.path(forResource: item.localizationName, ofType: "lproj") != nil
        }
    }
}

/// 语言设置单例。
///
/// 之所以自己解析 lproj 而不是只用 `NSLocalizedString`：
/// 开发区域是 en，`Bundle.main` 的默认表永远是英文，
/// 一旦用户在设置里手动选中文，必须显式切到 zh-Hans.lproj 才能生效。
final class LanguageManager: ObservableObject {
    static let shared = LanguageManager()

    private static let storageKey = "fh.language"
    /// 是否由本 App 写过 AppleLanguages（用于「跟随系统」时干净地撤回）。
    private static let overrideFlagKey = "fh.systemLanguageOverride"

    @Published var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: Self.storageKey)
            // 系统渲染的界面（文件选择器、文档相机）不读我们的 lproj，只读进程的 AppleLanguages。
            // 这里同步一次，下次启动时那些系统按钮就和 App 内语言一致，而不是跟着手机系统语言走。
            syncSystemLanguageOverride()
        }
    }

    /// 把「App 内选择的语言」写进进程的 AppleLanguages。
    ///
    /// 照片/文件选择器、`VNDocumentCameraViewController` 这类系统 UI 的文案由 iOS 自己渲染，
    /// 只认 AppleLanguages 与设备语言；不写这一项就会出现「英文界面、中文相机按钮」。
    /// 该值在进程启动时被框架读取，所以改动会在下一次启动完全生效。
    func syncSystemLanguageOverride() {
        let defaults = UserDefaults.standard
        switch language {
        case .system:
            guard defaults.bool(forKey: Self.overrideFlagKey) else { return }
            defaults.removeObject(forKey: "AppleLanguages")
            defaults.removeObject(forKey: Self.overrideFlagKey)
        default:
            let target = [language.localizationName]
            if defaults.stringArray(forKey: "AppleLanguages") != target {
                defaults.set(target, forKey: "AppleLanguages")
                defaults.set(true, forKey: Self.overrideFlagKey)
            }
        }
        defaults.synchronize()
    }

    init() {
        let raw = UserDefaults.standard.string(forKey: Self.storageKey) ?? ""
        let stored = AppLanguage(rawValue: raw) ?? .system
        // 存的语言包已经被移除时（例如退回只带 en/zh 的版本），自动回落到跟随系统。
        if stored != .system, !AppLanguage.availableCases.contains(stored) {
            self.language = .system
        } else {
            self.language = stored
        }
        // init 里给属性赋值不会触发 didSet，这里补一次，保证启动瞬间系统 UI 语言已对齐。
        syncSystemLanguageOverride()
    }

    /// 当前真正生效的 lproj 名（en / zh-Hans / ja …）。
    var effectiveLocalizationName: String { language.localizationName }

    var isChinese: Bool { effectiveLocalizationName == "zh-Hans" }

    /// 当前语言的 BCP-47 语言码，用于挑选默认音色与示例文档。
    var contentLanguageCode: String {
        switch effectiveLocalizationName {
        case "zh-Hans": return "zh-CN"
        case "ja": return "ja-JP"
        case "ko": return "ko-KR"
        case "hi": return "hi-IN"
        case "es": return "es-ES"
        case "fr": return "fr-FR"
        case "bn": return "bn-IN"
        case "pt": return "pt-BR"
        case "id": return "id-ID"
        default: return "en-US"
        }
    }

    /// 内置示例文档的资源名。
    ///
    /// 示例必须用「当前界面语言」的正文，否则日文界面里点「示例」听到的却是英文，
    /// 又变成半翻译体验。包里没有该语种的示例文本时再回落英文。
    var sampleResourceName: String {
        let name = effectiveLocalizationName == "zh-Hans" ? "sample_zh" : "sample_\(effectiveLocalizationName)"
        if Bundle.main.url(forResource: name, withExtension: "txt") != nil { return name }
        return "sample_en"
    }

    private var effectiveBundle: Bundle? {
        let name = effectiveLocalizationName
        guard let path = Bundle.main.path(forResource: name, ofType: "lproj") else { return nil }
        return Bundle(path: path)
    }

    func localized(_ key: String) -> String {
        if let bundle = effectiveBundle {
            let value = NSLocalizedString(key, bundle: bundle, comment: "")
            if value != key { return value }
        }
        return NSLocalizedString(key, bundle: Bundle.main, comment: "")
    }
}

// MARK: - 全局取值快捷函数

/// 全 UI 统一的取文案入口。键名与各 .lproj/Localizable.strings 严格一一对应，
/// CI 的 `validate.sh` 会校验各语言包的键集合完全一致、
/// 且源码里出现的每个 `L("...")` 键都真实存在。
func L(_ key: String) -> String {
    LanguageManager.shared.localized(key)
}

func L(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: LanguageManager.shared.localized(key), arguments: arguments)
}