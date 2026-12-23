import Combine
import Foundation

// MARK: - 词条

struct PronunciationEntry: Identifiable, Hashable {
    let source: String
    let spoken: String
    let isBuiltIn: Bool

    var id: String { source }
}

// MARK: - 读音纠正

/// 端侧 TTS 的读音由系统语音引擎决定，App 无法给某个字指定拼音；
/// 唯一能在本地做到的，是把**送给合成器**的文本换成一个等长的同音写法，
/// 显示与高亮仍然用原文。
///
/// 约束（很关键，直接关系到高亮不错位）：
/// 1. 替换前后 UTF-16 长度必须完全相同，否则偏移量会漂移，逐词高亮立刻错位；
/// 2. 只对多字词组生效，单字替换误伤太大；
/// 3. 默认只放确定性高的词条，用户可在「读音纠正」页自行增删，并可整体关闭。
///
/// 这是权宜之计，不是根治。真正做到逐字正音要换成可下发发音词典的 TTS 引擎，
/// 与「完全离线、不联网」的承诺冲突，因此当前版本选择「可关闭的同音替换」。
final class PronunciationLexicon: ObservableObject {

    static let shared = PronunciationLexicon()

    private static let storageKey = "fh.pronunciation.custom"

    /// 内置词条：全部为 2 字词组，替换后字数不变。
    private static let builtInPairs: [(String, String)] = [
        ("应该", "鹰该"),
        ("处理", "楚理"),
        ("银行", "银航"),
        ("行业", "航业"),
        ("重要", "仲要"),
        ("重复", "崇复"),
        ("重新", "崇新"),
        ("音乐", "音越"),
        ("快乐", "快勒"),
        ("的确", "敌确"),
        ("目的", "目地"),
        ("长度", "常度"),
        ("长大", "掌大"),
        ("得到", "德到"),
        ("还是", "孩是"),
        ("教书", "焦书")
    ]

    private let store = UserDefaults.standard

    /// 用户自定义词条（覆盖内置）。
    @Published private(set) var custom: [PronunciationEntry] = []

    private init() {
        load()
    }

    var builtIn: [PronunciationEntry] {
        Self.builtInPairs.map { PronunciationEntry(source: $0.0, spoken: $0.1, isBuiltIn: true) }
    }

    /// 生效的全部词条：自定义优先，随后内置（同 source 只保留一条）。
    var effectiveEntries: [PronunciationEntry] {
        var seen = Set<String>()
        var result: [PronunciationEntry] = []
        for entry in custom + visibleBuiltIn where !seen.contains(entry.source) {
            seen.insert(entry.source)
            result.append(entry)
        }
        // 长词先替换，避免短词把长词拆坏。
        return result.sorted { $0.source.count > $1.source.count }
    }

    // MARK: 应用

    /// 把原文转换为「送给合成器」的等长同音文本。关闭开关时原样返回。
    func spokenText(for text: String) -> String {
        guard AppSettings.shared.pronunciationFixEnabled, !text.isEmpty else { return text }
        var result = text
        for entry in effectiveEntries {
            guard entry.source.utf16.count == entry.spoken.utf16.count else { continue }
            guard result.contains(entry.source) else { continue }
            result = result.replacingOccurrences(of: entry.source, with: entry.spoken)
        }
        return result
    }

    // MARK: 增删

    enum ValidationError: String {
        case empty
        case sameText
        case lengthMismatch
        case duplicate
        case tooShort

        var messageKey: String {
            switch self {
            case .empty: return "pron.error.empty"
            case .sameText: return "pron.error.same"
            case .lengthMismatch: return "pron.error.length"
            case .duplicate: return "pron.error.duplicate"
            case .tooShort: return "pron.error.short"
            }
        }
    }

    @discardableResult
    func add(source rawSource: String, spoken rawSpoken: String) -> ValidationError? {
        let source = rawSource.trimmingCharacters(in: .whitespacesAndNewlines)
        let spoken = rawSpoken.trimmingCharacters(in: .whitespacesAndNewlines)

        if source.isEmpty || spoken.isEmpty { return .empty }
        if source == spoken { return .sameText }
        if source.count < 2 { return .tooShort }
        if source.utf16.count != spoken.utf16.count { return .lengthMismatch }
        if effectiveEntries.contains(where: { $0.source == source }) { return .duplicate }

        custom.append(PronunciationEntry(source: source, spoken: spoken, isBuiltIn: false))
        save()
        AppSettings.shared.refreshPlaybackIfNeeded()
        return nil
    }

    func remove(source: String) {
        custom.removeAll { $0.source == source }
        save()
        AppSettings.shared.refreshPlaybackIfNeeded()
    }

    /// 删除内置词条：以「同 source 覆盖为空」做不到，这里用隐藏集合处理。
    func isHidden(_ entry: PronunciationEntry) -> Bool {
        hiddenSources.contains(entry.source)
    }

    private static let hiddenKey = "fh.pronunciation.hidden"
    private var hiddenSources: Set<String> = []

    func hide(_ entry: PronunciationEntry) {
        guard entry.isBuiltIn else { return }
        hiddenSources.insert(entry.source)
        store.set(Array(hiddenSources), forKey: Self.hiddenKey)
        refreshEffective()
        AppSettings.shared.refreshPlaybackIfNeeded()
    }

    func restore(_ source: String) {
        hiddenSources.remove(source)
        store.set(Array(hiddenSources), forKey: Self.hiddenKey)
        refreshEffective()
        AppSettings.shared.refreshPlaybackIfNeeded()
    }

    var hiddenEntries: [PronunciationEntry] {
        builtIn.filter { hiddenSources.contains($0.source) }
    }

    private var visibleBuiltIn: [PronunciationEntry] {
        builtIn.filter { !hiddenSources.contains($0.source) }
    }

    private func refreshEffective() {
        objectWillChange.send()
    }

    // MARK: 持久化

    private func load() {
        if let raw = store.array(forKey: Self.storageKey) as? [[String]] {
            custom = raw.compactMap { pair -> PronunciationEntry? in
                guard pair.count == 2 else { return nil }
                return PronunciationEntry(source: pair[0], spoken: pair[1], isBuiltIn: false)
            }
        }
        if let hidden = store.stringArray(forKey: Self.hiddenKey) {
            hiddenSources = Set(hidden)
        }
    }

    private func save() {
        store.set(custom.map { [$0.source, $0.spoken] }, forKey: Self.storageKey)
    }
}

extension PronunciationLexicon {
    /// 生效的内置词条（去掉被隐藏的），供 UI 展示。
    var visibleBuiltInEntries: [PronunciationEntry] { visibleBuiltIn }
}