import Combine
import Foundation

// MARK: - 语言

/// App 支持两种语言：英文（en）与简体中文（zh-Hans）。
/// 默认「跟随系统」：系统首选语言是中文则用中文，其余一律回落到英文。
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zhHans
    case english

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system:
            return L("settings.language.system")
        case .zhHans:
            return "简体中文"
        case .english:
            return "English"
        }
    }

    /// 该选项对应的 lproj 目录名；`.system` 需要按系统首选语言实时解析。
    var localizationName: String {
        switch self {
        case .zhHans:
            return "zh-Hans"
        case .english:
            return "en"
        case .system:
            let preferred = (Locale.preferredLanguages.first ?? "en").lowercased()
            return preferred.hasPrefix("zh") ? "zh-Hans" : "en"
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

    @Published var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: Self.storageKey)
        }
    }

    init() {
        let raw = UserDefaults.standard.string(forKey: Self.storageKey) ?? ""
        self.language = AppLanguage(rawValue: raw) ?? .system
    }

    /// 当前真正生效的 lproj 名（en / zh-Hans）。
    var effectiveLocalizationName: String { language.localizationName }

    var isChinese: Bool { effectiveLocalizationName == "zh-Hans" }

    /// 当前语言的 BCP-47 语言码，用于挑选默认音色与示例文档。
    var contentLanguageCode: String { isChinese ? "zh-CN" : "en-US" }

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

/// 全 UI 统一的取文案入口。键名与 en.lproj / zh-Hans.lproj 严格一一对应，
/// CI 的 `validate.sh` 会校验两份 .strings 的键集合完全一致、
/// 且源码里出现的每个 `L("...")` 键都真实存在。
func L(_ key: String) -> String {
    LanguageManager.shared.localized(key)
}

func L(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: LanguageManager.shared.localized(key), arguments: arguments)
}