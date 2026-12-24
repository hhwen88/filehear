import SwiftUI

// MARK: - 设置

/// 设置页刻意不写「设置」二字：顶部是一张状态卡（本机朗读 / 离线状态 / 占用量），
/// 下面按「朗读 → 显示 → 安全 → 离线与隐私 → 存储 → 关于」排列。
struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var language: LanguageManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlaybackController
    @StateObject private var lock = AppLock.shared
    @StateObject private var listening = ListeningStats.shared

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                heroSection
                interfaceLanguageSection
                readingSection
                listeningSection
                displaySection
                securitySection
                offlineSection
                storageSection
                aboutSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    // MARK: 顶部状态卡

    private var heroSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.and.doc")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(AppTheme.accentGradient)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("FileHear")
                            .font(.headline)
                        Text(L("settings.hero.subtitle"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer(minLength: 0)
                }

                HStack(spacing: 8) {
                    statusChip(
                        icon: "airplane",
                        text: settings.offlineVerifiedAt == nil
                            ? L("settings.offlineCheck.pending")
                            : L("settings.offlineCheck.verified"),
                        tint: settings.offlineVerifiedAt == nil ? .secondary : .green
                    )
                    statusChip(
                        icon: "doc.text",
                        text: L("settings.hero.docs", library.documents.count),
                        tint: .secondary
                    )
                    statusChip(
                        icon: "internaldrive",
                        text: library.storageDescription,
                        tint: .secondary
                    )
                }
            }
            .padding(.vertical, 6)
        }
    }

    private func statusChip(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.caption2)
            Text(text).font(.caption2)
        }
        .foregroundColor(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            Capsule().fill(Color.primary.opacity(0.06))
        )
    }

    // MARK: 界面语言

    private var interfaceLanguageSection: some View {
        Section {
            Picker(L("settings.uiLanguage"), selection: $language.language) {
                ForEach(AppLanguage.availableCases) { item in
                    Text(item.displayName).tag(item)
                }
            }
            .pickerStyle(.menu)
        } header: {
            Text(L("settings.uiLanguage"))
        } footer: {
            Text(L("settings.language.footer"))
        }
    }

    // MARK: 朗读

    private var readingSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L("player.speed"))
                    Spacer()
                    Text(settings.speedLabel)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $settings.speed, in: 0.6...2.0, step: 0.1) { editing in
                    if !editing {
                        player.applySettingsChange()
                        settings.selectionHaptic()
                    }
                }
                .tint(AppTheme.accent)
            }
            .padding(.vertical, 2)

            NavigationLink {
                VoicePickerView()
            } label: {
                HStack(spacing: 10) {
                    Label(L("player.voice"), systemImage: "speaker.wave.2")
                    Spacer()
                    Text(currentVoiceName)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }

            NavigationLink {
                PronunciationSettingsView()
            } label: {
                HStack(spacing: 10) {
                    Label(L("pron.title"), systemImage: "character.book.closed")
                    Spacer()
                    Text(settings.pronunciationFixEnabled ? L("pron.enabled") : L("pron.disabled"))
                        .foregroundColor(.secondary)
                }
            }

            ChineseDialectPicker()

            Toggle(L("player.autoAdvance"), isOn: $settings.autoAdvanceChapter)
            Toggle(L("player.autoNextDocument"), isOn: $settings.autoPlayNextDocument)
            Toggle(L("player.loop"), isOn: $settings.loopCurrentSegment)
        } header: {
            Text(L("settings.reading"))
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("settings.reading.footer"))
                // 设备上只装了「标准音质」音色时，这里直接给出整改路径：
                // 换成系统自带的「增强 / 高清」音色是当下唯一能显著提升连贯度与语气的手段。
                if VoiceCatalog.bestQuality(forLanguage: resolvedSpeechLanguage) < 2 {
                    Text(L("voice.quality.hint"))
                        .foregroundColor(.orange)
                }
            }
        }
    }

    /// 当前朗读语言：用户指定优先，否则按中文兜底（设置页拿不到正文）。
    private var resolvedSpeechLanguage: String {
        settings.speechLanguage ?? "zh-CN"
    }

    // MARK: 收听画像

    /// 把「今天听了多久」直接摆在设置里，作为进入画像页的入口：
    /// 不用点进去也能看到这周有没有坚持，点进去才是累计、连续天数与常听时段。
    private var listeningSection: some View {
        Section {
            NavigationLink {
                ListeningProfileView()
            } label: {
                HStack(spacing: 10) {
                    Label(L("listen.title"), systemImage: "chart.bar.doc.horizontal")
                    Spacer(minLength: 8)
                    Text(L("duration.minutes", Int((listening.todaySeconds / 60).rounded())))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
        } footer: {
            Text(L("listen.subtitle"))
        }
    }

    private var currentVoiceName: String {
        guard let identifier = settings.voiceIdentifier else {
            let languageName = settings.speechLanguage
                .flatMap { FHLanguageOption.option(forNormalized: $0)?.title }
            if let languageName = languageName {
                return "\(L("voice.automatic")) · \(languageName)"
            }
            return L("voice.automatic")
        }
        return VoiceCatalog.allVoices().first(where: { $0.id == identifier })?.name ?? L("voice.automatic")
    }

    // MARK: 显示

    private var displaySection: some View {
        Section {
            Picker(L("settings.textsize"), selection: $settings.textSize) {
                ForEach(TextSizeLevel.allCases) { level in
                    Text(level.title).tag(level)
                }
            }
            .pickerStyle(.segmented)

            Toggle(L("settings.contrast"), isOn: $settings.highContrast)
            Toggle(L("settings.keepAwake"), isOn: $settings.keepScreenAwake)
            Toggle(L("settings.haptics"), isOn: $settings.hapticsEnabled)
        } header: {
            Text(L("settings.display"))
        } footer: {
            Text(L("settings.contrast.footer"))
        }
    }

    // MARK: 安全

    private var securitySection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { settings.biometricLockEnabled },
                set: { newValue in
                    settings.biometricLockEnabled = newValue
                    if newValue {
                        // 打开后立刻锁一次并验证，确保用户记住的是「能解锁」的那张脸/那根手指。
                        AppLock.shared.lockIfNeeded()
                        Task { await AppLock.shared.unlock() }
                    }
                }
            )) {
                Label(L("lock.setting.title"), systemImage: lock.biometrySymbol)
            }
            .disabled(!lock.isBiometricAvailable)

            if !lock.isBiometricAvailable {
                Text(L("lock.setting.unavailable"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        } header: {
            Text(L("settings.security"))
        } footer: {
            Text(L("lock.setting.footer"))
        }
    }

    // MARK: 离线

    private var offlineSection: some View {
        Section {
            NavigationLink {
                OfflineCheckView()
            } label: {
                HStack(spacing: 10) {
                    Label(L("settings.offlineCheck"), systemImage: "airplane")
                    Spacer()
                    if settings.offlineVerifiedAt != nil {
                        Text(L("settings.offlineCheck.verified"))
                            .font(.caption)
                            .foregroundColor(.green)
                    } else {
                        Text(L("settings.offlineCheck.pending"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }

            NavigationLink {
                LegalView(kind: .privacy)
            } label: {
                Label(L("legal.privacy.title"), systemImage: "hand.raised")
            }

            NavigationLink {
                LegalView(kind: .terms)
            } label: {
                Label(L("legal.terms.title"), systemImage: "doc.text")
            }
        } header: {
            Text(L("settings.privacy"))
        } footer: {
            Text(L("settings.privacy.footer"))
        }
    }

    // MARK: 存储

    private var storageSection: some View {
        Section(L("settings.storage")) {
            NavigationLink {
                StorageView()
            } label: {
                HStack {
                    Label(L("settings.storage.usage"), systemImage: "internaldrive")
                    Spacer()
                    Text(library.storageDescription)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
        }
    }

    // MARK: 关于

    private var aboutSection: some View {
        Section {
            HStack {
                Text(L("settings.version"))
                Spacer()
                Text(appVersion)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            }
            HStack {
                Text(L("settings.documents"))
                Spacer()
                Text("\(library.documents.count)")
                    .foregroundColor(.secondary)
            }
            Link(destination: URL(string: "mailto:hi@filehear.com")!) {
                Label(L("settings.contact"), systemImage: "envelope")
            }
        } header: {
            Text(L("settings.about"))
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("settings.about.footer"))
                Text(L("settings.about.legal"))
            }
        }
    }
}