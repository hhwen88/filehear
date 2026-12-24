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
    /// 对它内部已经排队、还没开口的 utterance 并不保证回收——于是换文档时会出现
    /// 「点了另一篇，上一篇还在继续念」的现象（最多能多念完 6 段预取）。
    /// 硬切换时直接换一个新实例，旧实例先停再交回系统，是唯一能确定立刻静音的写法。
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

    private var enqueueCursor = 0
    private var activeSegmentIndex = 0
    private var activeBatch: SpeechBatch?

    /// 已送进合成器、还没念完的批次，用 utterance 本体做键。
    /// 上一版用「下标 + consumed 计数器」记账，一旦 stop / cancel 让回调少来一次，
    /// 记账就永久错位（表现为跳句、串音、切换文档后串着念），所以改成按对象键记录。
    private var speaking: [ObjectIdentifier: SpeechBatch] = [:]
    /// 每个在途 utterance 属于第几次「播放会话」；换文档 / 跳转后旧会话的回调一律忽略。
    private var speakingGeneration: [ObjectIdentifier: Int] = [:]
    private var generation = 0
    /// 「单句循环」时只合成当前这一句，不要把整段一起循环。
    private var loopSingleSegment = false
    private var segmentFraction: Double = 0

    private var segmentDurations: [Double] = []
    private var prefixDurations: [Double] = []
    private var chapterUTF16Length: Int = 0
    private var cachedVoice: AVSpeechSynthesisVoice?

    private var ticker: Timer?
    private var sleepTimer: Timer?
    private var sleepDeadline: Date?
    private var isSleepPendingAtChapterEnd = false
    private var wasPlayingBeforeInterruption = false
    private var observerTokens: [NSObjectProtocol] = []

    private let settings: AppSettings { AppSettings.shared }
    /// 预取条数。现在每条 utterance 覆盖约 700 字（3–5 分钟），3 条就足够填满合成管线；
    /// 再往上加只是把「换文档 / 调语速时不该再念的内容」堆进队列。
    private let prefetchCount = 3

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
        enqueueCursor = 0
        activeBatch = nil
        loopSingleSegment = false
        isPlaying = false
        stopTicker()

        self.document = document
        documentID = document.id
        documentTitle = document.title
        chapterCount = document.chapters.count
        cachedVoice = nil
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

        if synthesizer.isPaused, !speaking.isEmpty {
            synthesizer.continueSpeaking()
            isPlaying = true
            startTicker()
            updateNowPlaying()
            return
        }
        if synthesizer.isSpeaking && isPlaying { return }

        isPlaying = true
        if speaking.isEmpty {
            restart(from: activeSegmentIndex)
        }
        startTicker()
        updateNowPlaying()
        DispatchQueue.main.async { [weak self] in self?.pump() }
    }

    func pause() {
        if synthesizer.isSpeaking {
            synthesizer.pauseSpeaking(at: .word)
        }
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
        enqueueCursor = 0
        activeBatch = nil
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
            DispatchQueue.main.async { [weak self] in self?.pump() }
        } else {
            activeSegmentIndex = target
            segmentIndex = target
            segmentFraction = 0
            highlightRange = nil
            currentSegmentRange = chapter.segments[target].range
            updateComputedProgress()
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
        enqueueCursor = 0
        activeBatch = nil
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
        DispatchQueue.main.async { [weak self] in self?.pump() }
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
        updateComputedProgress()
    }

    // MARK: 队列推进

    private func restart(from index: Int) {
        // 只有真的有东西在响（或排着队）才换合成器，避免 load 之后紧接着的一次重建。
        if !speaking.isEmpty || synthesizer.isSpeaking || synthesizer.isPaused {
            hardStopSynthesis()
        }
        enqueueCursor = index
        activeBatch = nil
        loopSingleSegment = false
        activeSegmentIndex = index
        segmentIndex = index
        segmentFraction = 0
        highlightRange = nil
        if let chapter = chapter, index < chapter.segments.count {
            currentSegmentRange = chapter.segments[index].range
        }
        updateComputedProgress()
    }

    /// 立刻静音并作废所有在途 utterance。
    ///
    /// 两步都必须做：
    /// 1. 代际 +1，之后旧 utterance 的 didStart / didFinish 一律丢弃，不会再推进任何状态；
    /// 2. 换一个全新的 `AVSpeechSynthesizer`。已排队但还没开口的 utterance 不在
    ///    `stopSpeaking` 的保证范围内，只有让旧实例退役，才能真的立刻安静——
    ///    这正是「切到另一篇，上一篇还在念」的根因。
    private func hardStopSynthesis() {
        generation &+= 1
        speaking.removeAll()
        speakingGeneration.removeAll()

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

    private func pump() {
        guard isPlaying, let chapter = chapter, !chapter.segments.isEmpty else { return }

        let loop = settings.loopCurrentSegment
        let limit = loop ? 1 : prefetchCount
        var guardCount = 0

        while speaking.count < limit && enqueueCursor < chapter.segments.count && guardCount < max(1, limit) {
            let batch = makeBatch(startingAt: enqueueCursor, in: chapter, singleSegment: loopSingleSegment || loop)
            loopSingleSegment = false
            guard !batch.segmentIndices.isEmpty, !batch.text.isEmpty else {
                enqueueCursor += max(1, batch.segmentIndices.count)
                continue
            }
            enqueue(batch)
            enqueueCursor += batch.segmentIndices.count
            guardCount += 1

            if loop { break }
        }
    }

    private func enqueue(_ batch: SpeechBatch) {
        let utterance = makeUtterance(for: batch)
        let key = ObjectIdentifier(utterance)
        speaking[key] = batch
        speakingGeneration[key] = generation
        synthesizer.speak(utterance)
    }

    // 合成粒度很关键：utterance 越短，句首语调重置越频繁，听感就越「一顿一顿」。
    // PDF / EPUB 抽出来的正文常常一行一句（一行就是一个段落），若只在同一段内合并，
    // 实际等于「逐句合成」——这正是上一版听起来不连贯的原因。所以这里允许跨段落合并，
    // 段落之间用一个换行（合成器的自然停顿）隔开，而不是另起一条 utterance。
    private static let maxSegmentsPerBatch = 40
    private static let maxCharactersPerBatch = 700
    private static let maxParagraphsPerBatch = 4

    /// 同一段里的相邻句子合并成一次合成；中文不加空格，西文补一个空格；
    /// 跨段落时用一个换行当自然停顿。每句仍单独记录偏移，高亮与「点哪读哪」不受影响。
    private func makeBatch(startingAt index: Int, in chapter: FHChapter, singleSegment: Bool) -> SpeechBatch {
        guard index < chapter.segments.count else {
            return SpeechBatch(segmentIndices: [], text: "", starts: [], lengths: [])
        }
        let first = chapter.segments[index]
        var text = PronunciationLexicon.shared.spokenText(for: first.text)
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
            let piece = PronunciationLexicon.shared.spokenText(for: chapter.segments[cursor].text)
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
        // 送进合成器的是「纠正后」的等长文本：字数不变，所以逐词高亮的偏移仍然对得上；
        // 屏幕上显示的始终是原文。
        let utterance = AVSpeechUtterance(string: batch.text)
        utterance.voice = resolvedVoice()
        utterance.rate = utteranceRate(for: settings.speed)
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        // 队列里已经预取了 6 条，任何人为的首尾延迟都会堆成肉眼可见的空档：
        // 停顿交给文本里的标点与换行，让合成器自己处理最自然。
        utterance.preUtteranceDelay = 0
        utterance.postUtteranceDelay = 0
        return utterance
    }

    private func resolvedVoice() -> AVSpeechSynthesisVoice? {
        if let cached = cachedVoice { return cached }
        if let manual = VoiceCatalog.voice(for: settings.voiceIdentifier) {
            cachedVoice = manual
            return manual
        }
        let auto = VoiceCatalog.automaticVoice(for: chapterText, preferredLanguage: settings.speechLanguage)
        cachedVoice = auto
        return auto
    }

    private func utteranceRate(for speed: Double) -> Float {
        let clamped = Float(max(0.6, min(2.0, speed)))
        let rate = AVSpeechUtteranceDefaultSpeechRate * clamped
        return min(max(rate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
    }

    // MARK: 代理回调

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let key = ObjectIdentifier(utterance)
            // 换了文档 / 跳转之后，旧会话的 utterance 还可能回调进来，必须按代际丢弃。
            guard self.speakingGeneration[key] == self.generation,
                  let batch = self.speaking[key] else { return }
            self.activeBatch = batch
            let index = batch.segmentIndices.first ?? self.activeSegmentIndex
            self.activeSegmentIndex = index
            self.segmentIndex = index
            self.segmentFraction = 0
            self.highlightRange = nil
            if let chapter = self.chapter, index < chapter.segments.count {
                self.currentSegmentRange = chapter.segments[index].range
            }
            self.isPlaying = true
            self.updateComputedProgress()
            self.updateNowPlaying()
            self.persistProgress()
            self.pump()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let key = ObjectIdentifier(utterance)
            guard self.speakingGeneration[key] == self.generation else { return }
            self.speaking[key] = nil
            self.speakingGeneration[key] = nil

            guard self.speaking.isEmpty else {
                // 队列里还有下一条在念：顺手把预取补满，避免段间空档。
                self.pump()
                return
            }
            // 队列已空：要么单句循环，要么整章结束。
            if self.settings.loopCurrentSegment, self.isPlaying {
                self.enqueueCursor = self.segmentIndex
                self.loopSingleSegment = true
                self.pump()
                return
            }
            if self.enqueueCursor >= self.segmentCount {
                self.handleChapterEnd()
            } else {
                self.pump()
            }
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        // 主动停止时触发：只把这一条从在途表里摘掉，状态由 restart / stop 维护。
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let key = ObjectIdentifier(utterance)
            self.speaking[key] = nil
            self.speakingGeneration[key] = nil
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                           willSpeakRangeOfSpeechString characterRange: NSRange,
                           utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard let chapter = self.chapter, let batch = self.activeBatch else { return }
            // 一次 utterance 可能覆盖整段里的多句：先定位是第几句，再折算成章节偏移。
            guard let localIndex = PlaybackController.segmentIndex(in: batch, at: characterRange.location) else { return }
            let segmentIndex = batch.segmentIndices[localIndex]
            guard segmentIndex < chapter.segments.count else { return }
            let segment = chapter.segments[segmentIndex]
            let offsetInSegment = max(0, characterRange.location - batch.starts[localIndex])
            let location = segment.charStart + offsetInSegment
            let available = max(1, segment.charLength - offsetInSegment)
            let length = min(max(1, characterRange.length), available)
            guard location >= 0, length > 0, location + length <= self.chapterUTF16Length else { return }

            self.activeSegmentIndex = segment.index
            self.segmentIndex = segment.index
            self.highlightRange = NSRange(location: location, length: length)
            self.currentSegmentRange = segment.range
            self.segmentFraction = min(1.0, Double(offsetInSegment + length) / Double(max(1, segment.charLength)))
            self.updateComputedProgress()
        }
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
        enqueueCursor = 0
        setChapter(index: chapterIndex + 1, segment: 0)
        isPlaying = true
        updateNowPlaying()
        persistProgress()
        DispatchQueue.main.async { [weak self] in self?.pump() }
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

    private func updateComputedProgress() {
        guard let chapter = chapter, !chapter.segments.isEmpty else { return }
        let index = min(activeSegmentIndex, chapter.segments.count - 1)
        let base = index < prefixDurations.count ? prefixDurations[index] : 0
        let duration = index < segmentDurations.count ? segmentDurations[index] : 0
        let value = base + duration * segmentFraction
        elapsedInChapter = min(value, chapterDuration)
        chapterProgress = chapterDuration > 0 ? min(1.0, elapsedInChapter / chapterDuration) : 0
    }

    private func persistProgress() {
        guard let id = documentID, let chapter = chapter, chapter.index == chapterIndex else { return }
        guard !chapter.segments.isEmpty else { return }
        let index = min(activeSegmentIndex, chapter.segments.count - 1)
        onProgressChanged?(id, chapterIndex, index)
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
        updateComputedProgress()
        updateNowPlaying()
        // 收听画像：只在这个每秒 tick 里累加，暂停 / 停播都会把 ticker 停掉，
        // 所以「听了几分钟」统计的是真的出声时长，而不是 App 前台待了多久。
        if isPlaying {
            ListeningStats.shared.add()
        }
        if hasSleepTimer {
            checkSleepTimer()
        }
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