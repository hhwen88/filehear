import SwiftUI

// MARK: - 阅读页

struct ReaderView: View {
    let summary: FHDocumentSummary

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var player: PlaybackController

    @State private var document: FHDocument?
    @State private var chapterIndex: Int = 0
    @State private var showChapterList = false
    @State private var showDisplayOptions = false
    @State private var loadFailed = false
    @State private var didLoad = false

    private var palette: ReaderPalette {
        ReaderPalette.make(highContrast: settings.highContrast)
    }

    private var chapter: FHChapter? {
        document?.chapter(at: chapterIndex)
    }

    /// 当前显示的章节是否就是播放器正在读的章节。
    private var isActiveChapter: Bool {
        guard let document = document else { return false }
        return player.isLoaded(document: document.id) && player.chapterIndex == chapterIndex
    }

    var body: some View {
        ZStack {
            palette.background.ignoresSafeArea()

            VStack(spacing: 0) {
                if document != nil { chapterHeader }
                content
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            PlayerBar(document: document, chapterIndex: chapterIndex) {
                startPlayback()
            }
        }
        .navigationTitle(summary.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .sheet(isPresented: $showChapterList) {
            NavigationStack {
                if let document = document {
                    ChapterListView(document: document, currentChapter: chapterIndex) { index in
                        goToChapter(index)
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showDisplayOptions) {
            DisplayOptionsView()
                .environmentObject(settings)
                .presentationDetents([.medium])
        }
        .task { loadDocumentIfNeeded() }
        .onChange(of: player.chapterIndex) { _, newValue in
            guard let document = document,
                  player.isLoaded(document: document.id),
                  newValue != chapterIndex,
                  newValue >= 0,
                  newValue < document.chapters.count else { return }
            chapterIndex = newValue
        }
    }

    // MARK: 子视图

    @ViewBuilder
    private var chapterHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(chapter?.title ?? "")
                    .font(.headline)
                    .foregroundColor(palette.text)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let document = document {
                    Text(L("reader.chapterIndex", chapterIndex + 1, document.chapters.count))
                        .font(.caption)
                        .foregroundColor(palette.secondaryText)
                }
            }
            if let warning = document?.warnings.first {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption2)
                    .foregroundColor(.orange)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private var content: some View {
        if loadFailed {
            EmptyStateView(
                systemImage: "exclamationmark.triangle",
                title: L("reader.loadFailed.title"),
                message: L("reader.loadFailed.message")
            )
        } else if let chapter = chapter {
            if chapter.segments.isEmpty {
                EmptyStateView(
                    systemImage: "text.badge.xmark",
                    title: L("reader.emptyChapter.title"),
                    message: L("reader.emptyChapter.message")
                )
            } else {
                ChapterTextView(
                    text: chapter.text,
                    fontSize: settings.textSize.bodySize,
                    highContrast: settings.highContrast,
                    segmentRange: isActiveChapter ? player.currentSegmentRange : nil,
                    wordRange: isActiveChapter ? player.highlightRange : nil,
                    autoFollow: isActiveChapter && player.isPlaying,
                    onTapCharacter: { characterIndex in
                        handleTap(at: characterIndex)
                    }
                )
                // 明确把正文框限定在剩余空间里：正文内部自己滚动，
                // 而不是把整页撑高（撑高就没有可滚动余量，手指怎么滑都不动）。
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if document == nil {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showChapterList = true
            } label: {
                Image(systemName: "list.bullet")
            }
            .accessibilityLabel(L("reader.chapters"))
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showDisplayOptions = true
            } label: {
                Image(systemName: "textformat.size")
            }
            .accessibilityLabel(L("reader.display"))
        }
    }

    // MARK: 逻辑

    private func loadDocumentIfNeeded() {
        guard !didLoad else { return }
        didLoad = true

        if player.isLoaded(document: summary.id) {
            chapterIndex = min(max(0, player.chapterIndex), max(0, summary.chapterCount - 1))
        } else if let progress = library.progress(for: summary.id) {
            chapterIndex = min(max(0, progress.chapterIndex), max(0, summary.chapterCount - 1))
        }

        guard let loaded = library.document(id: summary.id) else {
            loadFailed = true
            return
        }
        document = loaded
        chapterIndex = min(chapterIndex, max(0, loaded.chapters.count - 1))
    }

    private func goToChapter(_ index: Int) {
        guard let document = document,
              index >= 0, index < document.chapters.count else { return }
        chapterIndex = index
        if player.isLoaded(document: document.id) {
            player.goToChapter(index, autoplay: player.isPlaying)
        }
    }

    private func startPlayback() {
        guard let document = document else { return }
        if player.isLoaded(document: document.id) && player.chapterIndex == chapterIndex {
            player.play()
        } else {
            player.play(
                document: document,
                chapterIndex: chapterIndex,
                segmentIndex: resumeSegment(in: document)
            )
        }
    }

    private func handleTap(at characterIndex: Int) {
        guard let document = document, let chapter = chapter else { return }
        guard let segment = chapter.segment(containingCharacter: characterIndex) else { return }
        settings.haptic()
        player.play(document: document, chapterIndex: chapterIndex, segmentIndex: segment.index)
    }

    private func resumeSegment(in document: FHDocument) -> Int {
        guard chapterIndex >= 0, chapterIndex < document.chapters.count else { return 0 }
        guard let progress = library.progress(for: document.id),
              progress.chapterIndex == chapterIndex else { return 0 }
        let count = document.chapters[chapterIndex].segments.count
        guard count > 0 else { return 0 }
        return min(max(0, progress.segmentIndex), count - 1)
    }
}

// MARK: - 章节列表

struct ChapterListView: View {
    let document: FHDocument
    let currentChapter: Int
    let onSelect: (Int) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(document.chapters) { chapter in
                Button {
                    onSelect(chapter.index)
                    dismiss()
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(chapter.title)
                                .font(.subheadline)
                                .foregroundColor(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(L("chapter.meta",
                                   chapter.segments.count,
                                   SpeechEstimator.humanDuration(chapter.estimatedSeconds)))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer(minLength: 4)
                        if chapter.index == currentChapter {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.caption)
                                .foregroundColor(AppTheme.accent)
                        }
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .navigationTitle(L("reader.chapters"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(L("common.done")) { dismiss() }
            }
        }
    }
}

// MARK: - 阅读设置

struct DisplayOptionsView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section(L("settings.textsize")) {
                    Picker(L("settings.textsize"), selection: $settings.textSize) {
                        ForEach(TextSizeLevel.allCases) { level in
                            Text(level.title).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    Toggle(L("settings.contrast"), isOn: $settings.highContrast)
                    Toggle(L("settings.keepAwake"), isOn: $settings.keepScreenAwake)
                    Toggle(L("settings.autoAdvance"), isOn: $settings.autoAdvanceChapter)
                } footer: {
                    Text(L("settings.contrast.footer"))
                }
            }
            .navigationTitle(L("reader.display"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("common.done")) { dismiss() }
                }
            }
        }
    }
}