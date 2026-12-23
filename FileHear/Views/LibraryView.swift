import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 书库

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var player: PlaybackController

    @State private var showImporter = false
    @State private var searchText = ""
    @State private var renaming: FHDocumentSummary?
    @State private var renameText = ""
    @State private var pendingDelete: FHDocumentSummary?
    @State private var showDeleteAllConfirm = false
    @State private var isDropTargeted = false
    @State private var path: [FHDocumentSummary] = []

    /// 当前正在朗读的文档（返回书库后仍需给出播放控制）
    private var activeSummary: FHDocumentSummary? {
        guard let id = player.documentID else { return nil }
        return library.documents.first { $0.id == id }
    }

    private var filtered: [FHDocumentSummary] {
        library.search(searchText)
    }

    private var allowedTypes: [UTType] {
        var types: [UTType] = [.pdf, .plainText, .html]
        for ext in ["epub", "docx", "md"] {
            if let type = UTType(filenameExtension: ext) {
                types.append(type)
            }
        }
        return types
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                listContent
                if library.isImporting {
                    importingOverlay
                }
            }
            .navigationTitle(L("library.title"))
            .searchable(text: $searchText, prompt: L("library.search"))
            .toolbar { toolbarContent }
            .safeAreaInset(edge: .top) { bannerArea }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let summary = activeSummary {
                    NowPlayingMiniBar(summary: summary) { path = [summary] }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: allowedTypes,
                allowsMultipleSelection: true
            ) { result in
                handleImport(result)
            }
            .dropDestination(for: URL.self) { urls, _ in
                handleDrop(urls)
            } isTargeted: { targeted in
                withAnimation { isDropTargeted = targeted }
            }
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(AppTheme.accent, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                        .padding(16)
                        .allowsHitTesting(false)
                }
            }
            .navigationDestination(for: FHDocumentSummary.self) { summary in
                ReaderView(summary: summary)
            }
            .alert(
                L("library.rename.title"),
                isPresented: Binding(
                    get: { renaming != nil },
                    set: { if !$0 { renaming = nil } }
                )
            ) {
                TextField(L("library.rename.placeholder"), text: $renameText)
                Button(L("common.cancel"), role: .cancel) { renaming = nil }
                Button(L("common.save")) {
                    if let target = renaming {
                        library.rename(id: target.id, to: renameText)
                    }
                    renaming = nil
                }
            }
            .confirmationDialog(
                L("library.delete.confirm.title"),
                isPresented: Binding(
                    get: { pendingDelete != nil },
                    set: { if !$0 { pendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button(L("common.delete"), role: .destructive) {
                    if let target = pendingDelete {
                        if player.documentID == target.id {
                            player.stop()
                        }
                        library.delete(id: target.id)
                    }
                    pendingDelete = nil
                }
                Button(L("common.cancel"), role: .cancel) { pendingDelete = nil }
            } message: {
                Text(pendingDelete?.title ?? "")
            }
            .confirmationDialog(
                L("library.deleteAll.confirm"),
                isPresented: $showDeleteAllConfirm,
                titleVisibility: .visible
            ) {
                Button(L("common.delete"), role: .destructive) {
                    player.stop()
                    library.deleteAll()
                }
                Button(L("common.cancel"), role: .cancel) {}
            }
            .onChange(of: library.banner) { _, newValue in
                guard let banner = newValue else { return }
                Task {
                    try? await Task.sleep(nanoseconds: 3_600_000_000)
                    if library.banner?.id == banner.id {
                        withAnimation { library.banner = nil }
                    }
                }
            }
        }
    }

    // MARK: 内容

    private var listContent: some View {
        Group {
            if filtered.isEmpty {
                emptyState
            } else {
                List {
                    if searchText.isEmpty, let recent = library.lastOpened() {
                        Section {
                            NavigationLink(value: recent) {
                                recentCard(recent)
                            }
                        } header: {
                            Text(L("library.continue"))
                        }
                    }
                    Section {
                        ForEach(filtered) { summary in
                            NavigationLink(value: summary) {
                                DocumentRowView(
                                    summary: summary,
                                    progress: library.progress(for: summary.id)
                                )
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    pendingDelete = summary
                                } label: {
                                    Label(L("common.delete"), systemImage: "trash")
                                }
                                Button {
                                    renameText = summary.title
                                    renaming = summary
                                } label: {
                                    Label(L("common.rename"), systemImage: "pencil")
                                }
                                .tint(.blue)
                            }
                            .contextMenu {
                                Button {
                                    renameText = summary.title
                                    renaming = summary
                                } label: {
                                    Label(L("common.rename"), systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    pendingDelete = summary
                                } label: {
                                    Label(L("common.delete"), systemImage: "trash")
                                }
                            }
                        }
                    } header: {
                        Text(L("library.section.all", library.documents.count))
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
    }

    private var emptyState: some View {
        Group {
            if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                VStack(spacing: 22) {
                    EmptyStateView(
                        systemImage: "waveform.and.doc",
                        title: L("library.empty.title"),
                        message: L("library.empty.message")
                    )
                    VStack(spacing: 12) {
                        BigActionButton(title: L("library.import"), systemImage: "doc.badge.plus") {
                            showImporter = true
                        }
                        BigActionButton(title: L("library.sample"), systemImage: "text.book.closed", filled: false) {
                            Task { await library.importSampleIfNeeded() }
                        }
                    }
                    .padding(.horizontal, 32)
                    .padding(.bottom, 40)
                }
            } else {
                EmptyStateView(
                    systemImage: "magnifyingglass",
                    title: L("library.search.empty.title"),
                    message: L("library.search.empty.message")
                )
            }
        }
    }

    private func recentCard(_ summary: FHDocumentSummary) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(AppTheme.accent.opacity(0.12))
                    .frame(width: 44, height: 44)
                Image(systemName: "play.fill")
                    .foregroundColor(AppTheme.accent)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(summary.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let progress = library.progress(for: summary.id) {
                    Text(L("library.continue.detail", progress.chapterIndex + 1, summary.chapterCount))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showImporter = true
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel(L("library.import"))
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    Task { await library.importSampleIfNeeded() }
                } label: {
                    Label(L("library.sample"), systemImage: "text.book.closed")
                }
                if !library.documents.isEmpty {
                    Divider()
                    Button(role: .destructive) {
                        showDeleteAllConfirm = true
                    } label: {
                        Label(L("library.deleteAll"), systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel(L("common.more"))
        }
    }

    @ViewBuilder
    private var bannerArea: some View {
        if let banner = library.banner {
            BannerView(message: banner)
                .padding(.top, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var importingOverlay: some View {
        ZStack {
            Color.black.opacity(0.22).ignoresSafeArea()
            VStack(spacing: 16) {
                ProgressView(value: max(0.02, library.importFraction))
                    .progressViewStyle(.linear)
                    .tint(AppTheme.accent)
                Text(library.importStatus.isEmpty ? L("import.status.parsing") : library.importStatus)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            .padding(24)
            .frame(maxWidth: 300)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemBackground))
                    .shadow(radius: 18, y: 6)
            )
        }
        .transition(.opacity)
    }

    // MARK: 动作

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            Task {
                for url in urls {
                    await library.importFile(at: url)
                }
            }
        case .failure(let error):
            library.banner = .failure(error.localizedDescription)
        }
    }

    private func handleDrop(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }
        Task {
            for url in urls {
                await library.importFile(at: url)
            }
        }
        return true
    }
}

// MARK: - 列表行

struct DocumentRowView: View {
    let summary: FHDocumentSummary
    let progress: FHProgress?

    private var fraction: Double {
        guard let progress = progress, summary.chapterCount > 0 else { return 0 }
        return min(1.0, Double(progress.chapterIndex) / Double(summary.chapterCount))
    }

    private var subtitle: String {
        let chapters = L("library.meta.chapters", summary.chapterCount)
        let characters = L("library.meta.characters", summary.characterCount)
        let duration = SpeechEstimator.humanDuration(summary.estimatedSeconds)
        return "\(chapters) · \(characters) · \(duration)"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            FormatBadge(format: summary.format)
            VStack(alignment: .leading, spacing: 5) {
                Text(summary.title)
                    .font(.headline)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                if fraction > 0.001 {
                    ProgressView(value: fraction)
                        .tint(AppTheme.accent)
                        .scaleEffect(x: 1, y: 0.7, anchor: .center)
                }
                if summary.warningsCount > 0 {
                    Label(L("library.meta.warning", summary.warningsCount), systemImage: "exclamationmark.triangle")
                        .font(.caption2)
                        .foregroundColor(.orange)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 迷你播放条（书库页）

/// 播放中返回书库时仍然可见的控制条：显示进度、章节位置，并可暂停 / 上一句 / 下一句。
/// 点标题区回到阅读页。
struct NowPlayingMiniBar: View {
    @EnvironmentObject private var player: PlaybackController

    let summary: FHDocumentSummary
    let onOpen: () -> Void

    private var positionText: String {
        L("player.status",
          player.chapterIndex + 1,
          max(1, player.chapterCount),
          player.segmentIndex + 1,
          max(1, player.segmentCount))
    }

    var body: some View {
        VStack(spacing: 6) {
            ProgressView(value: min(max(player.chapterProgress, 0), 1))
                .progressViewStyle(.linear)
                .tint(AppTheme.accent)

            HStack(spacing: 10) {
                Button(action: onOpen) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(player.documentTitle.isEmpty ? summary.title : player.documentTitle)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        Text(positionText)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    player.previousSegment()
                } label: {
                    Image(systemName: "backward.fill")
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .foregroundColor(AppTheme.accent)

                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(AppTheme.accent))
                }
                .buttonStyle(.plain)

                Button {
                    player.nextSegment()
                } label: {
                    Image(systemName: "forward.fill")
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .foregroundColor(AppTheme.accent)
            }
            .font(.system(size: 15, weight: .semibold))
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .background(.regularMaterial)
        .overlay(alignment: .top) {
            Divider()
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}