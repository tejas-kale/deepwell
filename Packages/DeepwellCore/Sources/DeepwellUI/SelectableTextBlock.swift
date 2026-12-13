import SwiftUI
import DeepwellModel
#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Visual style for a single text block in `MarkdownBody`.
struct TextBlockStyle: Equatable {
    let fontSize: CGFloat
    let isBold: Bool
    let isItalic: Bool
    let isSecondary: Bool
    let lineSpacing: CGFloat
    let linkTintIsText: Bool

    static let body = TextBlockStyle(fontSize: 17, isBold: false, isItalic: false, isSecondary: false, lineSpacing: 7, linkTintIsText: false)
    static let quote = TextBlockStyle(fontSize: 17, isBold: false, isItalic: true, isSecondary: true, lineSpacing: 7, linkTintIsText: false)
    static let caption = TextBlockStyle(fontSize: 12, isBold: false, isItalic: false, isSecondary: true, lineSpacing: 3, linkTintIsText: false)

    static func heading(_ level: Int) -> TextBlockStyle {
        let size: CGFloat = level == 1 ? 28 : level == 2 ? 22 : 19
        return TextBlockStyle(fontSize: size, isBold: true, isItalic: false, isSecondary: false, lineSpacing: 4, linkTintIsText: false)
    }

    var citationFontSize: CGFloat { max(10, round(fontSize * 0.65)) }
    var citationBaselineOffset: CGFloat { round(fontSize * 0.3) }

    func withNarrationLinks(_ active: Bool) -> TextBlockStyle {
        TextBlockStyle(fontSize: fontSize, isBold: isBold, isItalic: isItalic, isSecondary: isSecondary, lineSpacing: lineSpacing, linkTintIsText: active)
    }
}

private func nsRange(
    for runRange: Range<AttributedString.Index>,
    in attr: AttributedString,
    plain: String
) -> NSRange? {
    let lo = attr.characters.distance(from: attr.startIndex, to: runRange.lowerBound)
    let hi = attr.characters.distance(from: attr.startIndex, to: runRange.upperBound)
    guard lo >= 0, hi <= plain.count, hi > lo else { return nil }
    let sLo = plain.index(plain.startIndex, offsetBy: lo)
    let sHi = plain.index(plain.startIndex, offsetBy: hi)
    return NSRange(sLo..<sHi, in: plain)
}

private func listBadgeRanges(in attr: AttributedString, plain: String) -> [NSRange] {
    attr.runs.compactMap { run in
        guard run.font == MarkdownBody.listBadgeFont else { return nil }
        return nsRange(for: run.range, in: attr, plain: plain)
    }
}

private func citationRanges(in attr: AttributedString, plain: String, style: TextBlockStyle) -> [NSRange] {
    let expectedFont = MarkdownBody.citationFont(for: style)
    return attr.runs.compactMap { run in
        guard run.font == expectedFont else { return nil }
        return nsRange(for: run.range, in: attr, plain: plain)
    }
}

private func firstLineBaselineOffset(for rendered: NSAttributedString, width: CGFloat) -> CGFloat? {
    guard rendered.length > 0 else { return nil }
    let storage = NSTextStorage(attributedString: rendered)
    let layoutManager = NSLayoutManager()
    let containerWidth = width > 0 ? width : CGFloat.greatestFiniteMagnitude
    let container = NSTextContainer(size: CGSize(width: containerWidth, height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    layoutManager.addTextContainer(container)
    storage.addLayoutManager(layoutManager)
    layoutManager.ensureLayout(for: container)
    guard layoutManager.numberOfGlyphs > 0 else { return nil }
    let lineRect = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
    let glyphLocation = layoutManager.location(forGlyphAt: 0)
    return lineRect.minY + glyphLocation.y
}

#if canImport(UIKit)
/// Read-only, non-scrolling `UITextView` that supports native touch and Apple Pencil text selection
/// with custom "Highlight" and "Add Note" actions in the system edit menu.
struct SelectableTextBlock: UIViewRepresentable {
    let blockIndex: Int
    let attributed: AttributedString
    let style: TextBlockStyle
    let onHighlight: (AnnotationAnchor) -> Void
    let onAnnotate: (AnnotationAnchor) -> Void
    let onOpenURL: (URL) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.dataDetectorTypes = []
        tv.delegate = context.coordinator
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.required, for: .vertical)
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        context.coordinator.parent = self
        let rendered = Self.makeNSAttributedString(attributed, style: style)
        if tv.attributedText != rendered {
            let selected = tv.selectedRange
            tv.attributedText = rendered
            if selected.location != NSNotFound, selected.location + selected.length <= rendered.length {
                tv.selectedRange = selected
            }
        }
        tv.linkTextAttributes = [
            .foregroundColor: style.linkTintIsText ? UIColor(Ayu.text) : UIColor(Ayu.accent)
        ]
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0 else { return nil }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fitted.height))
    }

    static func makeNSAttributedString(_ attr: AttributedString, style: TextBlockStyle) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attr)
        let fullRange = NSRange(location: 0, length: mutable.length)
        guard fullRange.length > 0 else { return mutable }

        let baseFont = serifFont(size: style.fontSize, bold: style.isBold, italic: style.isItalic)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = style.lineSpacing

        mutable.addAttribute(.paragraphStyle, value: paragraph, range: fullRange)
        // Bridge SwiftUI `backgroundColor` runs (saved highlights, Example badges, and narration tints) into native UIKit attributes.
        let plain = String(attr.characters)
        for run in attr.runs {
            guard let bg = run.backgroundColor, let nsRange = nsRange(for: run.range, in: attr, plain: plain) else { continue }
            mutable.addAttribute(.backgroundColor, value: UIColor(bg), range: nsRange)
        }
        mutable.enumerateAttribute(.font, in: fullRange) { value, range, _ in
            if let existing = value as? UIFont {
                let traits = existing.fontDescriptor.symbolicTraits
                let isMono = traits.contains(.traitMonoSpace)
                if isMono {
                    mutable.addAttribute(.font, value: UIFont.monospacedSystemFont(ofSize: max(13, style.fontSize - 2), weight: .regular), range: range)
                } else {
                    let bold = style.isBold || traits.contains(.traitBold)
                    let italic = style.isItalic || traits.contains(.traitItalic)
                    mutable.addAttribute(.font, value: serifFont(size: style.fontSize, bold: bold, italic: italic), range: range)
                }
            } else {
                mutable.addAttribute(.font, value: baseFont, range: range)
            }
        }
        let badgeFont = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .semibold)
        for range in listBadgeRanges(in: attr, plain: plain) {
            mutable.addAttribute(.font, value: badgeFont, range: range)
        }
        let citationFont = UIFont.systemFont(ofSize: style.citationFontSize, weight: .medium)
        for range in citationRanges(in: attr, plain: plain, style: style) {
            mutable.addAttribute(.font, value: citationFont, range: range)
            mutable.addAttribute(.baselineOffset, value: style.citationBaselineOffset, range: range)
        }
        mutable.enumerateAttribute(.foregroundColor, in: fullRange) { value, range, _ in
            if value == nil {
                mutable.addAttribute(.foregroundColor, value: style.isSecondary ? UIColor.secondaryLabel : UIColor(Ayu.text), range: range)
            }
        }
        return mutable
    }

    static func firstBaselineOffset(for attr: AttributedString, style: TextBlockStyle, width: CGFloat) -> CGFloat {
        let rendered = makeNSAttributedString(attr, style: style)
        return firstLineBaselineOffset(for: rendered, width: width)
            ?? serifFont(size: style.fontSize, bold: style.isBold, italic: style.isItalic).ascender
    }

    private static func serifFont(size: CGFloat, bold: Bool, italic: Bool) -> UIFont {
        var traits: UIFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        let base = UIFont.systemFont(ofSize: size).fontDescriptor
        let serif = base.withDesign(.serif) ?? base
        let styled = serif.withSymbolicTraits(traits) ?? serif
        return UIFont(descriptor: styled, size: size)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: SelectableTextBlock
        init(parent: SelectableTextBlock) { self.parent = parent }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard range.length > 0,
                  let text = textView.text,
                  let anchor = AnnotationTextRange.anchor(blockIndex: parent.blockIndex, utf16Range: range, in: text) else {
                return UIMenu(children: suggestedActions)
            }
            let highlight = UIAction(title: "Highlight", image: UIImage(systemName: "highlighter")) { [weak self, weak textView] _ in
                self?.parent.onHighlight(anchor)
                textView?.selectedTextRange = nil
            }
            let addNote = UIAction(title: "Add Note", image: UIImage(systemName: "note.text.badge.plus")) { [weak self, weak textView] _ in
                self?.parent.onAnnotate(anchor)
                textView?.selectedTextRange = nil
            }
            return UIMenu(children: [highlight, addNote] + suggestedActions)
        }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            if case .link(let url) = textItem.content {
                if url.scheme == NarrationMark.scheme || url.scheme == AnnotationBlockMark.scheme || ArticleBlocks.sectionFragment(in: url) != nil {
                    return UIAction { [weak self] _ in
                        _ = self?.parent.onOpenURL(url)
                    }
                }
            }
            return defaultAction
        }
    }
}

#elseif os(macOS)
/// Read-only, non-scrolling `NSTextView` that supports native text selection with "Highlight" and "Add Note…"
/// in the context menu.
struct SelectableTextBlock: NSViewRepresentable {
    let blockIndex: Int
    let attributed: AttributedString
    let style: TextBlockStyle
    let onHighlight: (AnnotationAnchor) -> Void
    let onAnnotate: (AnnotationAnchor) -> Void
    let onOpenURL: (URL) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NonScrollingTextView {
        let tv = NonScrollingTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = false
        tv.isHorizontallyResizable = false
        tv.isVerticallyResizable = false
        tv.delegate = context.coordinator
        return tv
    }

    func updateNSView(_ tv: NonScrollingTextView, context: Context) {
        context.coordinator.parent = self
        let rendered = Self.makeNSAttributedString(attributed, style: style)
        if tv.attributedString() != rendered {
            let selected = tv.selectedRange()
            tv.textStorage?.setAttributedString(rendered)
            if selected.location != NSNotFound, selected.location + selected.length <= rendered.length {
                tv.setSelectedRange(selected)
            }
        }
        tv.linkTextAttributes = [
            .foregroundColor: style.linkTintIsText ? NSColor(Ayu.text) : NSColor(Ayu.accent),
            .cursor: NSCursor.pointingHand
        ]
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NonScrollingTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? nsView.bounds.width
        guard width > 0, let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let rect = layout.usedRect(for: container)
        return CGSize(width: width, height: ceil(max(rect.height, 1)))
    }

    static func makeNSAttributedString(_ attr: AttributedString, style: TextBlockStyle) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attr)
        let fullRange = NSRange(location: 0, length: mutable.length)
        guard fullRange.length > 0 else { return mutable }

        let baseFont = serifFont(size: style.fontSize, bold: style.isBold, italic: style.isItalic)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = style.lineSpacing

        mutable.addAttribute(.paragraphStyle, value: paragraph, range: fullRange)
        // Bridge SwiftUI `backgroundColor` runs (saved highlights, Example badges, and narration tints) into native AppKit attributes.
        let plain = String(attr.characters)
        for run in attr.runs {
            guard let bg = run.backgroundColor, let nsRange = nsRange(for: run.range, in: attr, plain: plain) else { continue }
            mutable.addAttribute(.backgroundColor, value: NSColor(bg), range: nsRange)
        }
        mutable.enumerateAttribute(.font, in: fullRange) { value, range, _ in
            if let existing = value as? NSFont {
                let traits = existing.fontDescriptor.symbolicTraits
                if traits.contains(.monoSpace) {
                    mutable.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: max(12, style.fontSize - 2), weight: .regular), range: range)
                } else {
                    let bold = style.isBold || traits.contains(.bold)
                    let italic = style.isItalic || traits.contains(.italic)
                    mutable.addAttribute(.font, value: serifFont(size: style.fontSize, bold: bold, italic: italic), range: range)
                }
            } else {
                mutable.addAttribute(.font, value: baseFont, range: range)
            }
        }
        let badgeFont = NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .semibold)
        for range in listBadgeRanges(in: attr, plain: plain) {
            mutable.addAttribute(.font, value: badgeFont, range: range)
        }
        let citationFont = NSFont.systemFont(ofSize: style.citationFontSize, weight: .medium)
        for range in citationRanges(in: attr, plain: plain, style: style) {
            mutable.addAttribute(.font, value: citationFont, range: range)
            mutable.addAttribute(.baselineOffset, value: style.citationBaselineOffset, range: range)
        }
        mutable.enumerateAttribute(.foregroundColor, in: fullRange) { value, range, _ in
            if value == nil {
                mutable.addAttribute(.foregroundColor, value: style.isSecondary ? NSColor.secondaryLabelColor : NSColor(Ayu.text), range: range)
            }
        }
        return mutable
    }

    static func firstBaselineOffset(for attr: AttributedString, style: TextBlockStyle, width: CGFloat) -> CGFloat {
        let rendered = makeNSAttributedString(attr, style: style)
        if let offset = firstLineBaselineOffset(for: rendered, width: width) {
            return offset
        }
        let font = serifFont(size: style.fontSize, bold: style.isBold, italic: style.isItalic)
        return NSLayoutManager().defaultBaselineOffset(for: font)
    }

    private static func serifFont(size: CGFloat, bold: Bool, italic: Bool) -> NSFont {
        var traits: NSFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        let base = NSFont.systemFont(ofSize: size).fontDescriptor
        let serif = base.withDesign(.serif) ?? base
        let styled = serif.withSymbolicTraits(traits)
        return NSFont(descriptor: styled, size: size) ?? NSFont.systemFont(ofSize: size)
    }

    final class NonScrollingTextView: NSTextView {
        override func scrollWheel(with event: NSEvent) {
            nextResponder?.scrollWheel(with: event)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SelectableTextBlock
        private var pendingAnchor: AnnotationAnchor?
        private weak var activeTextView: NSTextView?

        init(parent: SelectableTextBlock) { self.parent = parent }

        func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
            let selected = view.selectedRange()
            guard selected.length > 0,
                  let anchor = AnnotationTextRange.anchor(blockIndex: parent.blockIndex, utf16Range: selected, in: view.string) else {
                return menu
            }
            pendingAnchor = anchor
            activeTextView = view

            let highlightItem = NSMenuItem(title: "Highlight", action: #selector(handleHighlight), keyEquivalent: "")
            highlightItem.target = self
            let noteItem = NSMenuItem(title: "Add Note…", action: #selector(handleAnnotate), keyEquivalent: "")
            noteItem.target = self

            menu.insertItem(NSMenuItem.separator(), at: 0)
            menu.insertItem(noteItem, at: 0)
            menu.insertItem(highlightItem, at: 0)
            return menu
        }

        @objc private func handleHighlight() {
            guard let anchor = pendingAnchor else { return }
            parent.onHighlight(anchor)
            activeTextView?.setSelectedRange(NSRange(location: 0, length: 0))
            pendingAnchor = nil
        }

        @objc private func handleAnnotate() {
            guard let anchor = pendingAnchor else { return }
            parent.onAnnotate(anchor)
            activeTextView?.setSelectedRange(NSRange(location: 0, length: 0))
            pendingAnchor = nil
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url: URL? = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
            guard let url else { return false }
            return parent.onOpenURL(url)
        }
    }
}
#endif
