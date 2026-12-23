import AVFoundation
import SwiftUI

// MARK: - 音色选择

/// 音色页的两层结构：
/// 1. 顶部先选**朗读语言**（下拉框），决定「自动」音色怎么挑、试听用哪种语言；
/// 2. 下面按语言分组列出设备上真实装了的音色，男声排前面，未安装的语言给出下载指引。
///
/// 性别只能按系统音色名推断（AVFoundation 没有性别字段），所以标签后面始终配「试听」，
/// 并且页面底部明确写出「标注仅供参考」，不假装准确。
struct VoicePickerView: View {
    @EnvironmentObject private var settings: AppSettings
    @StateObject private var previewer = VoicePreviewer()

    /// 「自动」在下拉框里的占位值。
    private static let automaticTag = "auto"

    private var languageSelection: Binding<String> {
        Binding(
            get: { settings.speechLanguage ?? Self.automaticTag },
            set: { value in
                settings.speechLanguage = (value == Self.automaticTag) ? nil : value
                settings.selectionHaptic()
                // 换语言必须让播放器丢掉缓存的音色，否则会继续用上一语言的声音读完本章。
                PlaybackController.shared.applySettingsChange()
            }
        )
    }

    private var activeLanguageCode: String {
        settings.speechLanguage
            ?? VoiceCatalog.detectedLanguage(for: VoiceCatalog.previewText(forLanguage: LanguageManager.shared.contentLanguageCode))
    }

    private var previewText: String {
        VoiceCatalog.previewText(forLanguage: activeLanguageCode)
    }

    private var installedGroups: [(option: FHLanguageOption, voices: [FHVoice])] {
        FHLanguageOption.all.compactMap { option in
            let voices = VoiceCatalog.voices(forLanguage: option.code)
            return voices.isEmpty ? nil : (option, voices)
        }
    }

    private var missingLanguages: [FHLanguageOption] {
        FHLanguageOption.all.filter { VoiceCatalog.voices(forLanguage: $0.code).isEmpty }
    }

    var body: some View {
        List {
            Section {
                Picker(L("voice.language"), selection: languageSelection) {
                    Text(L("voice.language.auto")).tag(Self.automaticTag)
                    ForEach(FHLanguageOption.all) { option in
                        Text("\(option.flag) \(option.title)").tag(option.code)
                    }
                }
                .pickerStyle(.menu)

                voiceRow(
                    title: L("voice.automatic"),
                    subtitle: L("voice.automatic.detail"),
                    selected: settings.voiceIdentifier == nil,
                    previewIdentifier: nil
                ) {
                    settings.voiceIdentifier = nil
                }
            } header: {
                Text(L("voice.section.language"))
            } footer: {
                Text(L("voice.language.footer"))
            }

            ForEach(installedGroups, id: \.option.id) { group in
                Section {
                    ForEach(group.voices) { voice in
                        voiceRow(
                            title: voice.name,
                            subtitle: voice.subtitle,
                            selected: settings.voiceIdentifier == voice.id,
                            previewIdentifier: voice.id
                        ) {
                            settings.voiceIdentifier = voice.id
                        }
                    }
                } header: {
                    Text("\(group.option.flag) \(group.option.title)")
                }
            }

            if !missingLanguages.isEmpty {
                Section {
                    ForEach(missingLanguages) { option in
                        HStack(spacing: 10) {
                            Text(option.flag)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.title)
                                    .foregroundColor(.secondary)
                                Text(L("voice.missing.hint"))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer(minLength: 4)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text(L("voice.section.missing"))
                } footer: {
                    Text(L("voice.missing.footer"))
                }
            }

            if !VoiceCatalog.otherVoices().isEmpty {
                Section {
                    ForEach(VoiceCatalog.otherVoices()) { voice in
                        voiceRow(
                            title: voice.name,
                            subtitle: voice.subtitle,
                            selected: settings.voiceIdentifier == voice.id,
                            previewIdentifier: voice.id
                        ) {
                            settings.voiceIdentifier = voice.id
                        }
                    }
                } header: {
                    Text(L("voice.section.others"))
                } footer: {
                    Text(L("voice.section.others.footer"))
                }
            }

            if VoiceCatalog.bestQuality(forLanguage: activeLanguageCode) < 2 {
                Section {
                    Text(L("voice.quality.hint"))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } header: {
                    Text(L("voice.quality.title"))
                }
            }

            Section {
                Text(L("voice.gender.disclaimer"))
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Text(L("voice.footer"))
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle(L("player.voice"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: settings.voiceIdentifier) { _, _ in
            // 选中新音色后从当前句重来，保证「听到的」就是「选中的」。
            PlaybackController.shared.applySettingsChange()
        }
    }

    @ViewBuilder
    private func voiceRow(title: String,
                          subtitle: String,
                          selected: Bool,
                          previewIdentifier: String?,
                          action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Button {
                action()
                settings.selectionHaptic()
                previewer.speak(text: previewText, voiceIdentifier: previewIdentifier)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .foregroundColor(.primary)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer(minLength: 4)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(AppTheme.accent)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                previewer.speak(text: previewText, voiceIdentifier: previewIdentifier)
            } label: {
                Image(systemName: "play.circle")
                    .font(.system(size: 22))
                    .foregroundColor(AppTheme.accent)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L("voice.preview"))
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 中文口音（普通话 / 粤语）

/// 中文朗读语言不该藏在音色列表里：播放面板和设置页各放一条，随手能切。
/// 选「自动」时恢复按文档语言挑音色；选具体口音则整篇都用该语言朗读。
struct ChineseDialectPicker: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var player: PlaybackController

    private static let autoTag = "auto"

    private var selection: Binding<String> {
        Binding(
            get: {
                guard let code = settings.speechLanguage, code.hasPrefix("zh") || code.hasPrefix("yue") else {
                    return Self.autoTag
                }
                return VoiceCatalog.normalizedLanguageCode(code)
            },
            set: { value in
                settings.speechLanguage = (value == Self.autoTag) ? nil : value
                settings.selectionHaptic()
                player.applySettingsChange()
            }
        )
    }

    private var qualityHint: String? {
        let code = (settings.speechLanguage?.hasPrefix("zh") == true) ? (settings.speechLanguage ?? "zh-CN") : "zh-CN"
        return VoiceCatalog.bestQuality(forLanguage: code) < 2 ? L("voice.quality.hint") : nil
    }

    /// 粤语语音不是每个系统都预装。没装就别让用户选——否则选了也只能用普通话声音读粤语字，更糟。
    private var cantoneseInstalled: Bool {
        !VoiceCatalog.voices(forLanguage: "zh-HK").isEmpty
    }

    @ViewBuilder
    var body: some View {
        Picker(L("voice.dialect.title"), selection: selection) {
            Text(L("voice.dialect.auto")).tag(Self.autoTag)
            Text(L("voice.dialect.mandarin")).tag("zh-CN")
            Text(L("voice.dialect.cantonese"))
                .tag("zh-HK")
                .disabled(!cantoneseInstalled)
        }
        .pickerStyle(.menu)

        if let qualityHint = qualityHint {
            Text(qualityHint)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        if !cantoneseInstalled {
            Text("\(L("voice.missing.hint")) · \(L("voice.missing.footer"))")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }
}

// MARK: - 试听

/// 试听用独立合成器，不打断正在朗读的播放器（若正在播放则先暂停，避免两个声音打架）。
final class VoicePreviewer: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(text: String, voiceIdentifier: String?) {
        if PlaybackController.shared.isPlaying {
            PlaybackController.shared.pause()
        }
        synthesizer.stopSpeaking(at: .immediate)
        AudioSessionManager.activate()
        let utterance = AVSpeechUtterance(string: text)
        if let identifier = voiceIdentifier, let voice = AVSpeechSynthesisVoice(identifier: identifier) {
            utterance.voice = voice
        } else {
            utterance.voice = VoiceCatalog.automaticVoice(for: text, preferredLanguage: AppSettings.shared.speechLanguage)
        }
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
    }
}