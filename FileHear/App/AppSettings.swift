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
}