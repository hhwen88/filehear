import Foundation
import SwiftUI

// MARK: - 提示消息

struct BannerMessage: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var isError: Bool

    static func success(_ text: String) -> BannerMessage {
        BannerMessage(text: text, isError: false)
    }

    static func failure(_ text: String) -> BannerMessage {
        BannerMessage(text: text, isError: true)
    }
}

// MARK: - 索引文件

private struct LibraryIndex: Codable {
    var documents: [FHDocumentSummary] = []
    var progress: [String: FHProgress] = [:]
    /// 可选：旧版本 index 里没有这个键，缺省即「还没有分类」。
    var collections: [FHCollection]?
}

// MARK: - 书库

/// 书库存储层。
///
/// 目录结构（全部在 App 沙盒 Application Support 内，不上传、不同步）：
/// ```
/// FileHear/
///   library.json          # 摘要 + 阅读进度（体积很小，启动时同步加载）
///   docs/<id>.json        # 单文档正文（章节 + 句级分段），按需懒加载
///   files/<id>.<ext>      # 用户导入的原始文件副本
/// ```
/// 之所以不把正文塞进 library.json：一本 200 页 PDF 的正文有几百 KB，
/// 十本书一起加载会让冷启动明显变慢。
@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var documents: [FHDocumentSummary] = []
    @Published private(set) var collections: [FHCollection] = []
    @Published private(set) var progress: [String: FHProgress] = [:]
    @Published private(set) var isImporting = false
    @Published private(set) var importStatus: String = ""
    @Published private(set) var importFraction: Double = 0
    @Published private(set) var storageBytes: Int64 = 0
    @Published var banner: BannerMessage?

    private var cache: [String: FHDocument] = [:]
    private var cacheOrder: [String] = []
    private let cacheLimit = 3

    private let indexEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private let indexDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private init() {
        Self.ensureDirectories()
        loadIndex()
        refreshStorage()
    }

    // MARK: 路径

    static var rootURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("FileHear", isDirectory: true)
    }

    static var docsURL: URL {
        rootURL.appendingPathComponent("docs", isDirectory: true)
    }

    static var filesURL: URL {
        rootURL.appendingPathComponent("files", isDirectory: true)
    }

    static var indexURL: URL {
        rootURL.appendingPathComponent("library.json")
    }

    private static func ensureDirectories() {
        let manager = FileManager.default
        for url in [rootURL, docsURL, filesURL] {
            if !manager.fileExists(atPath: url.path) {
                try? manager.createDirectory(at: url, withIntermediateDirectories: true)
            }
        }
    }

    private func documentFileURL(_ id: String) -> URL {
        Self.docsURL.appendingPathComponent("\(id).json")
    }

    // MARK: 索引读写

    private func loadIndex() {
        guard let data = try? Data(contentsOf: Self.indexURL) else { return }
        guard let index = try? indexDecoder.decode(LibraryIndex.self, from: data) else { return }
        documents = index.documents.sorted { $0.createdAt > $1.createdAt }
        progress = index.progress
        collections = (index.collections ?? []).sorted { $0.createdAt < $1.createdAt }
    }

    private func saveIndex() {
        let index = LibraryIndex(documents: documents, progress: progress, collections: collections)
        guard let data = try? indexEncoder.encode(index) else { return }
        try? data.write(to: Self.indexURL, options: .atomic)
    }

    func saveNow() {
        saveIndex()
    }

    // MARK: 查询

    func document(id: String) -> FHDocument? {
        if let cached = cache[id] { return cached }
        guard let data = try? Data(contentsOf: documentFileURL(id)) else { return nil }
        guard let document = try? indexDecoder.decode(FHDocument.self, from: data) else { return nil }
        cache[id] = document
        cacheOrder.append(id)
        trimCache()
        return document
    }

    private func trimCache() {
        while cacheOrder.count > cacheLimit {
            let oldest = cacheOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    func progress(for id: String) -> FHProgress? {
        progress[id]
    }

    func lastOpened() -> FHDocumentSummary? {
        documents
            .compactMap { summary -> (FHDocumentSummary, Date)? in
                guard let item = progress[summary.id] else { return nil }
                return (summary, item.updatedAt)
            }
            .max { $0.1 < $1.1 }?
            .0
    }

    func search(_ keyword: String) -> [FHDocumentSummary] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return documents }
        let lowered = trimmed.lowercased()
        return documents.filter {
            $0.title.lowercased().contains(lowered)
                || ($0.author?.lowercased().contains(lowered) ?? false)
        }
    }

    // MARK: 导入

    struct ImportPayload: Sendable {
        var title: String
        var author: String?
        var chapters: [FHChapter]
        var warnings: [String]
    }

    /// 导入一个文件。调用方负责提示错误（返回值 nil 表示失败，原因已写进 banner）。
    @discardableResult
    func importFile(at url: URL, displayName: String? = nil) async -> FHDocumentSummary? {
        guard !isImporting else { return nil }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let ext = url.pathExtension.lowercased()
        guard let format = FHDocumentFormat.from(fileExtension: ext) else {
            banner = .failure(L("error.unsupportedFormat", ext.isEmpty ? url.lastPathComponent : ext))
            return nil
        }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if fileSize > ImportLimits.maxBytes {
            banner = .failure(L("error.fileTooLarge", ImportLimits.maxBytes / (1024 * 1024)))
            return nil
        }

        isImporting = true
        importFraction = 0.1
        importStatus = L("import.status.copying")
        defer {
            isImporting = false
            importStatus = ""
            importFraction = 0
        }

        let id = UUID().uuidString
        let storedName = "\(id).\(ext)"
        let destination = Self.filesURL.appendingPathComponent(storedName)

        do {
            try FileManager.default.copyItem(at: url, to: destination)
        } catch {
            banner = .failure(L("error.unreadableFile", url.lastPathComponent))
            return nil
        }

        importFraction = 0.35
        importStatus = L("import.status.parsing")

        let suggestedTitle = displayName ?? url.deletingPathExtension().lastPathComponent
        let fileName = displayName ?? url.lastPathComponent

        do {
            let payload = try await Task.detached(priority: .userInitiated) { () throws -> ImportPayload in
                let parsed = try DocumentParser.parse(url: destination, suggestedTitle: suggestedTitle)
                let built = try TextPipeline.build(parsed: parsed, format: format)
                return ImportPayload(
                    title: parsed.title.isEmpty ? suggestedTitle : parsed.title,
                    author: parsed.author,
                    chapters: built.chapters,
                    warnings: built.warnings
                )
            }.value

            importFraction = 0.9
            importStatus = L("import.status.saving")

            let characterCount = payload.chapters.reduce(0) { $0 + $1.characterCount }
            let document = FHDocument(
                id: id,
                title: payload.title.isEmpty ? suggestedTitle : payload.title,
                author: payload.author,
                format: format,
                fileName: fileName,
                storedFileName: storedName,
                byteSize: max(fileSize, 0),
                characterCount: characterCount,
                createdAt: Date(),
                chapters: payload.chapters,
                warnings: payload.warnings
            )

            let data = try indexEncoder.encode(document)
            try data.write(to: documentFileURL(id), options: .atomic)

            cache[id] = document
            cacheOrder.append(id)
            trimCache()

            let summary = document.summary()
            documents.insert(summary, at: 0)
            progress[id] = FHProgress(chapterIndex: 0, segmentIndex: 0, charOffsetInChapter: 0, updatedAt: Date())
            saveIndex()
            refreshStorage()

            importFraction = 1.0
            banner = .success(L("import.success", summary.title, summary.chapterCount))
            return summary
        } catch {
            try? FileManager.default.removeItem(at: destination)
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            banner = .failure(message)
            return nil
        }
    }

    /// 从其它 App / 「文件」App 分享进来（onOpenURL）。
    ///
    /// 微信、QQ 这类 App 往往在 App 冷启动的同一瞬间把文件抛过来，
    /// 而此时可能还有另一份正在解析。直接 return 会让用户的这一份无声消失，
    /// 所以这里等当前导入结束后再补一次（最多 30 秒）。
    func handleIncomingURL(_ url: URL) {
        Task { @MainActor in
            var waited = 0
            while isImporting && waited < 60 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                waited += 1
            }
            await importFile(at: url)
        }
    }

    /// 把一段纯文本（剪贴板、分享进来的文字）直接变成一篇可朗读的文档。
    ///
    /// 微信里「复制」一段文章、或者别的 App 只能分享文字时走这里：
    /// 先在本机落成 .txt，再复用同一条解析 / 分段链路，不额外维护一套逻辑。
    @discardableResult
    func importPlainText(_ text: String, title: String? = nil) async -> FHDocumentSummary? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            banner = .failure(L("import.paste.empty"))
            return nil
        }
        // 单篇上限与文件导入保持一致，避免一屏几万字的粘贴把分段卡死。
        guard trimmed.utf8.count <= ImportLimits.maxBytes else {
            banner = .failure(L("error.fileTooLarge", ImportLimits.maxBytes / (1024 * 1024)))
            return nil
        }

        let id = UUID().uuidString
        let destination = Self.filesURL.appendingPathComponent("\(id).txt")
        do {
            try trimmed.write(to: destination, atomically: true, encoding: .utf8)
        } catch {
            banner = .failure(L("error.unreadableFile", title ?? L("import.paste.title")))
            return nil
        }
        let summary = await importFile(at: destination, displayName: title ?? L("import.paste.title"))
        // importFile 已经把内容复制成自己的一份，这里的中间文件可以删掉。
        try? FileManager.default.removeItem(at: destination)
        if summary != nil {
            banner = .success(L("import.paste.success"))
        }
        return summary
    }

    /// 导入内置示例文档，用于首次体验与「离线自检」。
    @discardableResult
    func importSampleIfNeeded() async -> FHDocumentSummary? {
        if let existing = documents.first(where: { $0.title == L("sample.title") }) {
            return existing
        }
        // 示例正文必须跟随界面语言（见 LanguageManager.sampleResourceName），
        // 否则日文界面里点开示例听到的是英文。
        let resource = LanguageManager.shared.sampleResourceName
        guard let url = Bundle.main.url(forResource: resource, withExtension: "txt") else {
            banner = .failure(L("error.sampleMissing"))
            return nil
        }
        return await importFile(at: url, displayName: L("sample.title"))
    }

    // MARK: 修改

    func rename(id: String, to newTitle: String) {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        if let index = documents.firstIndex(where: { $0.id == id }) {
            documents[index].title = title
        }
        if var updated = document(id: id) {
            updated.title = title
            cache[id] = updated
            if let data = try? indexEncoder.encode(updated) {
                try? data.write(to: documentFileURL(id), options: .atomic)
            }
        }
        saveIndex()
    }

    func delete(id: String) {
        if let summary = documents.first(where: { $0.id == id }) {
            try? FileManager.default.removeItem(at: Self.filesURL.appendingPathComponent(summary.storedFileName))
        }
        try? FileManager.default.removeItem(at: documentFileURL(id))
        documents.removeAll { $0.id == id }
        progress.removeValue(forKey: id)
        cache.removeValue(forKey: id)
        cacheOrder.removeAll { $0 == id }
        ListeningStats.shared.forgetDocument(id)
        saveIndex()
        refreshStorage()
    }

    func deleteAll() {
        for summary in documents {
            try? FileManager.default.removeItem(at: Self.filesURL.appendingPathComponent(summary.storedFileName))
            try? FileManager.default.removeItem(at: documentFileURL(summary.id))
            ListeningStats.shared.forgetDocument(summary.id)
        }
        documents.removeAll()
        progress.removeAll()
        cache.removeAll()
        cacheOrder.removeAll()
        saveIndex()
        refreshStorage()
    }

    func saveProgress(_ value: FHProgress, for id: String) {
        guard progress[id] != value else { return }
        progress[id] = value
        saveIndex()
    }

    // MARK: 分类

    func documents(in collectionID: String) -> [FHDocumentSummary] {
        documents.filter { $0.collectionID == collectionID }
    }

    var uncategorizedDocuments: [FHDocumentSummary] {
        documents.filter { $0.collectionID == nil }
    }

    func collectionCount(_ collectionID: String) -> Int {
        documents.reduce(0) { $0 + ($1.collectionID == collectionID ? 1 : 0) }
    }

    @discardableResult
    func addCollection(name rawName: String, symbol: String = "folder") -> FHCollection? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        guard !collections.contains(where: { $0.name == name }) else {
            banner = .failure(L("collection.error.duplicate", name))
            return nil
        }
        let collection = FHCollection(name: name, symbol: symbol)
        collections.append(collection)
        saveIndex()
        return collection
    }

    func renameCollection(id: String, to newName: String) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard let index = collections.firstIndex(where: { $0.id == id }) else { return }
        collections[index].name = name
        saveIndex()
    }

    /// 删除分类只删分类本身，文档回到「未分类」，绝不连删文档。
    func deleteCollection(id: String) {
        collections.removeAll { $0.id == id }
        for index in documents.indices where documents[index].collectionID == id {
            documents[index].collectionID = nil
            if var detail = cache[documents[index].id] {
                detail.collectionID = nil
                cache[detail.id] = detail
                if let data = try? indexEncoder.encode(detail) {
                    try? data.write(to: documentFileURL(detail.id), options: .atomic)
                }
            } else if var detail = document(id: documents[index].id) {
                detail.collectionID = nil
                cache[detail.id] = detail
                if let data = try? indexEncoder.encode(detail) {
                    try? data.write(to: documentFileURL(detail.id), options: .atomic)
                }
            }
        }
        saveIndex()
    }

    /// 把文档放进分类（collectionID 传 nil 等于移出分类）。
    func assign(documentIDs: [String], to collectionID: String?) {
        for id in documentIDs {
            if let index = documents.firstIndex(where: { $0.id == id }) {
                documents[index].collectionID = collectionID
            }
            if var detail = document(id: id) {
                detail.collectionID = collectionID
                cache[id] = detail
                if let data = try? indexEncoder.encode(detail) {
                    try? data.write(to: documentFileURL(id), options: .atomic)
                }
            }
        }
        saveIndex()
    }

    /// 书库排序里的下一篇（按 created_at 倒序，即界面自上而下）。
    func nextDocument(after id: String) -> FHDocumentSummary? {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return nil }
        let next = index + 1
        return next < documents.count ? documents[next] : nil
    }

    // MARK: 纯文本导入（拍照识别 / 粘贴文本 / 其它 App 分享的字符串）

    /// 把一段纯文本写成临时 .txt 再走统一导入管线，格式、编码、分段逻辑与文件导入完全一致。
    @discardableResult
    func importText(_ text: String, title suggestedTitle: String) async -> FHDocumentSummary? {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.count >= 20 else {
            banner = .failure(L("error.textTooShort"))
            return nil
        }
        let safeTitle = suggestedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = (safeTitle.isEmpty ? L("scan.defaultTitle") : safeTitle) + ".txt"
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("fh-\(UUID().uuidString).txt")
        do {
            try body.write(to: tempURL, atomically: true, encoding: .utf8)
        } catch {
            banner = .failure(error.localizedDescription)
            return nil
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }
        return await importFile(at: tempURL, displayName: fileName)
    }

    // MARK: 存储

    func refreshStorage() {
        storageBytes = Self.directorySize(Self.rootURL)
    }

    private static func directorySize(_ url: URL) -> Int64 {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(at: url,
                                                includingPropertiesForKeys: [.fileSizeKey],
                                                options: [.skipsHiddenFiles]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }

    var storageDescription: String {
        ByteCountFormatter.string(fromByteCount: storageBytes, countStyle: .file)
    }
}