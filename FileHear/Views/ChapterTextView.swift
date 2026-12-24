import SwiftUI
import UIKit

// MARK: - 正文视图

/// 正文显示：UIKit `UITextView` 包装。
///
/// 用 UIKit 而不是纯 SwiftUI Text 的原因：
/// 1. 需要「点到哪个字就从哪个字读」——必须能拿到字符索引（layoutManager 命中测试）；
/// 2. 朗读回调每秒会推几次逐词 range，只改属性、不重建视图，才不卡；
/// 3. 自动滚动跟随需要一个可控的 contentOffset。
///
/// 朗读与滚动的分工（这一版的重点）：
/// * **手指在动的时候，这个视图一个字都不改**。`textStorage` 一改就要重新排版，
///   排版若落在拖动的那几帧里，手感就是「滑不动 / 发涩 / 被拽回去」；
/// * 高亮最多 12Hz 应用一次，且只在真正变化的那一段上改，避免整篇重排；
/// * 自动跟随只在「当前词已经离开可视区中段」时滚一次，最多 1 秒一次，
///   抬手瞬间还会把正在跑的滚动动画停掉，保证拖动永远优先于自动跟随。
struct ChapterTextView: UIViewRepresentable {
    var text: String
    var fontSize: CGFloat
    var highContrast: Bool
    var segmentRange: NSRange?
    var wordRange: NSRange?
    var autoFollow: Bool
    var onTapCharacter: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.isEditable = false
        textView.isSelectable = false
        textView.isScrollEnabled = true
        textView.backgroundColor = .clear
        textView.dataDetectorTypes = []
        textView.alwaysBounceVertical = true
        textView.showsVerticalScrollIndicator = true
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 20, bottom: 170, right: 20)
        textView.textContainer.lineFragmentPadding = 0
        textView.delegate = context.coordinator
        // 体积永远由外层给的框决定，绝不反过来被正文内容撑高：
        // UITextView 一旦被撑成「内容有多高就多高」，它自己就没有可滚动的余量，
        // 表现就是「正文一动不动、上下滑不动」。
        textView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.setContentHuggingPriority(.defaultLow, for: .vertical)
        textView.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.numberOfTapsRequired = 1
        // 关键：不吞触摸、与滚动手势并行识别。
        // 默认的 `cancelsTouchesInView = true` 会让「点一下就读」和「上下滑」互相抢事件，
        // 用户拖到正文上时偶尔完全滑不动，就是这个手势把 touches 取消了。
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        textView.addGestureRecognizer(tap)

        context.coordinator.textView = textView
        context.coordinator.apply(to: textView, forceRebuild: true)
        return textView
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.apply(to: uiView, forceRebuild: false)
    }

    // MARK: 协调器

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: ChapterTextView
        weak var textView: UITextView?

        private var renderedText: String = ""
        private var renderedStyleKey: String = ""
        private var appliedSegment: NSRange?
        private var appliedWord: NSRange?
        private var lastUserScroll: Date = .distantPast
        private var lastAutoScrollAt: Date = .distantPast
        private var lastHighlightApply: Date = .distantPast

        init(parent: ChapterTextView) {
            self.parent = parent
        }

        // MARK: 刷新

        func apply(to textView: UITextView, forceRebuild: Bool) {
            let styleKey = "\(parent.fontSize)|\(parent.highContrast)"
            let needsRebuild = forceRebuild || renderedText != parent.text || renderedStyleKey != styleKey
            let isNewContent = renderedText != parent.text

            if needsRebuild {
                let previousOffset = textView.contentOffset
                renderedText = parent.text
                renderedStyleKey = styleKey
                appliedSegment = nil
                appliedWord = nil
                textView.attributedText = makeAttributedString()
                if isNewContent {
                    textView.setContentOffset(.zero, animated: false)
                } else {
                    textView.setContentOffset(previousOffset, animated: false)
                }
                lastHighlightApply = .distantPast
            }

            // 用户正在拖动 / 惯性滑动：这一次更新什么都不做，等松手后统一补齐。
            // 这是「朗读时还能顺畅上下滑动」的硬保证——不是靠调参数，而是根本不去碰正文。
            if textView.isTracking || textView.isDragging || textView.isDecelerating {
                return
            }

            applyHighlights(to: textView, throttled: true)

            if parent.autoFollow {
                scrollToMakeVisible(range: parent.wordRange, in: textView)
            }
        }

        private func makeAttributedString() -> NSAttributedString {
            let palette = ReaderPalette.make(highContrast: parent.highContrast)
            let style = NSMutableParagraphStyle()
            style.lineSpacing = parent.fontSize * 0.42
            style.paragraphSpacing = parent.fontSize * 0.70
            style.lineBreakMode = .byWordWrapping
            let font = UIFont.systemFont(ofSize: parent.fontSize, weight: .regular)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: palette.uiText,
                .paragraphStyle: style,
                .kern: 0.2
            ]
            return NSAttributedString(string: parent.text, attributes: attributes)
        }

        private func applyHighlights(to textView: UITextView, throttled: Bool) {
            // UITextView.textStorage 是非可选属性（NSTextStorage），不能用 guard let 绑定。
            let storage = textView.textStorage
            let palette = ReaderPalette.make(highContrast: parent.highContrast)
            let length = storage.length
            let newSegment = clamped(parent.segmentRange, length: length)
            let newWord = clamped(parent.wordRange, length: length)

            let segmentChanged = !isSame(appliedSegment, newSegment)
            let wordChanged = !isSame(appliedWord, newWord)
            guard segmentChanged || wordChanged else { return }

            if throttled {
                let now = Date()
                // 上限约 12Hz：再快也只是让整篇正文多排几次版，肉眼分辨不出来。
                guard now.timeIntervalSince(lastHighlightApply) >= 0.08 else { return }
                lastHighlightApply = now
            }

            storage.beginEditing()

            // 先清掉上一次的两层高亮，再把新的按「句 → 词」顺序叠回去，
            // 否则词高亮移动时会在句子底色上留下白洞。
            // 只有真的变了的那一层才动——句子底色的重加会被降到每句一次，而不是每个词一次。
            if wordChanged, let oldWord = appliedWord {
                storage.removeAttribute(.backgroundColor, range: oldWord)
                storage.addAttribute(.foregroundColor, value: palette.uiText, range: oldWord)
            }
            if segmentChanged, let oldSegment = appliedSegment {
                storage.removeAttribute(.backgroundColor, range: oldSegment)
            }
            if segmentChanged, let segment = newSegment {
                storage.addAttribute(.backgroundColor, value: palette.uiSegmentHighlight, range: segment)
            }
            if wordChanged, let word = newWord {
                storage.addAttribute(.backgroundColor, value: palette.uiWordHighlight, range: word)
                storage.addAttribute(.foregroundColor, value: palette.uiWordText, range: word)
            }

            storage.endEditing()

            appliedSegment = newSegment
            appliedWord = newWord
        }

        // MARK: 滚动

        private func scrollToMakeVisible(range: NSRange?, in textView: UITextView) {
            guard let range = range, range.length > 0 else { return }
            guard Date().timeIntervalSince(lastUserScroll) > 4.0 else { return }
            guard Date().timeIntervalSince(lastAutoScrollAt) > 1.0 else { return }
            guard !textView.isTracking, !textView.isDragging, !textView.isDecelerating else { return }

            // UITextView.textStorage 非可选，这里只校验范围是否越界。
            let storage = textView.textStorage
            guard range.location >= 0, range.location + range.length <= storage.length else { return }

            let glyphRange = textView.layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var rect = textView.layoutManager.boundingRect(forGlyphRange: glyphRange, in: textView.textContainer)
            guard rect.height.isFinite, rect.height > 0 else { return }
            rect.origin.x += textView.textContainerInset.left
            rect.origin.y += textView.textContainerInset.top

            let visible = textView.bounds

            // 当前词已经离屏幕一屏多：说明用户自己翻到别处去看了（回看前文 / 往后翻），
            // 这时候跟着朗读把人拽回去最招人烦，直接不动。
            let distance: CGFloat
            if rect.maxY < visible.minY {
                distance = visible.minY - rect.maxY
            } else if rect.minY > visible.maxY {
                distance = rect.minY - visible.maxY
            } else {
                distance = 0
            }
            guard distance < visible.height * 1.1 else { return }

            // 中段留一段缓冲区：只要当前词还在这条带子里就不动，避免每个词都触发滚动、
            // 画面一直在「蹭」，人眼看着像闪烁。
            let margin = max(44, visible.height * 0.22)
            let needsScroll = rect.minY < visible.minY + margin || rect.maxY > visible.maxY - margin
            guard needsScroll else { return }

            let targetY = rect.midY - visible.height * 0.38
            let maxOffset = max(0, textView.contentSize.height - visible.height + textView.textContainerInset.bottom)
            let y = min(max(0, targetY), maxOffset)
            lastAutoScrollAt = Date()
            textView.setContentOffset(CGPoint(x: 0, y: y), animated: true)
        }

        // MARK: 点击

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let textView = textView else { return }
            let point = gesture.location(in: textView)
            let containerPoint = CGPoint(
                x: point.x - textView.textContainerInset.left,
                y: point.y - textView.textContainerInset.top
            )
            let index = textView.layoutManager.characterIndex(
                for: containerPoint,
                in: textView.textContainer,
                fractionOfDistanceBetweenInsertionPoints: nil
            )
            parent.onTapCharacter(index)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        // MARK: UITextViewDelegate / UIScrollViewDelegate

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            lastUserScroll = Date()
            // 用户一上手，立刻掐掉正在跑的自动滚动动画：否则动画会继续和手指抢偏移量，
            // 手感就是「拽不动」。
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            lastUserScroll = Date()
            if !decelerate { flushAfterInteraction() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            flushAfterInteraction()
        }

        /// 松手后把拖拽期间攒下的高亮一次性补上（不再跟滚动抢帧）。
        private func flushAfterInteraction() {
            guard let textView = textView else { return }
            lastUserScroll = Date()
            applyHighlights(to: textView, throttled: false)
        }

        // MARK: 工具

        private func clamped(_ range: NSRange?, length: Int) -> NSRange? {
            guard let range = range, range.location >= 0, range.length > 0 else { return nil }
            guard range.location < length else { return nil }
            let safeLength = min(range.length, length - range.location)
            guard safeLength > 0 else { return nil }
            return NSRange(location: range.location, length: safeLength)
        }

        private func isSame(_ left: NSRange?, _ right: NSRange?) -> Bool {
            switch (left, right) {
            case (nil, nil):
                return true
            case let (l?, r?):
                return l.location == r.location && l.length == r.length
            default:
                return false
            }
        }
    }
}