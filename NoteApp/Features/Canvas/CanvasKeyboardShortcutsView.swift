import SwiftUI

/// Hardware / Magic Keyboard shortcut bridge mounted inside `NotebookWorkspaceView`.
/// Automatically disabled while editing rich text or presenting modal sheets so typing keys never collide.
/// Uses `⌘F` for in-notebook search (`⌘⇧F` is reserved globally by the app shell for Library Global Search).
public struct CanvasKeyboardShortcutsView: View {
    public let viewModel: CanvasViewModel
    public let isEnabled: Bool
    public let onOpenSearch: () -> Void
    public let onToggleBookmark: () -> Void
    public let onPreviousPage: () -> Void
    public let onNextPage: () -> Void

    public init(
        viewModel: CanvasViewModel,
        isEnabled: Bool,
        onOpenSearch: @escaping () -> Void,
        onToggleBookmark: @escaping () -> Void,
        onPreviousPage: @escaping () -> Void,
        onNextPage: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.isEnabled = isEnabled
        self.onOpenSearch = onOpenSearch
        self.onToggleBookmark = onToggleBookmark
        self.onPreviousPage = onPreviousPage
        self.onNextPage = onNextPage
    }

    public var body: some View {
        if isEnabled {
            ZStack {
                // Undo / Redo
                shortcutButton("撤销", key: "z", modifiers: .command) {
                    viewModel.performUndo()
                }
                shortcutButton("重做", key: "z", modifiers: [.command, .shift]) {
                    viewModel.performRedo()
                }

                // Copy / Cut / Paste
                shortcutButton("复制", key: "c", modifiers: .command) {
                    viewModel.copySelectionOrInk()
                }
                shortcutButton("剪切", key: "x", modifiers: .command) {
                    viewModel.cutSelectionOrInk()
                }
                shortcutButton("粘贴", key: "v", modifiers: .command) {
                    viewModel.triggerInkCommand(.pasteIntoPage)
                }

                // Search, Bookmark & Page Navigation
                shortcutButton("笔记内搜索", key: "f", modifiers: .command) {
                    onOpenSearch()
                }
                shortcutButton("切换当前页书签", key: "d", modifiers: .command) {
                    onToggleBookmark()
                }
                shortcutButton("上一页", key: "[", modifiers: .command) {
                    onPreviousPage()
                }
                shortcutButton("下一页", key: "]", modifiers: .command) {
                    onNextPage()
                }

                // Zoom, Ruler, Zoom Lock, Zoom Writing Window, Study Tapes
                shortcutButton("适配页宽", key: "0", modifiers: .command) {
                    viewModel.requestFitToWidth()
                }
                shortcutButton("放大画布", key: "=", modifiers: .command) {
                    viewModel.requestZoomStep(factor: 1.25)
                }
                shortcutButton("缩小画布", key: "-", modifiers: .command) {
                    viewModel.requestZoomStep(factor: 0.8)
                }
                shortcutButton("切换直尺", key: "r", modifiers: .command) {
                    viewModel.toggleRuler()
                }
                shortcutButton("锁定缩放", key: "l", modifiers: .command) {
                    viewModel.toggleZoomLock()
                }
                shortcutButton("放大书写框", key: "m", modifiers: .command) {
                    viewModel.toggleZoomWindow()
                }
                shortcutButton("切换全部胶带", key: "e", modifiers: .command) {
                    if viewModel.hasAnyStudyTapes {
                        viewModel.toggleAllStudyTapes()
                        HapticFeedbackEngine.shared.studyTapeToggled(
                            isRevealed: viewModel.areAllStudyTapesRevealed,
                            at: .zero
                        )
                    }
                }

                // Switch Canvas Interaction Modes (⌘1 - ⌘7)
                shortcutButton("手写模式", key: "1", modifiers: .command) { switchMode(.handwriting) }
                shortcutButton("识字笔", key: "2", modifiers: .command) { switchMode(.ocrPen) }
                shortcutButton("学习胶带", key: "3", modifiers: .command) { switchMode(.studyTape) }
                shortcutButton("激光笔", key: "4", modifiers: .command) { switchMode(.laserPointer) }
                shortcutButton("选对象", key: "5", modifiers: .command) { switchMode(.objectSelect) }
                shortcutButton("富文本", key: "6", modifiers: .command) { switchMode(.richText) }
                shortcutButton("复习模式", key: "7", modifiers: .command) { switchMode(.review) }

                // Delete currently selected overlay object (Backspace or ⌘⌫)
                if viewModel.selectedElementID != nil {
                    shortcutButton("删除选中对象", key: .delete, modifiers: []) {
                        viewModel.deleteSelectedElementIfAny()
                    }
                    shortcutButton("删除选中对象", key: .delete, modifiers: .command) {
                        viewModel.deleteSelectedElementIfAny()
                    }
                }
            }
            .frame(width: 0, height: 0)
            .opacity(0.001)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func shortcutButton(
        _ title: String,
        key: KeyEquivalent,
        modifiers: EventModifiers,
        action: @escaping () -> Void
    ) -> some View {
        Button(title, action: action)
            .keyboardShortcut(key, modifiers: modifiers)
    }

    private func switchMode(_ mode: CanvasInteractionMode) {
        viewModel.interactionMode = mode
        if mode != .objectSelect {
            viewModel.selectedElementID = nil
        }
        if mode != .richText {
            viewModel.editingRichTextID = nil
        }
        HapticFeedbackEngine.shared.toolSelected()
    }
}
