import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 书库

/// 书库页刻意不显示「书库」二字：顶部是分类胶囊 + 搜索，下面是文档列表与「继续听」。
struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var player: PlaybackController

    @State private var showImporter = false
    @State private var showImportSheet = false
    @State private var searchText = ""
    @State private var renaming: FHDocumentSummary?
    @State private var renameText = ""
    @State private var pendingDelete: FHDocumentSummary?
    @State private var showDeleteAllConfirm = false
    @State private var isDropTargeted = false
    @State private var path: [FHDocumentSummary] = []

    @State private var filter: LibraryFilter = .all
    @State private var showCamera = false
    @State private var showScanReview = false
    @State private var scannedText = ""
    @State private var showNewCollection = false
    @State private var newCollectionName = ""

    enum LibraryFilter: Hashable {
        case all
        case uncategorized
        case collection(String)
    }

    /// 当前正在朗读的文档（返回书库后仍需给出播放控制）
    private var activeSummary: FHDocumentSummary? {
        guard let id = player.documentID else { return nil }
        return library.documents.first { $0.id == id }
    }

    private var filteredDocs: [FHDocumentSummary] {
        let base = library.search(searchText)
        switch filter {
        case .all:
            return base
        case .uncategorized:
            return base.filter { $0.collectionID == nil }
        case .collection(let id):
            return base.filter { $0.collectionID == id }
        }
    }

    private var showsFilterBar: Bool {
        !library.documents.isEmpty
    }

    /// 文件选择器里只出现真正支持的格式：列表来自 `FHDocumentFormat.supportedExtensions`，
/// 避免用户选中 .pages、.rtf、.zip 之后才在解析阶段失败。
    private var allowedTypes: [UTType] {
        var types: [UTType] = [.pdf, .plainText, .html, .jpeg, .png]
        if let heic = UTType(filenameExtension: "heic") { types.append(heic) }
        if let heif = UTType(filenameExtension: "heif") { types.append(heif) }
        for ext in FHDocumentFormat.supportedExtensions {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        // Word 97 的 UTI 在部分系统上不会由扩展名自动推断出来，这里显式补一条。
        if let legacyDoc = UTType("com.microsoft.word.doc") { types.append(legacyDoc) }

        var seen = Set<String>()
        return types.filter { seen.insert($0.identifier).inserted }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                VStack(spacing: 0) {
                    if showsFilterBar {
                        filterBar
                    }
                    listContent
                }
                if library.isImporting {
                    importingOverlay
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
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
            .sheet(isPresented: $showImportSheet) {
                ImportSheetView(
                    onPickFiles: { showImporter = true },
                    onScan: { showCamera = true }
                )
                .environmentObject(library)
                .environmentObject(settings)
            }
            .sheet(isPresented: $showCamera) {
                DocumentCameraView(
                    onRecognized: { text in
                        showCamera = false
                        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            library.banner = .failure(L("scan.error.noText"))
                            return
                        }
                        scannedText = text
                        showScanReview = true
                    },
                    onCancel: { showCamera = false }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showScanReview) {
                ScanReviewView(recognizedText: scannedText)
                    .environmentObject(library)
                    .environmentObject(settings)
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
            .alert(
                L("library.collection.new"),
                isPresented: $showNewCollection
            ) {
                TextField(L("library.collection.placeholder"), text: $newCollectionName)
                Button(L("common.cancel"), role: .cancel) { newCollectionName = "" }
                Button(L("common.save")) {
                    if let created = library.addCollection(name: newCollectionName) {
                        filter = .collection(created.id)
                    }
                    newCollectionName = ""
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

    // MARK: 分类栏

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: L("library.filter.all"),
                     count: library.documents.count,
                     icon: "square.grid.2x2",
                     selected: filter == .all) {
                    filter = .all
                }

                chip(title: L("library.filter.uncategorized"),
                     count: library.uncategorizedDocuments.count,
                     icon: "tray",
                     selected: filter == .uncategorized) {
                    filter = .uncategorized
                }

                ForEach(library.collections) { collection in
                    chip(title: collection.name,
                         count: library.collectionCount(collection.id),
                         icon: collection.symbol,
                         selected: filter == .collection(collection.id)) {
                        filter = .collection(collection.id)
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            if filter == .collection(collection.id) { filter = .all }
                            library.deleteCollection(id: collection.id)
                        } label: {
                            Label(L("library.collection.delete"), systemImage: "trash")
                        }
                    }
                }

                Button {
                    settings.selectionHaptic()
                    showNewCollection = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(AppTheme.accent)
                        .frame(width: 30, height: 30)
                        .background(
                            Circle().strokeBorder(AppTheme.accent.opacity(0.35), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("library.collection.new"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func chip(title: String,
                      count: Int,
                      icon: String,
                      selected: Bool,
                      action: @escaping () -> Void) -> some View {
        Button {
            settings.selectionHaptic()
            withAnimation(.easeOut(duration: 0.15)) { action() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption2)
                Text(title)
                    .font(.footnote.weight(.medium))
                Text("\(count)")
                    .font(.caption2)
                    .monospacedDigit()
                    .opacity(0.7)
            }
            .foregroundColor(selected ? .white : .primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                Capsule().fill(selected ? AppTheme.accent : Color.primary.opacity(0.06))
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: 内容

    private var listContent: some View {
        Group {
            if filteredDocs.isEmpty && searchText.trimmingCharacters(in: .whitespaces).isEmpty && filter == .all {
                emptyState
            } else if filteredDocs.isEmpty {
                EmptyStateView(
                    systemImage: "magnifyingglass",
                    title: L("library.search.empty.title"),
                    message: L("library.search.empty.message")
                )
            } else {
                List {
                    if searchText.isEmpty, filter == .all, let recent = library.lastOpened() {
                        Section {
                            NavigationLink(value: recent) {
                                recentCard(recent)
                            }
                        } header: {
                            Text(L("library.continue"))
                        }
                    }

                    if filter == .all, !library.collections.isEmpty {
                        groupedSections
                    } else {
                        Section {
                            ForEach(filteredDocs) { summary in
                                row(for: summary)
                            }
                        } header: {
                            Text(L("library.section.all", filteredDocs.count))
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
    }

    @ViewBuilder
    private var groupedSections: some View {
        let uncategorized = filteredDocs.filter { $0.collectionID == nil }
        if !uncategorized.isEmpty {
            Section {
                ForEach(uncategorized) { summary in
                    row(for: summary)
                }
            } header: {
                Text(L("library.filter.uncategorized"))
            }
        }

        ForEach(library.collections) { collection in
            let docs = filteredDocs.filter { $0.collectionID == collection.id }
            if !docs.isEmpty {
                Section {
                    ForEach(docs) { summary in
                        row(for: summary)
                    }
                } header: {
                    HStack(spacing: 6) {
                        Image(systemName: collection.symbol)
                        Text(collection.name)
                        Spacer()
                        Text("\(docs.count)")
                            .monospacedDigit()
                    }
                }
            }
        }
    }

    private func row(for summary: FHDocumentSummary) -> some View {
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
            assignMenu(for: summary)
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

    private func assignMenu(for summary: FHDocumentSummary) -> some View {
        Menu {
            if library.collections.isEmpty {
                Text(L("library.collection.empty"))
            } else {
                ForEach(library.collections) { collection in
                    Button {
                        library.assign(documentIDs: [summary.id], to: collection.id)
                    } label: {
                        Label(collection.name,
                              systemImage: summary.collectionID == collection.id ? "checkmark" : collection.symbol)
                    }
                }
                Divider()
            }
            Button {
                library.assign(documentIDs: [summary.id], to: nil)
            } label: {
                Label(L("library.collection.remove"), systemImage: "tray")
            }
            Button {
                showNewCollection = true
            } label: {
                Label(L("library.collection.new"), systemImage: "folder.badge.plus")
            }
        } label: {
            Label(L("library.collection.assign"), systemImage: "folder")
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
                            showImportSheet = true
                        }
                        BigActionButton(title: L("library.scan"), systemImage: "doc.viewfinder", filled: false) {
                            showCamera = true
                        }
                        BigActionButton(title: L("library.sample"), systemImage: "text.book.closed", filled: false) {
                            Task { await library.importSampleIfNeeded() }
                        }
                        Text(L("library.import.formats"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                        Text(L("library.import.external"))
                            .font(.caption2)
                            .foregroundColor(.secondary.opacity(0.85))
                            .multilineTextAlignment(.center)
                            .padding(.top, 2)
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
                settings.selectionHaptic()
                showCamera = true
            } label: {
                Image(systemName: "doc.viewfinder")
            }
            .accessibilityLabel(L("library.scan"))
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                settings.selectionHaptic()
                showImportSheet = true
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
                Button {
                    showNewCollection = true
                } label: {
                    Label(L("library.collection.new"), systemImage: "folder.badge.plus")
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
            SeekBar(
                progress: player.chapterProgress,
                isEnabled: true,
                onSeek: { player.seek(toChapterFraction: $0) }
            )
            .padding(.horizontal, 12)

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