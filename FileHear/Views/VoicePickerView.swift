import AVFoundation
import SwiftUI

// MARK: - 音色选择

struct VoicePickerView: View {
    @EnvironmentObject private var settings: AppSettings
    @StateObject private var previewer = VoicePreviewer()

    private var chineseVoices: [FHVoice] { VoiceCatalog.voices(isChinese: true) }
    private var englishVoices: [FHVoice] { VoiceCatalog.voices(isChinese: false) }

    private var previewText: String {
        LanguageManager.shared.isChinese
            ? L("voice.preview.zh")
            : L("voice.preview.en")
    }

    var body: some View {
        List {
            Section {
                voiceRow(
                    title: L("voice.automatic"),
                    subtitle: L("voice.automatic.detail"),
                    selected: settings.voiceIdentifier == nil,
                    previewIdentifier: nil
                ) {
                    settings.voiceIdentifier = nil
                }
            }

            if !chineseVoices.isEmpty {
                Section(L("voice.section.chinese")) {
                    ForEach(chineseVoices) { voice in
                        voiceRow(
                            title: voice.name,
                            subtitle: subtitle(for: voice),
                            selected: settings.voiceIdentifier == voice.id,
                            previewIdentifier: voice.id
                        ) {
                            settings.voiceIdentifier = voice.id
                        }
                    }
                }
            }

            if !englishVoices.isEmpty {
                Section(L("voice.section.english")) {
                    ForEach(englishVoices) { voice in
                        voiceRow(
                            title: voice.name,
                            subtitle: subtitle(for: voice),
                            selected: settings.voiceIdentifier == voice.id,
                            previewIdentifier: voice.id
                        ) {
                            settings.voiceIdentifier = voice.id
                        }
                    }
                }
            }

            Section {
                Text(L("voice.footer"))
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle(L("player.voice"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func subtitle(for voice: FHVoice) -> String {
        if let quality = voice.qualityLabel {
            return "\(voice.languageLabel) · \(quality)"
        }
        return voice.languageLabel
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
        if let identifier = voiceIdentifier {
            utterance.voice = AVSpeechSynthesisVoice(identifier: identifier)
        }
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
    }
}