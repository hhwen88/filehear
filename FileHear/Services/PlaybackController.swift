import AVFoundation
import Combine
import Foundation
import MediaPlayer
import UIKit

// MARK: - 播放控制器

/// 端侧朗读引擎。
///
/// 设计要点（对应 PRD 2.5 的「合成 / 播放解耦」）：
/// * 合成用 `AVSpeechSynthesizer`，它是**系统自带的端侧神经网络 TTS**，
///   不产生网络请求，也不需要下载模型；先把后续若干段 `speak()` 进队列，
///   锁屏后只要音频会话还在出声，回调就会持续补队，从而连续朗读。
/// * 队列里始终保留 `prefetch` 段待播，避免段间出现空档。
/// * 逐词高亮来自 `willSpeakRangeOfSpeechString`，是真实音素对齐，
///   不是按字数估算的假高亮。
/// * 任何跳转都重新从目标句开始，不需要「已就绪边界」这种妥协，
///   因此锁屏状态下也能自由拖动（比预合成方案对用户更友好）。
final class PlaybackController: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {

    static let shared = PlaybackController()

    // MARK: 对外状态

    @Published private(set) var documentID: String?
    @Published private(set) var documentTitle: String = ""
    @Published private(set) var chapterIndex: Int = 0
    @Published private(set) var chapterCount: Int = 0
    @Published private(set) var chapterTitle: String = ""
    @Published private(set) var chapterText: String = ""
    @Published private(set) var segmentIndex: Int = 0
    @Published private(set) var segmentCount: Int = 0
    @Published private(set) var isPlaying: Bool = false

    /// 当前朗读的词在**章节全文**中的 NSRange（UTF-16）。
    @Published private(set) var highlightRange: NSRange?
    /// 当前朗读句在章节全文中的 NSRange。
    @Published private(set) var currentSegmentRange: NSRange?

    @Published private(set) var chapterProgress: Double = 0
    @Published private(set) var elapsedInChapter: Double = 0
    @Published private(set) var chapterDuration: Double = 0
    @Published private(set) var sleepRemainingSeconds: Int?

    /// 进入下一段时回调，供书库持久化续播位置。
    var onProgressChanged: ((String, Int, Int) -> Void)?

    /// 定时停止：播完当前章就停（配合定时器里的「播完本章」选项）。
    var stopAtChapterEnd: Bool = false {
        didSet { if !stopAtChapterEnd { isSleepPendingAtChapterEnd = false } }
    }

    // MARK: 内部状态

    /// 合成器**不是常量**。`stopSpeaking(at: .immediate)` 只保证「正在念的这一句」停下，
    /// 对它内部已经排队、还没开口的 utterance 并不保证回收——只要队列里还有一条，
    /// 就会出现「已经按了暂停 / 已经切了文档，却还有内容接着念」。
    /// 因此暂停、跳句、换文档都直接换一个新实例，旧实例先停再交回系统，
    /// 这是唯一能确定「停就是静音」的写法。
    private var synthesizer = AVSpeechSynthesizer()
    /// 已经退役、等系统收尾的旧合成器（弱持有意义不大，这里只是防过早释放）。
    private var retiredSynthesizers: [AVSpeechSynthesizer] = []
    private var document: FHDocument?
    private var chapter: FHChapter?

    /// 一次送进合成器的「自然段落」：把同一段里的相邻句子拼成一句长长的 utterance。
    ///
    /// 逐句 speak 会把每句都当成独立语调重新起音，听感像机器在念清单；
    /// 按段落合成后语流连贯，停顿只出现在段尾。`starts` / `lengths` 记录每句在
    /// 这段文本里的 UTF-16 偏移，`willSpeakRange` 仍然能把高亮精确映射回原句。
    private struct SpeechBatch {
        var segmentIndices: [Int]
        var text: String
        var starts: [Int]
        var lengths: [Int]
    }

    /// 在途 utterance 的记录。这里**强持有 `utterance` 本体**，不只是为了取 Batch：
    /// `ObjectIdentifier` 只是对象地址，utterance 一旦被系统释放，下一次分配很可能
    /// 落在同一个地址上，旧会话迟到的回调就会认成新批次——表现出来就是高亮乱跳、
    /// 句子被跳过。持住对象可以保证在途期间地址绝不复用。
    private struct InFlightRecord {
        let utterance: AVSpeechUtterance
        let batch: SpeechBatch
        let generation: Int
    }

    private var inFlight: [ObjectIdentifier: InFlightRecord] = [:]
    /// 播放会话号。停止 / 跳转时 +1，旧 utterance 迟到的回调一律作废。
    private var generation = 0
    /// 权威游标：下一条要合成的句号。它只由批次回执推进（= 上一批最后一句 + 1），
    /// 全流程只有这一份「念到哪」的记录，不存在两份计数器互相竞争而错位漏读。
    private var queueCursor = 0
    private var activeSegmentIndex = 0
    /// 最近一次音频事件（开口 / 念完）的时间，用于看门狗判断队列是否卡死。
    private var lastAudioEvent = Date.distantPast
    /// 续播位置落盘节流：`onProgressChanged` 会走到 LibraryStore 的同步写盘，
    /// 不该在「刚要开口」的这一刻占主线程。
    private var lastPersistAt = Date.distantPast
    /// 高亮发布节流用的暂存：委托回调可能每个词都来，不必每个词都惊动 SwiftUI。
    private var pendingHighlight: NSRange?
    private var pendingSegmentRange: NSRange?
    private var lastHighlightPublish = Date.distantPast
    /// 「单句循环」时只合成当前这一句，不要把整段一起循环。
    private var loopSingleSegment = false
    private var segmentFraction: Double = 0

    /// 暂停后要回到的句号。暂停不是「挂着引擎」，而是直接停掉再从这句重新开口。
    /// 刻意只记「到句」，不记「到字」：句内续读要按字符裁文本，一旦偏移算错
    /// （改了语速、换了音色、文本被规范化过）就会从半个词开始念，听起来像乱码。
    /// 重念一句的代价远小于这种失准。
    private var pauseResumeSegment: Int?
    /// 进度发布节流：每念一个词就改一次 @Published 会让 SwiftUI / UIKit 反复重排正文。
    private var pendingElapsed: Double = 0
    private var pendingProgress: Double = 0
    private var lastProgressPublish: Date = .distantPast

    private var segmentDurations: [Double] = []
    private var prefixDurations: [Double] = []
    private var chapterUTF16Length: Int = 0
    private var cachedVoice: AVSpeechSynthesisVoice?
    /// 整篇文档的语种：装载时按全文判定一次，不按章判定。
    /// 按章判定会被「拉丁开头的页眉/书名」带偏，导致同一篇中文里某几章用英文音色朗读。
    private var documentLanguage: String = "en-US"

    private var ticker: Timer?
    private var sleepTimer: Timer?
    private var sleepDeadline: Date?
    private var isSleepPendingAtChapterEnd = false
    private var wasPlayingBeforeInterruption = false
    private var observerTokens: [NSObjectProtocol] = []

    private var settings: AppSettings { AppSettings.shared }
    /// 同时在合成器里的 utterance 条数。
    ///
    /// 取 3（一条在念 + 两条已排队）：只要主线程有几十毫秒的抖动、或者批次交界处
    /// 合成器要重新起音，后面永远还有一条已经就绪的 utterance 顶着，听不到空档。
    /// 队列深度不再影响「停得干不干脆」——暂停一律换新实例（见 `hardStopSynthesis`）。
    private let queueDepth = 3

    // MARK: 生命周期

    override init() {
        super.init()
        synthesizer.delegate = self
        // 走我们自己的 .playback / .spokenAudio 会话，而不是让合成器另开一路，
        // 这样锁屏控制、蓝牙耳机与音量归类都正确，也避免二次重采样。
        synthesizer.usesApplicationAudioSession = true
        AudioSessionManager.configure()
        setupRemoteCommands()
        observeAudioSession()
        updateNowPlaying()
    }

    deinit {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        ticker?.invalidate()
        sleepTimer?.invalidate()
    }

    // MARK: 装载

    var hasDocument: Bool { document != nil }

    func load(document: FHDocument, chapterIndex: Int = 0, segmentIndex: Int = 0) {
        hardStopSynthesis()
        pauseResumeSegment = nil
        queueCursor = 0
        loopSingleSegment = false
        isPlaying = false
        stopTicker()

        self.document = document
        documentID = document.id
        documentTitle = document.title
        chapterCount = document.chapters.count
        cachedVoice = nil
        documentLanguage = resolvedDocumentLanguage(for: document)
        setChapter(index: chapterIndex, segment: segmentIndex)
        updateNowPlaying()
    }

    func isLoaded(document id: String) -> Bool {
        documentID == id
    }

    private func setChapter(index: Int, segment: Int) {
        guard let document = document, let chapter = document.chapter(at: index) else { return }
        self.chapter = chapter
        chapterIndex = index
        chapterTitle = chapter.title
        chapterText = chapter.text
        segmentCount = chapter.segments.count
        chapterUTF16Length = chapter.text.utf16.count
        activeSegmentIndex = min(max(0, segment), max(0, chapter.segments.count - 1))
        segmentIndex = activeSegmentIndex
        segmentFraction = 0
        highlightRange = nil
        // 每章重新选一次音色：上一章的缓存如果沿用下来，跨语言文档会拿上一章的语音读这一章，
        // 听起来就是一串听不懂的音节，屏幕上却还是中文/英文原文。
        cachedVoice = nil

        segmentDurations = chapter.segments.map { $0.estimatedSeconds / max(0.6, settings.speed) }
        prefixDurations = []
        var running: Double = 0
        for duration in segmentDurations {
            prefixDurations.append(running)
            running += duration
        }
        chapterDuration = running
        elapsedInChapter = 0
        chapterProgress = 0

        if activeSegmentIndex < chapter.segments.count {
            currentSegmentRange = chapter.segments[activeSegmentIndex].range
        } else {
            currentSegmentRange = nil
        }
    }

    // MARK: 播放控制

    func play() {
        guard let chapter = chapter, !chapter.segments.isEmpty else { return }

        AudioSessionManager.activate()
        UIApplication.shared.beginReceivingRemoteControlEvents()

        if synthesizer.isSpeaking && isPlaying { return }

        isPlaying = true
        if inFlight.isEmpty {
            // 暂停恢复：回到暂停时的那一句（句首）重新开口，不依赖 pause/continue 状态机。
            let start = pauseResumeSegment ?? activeSegmentIndex
            pauseResumeSegment = nil
            restart(from: start)
        }
        startTicker()
        updateNowPlaying()
        fillQueue()
    }

    /// 暂停 = 立刻静音，并记住当前句；再按播放时从这一句重新开口。
    ///
    /// 不用 `pauseSpeaking` / `continueSpeaking`：在「长文本 + 应用音频会话」的组合下
    /// 这套状态机在真机上会出现按了暂停还有余音、恢复后少半句、乃至被后续 `speak`
    /// 顶回播放状态的问题。
    ///
    /// 也不只调 `stopSpeaking`：它只保证「正在念的这条」停下，对队列里已排队的下一条
    /// 不保证回收（现在队列深度是 3）。所以这里直接**换掉合成器实例**：旧实例连它排队的
    /// utterance 一起退役，按下暂停就是真的安静，没有「半句尾音」也没有「下一条接着念」。
    func pause() {
        pauseResumeSegment = activeSegmentIndex
        hardStopSynthesis()
        isPlaying = false
        stopTicker()
        updateNowPlaying()
        persistProgress()
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { play() }
    }

    func stop() {
        hardStopSynthesis()
        pauseResumeSegment = nil
        queueCursor = 0
        loopSingleSegment = false
        isPlaying = false
        stopTicker()
        cancelSleepTimer()
        AudioSessionManager.deactivate()
        updateNowPlaying()
    }

    /// 从某一段开始播放（阅读页点词 / 章节列表跳转都走这里）。
    func play(document: FHDocument, chapterIndex: Int, segmentIndex: Int) {
        let needsLoad = (documentID != document.id) || (self.chapterIndex != chapterIndex)
        if needsLoad {
            load(document: document, chapterIndex: chapterIndex, segmentIndex: segmentIndex)
        } else {
            // 同一章内点另一句：必须把正在播的队列清掉并从目标句重来，
            // 否则 synthesizer 队列里还有旧句子，会继续把上一句读完。
            let target = max(0, min(segmentIndex, max(0, segmentCount - 1)))
            restart(from: target)
            isPlaying = true
        }
        play()
    }

    func jump(toSegment index: Int, autoplay: Bool = true) {
        guard let chapter = chapter, !chapter.segments.isEmpty else { return }
        let target = max(0, min(index, chapter.segments.count - 1))
        let wasPlaying = isPlaying || autoplay
        if wasPlaying {
            restart(from: target)
            isPlaying = true
            startTicker()
        } else {
            activeSegmentIndex = target
            segmentIndex = target
            segmentFraction = 0
            highlightRange = nil
            currentSegmentRange = chapter.segments[target].range
            updateComputedProgress(force: true)
        }
        persistProgress()
    }

    func nextSegment() {
        guard let chapter = chapter else { return }
        if segmentIndex + 1 < chapter.segments.count {
            jump(toSegment: segmentIndex + 1)
        } else {
            goToChapter(chapterIndex + 1, autoplay: isPlaying)
        }
    }

    func previousSegment() {
        // 已经读了 15% 以上时，先回到本句开头，符合通用播放器手感。
        if segmentFraction > 0.15 {
            jump(toSegment: segmentIndex)
            return
        }
        if segmentIndex > 0 {
            jump(toSegment: segmentIndex - 1)
        } else {
            goToChapter(chapterIndex - 1, autoplay: isPlaying, startAtLastSegment: true)
        }
    }

    func goToChapter(_ index: Int, autoplay: Bool, startAtLastSegment: Bool = false) {
        guard let document = document, index >= 0, index < document.chapters.count else { return }
        let targetSegment = startAtLastSegment ? max(0, document.chapters[index].segments.count - 1) : 0
        hardStopSynthesis()
        queueCursor = 0
        loopSingleSegment = false
        setChapter(index: index, segment: targetSegment)
        persistProgress()
        if autoplay {
            play()
        } else {
            updateNowPlaying()
        }
    }

    /// 按字符偏移定位（阅读页点击正文时使用）。
    func segmentIndex(forCharacter characterIndex: Int) -> Int? {
        guard let chapter = chapter else { return nil }
        return chapter.segment(containingCharacter: characterIndex)?.index
    }

    /// 拖动 / 点按进度条定位：把章节内的比例折算成目标句，从该句开头继续。
    /// 暂停状态拖动只挪位置不自动出声，符合播放器直觉。
    func seek(toChapterFraction fraction: Double) {
        guard let chapter = chapter, !chapter.segments.isEmpty else { return }
        let clamped = max(0, min(1, fraction))
        let raw = Int((Double(chapter.segments.count) * clamped).rounded(.down))
        let target = max(0, min(chapter.segments.count - 1, raw))
        jump(toSegment: target, autoplay: isPlaying)
    }

    // MARK: 设置联动

    /// 语速 / 音色变化后，从当前句重新开始，保证听到的就是当前设置。
    func applySettingsChange(restartImmediately: Bool = true) {
        cachedVoice = nil
        guard restartImmediately, isPlaying else {
            refreshDurations()
            return
        }
        restart(from: activeSegmentIndex)
    }

    private func refreshDurations() {
        guard let chapter = chapter else { return }
        segmentDurations = chapter.segments.map { $0.estimatedSeconds / max(0.6, settings.speed) }
        prefixDurations = []
        var running: Double = 0
        for duration in segmentDurations {
            prefixDurations.append(running)
            running += duration
        }
        chapterDuration = running
        updateComputedProgress(force: true)
    }

    // MARK: 队列推进

    private func restart(from index: Int) {
        // 队列深度是 3：只调 `stopSpeaking` 的话，排队里的下一条还会接着念出来，
        // 变成「旧的内容还在响、新内容也开始响」。所以跳转也走换实例，
        // 旧实例连队列一起退役，重新排队的永远只有新位置的内容。
        hardStopSynthesis()
        pauseResumeSegment = nil
        queueCursor = max(0, index)
        loopSingleSegment = false
        activeSegmentIndex = index
        segmentIndex = index
        segmentFraction = 0
        highlightRange = nil
        if let chapter = chapter, index < chapter.segments.count {
            currentSegmentRange = chapter.segments[index].range
        }
        updateComputedProgress(force: true)
        // 补队列就放在这里：所有「从某句重开」的入口（播放、跳句、拖动、
        // 点正文、改语速）都拿到同一份行为，不再依赖调用方记得补一句 pump。
        fillQueue()
    }

    /// 立刻停下并作废所有在途 utterance。
    ///
    /// 代际 +1 之后，旧 utterance 的 didStart / didFinish / willSpeakRange 全部作废，
    /// 不会再把状态推进或把高亮挪回去。
    private func stopSpeakingNow() {
        generation &+= 1
        inFlight.removeAll()
        pendingHighlight = nil
        pendingSegmentRange = nil
        lastHighlightPublish = .distantPast
        synthesizer.stopSpeaking(at: .immediate)
    }

    /// 换文档时用：停掉之后再换一个全新的 `AVSpeechSynthesizer`。
    ///
    /// 已排队但还没开口的 utterance 不在 `stopSpeaking` 的保证范围内，只有让旧实例退役，
    /// 才能保证「切到另一篇，上一篇立刻不响」。
    private func hardStopSynthesis() {
        stopSpeakingNow()

        let old = synthesizer
        old.delegate = nil
        // 先暂停再停止：直接 stop 偶尔会在音频线程留下半句尾音。
        old.pauseSpeaking(at: .immediate)
        old.stopSpeaking(at: .immediate)
        retiredSynthesizers.append(old)

        let fresh = AVSpeechSynthesizer()
        fresh.delegate = self
        fresh.usesApplicationAudioSession = true
        synthesizer = fresh

        // 旧实例留 1 秒收尾，之后交回系统，避免反复切换时越积越多。
        let retired = old
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.retiredSynthesizers.removeAll { $0 === retired }
        }
    }

    /// 把合成队列补满。调用点只有三个：开口、每念完一条、看门狗发现队列空了。
    private func fillQueue() {
        guard isPlaying, let chapter = chapter, !chapter.segments.isEmpty else { return }

        let loop = settings.loopCurrentSegment
        let limit = loop ? 1 : queueDepth
        var guardCount = 0

        while inFlight.count < limit && queueCursor < chapter.segments.count && guardCount < queueDepth * 2 {
            let batch = makeBatch(
                startingAt: queueCursor,
                in: chapter,
                singleSegment: loopSingleSegment || loop
            )
            loopSingleSegment = false
            guard !batch.segmentIndices.isEmpty, !batch.text.isEmpty else {
                queueCursor += max(1, batch.segmentIndices.count)
                guardCount += 1
                continue
            }
            enqueue(batch)
            // 游标只按这一批**真正包含**的句号推进（最后一句 + 1），不按条数猜，
            // 因此不会出现某些句子被跳过的情况。
            queueCursor = (batch.segmentIndices.last ?? queueCursor) + 1
            guardCount += 1

            if loop { break }
        }
    }

    private func enqueue(_ batch: SpeechBatch) {
        let utterance = makeUtterance(for: batch)
        let key = ObjectIdentifier(utterance)
        inFlight[key] = InFlightRecord(utterance: utterance, batch: batch, generation: generation)
        lastAudioEvent = Date()
        synthesizer.speak(utterance)
    }

    // 合成粒度很关键：utterance 越短，句首语调重置越频繁，听感就越「一顿一顿」。
    // PDF / EPUB 抽出来的正文常常一行一句（一行就是一个段落），若只在同一段内合并，
    // 实际等于「逐句合成」——这是听起来不连贯的根因之一。所以允许跨段落合并，
    // 段落之间用一个换行（合成器的自然停顿）隔开，而不是另起一条 utterance。
    //
    // 上限给到 900 字 / 4 段：系统合成器在**两条 utterance 的交界处**必然要重新起音，
    // 那一下就是用户听到的「顿一下 / 卡一下」。批越大，交界越少（约 1.5～2 分钟才一次），
    // 语流越连贯；而暂停、跳句走的是「换新实例 + 立即 stop」，响应速度不受批大小影响，
    // 代价只是跳转后要多等约 0.2 秒才重新开口，完全可以接受。
    private static let maxSegmentsPerBatch = 40
    private static let maxCharactersPerBatch = 900
    private static let maxParagraphsPerBatch = 4

    /// 同一段里的相邻句子合并成一次合成；中文不加空格，西文补一个空格；
    /// 跨段落时用一个换行当自然停顿。每句仍单独记录偏移，高亮与「点哪读哪」不受影响。
    private func makeBatch(startingAt index: Int, in chapter: FHChapter, singleSegment: Bool) -> SpeechBatch {
        guard index < chapter.segments.count else {
            return SpeechBatch(segmentIndices: [], text: "", starts: [], lengths: [])
        }
        let first = chapter.segments[index]
        // 送进合成器的就是正文原文，不做任何「同音替换」。
        // 替换过的字不是文档里的字（应该→鹰该、还是→孩是），人耳立刻听得出「读的不是这篇」，
        // 而且替换必然改变分词，句内会出现细碎停顿。宁可接受系统引擎的个别读音，
        // 也不能让听到的内容和屏幕上的内容不是同一句话。
        var text = first.text
        var batch = SpeechBatch(
            segmentIndices: [index],
            text: text,
            starts: [0],
            lengths: [text.utf16.count]
        )
        guard !singleSegment else { return batch }

        var cursor = index + 1
        while cursor < chapter.segments.count,
              batch.segmentIndices.count < PlaybackController.maxSegmentsPerBatch,
              text.count < PlaybackController.maxCharactersPerBatch,
              chapter.segments[cursor].paragraphIndex - first.paragraphIndex
                < PlaybackController.maxParagraphsPerBatch {
            let piece = chapter.segments[cursor].text
            if piece.isEmpty {
                cursor += 1
                continue
            }
            let previous = chapter.segments[cursor - 1]
            let sameParagraph = chapter.segments[cursor].paragraphIndex == previous.paragraphIndex
            let separator = sameParagraph
                ? PlaybackController.separator(between: text, and: piece)
                : "\n"
            let start = text.utf16.count + separator.utf16.count
            text += separator + piece
            batch.segmentIndices.append(cursor)
            batch.starts.append(start)
            batch.lengths.append(piece.utf16.count)
            cursor += 1
        }
        batch.text = text
        return batch
    }

    private static func separator(between left: String, and right: String) -> String {
        guard let last = left.last, let first = right.first else { return "" }
        if last == " " || first == " " || last == "\n" { return "" }
        if Reflow.isCJK(last) || Reflow.isCJK(first) { return "" }
        return " "
    }

    private func makeUtterance(for batch: SpeechBatch) -> AVSpeechUtterance {
        // 送进合成器的就是正文原文本身，字符偏移与屏幕上的文本一一对应，
        // 逐词高亮不需要任何换算。
        let utterance = AVSpeechUtterance(string: batch.text)
        utterance.voice = resolvedVoice()
        utterance.rate = utteranceRate(for: settings.speed)
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        // 人为的首尾延迟只会把段间空档拉长：停顿交给文本里的标点与换行，
        // 让合成器自己处理最自然。
        utterance.preUtteranceDelay = 0
        utterance.postUtteranceDelay = 0
        return utterance
    }

    private func resolvedVoice() -> AVSpeechSynthesisVoice? {
        if let cached = cachedVoice { return cached }

        // ① 手选音色：语言必须和本文档语种同族。
        //    中文正文配英文音色，引擎会把汉字当无意义符号跳过——听感就是「跳跃、漏读、
        //    不知道在读什么」。用户以前在音色页随手选过英文音色，设置会一直留着，
        //    所以这里不能无条件相信手选值。
        if let manual = VoiceCatalog.voice(for: settings.voiceIdentifier),
           VoiceCatalog.sameLanguageFamily(manual.language, documentLanguage) {
            cachedVoice = manual
            return manual
        }

        // ② 手选「朗读语言」同样要过语种校验。
        if let preferred = settings.speechLanguage,
           VoiceCatalog.sameLanguageFamily(preferred, documentLanguage),
           let voice = VoiceCatalog.bestInstalledVoice(forLanguage: preferred) {
            cachedVoice = voice
            return voice
        }

        // ③ 回到「按文档语种自动挑设备上音质最好的音色」。
        let auto = VoiceCatalog.bestInstalledVoice(forLanguage: documentLanguage)
            ?? VoiceCatalog.automaticVoice(for: chapterText, preferredLanguage: nil)
        cachedVoice = auto
        return auto
    }

    /// 播放面板显示的「实际在用哪个音色、哪种语言」。音色选错是朗读听起来不像人话的头号原因，
    /// 让它对用户可见，出问题时一眼能看出来，不用再靠猜。
    var voiceDescription: String {
        guard hasDocument, let voice = resolvedVoice() else { return L("voice.automatic") }
        return "\(voice.name) · \(VoiceCatalog.localizedLanguageName(voice.language))"
    }

    /// 当前正在朗读的正文片段（取当前句前 40 字）。
    var currentSpokenSnippet: String {
        guard let chapter = chapter, chapter.segments.indices.contains(activeSegmentIndex) else { return "" }
        let text = chapter.segments[activeSegmentIndex].text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        if text.count <= 40 { return text }
        return String(text.prefix(40)) + "…"
    }

    private func resolvedDocumentLanguage(for document: FHDocument) -> String {
        var pooled = ""
        for chapter in document.chapters {
            pooled += chapter.text + "\n"
            if pooled.unicodeScalars.count >= 3600 { break }
        }
        return VoiceCatalog.detectedLanguage(for: pooled)
    }

    private func utteranceRate(for speed: Double) -> Float {
        let clamped = max(0.6, min(2.0, speed))
        // 系统语速的可用区间是 0…1，其中默认值 0.5 才是「正常人念文章」的速度。
        // 旧写法直接把 UI 倍率乘上去（2.0× → 1.0 = 引擎上限），引擎在上限附近会
        // 吞音、把词组糊在一起、跳字，听感正是用户说的「跳跃、有些字没读到」。
        // 这里改用「以 0.5 为基准的线性映射」：1.0× 落在最自然的 0.5，
        // 2.0× 只到 0.64（明显变快但仍清晰），0.6× 到 0.44（慢而不断）。
        let rate = 0.5 + (clamped - 1.0) * 0.14
        let lower = Double(AVSpeechUtteranceMinimumSpeechRate)
        let upper = Double(AVSpeechUtteranceMaximumSpeechRate)
        return Float(min(max(rate, lower), upper))
    }

    // MARK: 代理回调

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            // 只认「当前这一批」的回调：换文档 / 跳转 / 暂停之后，旧会话的 utterance
            // 还可能回调进来，全部按代际丢弃，否则高亮会被拽回旧位置。
            let key = ObjectIdentifier(utterance)
            guard let record = self.inFlight[key], record.generation == self.generation else { return }
            let index = record.batch.segmentIndices.first ?? self.activeSegmentIndex
            self.activeSegmentIndex = index
            self.segmentIndex = index
            self.segmentFraction = 0
            self.highlightRange = nil
            // 上一批攒下的待发布范围立刻作废，否则它会在下一批开口后被补发出去，
            // 把高亮钉回上一批的位置。
            self.pendingHighlight = nil
            self.pendingSegmentRange = nil
            if let chapter = self.chapter, index < chapter.segments.count {
                self.currentSegmentRange = chapter.segments[index].range
            }
            self.lastAudioEvent = Date()
            // 不在这里把 isPlaying 置回 true：暂停之后如果还有一条刚开口的 utterance
            // 回调进来，会把 UI 和状态一起顶回「正在播放」，用户看到的就是「暂停没生效」。
            guard self.isPlaying else { return }
            self.updateComputedProgress(force: true)
            self.updateNowPlaying()
            self.persistProgressThrottled()
            self.fillQueue()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let key = ObjectIdentifier(utterance)
            // 只处理「属于本次播放会话」的回调：旧会话被换掉的 utterance 迟到回来时，
            // 若还继续走下面的推进逻辑，会把新会话的队列和游标一起搅乱（跳句 / 停不下来）。
            guard let record = self.inFlight[key], record.generation == self.generation else { return }
            self.inFlight[key] = nil
            self.lastAudioEvent = Date()
            // 收尾时把最后攒下的那个词补发出去，避免高亮停在半句。
            self.flushHighlightIfNeeded(force: true)
            guard self.isPlaying else { return }

            // 单句循环：把游标按回这一句，重新排一批。
            if self.settings.loopCurrentSegment {
                self.queueCursor = self.activeSegmentIndex
                self.loopSingleSegment = true
                self.fillQueue()
                return
            }

            self.fillQueue()
            // 补完队列还是空 = 这一章的句子已经全部送出去并且念完了。
            if self.inFlight.isEmpty, self.queueCursor >= self.segmentCount {
                self.handleChapterEnd()
            }
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        // 主动停止时触发：只把这一条从在途表里摘掉，状态由 restart / stop 维护。
        DispatchQueue.main.async { [weak self] in
            self?.inFlight[ObjectIdentifier(utterance)] = nil
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                           willSpeakRangeOfSpeechString characterRange: NSRange,
                           utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            // 必须用「这条回调自己的 utterance」查到它属于哪个批次。
            // 不能查一个全局的「当前批次」：停止 / 跳转之后，被停掉的那条 utterance 还会
            // 迟到几个 willSpeakRange，把高亮和当前句号改回旧位置——声音在念新的地方，
            // 屏幕却跳回旧的地方，正是用户说的「声音和内容对不上」。
            let key = ObjectIdentifier(utterance)
            guard let record = self.inFlight[key], record.generation == self.generation else { return }
            guard self.isPlaying, let chapter = self.chapter else { return }
            // 一次 utterance 可能覆盖整段里的多句：先定位是第几句，再折算成章节偏移。
            guard let localIndex = PlaybackController.segmentIndex(in: record.batch, at: characterRange.location) else { return }
            let segmentIndex = record.batch.segmentIndices[localIndex]
            guard segmentIndex < chapter.segments.count else { return }
            let segment = chapter.segments[segmentIndex]
            let offsetInSegment = max(0, characterRange.location - record.batch.starts[localIndex])
            let location = segment.charStart + offsetInSegment
            let available = max(1, segment.charLength - offsetInSegment)
            let length = min(max(1, characterRange.length), available)
            guard location >= 0, length > 0, location + length <= self.chapterUTF16Length else { return }

            // 纯状态字段每个词都更新（不加锁、不发布）：暂停恢复靠它定位到句。
            self.activeSegmentIndex = segment.index
            self.segmentIndex = segment.index
            self.segmentFraction = min(1.0, Double(offsetInSegment + length) / Double(max(1, segment.charLength)))

            // @Published 是「惊动 SwiftUI + 重排正文」的开关，必须限频。
            // 逐词直发会让主线程每秒重排整篇正文近十次，滚动不跟手、合成器也会抖。
            self.pendingHighlight = NSRange(location: location, length: length)
            self.pendingSegmentRange = segment.range
            self.flushHighlightIfNeeded(force: false)
            self.updateComputedProgress()
        }
    }

    /// 高亮发布限频：最多约 12Hz。句边界 / 开口处 `force` 刷一次，保证不漏句。
    private func flushHighlightIfNeeded(force: Bool) {
        guard let highlight = pendingHighlight else { return }
        let now = Date()
        if !force, now.timeIntervalSince(lastHighlightPublish) < 0.085 { return }
        lastHighlightPublish = now
        if highlightRange != highlight { highlightRange = highlight }
        if let segmentRange = pendingSegmentRange, currentSegmentRange != segmentRange {
            currentSegmentRange = segmentRange
        }
        pendingHighlight = nil
        pendingSegmentRange = nil
    }

    private static func segmentIndex(in batch: SpeechBatch, at location: Int) -> Int? {
        guard !batch.starts.isEmpty else { return nil }
        var result: Int?
        for index in batch.starts.indices {
            if batch.starts[index] <= location {
                result = index
            } else {
                break
            }
        }
        return result
    }

    private func handleChapterEnd() {
        guard isPlaying else { return }
        persistProgress()

        // 供收听画像判断「这篇读完了」：只有末尾章才记一次。
        let isLastChapter = chapterIndex + 1 >= (document?.chapters.count ?? 0)

        if isSleepPendingAtChapterEnd || stopAtChapterEnd {
            isSleepPendingAtChapterEnd = false
            stopAtChapterEnd = false
            isPlaying = false
            stopTicker()
            updateNowPlaying()
            return
        }

        guard settings.autoAdvanceChapter, let document = document, chapterIndex + 1 < document.chapters.count else {
            // 本章已是末尾：只有「继续下一章」和「读完自动下一篇」都开着，才接着读下一篇。
            if settings.autoAdvanceChapter, settings.autoPlayNextDocument,
               let id = documentID, playNextDocument(after: id) {
                if isLastChapter {
                    ListeningStats.shared.markCompleted(documentID: id)
                }
                return
            }
            if isLastChapter, let id = documentID {
                ListeningStats.shared.markCompleted(documentID: id)
            }
            isPlaying = false
            stopTicker()
            updateNowPlaying()
            return
        }

        // 本章已经念完，合成器里没有在途 utterance，这里只需把游标归零从新章开头重新排队。
        queueCursor = 0
        setChapter(index: chapterIndex + 1, segment: 0)
        isPlaying = true
        updateNowPlaying()
        persistProgress()
        fillQueue()
    }

    /// 读完一篇后自动接着读书库里的下一篇。
    ///
    /// LibraryStore 是 `@MainActor`，而这里处在合成器回调里，不能同步读它的状态；
    /// 因此先把「要不要接下一篇」判掉（返回 true 表示已接管），真正的装载切到主线程做。
    @discardableResult
    private func playNextDocument(after id: String) -> Bool {
        guard settings.autoPlayNextDocument else { return false }
        Task { @MainActor in
            let store = LibraryStore.shared
            guard let summary = store.nextDocument(after: id),
                  let next = store.document(id: summary.id) else {
                self.isPlaying = false
                self.stopTicker()
                self.updateNowPlaying()
                return
            }
            self.load(document: next, chapterIndex: 0, segmentIndex: 0)
            self.play()
        }
        return true
    }

    // MARK: 进度

    /// 计算章节内进度。
    ///
    /// `force = false` 时按 4 Hz 节流发布：`willSpeakRange` 每个词都会调到这里，
    /// 而 `elapsedInChapter` / `chapterProgress` 是 @Published，每词一改就会触发
    /// 播放条、阅读页整页重算——长章节里这本身就是掉帧和听感卡顿的来源之一。
    /// 真正的数值仍然每次都算好放在 pending 里，由 tick 或换句时强制发布。
    private func updateComputedProgress(force: Bool = false) {
        guard let chapter = chapter, !chapter.segments.isEmpty else { return }
        let index = min(activeSegmentIndex, chapter.segments.count - 1)
        let base = index < prefixDurations.count ? prefixDurations[index] : 0
        let duration = index < segmentDurations.count ? segmentDurations[index] : 0
        let value = base + duration * segmentFraction
        pendingElapsed = min(value, chapterDuration)
        if chapterDuration > 0 {
            pendingProgress = min(1.0, pendingElapsed / chapterDuration)
        } else {
            pendingProgress = 0
        }

        guard force || Date().timeIntervalSince(lastProgressPublish) >= 0.25 else { return }
        lastProgressPublish = Date()
        if elapsedInChapter != pendingElapsed {
            elapsedInChapter = pendingElapsed
        }
        if chapterProgress != pendingProgress {
            chapterProgress = pendingProgress
        }
    }

    private func persistProgress() {
        guard let id = documentID, let chapter = chapter, chapter.index == chapterIndex else { return }
        guard !chapter.segments.isEmpty else { return }
        let index = min(activeSegmentIndex, chapter.segments.count - 1)
        lastPersistAt = Date()
        onProgressChanged?(id, chapterIndex, index)
    }

    /// 批次交界处用：写入位置会触发 LibraryStore 同步写盘，没必要每次开口都写一遍。
    /// 暂停 / 跳句 / 章末仍然走不节流的 `persistProgress()`，保证退出 App 也不丢位置。
    private func persistProgressThrottled() {
        guard Date().timeIntervalSince(lastPersistAt) > 10 else { return }
        persistProgress()
    }

    /// 供阅读页恢复上次位置。
    func storedSegmentIndex(for progress: FHProgress?) -> Int {
        guard let progress = progress else { return 0 }
        return max(0, progress.segmentIndex)
    }

    // MARK: 定时停止

    func startSleepTimer(minutes: Int) {
        cancelSleepTimer()
        guard minutes > 0 else { return }
        sleepDeadline = Date().addingTimeInterval(Double(minutes) * 60)
        isSleepPendingAtChapterEnd = false
        sleepRemainingSeconds = minutes * 60
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.checkSleepTimer()
        }
        RunLoop.main.add(timer, forMode: .common)
        sleepTimer = timer
    }

    /// 播完本章再停（不设置绝对时间）。
    func stopAfterCurrentChapter() {
        cancelSleepTimer()
        stopAtChapterEnd = true
        isSleepPendingAtChapterEnd = true
        sleepRemainingSeconds = nil
    }

    func cancelSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepDeadline = nil
        sleepRemainingSeconds = nil
        isSleepPendingAtChapterEnd = false
        stopAtChapterEnd = false
    }

    var hasSleepTimer: Bool {
        sleepDeadline != nil || isSleepPendingAtChapterEnd
    }

    private func checkSleepTimer() {
        guard let deadline = sleepDeadline else { return }
        let remaining = Int(deadline.timeIntervalSinceNow.rounded())
        sleepRemainingSeconds = max(0, remaining)
        if remaining <= 0 {
            cancelSleepTimer()
            pause()
        }
    }

    // MARK: 计时器

    private func startTicker() {
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        // 每秒强制发布一次进度，把 4 Hz 节流期间攒下的值补齐。
        updateComputedProgress(force: true)
        updateNowPlaying()
        // 收听画像：只在这个每秒 tick 里累加，暂停 / 停播都会把 ticker 停掉，
        // 所以「听了几分钟」统计的是真的出声时长，而不是 App 前台待了多久。
        if isPlaying {
            ListeningStats.shared.add()
            recoverIfQueueStalled()
        }
        if hasSleepTimer {
            checkSleepTimer()
        }
    }

    /// 看门狗：合成器偶尔会「收下 utterance 却不回调、也不出声」（音频会话被系统抢走的边界情况）。
    /// 队列空了且两秒半没有任何音频事件，就按位置自救，避免整篇卡死在半途。
    private func recoverIfQueueStalled() {
        guard inFlight.isEmpty, isPlaying, let chapter = chapter, !chapter.segments.isEmpty else { return }
        guard Date().timeIntervalSince(lastAudioEvent) > 2.5 else { return }
        lastAudioEvent = Date()

        // 单句复读模式下永远不该「收尾」：回到当前句继续循环。
        if settings.loopCurrentSegment {
            queueCursor = min(max(0, activeSegmentIndex), chapter.segments.count - 1)
            loopSingleSegment = true
            fillQueue()
            return
        }

        // 最后一条的 didFinish 丢了：这里必须按章尾处理，否则整篇会停在末尾不动。
        if queueCursor >= chapter.segments.count {
            handleChapterEnd()
            return
        }
        // 中途丢回调：回到当前句重新排队（重复念一句可以接受，漏读不可以）。
        queueCursor = min(max(0, activeSegmentIndex), chapter.segments.count - 1)
        fillQueue()
    }

    // MARK: 锁屏信息

    private func updateNowPlaying() {
        guard hasDocument else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = documentTitle
        info[MPMediaItemPropertyArtist] = chapterTitle
        info[MPMediaItemPropertyAlbumTitle] = "FileHear"
        info[MPMediaItemPropertyPlaybackDuration] = chapterDuration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsedInChapter
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        if #available(iOS 13.0, *) {
            MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        }
    }

    // MARK: 远程控制

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.skipForwardCommand.isEnabled = true
        center.skipBackwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: 15)]
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: 15)]

        _ = center.playCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
            self?.play()
            return .success
        }
        _ = center.pauseCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
            self?.pause()
            return .success
        }
        _ = center.togglePlayPauseCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
            self?.togglePlayPause()
            return .success
        }
        _ = center.nextTrackCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
            guard let self = self, let document = self.document else { return .commandFailed }
            if self.chapterIndex + 1 < document.chapters.count {
                self.goToChapter(self.chapterIndex + 1, autoplay: true)
                return .success
            }
            return .noSuchContent
        }
        _ = center.previousTrackCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
            guard let self = self else { return .commandFailed }
            if self.chapterIndex > 0 {
                self.goToChapter(self.chapterIndex - 1, autoplay: true)
                return .success
            }
            self.jump(toSegment: 0)
            return .success
        }
        _ = center.skipForwardCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
            self?.skipBySeconds(15)
            return .success
        }
        _ = center.skipBackwardCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
            self?.skipBySeconds(-15)
            return .success
        }
    }

    /// 按预估时长换算成句级跳转（端侧 TTS 没有绝对时间轴，句是最小可信单位）。
    func skipBySeconds(_ seconds: Double) {
        guard let chapter = chapter, !chapter.segments.isEmpty else { return }
        var remaining = abs(seconds)
        var index = segmentIndex
        if seconds > 0 {
            while remaining > 0 && index + 1 < chapter.segments.count {
                index += 1
                remaining -= chapter.segments[index].estimatedSeconds
            }
        } else {
            while remaining > 0 && index > 0 {
                remaining -= chapter.segments[index].estimatedSeconds
                index -= 1
            }
        }
        jump(toSegment: index)
    }

    // MARK: 音频会话事件

    private func observeAudioSession() {
        let center = NotificationCenter.default

        observerTokens.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                                object: nil,
                                                queue: .main) { [weak self] notification in
            guard let self = self else { return }
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch type {
            case .began:
                self.wasPlayingBeforeInterruption = self.isPlaying
                if self.isPlaying { self.pause() }
            case .ended:
                let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
                if options.contains(.shouldResume), self.wasPlayingBeforeInterruption {
                    self.play()
                }
            @unknown default:
                break
            }
        })

        observerTokens.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                object: nil,
                                                queue: .main) { [weak self] notification in
            guard let self = self else { return }
            guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
            if reason == .oldDeviceUnavailable {
                // 拔耳机自动暂停，避免公共场合外放。
                if self.isPlaying { self.pause() }
            }
        })
    }
}
