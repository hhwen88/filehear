import Foundation
import SwiftUI
import UIKit

// MARK: - 正文字号

enum TextSizeLevel: String, CaseIterable, Identifiable {
    case standard
    case large
    case xLarge

    var id: String { rawValue }

    var bodySize: CGFloat {
        switch self {
        case .standard: return 18
        case .large: return 22
        case .xLarge: return 26
        }
    }

    var title: String {
        switch self {
        case .standard: return L("settings.textsize.standard")
        case .large: return L("settings.textsize.large")
        case .xLarge: return L("settings.textsize.xlarge")
        }
    }
}

// MARK: - 设置

/// 全部偏好只写本机 UserDefaults，不含任何账号或云端同步。
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private enum Key {
        static let speed = "fh.speed"
        static let voiceIdentifier = "fh.voice"
        static let speechLanguage = "fh.speechLanguage"
        static let pronunciationFix = "fh.pronunciationFix"
        static let autoPlayNext = "fh.autoPlayNext"
        static let biometricLock = "fh.biometricLock"
        static let autoAdvanceChapter = "fh.autoAdvanceChapter"
        static let loopCurrentSegment = "fh.loopCurrentSegment"
        static let textSize = "fh.textSize"
        static let highContrast = "fh.highContrast"
        static let haptics = "fh.haptics"
        static let keepAwake = "fh.keepAwake"
        static let sleepMinutes = "fh.sleepMinutes"
        static let onboardingDone = "fh.onboardingDone"
        static let offlineVerifiedAt = "fh.offlineVerifiedAt"
    }

    private let store = UserDefaults.standard

    /// 语速倍率 0.6 – 2.0，步进 0.1。
    @Published var speed: Double {
        didSet { store.set(speed, forKey: Key.speed) }
    }

    /// 手动选定的音色 identifier；nil 表示按文档语种自动选。
    @Published var voiceIdentifier: String? {
        didSet {
            if let value = voiceIdentifier {
                store.set(value, forKey: Key.voiceIdentifier)
            } else {
                store.removeObject(forKey: Key.voiceIdentifier)
            }
        }
    }

    /// 一章读完后自动接下一章。
    @Published var autoAdvanceChapter: Bool {
        didSet { store.set(autoAdvanceChapter, forKey: Key.autoAdvanceChapter) }
    }

    /// 手动指定的朗读语言（BCP-47，如 "zh-HK"）。nil 表示按正文脚本自动判断。
    @Published var speechLanguage: String? {
        didSet {
            if let value = speechLanguage {
                store.set(value, forKey: Key.speechLanguage)
            } else {
                store.removeObject(forKey: Key.speechLanguage)
            }
            notifyPlayback()
        }
    }

    /// 读音纠正（同音替换）。默认开启，可在设置里整体关掉。
    @Published var pronunciationFixEnabled: Bool {
        didSet {
            store.set(pronunciationFixEnabled, forKey: Key.pronunciationFix)
            notifyPlayback()
        }
    }

    /// 一篇读完自动接着读书库里的下一篇。
    @Published var autoPlayNextDocument: Bool {
        didSet { store.set(autoPlayNextDocument, forKey: Key.autoPlayNext) }
    }

    /// 启动 / 回前台时要求 Face ID 或指纹解锁。
    @Published var biometricLockEnabled: Bool {
        didSet { store.set(biometricLockEnabled, forKey: Key.biometricLock) }
    }

    /// 单段复读（语言学习场景）。
    @Published var loopCurrentSegment: Bool {
        didSet { store.set(loopCurrentSegment, forKey: Key.loopCurrentSegment) }
    }

    @Published var textSize: TextSizeLevel {
        didSet { store.set(textSize.rawValue, forKey: Key.textSize) }
    }

    /// 高对比配色（纯黑底 + 高亮文字），面向视力退化人群。
    @Published var highContrast: Bool {
        didSet { store.set(highContrast, forKey: Key.highContrast) }
    }

    @Published var hapticsEnabled: Bool {
        didSet { store.set(hapticsEnabled, forKey: Key.haptics) }
    }

    /// 朗读时保持屏幕常亮（默认关闭，省电）。
    @Published var keepScreenAwake: Bool {
        didSet { store.set(keepScreenAwake, forKey: Key.keepAwake) }
    }

    /// 定时停止的常用档位（分钟），0 表示关闭。
    @Published var defaultSleepMinutes: Int {
        didSet { store.set(defaultSleepMinutes, forKey: Key.sleepMinutes) }
    }

    @Published var hasCompletedOnboarding: Bool {
        didSet { store.set(hasCompletedOnboarding, forKey: Key.onboardingDone) }
    }

    /// 最近一次「离线自检」通过的时间。
    @Published var offlineVerifiedAt: Date? {
        didSet {
            if let date = offlineVerifiedAt {
                store.set(date.timeIntervalSince1970, forKey: Key.offlineVerifiedAt)
            } else {
                store.removeObject(forKey: Key.offlineVerifiedAt)
            }
        }
    }

    private init() {
        let speedValue = store.object(forKey: Key.speed) as? Double ?? 1.0
        speed = min(max(speedValue, 0.6), 2.0)
        voiceIdentifier = store.string(forKey: Key.voiceIdentifier)

        if store.object(forKey: Key.autoAdvanceChapter) == nil {
            autoAdvanceChapter = true
        } else {
            autoAdvanceChapter = store.bool(forKey: Key.autoAdvanceChapter)
        }

        if store.object(forKey: Key.loopCurrentSegment) == nil {
            loopCurrentSegment = false
        } else {
            loopCurrentSegment = store.bool(forKey: Key.loopCurrentSegment)
        }

        speechLanguage = store.string(forKey: Key.speechLanguage)

        // 读音纠正（同音替换）默认**关闭**。
        // 「应该 → 鹰该」这种等长替换虽然能把个别多音字读对，但它把引擎认识的词
        // 变成了引擎不认识的词，分词边界被破坏，整段朗读会出现字与字之间的细碎停顿，
        // 也就是用户听到的「词组不连贯」。宁可保留系统原本的语调与连读，需要时再开。
        if store.object(forKey: Key.pronunciationFix) == nil {
            pronunciationFixEnabled = false
        } else {
            pronunciationFixEnabled = store.bool(forKey: Key.pronunciationFix)
        }

        if store.object(forKey: Key.autoPlayNext) == nil {
            autoPlayNextDocument = true
        } else {
            autoPlayNextDocument = store.bool(forKey: Key.autoPlayNext)
        }

        biometricLockEnabled = store.bool(forKey: Key.biometricLock)

        textSize = TextSizeLevel(rawValue: store.string(forKey: Key.textSize) ?? "") ?? .standard

        highContrast = store.bool(forKey: Key.highContrast)

        if store.object(forKey: Key.haptics) == nil {
            hapticsEnabled = true
        } else {
            hapticsEnabled = store.bool(forKey: Key.haptics)
        }

        keepScreenAwake = store.bool(forKey: Key.keepAwake)
        defaultSleepMinutes = store.object(forKey: Key.sleepMinutes) as? Int ?? 0
        hasCompletedOnboarding = store.bool(forKey: Key.onboardingDone)

        if let stamp = store.object(forKey: Key.offlineVerifiedAt) as? Double, stamp > 0 {
            offlineVerifiedAt = Date(timeIntervalSince1970: stamp)
        } else {
            offlineVerifiedAt = nil
        }
    }

    // MARK: 便利方法

    /// 播放 / 暂停等关键按钮的触感反馈（可在设置里关掉）。
    func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        guard hapticsEnabled else { return }
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred()
    }

    func selectionHaptic() {
        guard hapticsEnabled else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// 语速的展示文案，如 "1.2×"。
    var speedLabel: String {
        String(format: "%.1f×", speed)
    }

    /// 音色 / 语言 / 读音词典变化后，让正在朗读的播放器重启当前句。
    /// 用异步派发，避免在属性观察器里同步触碰单例造成重入。
    func notifyPlayback() {
        DispatchQueue.main.async {
            PlaybackController.shared.applySettingsChange(restartImmediately: true)
        }
    }

    func refreshPlaybackIfNeeded() {
        notifyPlayback()
    }
}