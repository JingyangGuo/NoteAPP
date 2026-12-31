import SwiftUI
import UIKit

/// Complete docked Rich Text Editor card + `NSAttributedString` Formatting Toolbar
/// supporting fonts, sizes, bold, italic, underline, strikethrough, text colors,
/// background highlights, bullet/numbered lists, alignments, card fill, and hyperlinks.
public struct RichTextFormattingBar: View {
    public let element: RichTextElement
    public let currentNotebookID: UUID?
    public var externalCommitToken: UUID = UUID()
    public let onCommit: (RichTextElement) -> Void
    public let onDelete: () -> Void
    public let onCancel: () -> Void
    public let onTapLink: (URL) -> Void

    @State private var controller = RichTextEditorController()
    @State private var draftAttributed: NSAttributedString
    @State private var backgroundColorHex: String?
    @State private var showsBorder: Bool
    @State private var customTextColor: Color = Color(hex: "#1C2029")
    @State private var isPresentingHyperlinkSheet: Bool = false
    @State private var hasFinalizedEdit: Bool = false

    private let textColorSwatches: [(name: String, hex: String)] = [
        ("炭黑", "#1C2029"),
        ("纯白", "#FFFFFF"),
        ("钴蓝", "#2563EB"),
        ("朱红", "#DC2626"),
        ("翠绿", "#059669"),
        ("琥珀", "#D97706"),
        ("梅紫", "#7C3AED")
    ]

    private let highlightSwatches: [(name: String, hex: String?)] = [
        ("无高亮", nil),
        ("荧光黄", "#FDE047"),
        ("薄荷绿", "#86EFAC"),
        ("樱花粉", "#FDA4AF"),
        ("晴空蓝", "#93C5FD"),
        ("淡薰衣草", "#D8B4FE")
    ]

    private let cardBackgroundSwatches: [(name: String, hex: String?)] = [
        ("透明", nil),
        ("纯白", "#FFFFFF"),
        ("米白", "#FBF8F1"),
        ("淡黄", "#FEF9C3"),
        ("浅蓝", "#EFF6FF"),
        ("暗夜", "#262A34")
    ]

    public init(
        element: RichTextElement,
        currentNotebookID: UUID?,
        externalCommitToken: UUID = UUID(),
        onCommit: @escaping (RichTextElement) -> Void,
        onDelete: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onTapLink: @escaping (URL) -> Void
    ) {
        self.element = element
        self.currentNotebookID = currentNotebookID
        self.externalCommitToken = externalCommitToken
        self.onCommit = onCommit
        self.onDelete = onDelete
        self.onCancel = onCancel
        self.onTapLink = onTapLink
        _draftAttributed = State(initialValue: element.decodedAttributedString())
        _backgroundColorHex = State(initialValue: element.backgroundColorHex)
        _showsBorder = State(initialValue: element.borderColorHex != nil)
    }

    public var body: some View {
        VStack(spacing: 0) {
            editorHeaderBar
            Divider()
            formattingToolbarScroll
            Divider()

            // Live UIKit UITextView editing canvas
            RichTextUITextViewRepresentable(
                initialAttributedString: draftAttributed,
                controller: controller,
                cardBackgroundHex: backgroundColorHex,
                autoFocus: true
            )
            .frame(minHeight: 190, maxHeight: 300)
            .background(editorCardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(showsBorder ? Color.secondary.opacity(0.35) : Color.clear, lineWidth: 1)
            )
            .padding(12)
        }
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 22, x: 0, y: 10)
        .frame(maxWidth: 740)
        .onAppear {
            controller.onAttributedTextChanged = { updated in
                draftAttributed = updated
            }
            controller.onTapLink = onTapLink
        }
        .onChange(of: externalCommitToken) { _, _ in
            commitChanges(isAutoCommitFromBackdrop: true)
        }
        .sheet(isPresented: $isPresentingHyperlinkSheet) {
            HyperlinkEditorSheet(
                initialDisplayText: controller.selectedPlainText,
                currentNotebookID: currentNotebookID
            ) { url, displayText in
                controller.insertHyperlink(url: url, displayText: displayText)
            }
        }
    }

    // MARK: - Header Bar

    private var editorHeaderBar: some View {
        HStack(spacing: 12) {
            Label("富文本编辑器", systemImage: "textbox")
                .font(.subheadline.weight(.semibold))

            // Card fill swatches
            HStack(spacing: 5) {
                Text("卡片底色")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(cardBackgroundSwatches, id: \.name) { swatch in
                    let isSelected = (backgroundColorHex == swatch.hex)
                    Button {
                        backgroundColorHex = swatch.hex
                    } label: {
                        ZStack {
                            if let hex = swatch.hex {
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(width: 20, height: 20)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.8))
                            } else {
                                Circle()
                                    .strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                                    .frame(width: 20, height: 20)
                                    .overlay(
                                        Image(systemName: "nosign")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    )
                            }
                            if isSelected {
                                Circle()
                                    .strokeBorder(Color.accentColor, lineWidth: 2)
                                    .frame(width: 25, height: 25)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(swatch.name)
                }
            }

            Toggle("边框", isOn: $showsBorder)
                .toggleStyle(.button)
                .controlSize(.mini)

            Spacer()

            Button(role: .destructive) {
                guard !hasFinalizedEdit else { return }
                hasFinalizedEdit = true
                onDelete()
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("取消") {
                guard !hasFinalizedEdit else { return }
                hasFinalizedEdit = true
                onCancel()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .keyboardShortcut(.escape, modifiers: [])

            Button("完成") {
                commitChanges(isAutoCommitFromBackdrop: false)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .fontWeight(.semibold)
            .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Complete NSAttributedString Formatting Toolbar

    private var formattingToolbarScroll: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                // 1. Font Family Picker
                Menu {
                    ForEach(RichTextFontFamily.allCases) { family in
                        Button {
                            controller.setFontFamily(family)
                        } label: {
                            HStack {
                                Text(family.displayName)
                                if controller.fontFamily == family {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(controller.fontFamily.displayName)
                            .font(.caption.weight(.semibold))
                        Image(systemName: "chevron.down")
                            .font(.caption2)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                }
                .foregroundStyle(.primary)

                // 2. Font Size Controls (- / value / +)
                HStack(spacing: 2) {
                    Button {
                        controller.setFontSize(controller.fontSize - 2)
                    } label: {
                        Image(systemName: "minus")
                            .font(.caption.weight(.bold))
                            .frame(width: 26, height: 26)
                    }

                    Menu {
                        ForEach([12, 14, 16, 18, 20, 24, 28, 34, 42], id: \.self) { size in
                            Button("\(size) pt") {
                                controller.setFontSize(CGFloat(size))
                            }
                        }
                    } label: {
                        Text("\(Int(controller.fontSize))")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .frame(width: 30, height: 26)
                    }

                    Button {
                        controller.setFontSize(controller.fontSize + 2)
                    } label: {
                        Image(systemName: "plus")
                            .font(.caption.weight(.bold))
                            .frame(width: 26, height: 26)
                    }
                }
                .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(.primary)

                Divider().frame(height: 22)

                // 3. Bold / Italic / Underline / Strikethrough (with Magic Keyboard shortcuts ⌘B / ⌘I / ⌘U)
                HStack(spacing: 4) {
                    formatToggleButton(symbol: "bold", isActive: controller.isBold) {
                        controller.toggleBold()
                    }
                    .keyboardShortcut("b", modifiers: .command)

                    formatToggleButton(symbol: "italic", isActive: controller.isItalic) {
                        controller.toggleItalic()
                    }
                    .keyboardShortcut("i", modifiers: .command)

                    formatToggleButton(symbol: "underline", isActive: controller.isUnderline) {
                        controller.toggleUnderline()
                    }
                    .keyboardShortcut("u", modifiers: .command)

                    formatToggleButton(symbol: "strikethrough", isActive: controller.isStrikethrough) {
                        controller.toggleStrikethrough()
                    }
                }

                Divider().frame(height: 22)

                // 4. Text Color Menu + Custom ColorPicker
                Menu {
                    ForEach(textColorSwatches, id: \.hex) { swatch in
                        Button {
                            controller.setTextColor(hex: swatch.hex)
                        } label: {
                            Label(swatch.name, systemImage: "circle.fill")
                        }
                    }
                } label: {
                    VStack(spacing: 2) {
                        Text("A")
                            .font(.system(size: 14, weight: .bold))
                        Rectangle()
                            .fill(Color(hex: controller.textColorHex))
                            .frame(width: 18, height: 3)
                            .clipShape(Capsule())
                    }
                    .frame(width: 32, height: 30)
                    .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                }
                .foregroundStyle(.primary)
                .help("文字颜色")

                ColorPicker("", selection: $customTextColor, supportsOpacity: false)
                    .labelsHidden()
                    .frame(width: 26, height: 26)
                    .onChange(of: customTextColor) { _, newColor in
                        controller.setTextColor(hex: newColor.toHexString())
                    }

                // 5. Text Background Highlight Menu
                Menu {
                    ForEach(highlightSwatches, id: \.name) { swatch in
                        Button {
                            controller.setHighlightColor(hex: swatch.hex)
                        } label: {
                            Label(swatch.name, systemImage: swatch.hex == nil ? "eraser" : "highlighter")
                        }
                    }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "highlighter")
                            .font(.system(size: 13, weight: .semibold))
                        Rectangle()
                            .fill(controller.highlightColorHex.map { Color(hex: $0) } ?? Color.clear)
                            .frame(width: 18, height: 3)
                            .clipShape(Capsule())
                    }
                    .frame(width: 32, height: 30)
                    .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                }
                .foregroundStyle(.primary)
                .help("文字背景高亮")

                Divider().frame(height: 22)

                // 6. Bullet List & Numbered List
                HStack(spacing: 4) {
                    formatToggleButton(symbol: "list.bullet", isActive: false) {
                        controller.toggleBulletList()
                    }
                    formatToggleButton(symbol: "list.number", isActive: false) {
                        controller.toggleNumberedList()
                    }
                }

                Divider().frame(height: 22)

                // 7. Paragraph Alignment
                HStack(spacing: 4) {
                    formatToggleButton(symbol: "text.alignleft", isActive: controller.textAlignment == .left) {
                        controller.setAlignment(.left)
                    }
                    formatToggleButton(symbol: "text.aligncenter", isActive: controller.textAlignment == .center) {
                        controller.setAlignment(.center)
                    }
                    formatToggleButton(symbol: "text.alignright", isActive: controller.textAlignment == .right) {
                        controller.setAlignment(.right)
                    }
                    formatToggleButton(symbol: "text.justify", isActive: controller.textAlignment == .justified) {
                        controller.setAlignment(.justified)
                    }
                }

                Divider().frame(height: 22)

                // 8. Hyperlink Insert & Remove (⌘K)
                Button {
                    isPresentingHyperlinkSheet = true
                } label: {
                    Label("插入链接", systemImage: "link.badge.plus")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.blue.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(.blue)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("k", modifiers: .command)

                if controller.hasLinkAtSelection {
                    Button {
                        controller.removeHyperlink()
                    } label: {
                        Label("移除链接", systemImage: "link.slash")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    private func formatToggleButton(symbol: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isActive ? .white : .primary)
                .frame(width: 30, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isActive ? Color.accentColor : Color.secondary.opacity(0.12))
                )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var editorCardBackground: some View {
        if let hex = backgroundColorHex {
            Color(hex: hex)
        } else {
            Color(uiColor: .systemBackground).opacity(0.65)
        }
    }

    private func commitChanges(isAutoCommitFromBackdrop: Bool = false) {
        guard !hasFinalizedEdit else { return }
        hasFinalizedEdit = true

        let latest = controller.currentAttributedString()
        let latestTrimmed = latest.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let originalTrimmed = element.plainTextPreview.trimmingCharacters(in: .whitespacesAndNewlines)

        // If user created a brand-new empty text box and tapped outside without typing, discard the empty stub cleanly.
        if isAutoCommitFromBackdrop && latestTrimmed.isEmpty && originalTrimmed.isEmpty {
            onDelete()
            return
        }

        var updated = element
        updated.updateAttributedString(latest)
        updated.backgroundColorHex = backgroundColorHex
        updated.borderColorHex = showsBorder ? "#CBD5E1" : nil

        // Auto-fit container height sensibly so multi-line rich text isn't clipped on the canvas
        let width = CGFloat(updated.transform.size.width)
        let inset = CGFloat(updated.padding)
        let measured = latest.boundingRect(
            with: CGSize(width: max(80, width - inset * 2), height: 1200),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        let idealHeight = max(84, ceil(measured.height) + inset * 2 + 16)
        updated.transform.size.height = max(updated.transform.size.height, Double(min(720, idealHeight)))

        onCommit(updated)
    }
}
