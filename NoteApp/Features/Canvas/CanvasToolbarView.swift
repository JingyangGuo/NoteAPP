import SwiftUI

/// Top professional iPadOS toolbar controlling Hybrid Canvas modes, Study Tape parameters,
/// one-tap "Hide/Reveal All Tapes", unified Undo/Redo, Pencil Pro telemetry, and media insertion hooks.
public struct CanvasToolbarView: View {
    @Environment(\.adaptiveMetrics) private var metrics

    @Bindable public var viewModel: CanvasViewModel
    public let pageNumber: Int
    public let totalPages: Int
    public let isSidebarVisible: Bool
    public var isCurrentPageBookmarked: Bool = false
    public var currentPageBookmarkColorHex: String = BookmarkColorPreset.amber.hex
    public var bookmarkCount: Int = 0

    public let onBackToLibrary: () -> Void
    public let onToggleSidebar: () -> Void
    public let onInsertRichText: () -> Void
    public let onInsertPhoto: () -> Void
    public let onImportPDF: () -> Void
    public let onImportAudio: () -> Void
    public var onToggleCurrentPageBookmark: (() -> Void)?
    public var onOpenBookmarksOutline: (() -> Void)?
    public var onOpenInNewWindow: (() -> Void)?
    public var onOpenStickers: (() -> Void)?
    public var onOpenActiveRecall: (() -> Void)?
    public var onOpenSearch: (() -> Void)?
    public var onExportPDF: (() -> Void)?
    public var onStartAudioRecording: (() -> Void)?
    public var onStopAudioRecording: (() -> Void)?
    public var onFlagRecordingMarker: (() -> Void)?
    public var onEditNotebookCover: (() -> Void)?
    public var onOpenCustomTemplates: (() -> Void)?
    public var onEditCurrentPageTags: (() -> Void)?

    @State private var showsFavoritePenBar: Bool = true
    @State private var clipboard = CanvasClipboardManager.shared
    @State private var recorder = AudioRecorderService.shared

    public init(
        viewModel: CanvasViewModel,
        pageNumber: Int,
        totalPages: Int,
        isSidebarVisible: Bool,
        isCurrentPageBookmarked: Bool = false,
        currentPageBookmarkColorHex: String = BookmarkColorPreset.amber.hex,
        bookmarkCount: Int = 0,
        onBackToLibrary: @escaping () -> Void,
        onToggleSidebar: @escaping () -> Void,
        onInsertRichText: @escaping () -> Void,
        onInsertPhoto: @escaping () -> Void,
        onImportPDF: @escaping () -> Void,
        onImportAudio: @escaping () -> Void,
        onToggleCurrentPageBookmark: (() -> Void)? = nil,
        onOpenBookmarksOutline: (() -> Void)? = nil,
        onOpenInNewWindow: (() -> Void)? = nil,
        onOpenStickers: (() -> Void)? = nil,
        onOpenActiveRecall: (() -> Void)? = nil,
        onOpenSearch: (() -> Void)? = nil,
        onExportPDF: (() -> Void)? = nil,
        onStartAudioRecording: (() -> Void)? = nil,
        onStopAudioRecording: (() -> Void)? = nil,
        onFlagRecordingMarker: (() -> Void)? = nil,
        onEditNotebookCover: (() -> Void)? = nil,
        onOpenCustomTemplates: (() -> Void)? = nil,
        onEditCurrentPageTags: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.pageNumber = pageNumber
        self.totalPages = totalPages
        self.isSidebarVisible = isSidebarVisible
        self.isCurrentPageBookmarked = isCurrentPageBookmarked
        self.currentPageBookmarkColorHex = currentPageBookmarkColorHex
        self.bookmarkCount = bookmarkCount
        self.onBackToLibrary = onBackToLibrary
        self.onToggleSidebar = onToggleSidebar
        self.onInsertRichText = onInsertRichText
        self.onInsertPhoto = onInsertPhoto
        self.onImportPDF = onImportPDF
        self.onImportAudio = onImportAudio
        self.onToggleCurrentPageBookmark = onToggleCurrentPageBookmark
        self.onOpenBookmarksOutline = onOpenBookmarksOutline
        self.onOpenInNewWindow = onOpenInNewWindow
        self.onOpenStickers = onOpenStickers
        self.onOpenActiveRecall = onOpenActiveRecall
        self.onOpenSearch = onOpenSearch
        self.onExportPDF = onExportPDF
        self.onStartAudioRecording = onStartAudioRecording
        self.onStopAudioRecording = onStopAudioRecording
        self.onFlagRecordingMarker = onFlagRecordingMarker
        self.onEditNotebookCover = onEditNotebookCover
        self.onOpenCustomTemplates = onOpenCustomTemplates
        self.onEditCurrentPageTags = onEditCurrentPageTags
    }

    public var body: some View {
        VStack(spacing: 0) {
            primaryToolbarRow
            if recorder.isRecording {
                Divider()
                LiveRecordingStatusBarView(
                    recorder: recorder,
                    onFlagRecordingMarker: onFlagRecordingMarker,
                    onStopAudioRecording: onStopAudioRecording
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            if viewModel.interactionMode == .handwriting && viewModel.isUsingLasso {
                Divider()
                lassoClipboardSubBar
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else if viewModel.interactionMode == .handwriting && showsFavoritePenBar {
                Divider()
                FavoritePenBarView(viewModel: viewModel)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if viewModel.interactionMode == .laserPointer {
                Divider()
                laserPointerSubToolbar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if viewModel.interactionMode == .ocrPen {
                Divider()
                ocrPenSubToolbar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if shouldShowStudyTapeSubBar {
                Divider()
                studyTapeSubToolbar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .background(.bar)
        .overlay(alignment: .bottom) {
            Divider()
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: shouldShowStudyTapeSubBar)
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: viewModel.interactionMode)
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: viewModel.isUsingLasso)
    }

    private var shouldShowStudyTapeSubBar: Bool {
        viewModel.interactionMode == .studyTape
            || (viewModel.interactionMode == .review && viewModel.hasAnyStudyTapes)
    }

    // MARK: - Primary Bar

    private var primaryToolbarRow: some View {
        HStack(spacing: metrics.tier == .compact ? 4 : 8) {
            // Left: Back to Library + Page Sidebar Toggle + Quick Bookmark + Page Counter
            HStack(spacing: metrics.tier == .compact ? 4 : 6) {
                Button(action: onBackToLibrary) {
                    if metrics.tier == .compact {
                        Image(systemName: "chevron.left")
                            .font(.subheadline.weight(.semibold))
                    } else {
                        Label("书架", systemImage: "chevron.left")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)

                Button(action: onToggleSidebar) {
                    Image(systemName: isSidebarVisible ? "sidebar.left" : "sidebar.squares.left")
                        .font(.body.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(isSidebarVisible ? .accentColor : .secondary)
                .controlSize(.small)
                .help("显示/隐藏页面缩略图侧边栏")

                // Quick one-tap Bookmark toggle (long-press or menu opens Bookmarks Outline)
                if let onToggleCurrentPageBookmark {
                    Button(action: onToggleCurrentPageBookmark) {
                        Image(systemName: isCurrentPageBookmarked ? "bookmark.fill" : "bookmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isCurrentPageBookmarked ? Color(hex: currentPageBookmarkColorHex) : .secondary)
                    }
                    .buttonStyle(.bordered)
                    .tint(isCurrentPageBookmarked ? Color(hex: currentPageBookmarkColorHex) : .secondary)
                    .controlSize(.small)
                    .help(isCurrentPageBookmarked ? "取消当前页书签" : "收藏当前页到书签")
                }

                if metrics.tier != .compact {
                    Button {
                        onOpenBookmarksOutline?()
                    } label: {
                        HStack(spacing: 4) {
                            Text("\(pageNumber)/\(max(1, totalPages))")
                                .font(.caption.monospacedDigit().weight(.semibold))
                            if bookmarkCount > 0 {
                                Image(systemName: "bookmark.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.orange)
                                Text("\(bookmarkCount)")
                                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                                    .foregroundStyle(.orange)
                            }
                        }
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("打开书签与页面目录")
                }
            }

            Spacer(minLength: 2)

            // Center: Hybrid Canvas Interaction Modes (horizontally scrollable, adapts compact icons on narrow screens)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(CanvasInteractionMode.allCases) { mode in
                        let isSelected = (viewModel.interactionMode == mode)
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                viewModel.interactionMode = mode
                                if mode != .objectSelect {
                                    viewModel.selectedElementID = nil
                                }
                                if mode != .richText {
                                    viewModel.editingRichTextID = nil
                                }
                            }
                            HapticFeedbackEngine.shared.toolSelected()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: mode.symbolName)
                                    .font(.system(size: 12, weight: .semibold))
                                if !metrics.usesCompactToolbarLabels || isSelected {
                                    Text(mode.displayName)
                                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                        .lineLimit(1)
                                }
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(isSelected ? .white : .primary)
                            .padding(.horizontal, metrics.usesCompactToolbarLabels && !isSelected ? 7 : 8)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .fill(isSelected ? modeAccentColor(mode) : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
            }
            .background(Color.secondary.opacity(0.12), in: Capsule())
            .frame(maxWidth: metrics.modePillMaxWidth)

            Spacer(minLength: 2)

            // Right: Global Tape Toggle + Undo/Redo + Direct Export PDF + Insert Menu + Zoom/More Menu
            HStack(spacing: metrics.tier == .compact ? 4 : 6) {
                // Quick global toggle for Study Tapes right in the primary bar whenever tapes exist
                if viewModel.hasAnyStudyTapes {
                    Button {
                        viewModel.toggleAllStudyTapes()
                        HapticFeedbackEngine.shared.studyTapeToggled(
                            isRevealed: viewModel.areAllStudyTapesRevealed,
                            at: .zero
                        )
                    } label: {
                        Image(systemName: viewModel.areAllStudyTapesRevealed ? "eye.slash.fill" : "eye.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                    .controlSize(.small)
                    .help("一键切换当前页全部学习胶带的遮挡/半透明状态")
                }

                // Unified Undo & Redo
                HStack(spacing: 2) {
                    Button {
                        viewModel.performUndo()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .frame(width: metrics.tier == .compact ? 20 : 24, height: 24)
                    }
                    .disabled(!viewModel.canUndo)

                    Button {
                        viewModel.performRedo()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                            .frame(width: metrics.tier == .compact ? 20 : 24, height: 24)
                    }
                    .disabled(!viewModel.canRedo)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                // Quick GoodNotes-style Magnified Writing Window toggle on regular/expanded iPads
                if metrics.showsDirectExportButtonInToolbar {
                    Button {
                        viewModel.toggleZoomWindow()
                    } label: {
                        Image(systemName: "viewfinder")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(viewModel.isZoomWindowActive ? Color.accentColor : Color.secondary)
                    .controlSize(.small)
                    .help("开启/关闭放大书写框 (⌘M)")
                }

                // Prominent Direct PDF Export button on regular & expanded iPads
                if metrics.showsDirectExportButtonInToolbar, let onExportPDF {
                    Button(action: onExportPDF) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("导出笔记本为高清 PDF")
                }

                // Insert Rich Media Menu
                Menu {
                    Button(action: onInsertRichText) {
                        Label("新建富文本文本框", systemImage: "textbox")
                    }
                    if let onOpenStickers {
                        Button(action: onOpenStickers) {
                            Label("插入贴纸与常用图元（几何/流程/印章）", systemImage: "sparkles.rectangle.stack")
                        }
                    }
                    Button(action: onInsertPhoto) {
                        Label("从相册插入图片", systemImage: "photo.on.rectangle.angled")
                    }
                    Button(action: onImportPDF) {
                        Label("导入 PDF 页面作为背景", systemImage: "doc.richtext")
                    }
                    Button(action: onImportAudio) {
                        Label("导入外部音频文件", systemImage: "waveform.badge.plus")
                    }
                    if let onStartAudioRecording, !recorder.isRecording {
                        Button(action: onStartAudioRecording) {
                            Label("开始课堂同步录音（自动记翻页时间）", systemImage: "mic.badge.plus")
                        }
                    }
                    if clipboard.hasContent {
                        Divider()
                        Button {
                            viewModel.triggerInkCommand(.pasteIntoPage)
                        } label: {
                            Label("粘贴剪贴板内容到本页", systemImage: "doc.on.clipboard")
                        }
                    }
                } label: {
                    if metrics.usesCompactToolbarLabels {
                        Image(systemName: "plus")
                            .font(.subheadline.weight(.bold))
                    } else {
                        Label("插入", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)

                // Zoom Fit Pill & Workspace Layout / Bookmarks / Export / Multi-Window Menu
                Menu {
                    Section("阅读与多屏排版模式") {
                        Picker("视图模式", selection: $viewModel.readingLayout) {
                            ForEach(CanvasReadingLayout.allCases) { layout in
                                Label(layout.displayName, systemImage: layout.symbolName).tag(layout)
                            }
                        }

                        if let onOpenInNewWindow {
                            Button(action: onOpenInNewWindow) {
                                Label("在新窗口中双开此笔记（分屏 / Duo）", systemImage: "macwindow.badge.plus")
                            }
                        }
                    }

                    Divider()

                    Section("书写辅助与画布控制") {
                        Button {
                            viewModel.toggleZoomWindow()
                        } label: {
                            Label(
                                viewModel.isZoomWindowActive ? "关闭放大书写框 (⌘M)" : "开启放大书写框 (⌘M)",
                                systemImage: "viewfinder"
                            )
                        }

                        Button {
                            viewModel.toggleRuler()
                        } label: {
                            Label(
                                viewModel.isRulerActive ? "隐藏 PencilKit 直尺 (⌘R)" : "显示 PencilKit 直尺 (⌘R)",
                                systemImage: "ruler"
                            )
                        }

                        Button {
                            viewModel.toggleZoomLock()
                        } label: {
                            Label(
                                viewModel.isZoomLocked ? "解锁缩放与防误触翻页 (⌘L)" : "锁定缩放与防误触翻页 (⌘L)",
                                systemImage: viewModel.isZoomLocked ? "lock.open" : "lock.fill"
                            )
                        }

                        Button {
                            viewModel.requestFitToWidth()
                        } label: {
                            Label("适配页面宽度 (⌘0)", systemImage: "arrow.left.and.right.square")
                        }
                    }

                    if let onOpenBookmarksOutline {
                        Button(action: onOpenBookmarksOutline) {
                            Label("书签目录管理 (\(bookmarkCount))", systemImage: "bookmark.fill")
                        }
                    }

                    if let onOpenSearch {
                        Button(action: onOpenSearch) {
                            Label("笔记内全文搜索 / 提取 PDF 文字", systemImage: "magnifyingglass")
                        }
                    }

                    if let onExportPDF {
                        Button(action: onExportPDF) {
                            Label("导出笔记本为高清 PDF", systemImage: "square.and.arrow.up")
                        }
                    }

                    if let onOpenActiveRecall {
                        Button(action: onOpenActiveRecall) {
                            Label("闪卡 / 遮挡记忆复习模式", systemImage: "brain.head.profile")
                        }
                    }

                    if let onOpenCustomTemplates {
                        Button(action: onOpenCustomTemplates) {
                            Label("自定义纸张模板库", systemImage: "doc.text.image")
                        }
                    }

                    if let onEditCurrentPageTags {
                        Button(action: onEditCurrentPageTags) {
                            Label("编辑当前页标签 (#Tag)", systemImage: "tag")
                        }
                    }

                    if let onEditNotebookCover {
                        Button(action: onEditNotebookCover) {
                            Label("自定义笔记本封面与模板", systemImage: "book.closed.fill")
                        }
                    }

                    Divider()

                    Toggle("一笔成型（画直线/圆/矩形停顿 0.4 秒自动规整）", isOn: $viewModel.isDrawAndHoldEnabled)
                    Button {
                        viewModel.triggerInkCommand(.snapLastStrokeToShape)
                    } label: {
                        Label("立即规整上一笔为几何图形", systemImage: "pentagon")
                    }
                    Toggle("显示顶部快捷笔盒", isOn: $showsFavoritePenBar)
                    Toggle("允许手指绘制（关闭则仅 Apple Pencil 手写，手指左/右滑翻页）", isOn: $viewModel.allowsFingerDrawing)
                } label: {
                    HStack(spacing: 3) {
                        if viewModel.isZoomLocked {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.orange)
                        } else if viewModel.isRulerActive {
                            Image(systemName: "ruler")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Color.accentColor)
                        }
                        Text("\(Int(round(viewModel.currentZoomScale * 100)))%")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(viewModel.isZoomLocked ? Color.orange : Color.primary)
                    }
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, metrics.tier == .compact ? 6 : 8)
                    .padding(.vertical, 6)
                    .background(
                        (viewModel.isZoomLocked ? Color.orange.opacity(0.16) : Color.secondary.opacity(0.14)),
                        in: Capsule()
                    )
                }
            }
        }
        .padding(.horizontal, metrics.toolbarHorizontalPadding)
        .padding(.vertical, 8)
    }

    // MARK: - Study Tape Contextual Sub-Toolbar

    private var studyTapeSubToolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                if viewModel.interactionMode == .studyTape {
                    // Draw mode: Straight Line vs Freehand
                    Picker("胶带模式", selection: $viewModel.tapeDrawMode) {
                        ForEach(TapeDrawMode.allCases) { drawMode in
                            Label(drawMode.displayName, systemImage: drawMode.symbolName)
                                .tag(drawMode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 204)

                    Divider().frame(height: 22)

                    // Width Slider
                    HStack(spacing: 8) {
                        Image(systemName: "lineweight")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Slider(value: $viewModel.tapeWidth, in: 16...80, step: 2)
                            .frame(width: 110)
                            .tint(.orange)
                        Text("\(Int(viewModel.tapeWidth))pt")
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }

                    Divider().frame(height: 22)

                    // 7 Curated Study Tape Color Swatches
                    HStack(spacing: 7) {
                        ForEach(StudyTapeColorPreset.allPresets) { preset in
                            let isSelected = viewModel.tapeColorHex.caseInsensitiveCompare(preset.hex) == .orderedSame
                            Button {
                                viewModel.tapeColorHex = preset.hex
                                HapticFeedbackEngine.shared.toolSelected()
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(Color(hex: preset.hex))
                                        .frame(width: 24, height: 24)
                                    if isSelected {
                                        Circle()
                                            .strokeBorder(Color.primary, lineWidth: 2)
                                            .frame(width: 30, height: 30)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .help(preset.name)
                        }
                    }

                    Divider().frame(height: 22)

                    // 6 Study Tape Pattern Texture Pills
                    HStack(spacing: 6) {
                        ForEach(TapePattern.allCases) { pattern in
                            let isSelected = (viewModel.tapePattern == pattern)
                            Button {
                                viewModel.tapePattern = pattern
                                HapticFeedbackEngine.shared.toolSelected()
                            } label: {
                                Text(pattern.displayName)
                                    .font(.caption.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? .white : .primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? Color.orange : Color.secondary.opacity(0.14))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Divider().frame(height: 22)

                    // #7 One-Tap Convert Highlighter / RichText -> Study Tapes
                    HStack(spacing: 6) {
                        Button {
                            viewModel.convertHighlighterStrokesToStudyTapes()
                        } label: {
                            Label("高亮转胶带", systemImage: "highlighter")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .tint(.orange)
                        .controlSize(.small)

                        Button {
                            viewModel.coverRichTextWithStudyTapes()
                        } label: {
                            Label("覆盖文本框", systemImage: "textbox")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    // Review mode helper + #8 Auto-Rehide Timer + #6 Active Recall Flashcard Deck
                    Label(
                        "复习模式（\(viewModel.overlayState.tapes.count) 条胶带）",
                        systemImage: "sparkles"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                    Divider().frame(height: 20)

                    Menu {
                        Picker("定时自动遮挡", selection: $viewModel.tapeAutoRehideDelay) {
                            ForEach(TapeAutoRehideDelay.allCases) { delay in
                                Text(delay.displayName).tag(delay)
                            }
                        }
                    } label: {
                        Label("自动盖回：\(viewModel.tapeAutoRehideDelay.shortLabel)", systemImage: "timer")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(viewModel.tapeAutoRehideDelay == .off ? .secondary : .orange)
                    .controlSize(.small)

                    if let onOpenActiveRecall {
                        Button(action: onOpenActiveRecall) {
                            Label("进入闪卡自测", systemImage: "brain.head.profile")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .controlSize(.small)
                    }
                }

                if viewModel.hasAnyStudyTapes {
                    Divider().frame(height: 22)

                    HStack(spacing: 8) {
                        Button {
                            viewModel.setAllStudyTapesRevealed(true)
                            HapticFeedbackEngine.shared.studyTapeToggled(isRevealed: true, at: .zero)
                        } label: {
                            Label("全部显示答案", systemImage: "eye")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(viewModel.areAllStudyTapesRevealed)

                        Button {
                            viewModel.setAllStudyTapesRevealed(false)
                            HapticFeedbackEngine.shared.studyTapeToggled(isRevealed: false, at: .zero)
                        } label: {
                            Label("全部遮挡复习", systemImage: "eye.slash")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)
                        .disabled(!viewModel.overlayState.tapes.contains(where: \.isRevealed))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    // MARK: - Stage 6 Contextual Sub-Toolbars (#2 Laser, #4 Native Lasso, #15B OCR Pen)

    private var lassoClipboardSubBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Label("原生套索跨页操作", systemImage: "lasso")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.indigo)

                Button {
                    viewModel.triggerInkCommand(.copyLassoSelection)
                } label: {
                    Label("复制选中笔迹", systemImage: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    viewModel.triggerInkCommand(.cutLassoSelection)
                } label: {
                    Label("剪切跨页移动", systemImage: "scissors")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    viewModel.triggerInkCommand(.pasteIntoPage)
                } label: {
                    Label("粘贴到本页", systemImage: "doc.on.clipboard.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!clipboard.hasContent)

                Divider().frame(height: 20)

                Menu {
                    ForEach([
                        ("炭黑", "#1C2029"),
                        ("钴蓝", "#2563EB"),
                        ("朱红", "#DC2626"),
                        ("翠绿", "#059669"),
                        ("梅紫", "#7C3AED")
                    ], id: \.1) { item in
                        Button(item.0) {
                            viewModel.triggerInkCommand(.recolorStrokes(colorHex: item.1))
                        }
                    }
                } label: {
                    Label("整页笔迹改色", systemImage: "paintpalette")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if !clipboard.summaryLabel.isEmpty {
                    Text(clipboard.summaryLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
    }

    private var laserPointerSubToolbar: some View {
        HStack(spacing: 14) {
            Picker("激光样式", selection: $viewModel.laserStyle) {
                ForEach(LaserPointerStyle.allCases) { style in
                    Label(style.displayName, systemImage: style.symbolName).tag(style)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 210)

            HStack(spacing: 8) {
                ForEach(LaserColorPreset.allPresets) { preset in
                    let selected = viewModel.laserColorHex.caseInsensitiveCompare(preset.hex) == .orderedSame
                    Button {
                        viewModel.laserColorHex = preset.hex
                        HapticFeedbackEngine.shared.toolSelected()
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Color(hex: preset.hex))
                                .frame(width: 22, height: 22)
                            if selected {
                                Circle()
                                    .strokeBorder(Color.primary, lineWidth: 2)
                                    .frame(width: 28, height: 28)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(preset.name)
                }
            }

            Text("演示激光笔轨迹会自动消散，不会污染笔记内容")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }

    private var ocrPenSubToolbar: some View {
        HStack(spacing: 12) {
            Label("便签式手写识别笔（离线中/英文）", systemImage: "character.textbox")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.teal)

            Text(viewModel.ocrPenStatusMessage ?? "直接在纸面手写，停笔约 1 秒后自动转为可编辑文本框")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }

    private func modeAccentColor(_ mode: CanvasInteractionMode) -> Color {
        switch mode {
        case .handwriting: return .accentColor
        case .ocrPen: return .cyan
        case .studyTape: return .orange
        case .laserPointer: return .red
        case .objectSelect: return .purple
        case .richText: return .teal
        case .review: return .green
        }
    }
}

/// Isolated leaf subview for live 10Hz recording metering & elapsed timer so `CanvasToolbarView`
/// never re-renders its primary toolbar, mode strip, or favorite pen bar while recording.
private struct LiveRecordingStatusBarView: View {
    let recorder: AudioRecorderService
    let onFlagRecordingMarker: (() -> Void)?
    let onStopAudioRecording: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Circle()
                    .fill(recorder.isPaused ? Color.orange : Color.red)
                    .frame(width: 10, height: 10)
                Text(recorder.isPaused ? "录音已暂停" : "同步录音中")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(recorder.isPaused ? Color.orange : Color.red)
                Text(AudioPlayerManager.formatTime(recorder.elapsedSeconds))
                    .font(.caption.monospacedDigit().weight(.semibold))
            }

            // Live audio input level meter bar
            GeometryReader { barGeo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.2))
                    Capsule()
                        .fill((recorder.isPaused ? Color.orange : Color.red).gradient)
                        .frame(width: max(6, barGeo.size.width * CGFloat(recorder.normalizedMeterLevel)))
                }
            }
            .frame(width: 78, height: 8)

            Text("已自动记录 \(recorder.recordedMarkers.count) 个页码节点")
                .font(.caption2)
                .foregroundStyle(.secondary)

            Spacer()

            if let onFlagRecordingMarker {
                Button(action: onFlagRecordingMarker) {
                    Label("打重点标记", systemImage: "flag.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(.orange)
                .controlSize(.small)
            }

            Button {
                recorder.togglePauseResume()
            } label: {
                Label(
                    recorder.isPaused ? "继续" : "暂停",
                    systemImage: recorder.isPaused ? "play.fill" : "pause.fill"
                )
                .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .tint(recorder.isPaused ? Color.accentColor : Color.orange)
            .controlSize(.small)

            Button("取消") {
                recorder.cancelRecording()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if let onStopAudioRecording {
                Button(action: onStopAudioRecording) {
                    Label("完成并嵌入", systemImage: "stop.circle.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background((recorder.isPaused ? Color.orange : Color.red).opacity(0.08))
    }
}
