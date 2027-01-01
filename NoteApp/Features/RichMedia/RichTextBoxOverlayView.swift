import SwiftUI
import UIKit
import Observation

// MARK: - Supported Rich Text Font Families

public enum RichTextFontFamily: String, CaseIterable, Identifiable, Sendable {
    case system
    case serif
    case rounded
    case monospaced
    case handwriting

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "系统黑体"
        case .serif: return "优雅衬线"
        case .rounded: return "圆润体"
        case .monospaced: return "等宽代码"
        case .handwriting: return "手写体"
        }
    }

    public func makeFont(size: CGFloat, traits: UIFontDescriptor.SymbolicTraits = []) -> UIFont {
        let baseDescriptor: UIFontDescriptor
        switch self {
        case .system:
            baseDescriptor = UIFont.systemFont(ofSize: size).fontDescriptor
        case .serif:
            baseDescriptor = UIFont.systemFont(ofSize: size).fontDescriptor.withDesign(.serif)
                ?? UIFont(name: "Georgia", size: size)?.fontDescriptor
                ?? UIFont.systemFont(ofSize: size).fontDescriptor
        case .rounded:
            baseDescriptor = UIFont.systemFont(ofSize: size).fontDescriptor.withDesign(.rounded)
                ?? UIFont.systemFont(ofSize: size).fontDescriptor
        case .monospaced:
            baseDescriptor = UIFont.monospacedSystemFont(ofSize: size, weight: .regular).fontDescriptor
        case .handwriting:
            baseDescriptor = UIFont(name: "Noteworthy-Light", size: size)?.fontDescriptor
                ?? UIFont(name: "MarkerFelt-Thin", size: size)?.fontDescriptor
                ?? UIFont.systemFont(ofSize: size).fontDescriptor
        }

        let desiredTraits = traits.intersection([.traitBold, .traitItalic])
        if !desiredTraits.isEmpty, let combined = baseDescriptor.withSymbolicTraits(desiredTraits) {
            return UIFont(descriptor: combined, size: size)
        }
        return UIFont(descriptor: baseDescriptor, size: size)
    }

    public static func detect(from font: UIFont) -> RichTextFontFamily {
        let name = font.fontName.lowercased()
        let family = font.familyName.lowercased()
        if name.contains("noteworthy") || name.contains("marker") { return .handwriting }
        if name.contains("mono") || font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) { return .monospaced }
        if name.contains("rounded") { return .rounded }
        if name.contains("serif") || name.contains("georgia") || family.contains("song") || family.contains("times") {
            return .serif
        }
        return .system
    }
}

// MARK: - Rich Text Imperative Formatting Controller

/// Drives a live UIKit `UITextView` with full `NSAttributedString` rich-text formatting:
/// font family, font size, bold, italic, underline, strikethrough, foreground & highlight colors,
/// bulleted & numbered lists with hanging indents, paragraph alignment, and external/internal hyperlinks.
@MainActor
@Observable
public final class RichTextEditorController {
    public weak var textView: UITextView?

    // Live selection attributes mirrored for SwiftUI toolbar state
    public var fontFamily: RichTextFontFamily = .system
    public var fontSize: CGFloat = 18
    public var isBold: Bool = false
    public var isItalic: Bool = false
    public var isUnderline: Bool = false
    public var isStrikethrough: Bool = false
    public var textColorHex: String = "#1C2029"
    public var highlightColorHex: String? = nil
    public var textAlignment: NSTextAlignment = .left
    public var hasLinkAtSelection: Bool = false
    public var selectedPlainText: String = ""

    public var onAttributedTextChanged: ((NSAttributedString) -> Void)?
    public var onTapLink: ((URL) -> Void)?

    private static let numberedListRegex = try? NSRegularExpression(pattern: #"^\d+\.\s+"#)

    public init() {}

    /// Safely clamps an `NSRange` (handling `NSNotFound` or transient IME/Scribble out-of-bounds ranges)
    /// so `NSString.paragraphRange(for:)` and `NSTextStorage` mutations can never raise `NSRangeException`.
    private func clampedRange(_ range: NSRange, maxLength: Int) -> NSRange {
        let safeMax = max(0, maxLength)
        guard range.location != NSNotFound else {
            return NSRange(location: safeMax, length: 0)
        }
        let loc = max(0, min(safeMax, range.location))
        let len = max(0, min(safeMax - loc, range.length))
        return NSRange(location: loc, length: len)
    }

    // MARK: - Selection Inspection

    public func syncToolbarStateFromSelection() {
        guard let textView else { return }
        let storage = textView.textStorage
        let sel = clampedRange(textView.selectedRange, maxLength: storage.length)

        let nextSelectedPlain: String
        if sel.length > 0 && sel.location + sel.length <= storage.length {
            nextSelectedPlain = (storage.string as NSString).substring(with: sel)
        } else {
            nextSelectedPlain = ""
        }
        if selectedPlainText != nextSelectedPlain {
            selectedPlainText = nextSelectedPlain
        }

        let attrs: [NSAttributedString.Key: Any]
        if sel.length > 0, sel.location < storage.length {
            attrs = storage.attributes(at: sel.location, effectiveRange: nil)
        } else if sel.location > 0, sel.location - 1 < storage.length {
            attrs = textView.typingAttributes.isEmpty
                ? storage.attributes(at: sel.location - 1, effectiveRange: nil)
                : textView.typingAttributes
        } else {
            attrs = textView.typingAttributes
        }

        if let font = attrs[.font] as? UIFont {
            let nextSize = max(12, min(48, round(font.pointSize)))
            if fontSize != nextSize { fontSize = nextSize }
            let nextFamily = RichTextFontFamily.detect(from: font)
            if fontFamily != nextFamily { fontFamily = nextFamily }
            let traits = font.fontDescriptor.symbolicTraits
            let nextBold = traits.contains(.traitBold)
            if isBold != nextBold { isBold = nextBold }
            let nextItalic = traits.contains(.traitItalic)
            if isItalic != nextItalic { isItalic = nextItalic }
        }

        let nextUnderline = ((attrs[.underlineStyle] as? Int) ?? 0) != 0
        if isUnderline != nextUnderline { isUnderline = nextUnderline }

        let nextStrike = ((attrs[.strikethroughStyle] as? Int) ?? 0) != 0
        if isStrikethrough != nextStrike { isStrikethrough = nextStrike }

        if let fg = attrs[.foregroundColor] as? UIColor {
            let nextHex = fg.toHexString()
            if textColorHex != nextHex { textColorHex = nextHex }
        }

        let nextHighlight: String? = {
            if let bg = attrs[.backgroundColor] as? UIColor, bg != .clear {
                return bg.toHexString()
            }
            return nil
        }()
        if highlightColorHex != nextHighlight { highlightColorHex = nextHighlight }

        let nextAlignment: NSTextAlignment = (attrs[.paragraphStyle] as? NSParagraphStyle)?.alignment ?? .left
        if textAlignment != nextAlignment { textAlignment = nextAlignment }

        let nextHasLink = (attrs[.link] != nil)
        if hasLinkAtSelection != nextHasLink { hasLinkAtSelection = nextHasLink }
    }

    // MARK: - Font, Size & Traits

    public func setFontFamily(_ family: RichTextFontFamily) {
        fontFamily = family
        applyFontTransformation { currentFont in
            let existingTraits = currentFont.fontDescriptor.symbolicTraits.intersection([.traitBold, .traitItalic])
            return family.makeFont(size: currentFont.pointSize, traits: existingTraits)
        }
    }

    public func setFontSize(_ newSize: CGFloat) {
        let clamped = max(12, min(48, round(newSize)))
        fontSize = clamped
        applyFontTransformation { currentFont in
            let detected = RichTextFontFamily.detect(from: currentFont)
            let existingTraits = currentFont.fontDescriptor.symbolicTraits.intersection([.traitBold, .traitItalic])
            return detected.makeFont(size: clamped, traits: existingTraits)
        }
    }

    public func toggleBold() {
        let targetBold = !isBold
        isBold = targetBold
        applyFontTransformation { currentFont in
            var traits = currentFont.fontDescriptor.symbolicTraits.intersection([.traitBold, .traitItalic])
            if targetBold {
                traits.insert(.traitBold)
            } else {
                traits.remove(.traitBold)
            }
            let family = RichTextFontFamily.detect(from: currentFont)
            return family.makeFont(size: currentFont.pointSize, traits: traits)
        }
    }

    public func toggleItalic() {
        let targetItalic = !isItalic
        isItalic = targetItalic
        applyFontTransformation { currentFont in
            var traits = currentFont.fontDescriptor.symbolicTraits.intersection([.traitBold, .traitItalic])
            if targetItalic {
                traits.insert(.traitItalic)
            } else {
                traits.remove(.traitItalic)
            }
            let family = RichTextFontFamily.detect(from: currentFont)
            return family.makeFont(size: currentFont.pointSize, traits: traits)
        }
    }

    private func applyFontTransformation(_ transform: (UIFont) -> UIFont) {
        guard let textView else { return }
        let storage = textView.textStorage
        let range = clampedRange(textView.selectedRange, maxLength: storage.length)

        if range.length > 0 {
            storage.beginEditing()
            storage.enumerateAttribute(.font, in: range, options: []) { value, subRange, _ in
                let baseFont = (value as? UIFont) ?? fontFamily.makeFont(size: fontSize)
                storage.addAttribute(.font, value: transform(baseFont), range: subRange)
            }
            storage.endEditing()
            notifyTextChanged()
        } else {
            var typing = textView.typingAttributes
            let current = (typing[.font] as? UIFont) ?? fontFamily.makeFont(size: fontSize)
            typing[.font] = transform(current)
            textView.typingAttributes = typing
        }
        syncToolbarStateFromSelection()
    }

    // MARK: - Underline, Strikethrough, Text Color & Highlight

    public func toggleUnderline() {
        let next = !isUnderline
        isUnderline = next
        applyAttribute(.underlineStyle, value: next ? NSUnderlineStyle.single.rawValue : nil)
    }

    public func toggleStrikethrough() {
        let next = !isStrikethrough
        isStrikethrough = next
        applyAttribute(.strikethroughStyle, value: next ? NSUnderlineStyle.single.rawValue : nil)
    }

    public func setTextColor(hex: String) {
        textColorHex = hex
        applyAttribute(.foregroundColor, value: UIColor(hex: hex))
    }

    public func setHighlightColor(hex: String?) {
        highlightColorHex = hex
        if let hex {
            applyAttribute(.backgroundColor, value: UIColor(hex: hex).withAlphaComponent(0.45))
        } else {
            applyAttribute(.backgroundColor, value: nil)
        }
    }

    private func applyAttribute(_ key: NSAttributedString.Key, value: Any?) {
        guard let textView else { return }
        let storage = textView.textStorage
        let range = clampedRange(textView.selectedRange, maxLength: storage.length)

        if range.length > 0 {
            storage.beginEditing()
            if let value {
                storage.addAttribute(key, value: value, range: range)
            } else {
                storage.removeAttribute(key, range: range)
            }
            storage.endEditing()
            notifyTextChanged()
        } else {
            var typing = textView.typingAttributes
            if let value {
                typing[key] = value
            } else {
                typing.removeValue(forKey: key)
            }
            textView.typingAttributes = typing
        }
        syncToolbarStateFromSelection()
    }

    // MARK: - Paragraph Alignment

    public func setAlignment(_ alignment: NSTextAlignment) {
        guard let textView else { return }
        textAlignment = alignment
        let storage = textView.textStorage
        let nsString = storage.string as NSString
        let safeSel = clampedRange(textView.selectedRange, maxLength: nsString.length)
        let targetRange = nsString.paragraphRange(for: safeSel)

        if targetRange.length > 0 {
            storage.beginEditing()
            storage.enumerateAttribute(.paragraphStyle, in: targetRange, options: []) { value, subRange, _ in
                let mutable = ((value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
                mutable.alignment = alignment
                storage.addAttribute(.paragraphStyle, value: mutable, range: subRange)
            }
            storage.endEditing()
            notifyTextChanged()
        }

        var typing = textView.typingAttributes
        let mutable = ((typing[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        mutable.alignment = alignment
        typing[.paragraphStyle] = mutable
        textView.typingAttributes = typing
        syncToolbarStateFromSelection()
    }

    // MARK: - Bullet & Numbered Lists

    public func toggleBulletList() {
        toggleList(numbered: false)
    }

    public func toggleNumberedList() {
        toggleList(numbered: true)
    }

    private func toggleList(numbered: Bool) {
        guard let textView else { return }
        let storage = textView.textStorage
        let originalSelection = clampedRange(textView.selectedRange, maxLength: storage.length)

        if storage.length == 0 {
            let prefix = numbered ? "1. " : "• "
            let attrs = listParagraphAttributes(base: textView.typingAttributes, indented: true)
            storage.insert(NSAttributedString(string: prefix, attributes: attrs), at: 0)
            textView.selectedRange = NSRange(location: prefix.utf16.count, length: 0)
            textView.typingAttributes = attrs
            notifyTextChanged()
            syncToolbarStateFromSelection()
            return
        }

        let nsText = storage.string as NSString
        let paragraphBounds = nsText.paragraphRange(for: originalSelection)

        var lineRanges: [NSRange] = []
        var cursor = paragraphBounds.location
        let upperBound = paragraphBounds.location + paragraphBounds.length
        while cursor < upperBound {
            let lineRange = nsText.paragraphRange(for: NSRange(location: cursor, length: 0))
            lineRanges.append(lineRange)
            let nextCursor = lineRange.location + lineRange.length
            if nextCursor <= cursor { break }
            cursor = nextCursor
        }
        if lineRanges.isEmpty {
            lineRanges.append(paragraphBounds)
        }

        let bulletPrefix = "• "
        let numberRegex = Self.numberedListRegex

        // Determine if all lines already match the requested list style (if so, strip prefixes)
        let allAlreadyMatch = lineRanges.allSatisfy { range in
            let lineText = nsText.substring(with: range)
            if numbered {
                return numberRegex?.firstMatch(in: lineText, range: NSRange(location: 0, length: (lineText as NSString).length)) != nil
            } else {
                return lineText.hasPrefix(bulletPrefix)
            }
        }

        storage.beginEditing()
        var totalDelta = 0
        for (idx, originalLineRange) in lineRanges.enumerated() {
            let shiftedLoc = originalLineRange.location + totalDelta
            let currentText = storage.string as NSString
            let currentLineRange = NSRange(location: shiftedLoc, length: min(originalLineRange.length, currentText.length - shiftedLoc))
            let lineStr = currentText.substring(with: currentLineRange)

            // Strip any existing bullet or number prefix first
            var existingPrefixLen = 0
            if lineStr.hasPrefix(bulletPrefix) {
                existingPrefixLen = (bulletPrefix as NSString).length
            } else if let match = numberRegex?.firstMatch(in: lineStr, range: NSRange(location: 0, length: (lineStr as NSString).length)) {
                existingPrefixLen = match.range.length
            }

            let baseAttrs: [NSAttributedString.Key: Any] = (shiftedLoc < storage.length)
                ? storage.attributes(at: shiftedLoc, effectiveRange: nil)
                : textView.typingAttributes

            if existingPrefixLen > 0 {
                storage.deleteCharacters(in: NSRange(location: shiftedLoc, length: existingPrefixLen))
                totalDelta -= existingPrefixLen
            }

            if !allAlreadyMatch {
                let newPrefix = numbered ? "\(idx + 1). " : bulletPrefix
                let prefixAttrs = listParagraphAttributes(base: baseAttrs, indented: true)
                storage.insert(NSAttributedString(string: newPrefix, attributes: prefixAttrs), at: shiftedLoc)
                totalDelta += (newPrefix as NSString).length

                let updatedLen = max(0, currentLineRange.length - existingPrefixLen + (newPrefix as NSString).length)
                let updatedRange = NSRange(location: shiftedLoc, length: min(updatedLen, storage.length - shiftedLoc))
                if let pStyle = prefixAttrs[.paragraphStyle] {
                    storage.addAttribute(.paragraphStyle, value: pStyle, range: updatedRange)
                }
            } else {
                let updatedLen = max(0, currentLineRange.length - existingPrefixLen)
                let updatedRange = NSRange(location: shiftedLoc, length: min(updatedLen, storage.length - shiftedLoc))
                let plainAttrs = listParagraphAttributes(base: baseAttrs, indented: false)
                if let pStyle = plainAttrs[.paragraphStyle] {
                    storage.addAttribute(.paragraphStyle, value: pStyle, range: updatedRange)
                }
            }
        }
        storage.endEditing()

        let newSelectionLoc = max(0, min(storage.length, originalSelection.location + totalDelta))
        textView.selectedRange = NSRange(location: newSelectionLoc, length: 0)
        notifyTextChanged()
        syncToolbarStateFromSelection()
    }

    private func listParagraphAttributes(base: [NSAttributedString.Key: Any], indented: Bool) -> [NSAttributedString.Key: Any] {
        var copy = base
        let style = ((base[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.paragraphSpacing = indented ? 5 : 4
        style.firstLineHeadIndent = indented ? 4 : 0
        style.headIndent = indented ? 24 : 0
        copy[.paragraphStyle] = style
        if copy[.font] == nil {
            copy[.font] = fontFamily.makeFont(size: fontSize)
        }
        if copy[.foregroundColor] == nil {
            copy[.foregroundColor] = UIColor(hex: textColorHex)
        }
        return copy
    }

    // MARK: - Hyperlinks (External URLs & Internal Page Deep Links)

    public func insertHyperlink(url: URL, displayText: String) {
        guard let textView else { return }
        let label = displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? url.absoluteString
            : displayText

        let storage = textView.textStorage
        let sel = clampedRange(textView.selectedRange, maxLength: storage.length)

        var linkAttrs = textView.typingAttributes
        if sel.length > 0 && sel.location < storage.length {
            linkAttrs = storage.attributes(at: sel.location, effectiveRange: nil)
        }
        if linkAttrs[.font] == nil {
            linkAttrs[.font] = fontFamily.makeFont(size: fontSize)
        }
        linkAttrs[.link] = url
        linkAttrs[.foregroundColor] = UIColor.systemBlue
        linkAttrs[.underlineStyle] = NSUnderlineStyle.single.rawValue

        var trailingAttrs = linkAttrs
        trailingAttrs.removeValue(forKey: .link)
        trailingAttrs.removeValue(forKey: .underlineStyle)
        trailingAttrs[.foregroundColor] = UIColor(hex: textColorHex)

        let insertion = NSMutableAttributedString(string: label, attributes: linkAttrs)
        insertion.append(NSAttributedString(string: " ", attributes: trailingAttrs))

        storage.beginEditing()
        storage.replaceCharacters(in: sel, with: insertion)
        storage.endEditing()

        let caretPos = min(storage.length, sel.location + insertion.length)
        textView.selectedRange = NSRange(location: caretPos, length: 0)
        textView.typingAttributes = trailingAttrs

        notifyTextChanged()
        syncToolbarStateFromSelection()
    }

    public func removeHyperlink() {
        guard let textView else { return }
        let storage = textView.textStorage
        guard storage.length > 0 else { return }
        var targetRange = clampedRange(textView.selectedRange, maxLength: storage.length)

        if targetRange.length == 0 {
            let probe = max(0, min(storage.length - 1, targetRange.location > 0 ? targetRange.location - 1 : 0))
            var effective = NSRange(location: 0, length: 0)
            if storage.attribute(.link, at: probe, effectiveRange: &effective) != nil {
                targetRange = clampedRange(effective, maxLength: storage.length)
            } else {
                return
            }
        }

        storage.beginEditing()
        storage.removeAttribute(.link, range: targetRange)
        storage.removeAttribute(.underlineStyle, range: targetRange)
        storage.addAttribute(.foregroundColor, value: UIColor(hex: textColorHex), range: targetRange)
        storage.endEditing()

        notifyTextChanged()
        syncToolbarStateFromSelection()
    }

    public func currentAttributedString() -> NSAttributedString {
        guard let textView else { return NSAttributedString() }
        return NSAttributedString(attributedString: textView.attributedText)
    }

    private func notifyTextChanged() {
        guard let textView else { return }
        onAttributedTextChanged?(NSAttributedString(attributedString: textView.attributedText))
    }
}

// MARK: - UIKit UITextView SwiftUI Bridge

public struct RichTextUITextViewRepresentable: UIViewRepresentable {
    public let initialAttributedString: NSAttributedString
    public let controller: RichTextEditorController
    public let cardBackgroundHex: String?
    public let autoFocus: Bool

    public init(
        initialAttributedString: NSAttributedString,
        controller: RichTextEditorController,
        cardBackgroundHex: String?,
        autoFocus: Bool = true
    ) {
        self.initialAttributedString = initialAttributedString
        self.controller = controller
        self.cardBackgroundHex = cardBackgroundHex
        self.autoFocus = autoFocus
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    public func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.delegate = context.coordinator
        textView.backgroundColor = .clear
        textView.allowsEditingTextAttributes = true
        textView.isScrollEnabled = true
        textView.alwaysBounceVertical = true
        textView.textContainerInset = UIEdgeInsets(top: 14, left: 14, bottom: 18, right: 14)
        textView.linkTextAttributes = [
            .foregroundColor: UIColor.systemBlue,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
        textView.attributedText = initialAttributedString

        if initialAttributedString.length == 0 {
            let isDarkBg = cardBackgroundHex.map { UIColor(hex: $0).isDarkTone } ?? false
            textView.typingAttributes = [
                .font: UIFont.systemFont(ofSize: 18, weight: .regular),
                .foregroundColor: isDarkBg ? UIColor.white : UIColor(hex: "#1C2029")
            ]
        }

        controller.textView = textView

        Task { @MainActor in
            controller.syncToolbarStateFromSelection()
            if autoFocus, textView.window != nil {
                textView.becomeFirstResponder()
                let end = textView.textStorage.length
                textView.selectedRange = NSRange(location: end, length: 0)
            }
        }
        return textView
    }

    public func updateUIView(_ uiView: UITextView, context: Context) {
        controller.textView = uiView
    }

    @MainActor
    public final class Coordinator: NSObject, UITextViewDelegate {
        let controller: RichTextEditorController

        init(controller: RichTextEditorController) {
            self.controller = controller
        }

        public func textViewDidChange(_ textView: UITextView) {
            controller.onAttributedTextChanged?(NSAttributedString(attributedString: textView.attributedText))
            controller.syncToolbarStateFromSelection()
        }

        public func textViewDidChangeSelection(_ textView: UITextView) {
            controller.syncToolbarStateFromSelection()
        }

        public func textView(
            _ textView: UITextView,
            primaryActionFor textItem: UITextItem,
            defaultAction: UIAction
        ) -> UIAction? {
            if case .link(let url) = textItem.content {
                return UIAction { [weak self] _ in
                    self?.controller.onTapLink?(url)
                }
            }
            return defaultAction
        }
    }
}

private extension UIColor {
    var isDarkTone: Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return (0.299 * r + 0.587 * g + 0.114 * b) < 0.45
    }
}
