import SwiftUI

// MARK: - 设置

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var language: LanguageManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlaybackController

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                languageSection
                readingSection
                displaySection
                offlineSection
                storageSection
                aboutSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle(L("settings.title"))
        }
    }

    // MARK: 语言

    private var languageSection: some View {
        Section {
            Picker(L("settings.language"), selection: $language.language) {
                ForEach(AppLanguage.allCases) { item in
                    Text(item.displayName).tag(item)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text(L("settings.language"))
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
                HStack {
                    Label(L("player.voice"), systemImage: "speaker.wave.2")
                    Spacer()
                    Text(currentVoiceName)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }

            Toggle(L("player.autoAdvance"), isOn: $settings.autoAdvanceChapter)
            Toggle(L("player.loop"), isOn: $settings.loopCurrentSegment)
        } header: {
            Text(L("settings.reading"))
        } footer: {
            Text(L("settings.reading.footer"))
        }
    }

    private var currentVoiceName: String {
        guard let identifier = settings.voiceIdentifier else { return L("voice.automatic") }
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
            Link(destination: URL(string: "mailto:support@filehear.com")!) {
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