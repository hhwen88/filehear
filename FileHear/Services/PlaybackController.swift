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
        /// 第一句开头被裁掉的字符数（暂停后从半个句子接着念时用）。
        var skip: Int = 0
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

    /// 暂停后要回到的句号。暂停不是「挂着引擎」，而是直接停掉再从这句重新开口。
    private var pauseResumeSegment: Int?
    /// 暂停那一刻在这一句里的字符偏移：恢复时从句中接着念，而不是把整句重念一遍。
    private var pauseResumeSkip: Int = 0
    /// 下一次建 batch 时要跳过的首句字符数（由 restart 写入，pump 消费一次）。
    private var pendingStartSkip: Int = 0
    /// 进度发布节流：每念一个词就改一次 @Published 会让 SwiftUI / UIKit 反复重排正文。
    private var pendingElapsed: Double = 0
    private var pendingProgress: Double = 0
    private var lastProgressPublish: Date = .distantPast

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

    private var settings: AppSettings { AppSettings.shared }
    /// 同时在合成器里的 utterance 条数。
    ///
    /// 这里刻意只放 **1** 条：`stopSpeaking` 对「已经排队但还没开口」的 utterance
    /// 回收并不可靠，队列越深，暂停 / 跳句 / 换文档时就越容易听到「已经该停的内容
    /// 还在往外念」。一条一条送，停止就是真的停止；代价只是每段之间极短的接缝，
    /// 而单条覆盖数百字，这个接缝每分钟才出现一次，日常几乎听不出来。
    private let prefetchCount = 1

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

        if synthesizer.isSpeaking && isPlaying { return }

        isPlaying = true
        if speaking.isEmpty {
            // 暂停恢复：回到暂停那一刻的字符位置接着念，不依赖 pause/continue 的状态机。
            let start = pauseResumeSegment ?? activeSegmentIndex
            let skip = pauseResumeSegment == nil ? 0 : pauseResumeSkip
            pauseResumeSegment = nil
            pauseResumeSkip = 0
            restart(from: start, skip: skip)
        }
        startTicker()
        updateNowPlaying()
        DispatchQueue.main.async { [weak self] in self?.pump() }
    }

    /// 暂停 = 立刻停掉合成器并记住当前句，再按播放时从这句重新开口。
    ///
    /// 不用 `pauseSpeaking` / `continueSpeaking` 的原因：在「长文本 + 应用音频会话」
    /// 的组合下，这套状态机在真机上会出现按了暂停还有余音、恢复后少半句、乃至
    /// 被后续 `speak` 顶回播放状态的问题。直接停是确定性的；恢复时从暂停那一刻的
    /// 字符位置接着念（`pauseResumeSkip`），不会退回句首重念半句。
    func pause() {
        pauseResumeSegment = activeSegmentIndex
        pauseResumeSkip = offsetInCurrentSegment()
        stopSpeakingNow()
        isPlaying = false
        stopTicker()
        updateNowPlaying()
        persistProgress()

        // 兜底：极少数系统版本上 `stopSpeaking` 会在音频线程多吐半句尾音。
        // 250ms 后如果这个实例还在出声，就直接换掉它，保证「按了暂停就是安静的」。
        let current = synthesizer
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self = self,
                  self.synthesizer === current,
                  !self.isPlaying,
                  current.isSpeaking || current.isPaused else { return }
            self.hardStopSynthesis()
        }
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { play() }
    }

    func stop() {
        hardStopSynthesis()
        pauseResumeSegment = nil
        pauseResumeSkip = 0
        pendingStartSkip = 0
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
        updateComputedProgress(force: true)
    }

    // MARK: 队列推进

    private func restart(from index: Int, skip: Int = 0) {
        // 同一篇文档内的跳转只做「停」，不重建引擎：重建要重新初始化合成器，
        // 真机上表现为点一下停顿半拍甚至掉首字；换文档时才需要换实例。
        stopSpeakingNow()
        pauseResumeSegment = nil
        pauseResumeSkip = 0
        pendingStartSkip = max(0, skip)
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
        updateComputedProgress(force: true)
    }

    /// 立刻停下，但保留合成器实例——同一篇文档内的暂停 / 拖动 / 上下句都走这里。
    ///
    /// 代际 +1 之后，旧 utterance 的 didStart / didFinish / willSpeakRange 全部作废，
    /// 不会再把状态推进或把高亮挪回去。
    private func stopSpeakingNow() {
        generation &+= 1
        speaking.removeAll()
        speakingGeneration.removeAll()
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

    private func pump() {
        guard isPlaying, let chapter = chapter, !chapter.segments.isEmpty else { return }

        let loop = settings.loopCurrentSegment
        let limit = loop ? 1 : prefetchCount
        var guardCount = 0

        while speaking.count < limit && enqueueCursor < chapter.segments.count && guardCount < max(1, limit) {
            let skip = pendingStartSkip
            pendingStartSkip = 0
            let batch = makeBatch(
                startingAt: enqueueCursor,
                in: chapter,
                singleSegment: loopSingleSegment || loop,
                skip: skip
            )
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
    // 实际等于「逐句合成」——这是听起来不连贯的根因之一。所以允许跨段落合并，
    // 段落之间用一个换行（合成器的自然停顿）隔开，而不是另起一条 utterance。
    // 上限又不宜太大：一条 utterance 太长时，暂停与跳转的响应都会变钝。
    private static let maxSegmentsPerBatch = 24
    private static let maxCharactersPerBatch = 480
    private static let maxParagraphsPerBatch = 3

    /// 同一段里的相邻句子合并成一次合成；中文不加空格，西文补一个空格；
    /// 跨段落时用一个换行当自然停顿。每句仍单独记录偏移，高亮与「点哪读哪」不受影响。
    private func makeBatch(startingAt index: Int, in chapter: FHChapter, singleSegment: Bool, skip: Int = 0) -> SpeechBatch {
        guard index < chapter.segments.count else {
            return SpeechBatch(segmentIndices: [], text: "", starts: [], lengths: [])
        }
        let first = chapter.segments[index]
        let spoken = PronunciationLexicon.shared.spokenText(for: first.text)
        // 暂停恢复时从句中接着念：把这一句前面已经念过的部分裁掉。
        // 裁掉的字数记在 batch.skip 里，高亮换算时要加回去，否则会退回句首。
        let ns = spoken as NSString
        let safeSkip = min(max(0, skip), max(0, ns.length - 1))
        let head = safeSkip > 0 ? ns.substring(from: safeSkip) : spoken
        var text = head
        var batch = SpeechBatch(
            segmentIndices: [index],
            text: text,
            starts: [0],
            lengths: [text.utf16.count],
            skip: safeSkip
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
            // 不再在这里把 isPlaying 置回 true：暂停之后如果还有一条刚开口的 utterance
            // 回调进来，会把 UI 和状态一起顶回「正在播放」，用户看到的就是「暂停没生效」。
            guard self.isPlaying else { return }
            self.updateComputedProgress(force: true)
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
            // 首句如果是「裁掉开头」的续读批次，要把裁掉的字数加回去。
            let rawOffset = characterRange.location - batch.starts[localIndex]
            let offsetInSegment = max(0, rawOffset + (localIndex == 0 ? batch.skip : 0))
            let location = segment.charStart + offsetInSegment
            let available = max(1, segment.charLength - offsetInSegment)
            let length = min(max(1, characterRange.length), available)
            guard location >= 0, length > 0, location + length <= self.chapterUTF16Length else { return }
            guard self.isPlaying else { return }

            let newRange = NSRange(location: location, length: length)
            self.activeSegmentIndex = segment.index
            self.segmentIndex = segment.index
            // @Published 每次赋值都会让 SwiftUI 重算一遍视图，值没变就不要再发一次。
            if self.highlightRange != newRange {
                self.highlightRange = newRange
            }
            if self.currentSegmentRange != segment.range {
                self.currentSegmentRange = segment.range
            }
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
        onProgressChanged?(id, chapterIndex, index)
    }

    /// 当前朗读位置在「这一句」里的字符偏移（暂停时记下来，恢复时从句中接着念）。
    private func offsetInCurrentSegment() -> Int {
        guard let chapter = chapter,
              activeSegmentIndex >= 0,
              activeSegmentIndex < chapter.segments.count else { return 0 }
        let segment = chapter.segments[activeSegmentIndex]
        guard let word = highlightRange, word.location >= segment.charStart else { return 0 }
        let offset = word.location - segment.charStart
        return max(0, min(offset, max(0, segment.charLength - 1)))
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
