import SwiftUI
import UIKit

// MARK: - 正文视图

/// 正文显示：UIKit `UITextView` 包装。
///
/// 用 UIKit 而不是纯 SwiftUI Text 的原因：
/// 1. 需要「点到哪个字就从哪个字读」——必须能拿到字符索引（layoutManager 命中测试）；
/// 2. 朗读回调每秒会推几次逐词 range，只改属性、不重建视图，才不卡；
/// 3. 自动滚动跟随需要一个可控的 contentOffset。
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
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 20, bottom: 170, right: 20)
        textView.textContainer.lineFragmentPadding = 0
        textView.delegate = context.coordinator

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.numberOfTapsRequired = 1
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

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ChapterTextView
        weak var textView: UITextView?

        private var renderedText: String = ""
        private var renderedStyleKey: String = ""
        private var appliedSegment: NSRange?
        private var appliedWord: NSRange?
        private var lastUserScroll: Date = .distantPast
        private var lastAutoScrollAt: Date = .distantPast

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
            }

            applyHighlights(to: textView)

            if parent.autoFollow, let word = parent.wordRange {
                scrollToMakeVisible(range: word, in: textView)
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

        private func applyHighlights(to textView: UITextView) {
            // UITextView.textStorage 是非可选属性（NSTextStorage），不能用 guard let 绑定。
            let storage = textView.textStorage
            let palette = ReaderPalette.make(highContrast: parent.highContrast)
            let length = storage.length
            let newSegment = clamped(parent.segmentRange, length: length)
            let newWord = clamped(parent.wordRange, length: length)

            guard !isSame(appliedSegment, newSegment) || !isSame(appliedWord, newWord) else { return }

            storage.beginEditing()

            // 先清掉上一次的两层高亮，再把新的按「句 → 词」顺序叠回去，
            // 否则词高亮移动时会在句子底色上留下白洞。
            if let oldWord = appliedWord {
                storage.removeAttribute(.backgroundColor, range: oldWord)
                storage.addAttribute(.foregroundColor, value: palette.uiText, range: oldWord)
            }
            if let oldSegment = appliedSegment {
                storage.removeAttribute(.backgroundColor, range: oldSegment)
            }
            if let segment = newSegment {
                storage.addAttribute(.backgroundColor, value: palette.uiSegmentHighlight, range: segment)
            }
            if let word = newWord {
                storage.addAttribute(.backgroundColor, value: palette.uiWordHighlight, range: word)
                storage.addAttribute(.foregroundColor, value: palette.uiWordText, range: word)
            }

            storage.endEditing()

            appliedSegment = newSegment
            appliedWord = newWord
        }

        // MARK: 滚动

        private func scrollToMakeVisible(range: NSRange, in textView: UITextView) {
            guard Date().timeIntervalSince(lastUserScroll) > 3.0 else { return }
            guard Date().timeIntervalSince(lastAutoScrollAt) > 0.45 else { return }
            // UITextView.textStorage 非可选，这里只校验范围是否越界。
            let storage = textView.textStorage
            guard range.location + range.length <= storage.length else { return }

            let glyphRange = textView.layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var rect = textView.layoutManager.boundingRect(forGlyphRange: glyphRange, in: textView.textContainer)
            guard rect.height.isFinite, rect.height > 0 else { return }
            rect.origin.x += textView.textContainerInset.left
            rect.origin.y += textView.textContainerInset.top

            let visible = textView.bounds
            let margin: CGFloat = 36
            let needsScroll = rect.minY < visible.minY + margin || rect.maxY > visible.maxY - margin
            guard needsScroll else { return }

            let targetY = rect.midY - visible.height * 0.36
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

        // MARK: UITextViewDelegate / UIScrollViewDelegate

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            lastUserScroll = Date()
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