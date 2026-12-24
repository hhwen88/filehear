import SwiftUI

// MARK: - 播放面板

struct PlayerSheet: View {
    let document: FHDocument?
    let chapterIndex: Int
    let onStart: () -> Void

    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    @State private var showChapters = false

    private var loaded: Bool {
        guard let document = document else { return false }
        return player.isLoaded(document: document.id)
    }

    private var docTitle: String {
        document?.title ?? player.documentTitle
    }

    private var chapterTitle: String {
        if loaded, !player.chapterTitle.isEmpty { return player.chapterTitle }
        return document?.chapter(at: chapterIndex)?.title ?? ""
    }

    private var statusText: String {
        guard loaded else { return L("player.hint.tapPlay") }
        return L("player.status", player.chapterIndex + 1, max(1, player.chapterCount),
                 player.segmentIndex + 1, max(1, player.segmentCount))
    }

    private var voiceName: String {
        // 装载后显示的是「实际生效」的音色和语言——手选音色若不匹配文档语种会被自动让位，
        // 不显示真实值用户就会觉得「我明明选了这个，怎么念成这样」。
        if player.hasDocument { return player.voiceDescription }
        guard let identifier = settings.voiceIdentifier else { return L("voice.automatic") }
        return VoiceCatalog.allVoices().first(where: { $0.id == identifier })?.name
            ?? L("voice.automatic")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(docTitle)
                            .font(.headline)
                            .lineLimit(2)
                        Text(chapterTitle)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Text(statusText)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if loaded {
                            SeekBar(
                                progress: player.chapterProgress,
                                isEnabled: true,
                                showsTime: true,
                                elapsed: player.elapsedInChapter,
                                total: player.chapterDuration,
                                onSeek: { player.seek(toChapterFraction: $0) }
                            )
                            .padding(.top, 4)
                        }
                    }
                    .padding(.vertical, 4)

                    // 「正在朗读」原文片段：声音和正文对不上时，这一行能把问题摆在明面上，
                    // 不用再靠猜是音色错、语言错，还是读到了别的地方。
                    if loaded, !player.currentSpokenSnippet.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("player.nowReading"))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text(player.currentSpokenSnippet)
                                .font(.callout)
                                .foregroundColor(.primary)
                                .lineLimit(2)
                        }
                        .padding(.top, 2)
                    }

                    HStack(spacing: 24) {
                        transportButton(systemImage: "backward.end.fill", size: 22, label: L("player.previous")) {
                            if loaded { player.previousSegment() }
                        }
                        transportButton(
                            systemImage: (loaded && player.isPlaying) ? "pause.fill" : "play.fill",
                            size: 30,
                            label: (loaded && player.isPlaying) ? L("player.pause") : L("player.play")
                        ) {
                            settings.haptic(.medium)
                            if loaded {
                                player.togglePlayPause()
                            } else {
                                onStart()
                                dismiss()
                            }
                        }
                        transportButton(systemImage: "forward.end.fill", size: 22, label: L("player.next")) {
                            if loaded { player.nextSegment() }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }

                Section {
                    HStack(spacing: 10) {
                        Text("0.6×").font(.caption).foregroundColor(.secondary)
                        Slider(
                            value: $settings.speed,
                            in: 0.6...2.0,
                            step: 0.1,
                            onEditingChanged: { editing in
                                if !editing {
                                    player.applySettingsChange()
                                    settings.selectionHaptic()
                                }
                            }
                        )
                        .tint(AppTheme.accent)
                        Text("2.0×").font(.caption).foregroundColor(.secondary)
                    }
                    HStack {
                        Text(L("player.speed.current"))
                        Spacer()
                        Text(settings.speedLabel)
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                } header: {
                    Text(L("player.speed"))
                } footer: {
                    Text(L("player.speed.footer"))
                }

                Section(L("player.voice")) {
                    NavigationLink {
                        VoicePickerView()
                    } label: {
                        HStack(spacing: 10) {
                            Label(L("player.voice.current"), systemImage: "speaker.wave.2")
                            Spacer()
                            Text(voiceName)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }

                    // 中文听书最常切的两个口音，直接放在播放面板里，不用再翻进音色页。
                    ChineseDialectPicker()
                }

                Section {
                    HStack(spacing: 8) {
                        ForEach([15, 30, 45, 60], id: \.self) { minutes in
                            Button {
                                player.startSleepTimer(minutes: minutes)
                                settings.selectionHaptic()
                            } label: {
                                Text(L("player.sleep.minutes", minutes))
                                    .font(.footnote.weight(.medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(AppTheme.accent.opacity(0.12))
                                    )
                                    .foregroundColor(AppTheme.accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Button {
                        player.stopAfterCurrentChapter()
                    } label: {
                        Label(L("player.sleep.chapter"), systemImage: "text.append")
                    }

                    if let remaining = player.sleepRemainingSeconds {
                        HStack {
                            Label(L("player.sleep.active"), systemImage: "timer")
                            Spacer()
                            Text(timeText(remaining))
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                    } else if player.hasSleepTimer {
                        Label(L("player.sleep.chapter.active"), systemImage: "timer")
                            .foregroundColor(.secondary)
                    }

                    if player.hasSleepTimer {
                        Button(role: .destructive) {
                            player.cancelSleepTimer()
                        } label: {
                            Text(L("player.sleep.cancel"))
                        }
                    }
                } header: {
                    Text(L("player.sleep"))
                }

                Section(L("player.behaviour")) {
                    Toggle(L("player.loop"), isOn: $settings.loopCurrentSegment)
                    Toggle(L("player.autoAdvance"), isOn: $settings.autoAdvanceChapter)
                    Toggle(L("player.autoNextDocument"), isOn: $settings.autoPlayNextDocument)
                }

                if let document = document {
                    Section {
                        Button {
                            showChapters = true
                        } label: {
                            HStack {
                                Label(L("reader.chapters"), systemImage: "list.bullet")
                                Spacer()
                                Text("\(document.chapters.count)")
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(L("player.panel.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("common.done")) { dismiss() }
                }
            }
            .sheet(isPresented: $showChapters) {
                NavigationStack {
                    if let document = document {
                        ChapterListView(
                            document: document,
                            currentChapter: loaded ? player.chapterIndex : chapterIndex
                        ) { index in
                            player.goToChapter(index, autoplay: loaded ? player.isPlaying : false)
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            }
        }
    }

    private func transportButton(systemImage: String, size: CGFloat, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 56, height: 56)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func timeText(_ seconds: Int) -> String {
        let minutes = seconds / 60
        let rest = seconds % 60
        return String(format: "%02d:%02d", minutes, rest)
    }
}