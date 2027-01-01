import SwiftUI
import SwiftData
import PhotosUI
import UIKit

/// Main iPadOS notebook editing workspace uniting:
/// - Top `CanvasToolbarView` (modes, Study Tape controls, undo/redo, media insert)
/// - Collapsible left `PageThumbnailSidebarView` (add, reorder, bookmark, templates)
/// - Center `HybridCanvasRepresentable` (`PKCanvasView` + Apple Pencil Pro + Study Tape + Objects)
/// - Floating `RichTextFormattingBar`, `AudioMiniPlayerOverlayView`, `PhotosPicker`,
///   `DocumentPickerRepresentable` (PDF & Audio), `ImageCropEditorSheet`, and `SafariPreviewSheet`.
public struct NotebookWorkspaceView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.adaptiveMetrics) private var metrics
    @Environment(\.openWindow) private var openWindow

    public let notebook: Notebook
    public let router: NavigationRouter

    @State private var canvasViewModel = CanvasViewModel()
    @State private var audioManager = AudioPlayerManager.shared
    @State private var recorderService = AudioRecorderService.shared
    @State private var isSidebarVisible: Bool = true
    @State private var hasInitializedSidebarForMetrics: Bool = false
    @State private var canvasContainerBox = WeakCanvasContainerBox()

    // Media pickers & editors
    @State private var isPresentingPhotoPicker: Bool = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var activeDocumentImport: DocumentImportKind?
    @State private var editingImageElement: ImageElement?
    @State private var isEditingNotebookCover: Bool = false
    @State private var isPresentingCustomTemplates: Bool = false
    @State private var isEditingCurrentPageTags: Bool = false
    @State private var isPresentingStickerLibrary: Bool = false
    @State private var isPresentingActiveRecallDeck: Bool = false
    @State private var isPresentingNotebookSearch: Bool = false
    @State private var isPresentingBookmarksOutline: Bool = false
    @State private var isPresentingPDFExport: Bool = false
    @State private var pendingExportBookmarkedPDF: Bool = false
    @State private var pdfExportInitialRange: PDFExportPageRange = .allPages
    @State private var richTextBackdropCommitToken: UUID = UUID()
    @State private var importErrorMessage: String?

    public init(notebook: Notebook, router: NavigationRouter) {
        self.notebook = notebook
        self.router = router
    }

    // MARK: - Active Page Resolution

    private var orderedPages: [NotePage] {
        notebook.sortedPages
    }

    private var activePage: NotePage? {
        if let id = router.activePageID,
           let matched = orderedPages.first(where: { $0.id == id }) {
            return matched
        }
        return orderedPages.first
    }

    private var activePageNumber: Int {
        (activePage?.pageIndex ?? 0) + 1
    }

    private var activeEditingRichTextElement: RichTextElement? {
        guard let editingID = canvasViewModel.editingRichTextID else { return nil }
        return canvasViewModel.overlayState.textElements.first { $0.id == editingID }
    }

    private var isWorkspaceKeyboardShortcutEnabled: Bool {
        canvasViewModel.editingRichTextID == nil
            && !isPresentingPhotoPicker
            && activeDocumentImport == nil
            && editingImageElement == nil
            && !isEditingNotebookCover
            && !isPresentingCustomTemplates
            && !isEditingCurrentPageTags
            && !isPresentingStickerLibrary
            && !isPresentingActiveRecallDeck
            && !isPresentingNotebookSearch
            && !isPresentingBookmarksOutline
            && !isPresentingPDFExport
            && router.externalPreviewURL == nil
            && importErrorMessage == nil
    }

    // MARK: - Body

    public var body: some View {
        VStack(spacing: 0) {
            CanvasToolbarView(
                viewModel: canvasViewModel,
                pageNumber: activePageNumber,
                totalPages: orderedPages.count,
                isSidebarVisible: isSidebarVisible,
                isCurrentPageBookmarked: activePage?.isBookmarked ?? false,
                currentPageBookmarkColorHex: activePage?.effectiveBookmarkColorHex ?? BookmarkColorPreset.amber.hex,
                bookmarkCount: orderedPages.filter(\.isBookmarked).count,
                onBackToLibrary: {
                    canvasViewModel.flushPendingSavesImmediately()
                    try? modelContext.save()
                    router.returnToLibrary()
                },
                onToggleSidebar: {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        isSidebarVisible.toggle()
                    }
                },
                onInsertRichText: {
                    insertRichTextAtVisibleCenter()
                },
                onInsertPhoto: {
                    isPresentingPhotoPicker = true
                },
                onImportPDF: {
                    activeDocumentImport = .pdfBackground
                },
                onImportAudio: {
                    activeDocumentImport = .audioAttachment
                },
                onToggleCurrentPageBookmark: {
                    toggleCurrentPageBookmark()
                },
                onOpenBookmarksOutline: {
                    isPresentingBookmarksOutline = true
                },
                onOpenInNewWindow: {
                    canvasViewModel.flushPendingSavesImmediately()
                    try? modelContext.save()
                    openWindow(id: "notebook-window", value: notebook.id)
                    HapticFeedbackEngine.shared.toolSelected()
                    router.showToast("已在新窗口打开《\(notebook.title)》，支持分屏 / 双屏对照")
                },
                onOpenStickers: {
                    isPresentingStickerLibrary = true
                },
                onOpenActiveRecall: {
                    canvasViewModel.flushPendingSavesImmediately()
                    isPresentingActiveRecallDeck = true
                },
                onOpenSearch: {
                    canvasViewModel.flushPendingSavesImmediately()
                    isPresentingNotebookSearch = true
                },
                onExportPDF: {
                    canvasViewModel.flushPendingSavesImmediately()
                    pdfExportInitialRange = .allPages
                    isPresentingPDFExport = true
                },
                onStartAudioRecording: {
                    startLiveSynchronizedRecording()
                },
                onStopAudioRecording: {
                    stopLiveSynchronizedRecording()
                },
                onFlagRecordingMarker: {
                    if let page = activePage {
                        recorderService.addMarker(
                            pageID: page.id,
                            pageNumber: page.pageIndex + 1,
                            label: "重点 · 第 \(page.pageIndex + 1) 页"
                        )
                        HapticFeedbackEngine.shared.toolSelected()
                        router.showToast("已标记录音重点（第 \(page.pageIndex + 1) 页）")
                    }
                },
                onEditNotebookCover: {
                    isEditingNotebookCover = true
                },
                onOpenCustomTemplates: {
                    isPresentingCustomTemplates = true
                },
                onEditCurrentPageTags: {
                    isEditingCurrentPageTags = true
                }
            )

            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    if isSidebarVisible && !metrics.shouldOverlayPageSidebar {
                        pageSidebarComponent
                            .frame(width: metrics.pageSidebarWidth)
                            .transition(.move(edge: .leading))

                        Divider()
                    }

                    // Center Hybrid Canvas Stage + Floating Overlays
                    ZStack {
                    if let page = activePage {
                        switch canvasViewModel.readingLayout {
                        case .singlePageHorizontal:
                            HybridCanvasRepresentable(
                                page: page,
                                viewModel: canvasViewModel,
                                activeAudioID: audioManager.activeAudioID,
                                isAudioPlaying: audioManager.isPlaying,
                                audioProgress: 0,
                                onToggleAudioPlayback: { audioElement in
                                    toggleAudioPlayback(for: audioElement, on: page)
                                },
                                onSwipeNextPage: {
                                    handleFingerSwipeNextPage()
                                },
                                onSwipePreviousPage: {
                                    handleFingerSwipePreviousPage()
                                },
                                onDropPDFURL: { droppedTempURL in
                                    handleDroppedPDF(from: droppedTempURL)
                                },
                                onContainerReady: { container in
                                    canvasContainerBox.container = container
                                }
                            )
                            .ignoresSafeArea(.container, edges: .bottom)

                        case .verticalContinuous:
                            VerticalContinuousCanvasView(
                                pages: orderedPages,
                                activePageID: Binding(
                                    get: { router.activePageID ?? activePage?.id },
                                    set: { router.activePageID = $0 }
                                ),
                                viewModel: canvasViewModel,
                                activeAudioID: audioManager.activeAudioID,
                                isAudioPlaying: audioManager.isPlaying,
                                audioProgress: 0,
                                onToggleAudioPlayback: { audioElement, targetPage in
                                    toggleAudioPlayback(for: audioElement, on: targetPage)
                                },
                                onAppendNewPage: {
                                    appendNewPageAtEnd()
                                },
                                onDropPDFURL: { droppedTempURL in
                                    handleDroppedPDF(from: droppedTempURL)
                                },
                                onContainerReady: { container in
                                    canvasContainerBox.container = container
                                }
                            )

                        case .twoPageSpread:
                            TwoPageSpreadCanvasView(
                                pages: orderedPages,
                                activePageID: Binding(
                                    get: { router.activePageID ?? activePage?.id },
                                    set: { router.activePageID = $0 }
                                ),
                                viewModel: canvasViewModel,
                                activeAudioID: audioManager.activeAudioID,
                                isAudioPlaying: audioManager.isPlaying,
                                audioProgress: 0,
                                onToggleAudioPlayback: { audioElement, targetPage in
                                    toggleAudioPlayback(for: audioElement, on: targetPage)
                                },
                                onAppendNewPage: {
                                    appendNewPageAtEnd()
                                },
                                onDropPDFURL: { droppedTempURL in
                                    handleDroppedPDF(from: droppedTempURL)
                                },
                                onContainerReady: { container in
                                    canvasContainerBox.container = container
                                }
                            )
                        }
                    } else {
                        ContentUnavailableView(
                            "暂无页面",
                            systemImage: "doc.badge.plus",
                            description: Text("请点击下方按钮添加第一页。")
                        )
                    }

                    // Top Floating Navigation Back-Link Pill & Toast Banner
                    VStack(spacing: 8) {
                        HStack {
                            if let lastBack = router.backHistory.last {
                                Button {
                                    canvasViewModel.flushPendingSavesImmediately()
                                    router.navigateBackFromLink(in: modelContext)
                                } label: {
                                    Label("返回 \(lastBack.label)", systemImage: "arrow.uturn.left.circle.fill")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(.ultraThickMaterial, in: Capsule())
                                        .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1))
                                        .shadow(color: Color.black.opacity(0.12), radius: 8, y: 3)
                                }
                                .buttonStyle(.plain)
                                .transition(.move(edge: .top).combined(with: .opacity))
                            }

                            if !canvasViewModel.activeSearchHighlightRects.isEmpty && canvasViewModel.searchHighlightPageID == activePage?.id {
                                Button {
                                    canvasViewModel.clearSearchHighlights()
                                } label: {
                                    Label("清除搜索高亮", systemImage: "xmark.circle.fill")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(.ultraThickMaterial, in: Capsule())
                                        .overlay(Capsule().strokeBorder(Color.orange.opacity(0.55), lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                                .transition(.move(edge: .top).combined(with: .opacity))
                            }

                            Spacer()

                            if let toast = router.toastMessage {
                                Text(toast)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(.ultraThickMaterial, in: Capsule())
                                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                                    .shadow(color: Color.black.opacity(0.14), radius: 10, y: 4)
                                    .transition(.move(edge: .top).combined(with: .opacity))
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, 12)

                        Spacer()
                    }
                    .allowsHitTesting(
                        router.backHistory.last != nil
                            || (!canvasViewModel.activeSearchHighlightRects.isEmpty && canvasViewModel.searchHighlightPageID == activePage?.id)
                    )

                    // Floating Docked Rich Text Editor Panel (NSAttributedString + Hyperlinks)
                    if let editingText = activeEditingRichTextElement {
                        Color.black.opacity(0.16)
                            .ignoresSafeArea()
                            .onTapGesture {
                                // Auto-commit unsaved edits when tapping outside instead of silently discarding
                                richTextBackdropCommitToken = UUID()
                            }
                            .transition(.opacity)

                        VStack {
                            Spacer(minLength: 16)
                            RichTextFormattingBar(
                                element: editingText,
                                currentNotebookID: notebook.id,
                                externalCommitToken: richTextBackdropCommitToken,
                                onCommit: { updatedElement in
                                    canvasViewModel.commitOverlayMutation { state in
                                        if let idx = state.textElements.firstIndex(where: { $0.id == updatedElement.id }) {
                                            state.textElements[idx] = updatedElement
                                        }
                                    }
                                    canvasViewModel.editingRichTextID = nil
                                    canvasViewModel.selectedElementID = updatedElement.id
                                    HapticFeedbackEngine.shared.toolSelected()
                                    router.showToast("已保存：可拖动移动、拉动 8 个边框手柄调范围或顶部旋转，双击可继续编辑")
                                },
                                onDelete: {
                                    canvasViewModel.deleteElement(editingText.id)
                                    canvasViewModel.editingRichTextID = nil
                                },
                                onCancel: {
                                    canvasViewModel.editingRichTextID = nil
                                },
                                onTapLink: { url in
                                    handleTappedHyperlink(url)
                                }
                            )
                            .padding(.horizontal, 24)
                            .padding(.bottom, 18)
                            .id(editingText.id)
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    // Bottom Docked Mini Audio Player Bar (with #9 Sync Timestamp Page Jump)
                    if audioManager.activeAudioID != nil && activeEditingRichTextElement == nil {
                        VStack {
                            Spacer()
                            AudioMiniPlayerOverlayView(playerManager: audioManager) { marker in
                                if orderedPages.contains(where: { $0.id == marker.pageID }) {
                                    canvasViewModel.flushPendingSavesImmediately()
                                    router.activePageID = marker.pageID
                                    router.showToast("已同步跳转至 \(marker.label)")
                                }
                            }
                            .padding(.bottom, 18)
                            .padding(.horizontal, 20)
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.28, dampingFraction: 0.86), value: activeEditingRichTextElement?.id)
                .animation(.spring(response: 0.28, dampingFraction: 0.86), value: audioManager.activeAudioID)
                }

                // Slide Over / 1/3 Split View adaptive sliding drawer overlay so canvas retains full width
                if isSidebarVisible && metrics.shouldOverlayPageSidebar {
                    Color.black.opacity(0.24)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                isSidebarVisible = false
                            }
                        }
                        .transition(.opacity)

                    pageSidebarComponent
                        .frame(width: metrics.pageSidebarWidth)
                        .shadow(color: Color.black.opacity(0.22), radius: 16, x: 4, y: 0)
                        .transition(.move(edge: .leading))
                }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .background(
            CanvasKeyboardShortcutsView(
                viewModel: canvasViewModel,
                isEnabled: isWorkspaceKeyboardShortcutEnabled,
                onOpenSearch: {
                    canvasViewModel.flushPendingSavesImmediately()
                    isPresentingNotebookSearch = true
                },
                onToggleBookmark: {
                    toggleCurrentPageBookmark()
                },
                onPreviousPage: {
                    handleFingerSwipePreviousPage()
                },
                onNextPage: {
                    handleFingerSwipeNextPage()
                }
            )
        )
        .onAppear {
            if !hasInitializedSidebarForMetrics {
                hasInitializedSidebarForMetrics = true
                isSidebarVisible = metrics.defaultSidebarVisible
            }
            ensureNotebookHasAtLeastOnePage()
            bindCanvasViewModelCallbacks()
        }
        .onDisappear {
            canvasViewModel.flushPendingSavesImmediately()
            canvasViewModel.cancelAllPendingTasks()
            try? modelContext.save()
        }
        .onChange(of: notebook.id) { _, _ in
            ensureNotebookHasAtLeastOnePage()
            bindCanvasViewModelCallbacks()
        }
        .onChange(of: router.activePageID) { _, newPageID in
            if recorderService.isRecording,
               let newPageID,
               let matchedPage = orderedPages.first(where: { $0.id == newPageID }) {
                recorderService.addMarker(
                    pageID: matchedPage.id,
                    pageNumber: matchedPage.pageIndex + 1,
                    label: "翻至第 \(matchedPage.pageIndex + 1) 页"
                )
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .inactive || phase == .background {
                canvasViewModel.flushPendingSavesImmediately()
                try? modelContext.save()
            }
        }
        .photosPicker(
            isPresented: $isPresentingPhotoPicker,
            selection: $selectedPhotoItem,
            matching: .images,
            photoLibrary: .shared()
        )
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                await handlePickedPhotoItem(newItem)
                selectedPhotoItem = nil
            }
        }
        .sheet(item: $activeDocumentImport) { importKind in
            DocumentPickerRepresentable(importKind: importKind) { url in
                activeDocumentImport = nil
                switch importKind {
                case .pdfBackground:
                    handleImportedPDF(from: url)
                case .audioAttachment:
                    Task {
                        await handleImportedAudio(from: url)
                    }
                }
            } onCancel: {
                activeDocumentImport = nil
            }
        }
        .sheet(item: $editingImageElement) { imageElement in
            if let page = activePage,
               let sourceImage = NoteStorageManager.shared.loadImage(
                   fileName: imageElement.mediaFileName,
                   for: page.id,
                   in: notebook.id
               ) {
                ImageCropEditorSheet(
                    element: imageElement,
                    sourceImage: sourceImage,
                    onCommit: { updatedImage in
                        canvasViewModel.commitOverlayMutation { state in
                            if let idx = state.imageElements.firstIndex(where: { $0.id == updatedImage.id }) {
                                state.imageElements[idx] = updatedImage
                            }
                        }
                        canvasViewModel.selectedElementID = updatedImage.id
                        HapticFeedbackEngine.shared.toolSelected()
                    },
                    onDelete: {
                        canvasViewModel.deleteElement(imageElement.id)
                    }
                )
            } else {
                NavigationStack {
                    ContentUnavailableView(
                        "图片加载失败",
                        systemImage: "photo.badge.exclamationmark",
                        description: Text("本地图片文件已丢失或损坏。")
                    )
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { editingImageElement = nil }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $isPresentingStickerLibrary) {
            StickerLibrarySheet { stickerImage, stickerName in
                insertStickerImageOntoCanvas(stickerImage, name: stickerName)
            }
        }
        .sheet(isPresented: $isPresentingActiveRecallDeck) {
            ActiveRecallDeckSheet(notebook: notebook) { targetPage in
                router.activePageID = targetPage.id
            }
        }
        .sheet(isPresented: $isPresentingNotebookSearch) {
            NotebookSearchSheet(
                notebook: notebook,
                currentPage: activePage,
                onSelectResult: { result in
                    canvasViewModel.flushPendingSavesImmediately()
                    router.activePageID = result.pageID
                    canvasViewModel.searchHighlightPageID = result.pageID
                    canvasViewModel.activeSearchHighlightRects = result.highlightRectsInPageSpace
                    HapticFeedbackEngine.shared.toolSelected()
                    router.showToast("已定位至第 \(result.pageNumber) 页（\(result.source.rawValue)）")
                },
                onInsertExtractedQuote: { excerpt in
                    let center = visibleInsertionCenter()
                    _ = canvasViewModel.createRichTextElement(at: center, initialText: excerpt)
                    canvasViewModel.editingRichTextID = nil
                    router.showToast("已将 PDF 摘录插入为富文本框")
                }
            )
        }
        .sheet(
            isPresented: $isPresentingBookmarksOutline,
            onDismiss: {
                if pendingExportBookmarkedPDF {
                    pendingExportBookmarkedPDF = false
                    pdfExportInitialRange = .bookmarkedOnly
                    isPresentingPDFExport = true
                }
            }
        ) {
            BookmarksOutlineSheet(
                notebook: notebook,
                currentPage: activePage,
                onSelectPage: { targetPage in
                    if let curIdx = activePage.flatMap({ cur in orderedPages.firstIndex(where: { $0.id == cur.id }) }),
                       let targetIdx = orderedPages.firstIndex(where: { $0.id == targetPage.id }),
                       curIdx != targetIdx {
                        canvasViewModel.pendingPageFlipDirection = (targetIdx >= curIdx) ? .next : .previous
                    }
                    canvasViewModel.flushPendingSavesImmediately()
                    router.activePageID = targetPage.id
                    notebook.lastOpenedPageIndex = targetPage.pageIndex
                    try? modelContext.save()
                    HapticFeedbackEngine.shared.toolSelected()
                    router.showToast("已跳转至书签：\(targetPage.resolvedBookmarkTitle)")
                },
                onExportBookmarkedPDF: {
                    canvasViewModel.flushPendingSavesImmediately()
                    pendingExportBookmarkedPDF = true
                }
            )
        }
        .sheet(isPresented: $isPresentingPDFExport) {
            PDFExportSheet(
                notebook: notebook,
                currentPage: activePage,
                initialPageRange: pdfExportInitialRange
            )
        }
        .sheet(isPresented: $isEditingNotebookCover) {
            CreateNotebookSheet(editingNotebook: notebook) { _ in
                canvasViewModel.thumbnailRefreshToken = UUID()
                router.showToast("已更新笔记本封面与默认模板")
            }
        }
        .sheet(isPresented: $isPresentingCustomTemplates) {
            CustomTemplatesSheet(
                onApplyToCurrentPage: { customTemplate in
                    applyCustomTemplateToCurrentPage(customTemplate)
                },
                onInsertNewPageWithTemplate: { customTemplate in
                    insertNewPageWithCustomTemplate(customTemplate)
                }
            )
        }
        .sheet(isPresented: $isEditingCurrentPageTags) {
            if let page = activePage {
                TagEditorSheet(
                    title: page.displayTitle,
                    initialTags: page.tags,
                    suggestedPool: notebook.tags
                ) { updatedTags in
                    page.tags = updatedTags
                    page.updatedAt = Date()
                    notebook.updatedAt = Date()
                    try? modelContext.save()
                    router.showToast("已更新当前页标签")
                }
            }
        }
        .sheet(
            isPresented: Binding(
                get: { router.externalPreviewURL != nil },
                set: { if !$0 { router.externalPreviewURL = nil } }
            )
        ) {
            if let url = router.externalPreviewURL {
                SafariPreviewSheet(url: url)
                    .ignoresSafeArea()
            }
        }
        .alert(
            "导入提示",
            isPresented: Binding(
                get: { importErrorMessage != nil },
                set: { if !$0 { importErrorMessage = nil } }
            )
        ) {
            Button("确定", role: .cancel) { importErrorMessage = nil }
        } message: {
            Text(importErrorMessage ?? "")
        }
    }

    // MARK: - Adaptive Sidebar & Bookmark Helpers

    private var pageSidebarComponent: some View {
        PageThumbnailSidebarView(
            notebook: notebook,
            selectedPageID: Binding(
                get: { activePage?.id },
                set: { newID in
                    guard newID != router.activePageID else { return }
                    if let newID,
                       let curIdx = activePage.flatMap({ cur in orderedPages.firstIndex(where: { $0.id == cur.id }) }),
                       let targetIdx = orderedPages.firstIndex(where: { $0.id == newID }) {
                        canvasViewModel.pendingPageFlipDirection = (targetIdx >= curIdx) ? .next : .previous
                    }
                    canvasViewModel.flushPendingSavesImmediately()
                    router.activePageID = newID
                    if metrics.shouldOverlayPageSidebar {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                            isSidebarVisible = false
                        }
                    }
                }
            ),
            thumbnailRefreshToken: canvasViewModel.thumbnailRefreshToken,
            onRequestImportPDF: {
                activeDocumentImport = .pdfBackground
            }
        )
    }

    private func toggleCurrentPageBookmark() {
        guard let page = activePage else { return }
        page.isBookmarked.toggle()
        page.bookmarkedAt = page.isBookmarked ? Date() : nil
        page.updatedAt = Date()
        notebook.updatedAt = Date()
        try? modelContext.save()
        HapticFeedbackEngine.shared.toolSelected()
        router.showToast(
            page.isBookmarked
                ? "已加入书签：第 \(page.pageIndex + 1) 页（点击页码胶囊可命名与配色）"
                : "已取消第 \(page.pageIndex + 1) 页书签"
        )
    }

    // MARK: - Wiring & Initialization

    private func ensureNotebookHasAtLeastOnePage() {
        if notebook.sortedPages.isEmpty {
            let now = Date()
            let page = NotePage(
                pageIndex: 0,
                paperTemplate: notebook.defaultPaperTemplate,
                paperColor: notebook.defaultPaperColor,
                size: notebook.defaultPageSize.size,
                notebook: notebook,
                createdAt: now,
                updatedAt: now
            )
            modelContext.insert(page)
            try? modelContext.save()
            router.activePageID = page.id
        } else if router.activePageID == nil || !orderedPages.contains(where: { $0.id == router.activePageID }) {
            let fallbackIdx = max(0, min(notebook.lastOpenedPageIndex, orderedPages.count - 1))
            router.activePageID = orderedPages[fallbackIdx].id
        }
    }

    private func bindCanvasViewModelCallbacks() {
        canvasViewModel.onOpenExternalURL = { url in
            router.externalPreviewURL = url
        }
        canvasViewModel.onNavigateInternalLink = { internalLink in
            canvasViewModel.flushPendingSavesImmediately()
            router.navigateToInternalLink(
                internalLink,
                currentNotebookTitle: notebook.title,
                currentPageLabel: activePage?.displayTitle,
                in: modelContext
            )
        }
        canvasViewModel.onRequestInsertPhoto = {
            isPresentingPhotoPicker = true
        }
        canvasViewModel.onRequestImportPDF = {
            activeDocumentImport = .pdfBackground
        }
        canvasViewModel.onRequestImportAudio = {
            activeDocumentImport = .audioAttachment
        }
        canvasViewModel.onRequestEditImage = { element in
            editingImageElement = element
        }
        canvasViewModel.onRequestEditRichText = { element in
            canvasViewModel.editingRichTextID = element.id
        }
        canvasViewModel.onToastMessage = { message in
            router.showToast(message)
        }
    }

    // MARK: - Live In-App Synchronized Recording (#9)

    private func startLiveSynchronizedRecording() {
        guard let page = activePage else { return }
        Task {
            let started = await recorderService.startRecording(
                in: notebook.id,
                pageID: page.id,
                pageNumber: page.pageIndex + 1
            )
            if started {
                router.showToast("已开始同步录音：翻页将自动记录时间戳")
            } else if let err = recorderService.lastErrorMessage {
                importErrorMessage = err
            }
        }
    }

    private func stopLiveSynchronizedRecording() {
        guard let completed = recorderService.stopRecording() else { return }

        // If user stayed on the origin page, embed straight into live canvasViewModel;
        // otherwise save directly onto the origin page's overlay JSON and switch to it cleanly.
        if activePage?.id == completed.originPageID {
            let center = visibleInsertionCenter()
            canvasViewModel.addAudioElement(
                mediaFileName: completed.fileName,
                title: completed.title,
                durationSeconds: completed.durationSeconds,
                center: center,
                markers: completed.markers
            )
        } else {
            canvasViewModel.flushPendingSavesImmediately()
            let storage = NoteStorageManager.shared
            var originOverlay = storage.loadOverlayState(
                for: completed.originPageID,
                in: completed.originNotebookID
            )
            let element = AudioElement(
                mediaFileName: completed.fileName,
                title: completed.title,
                durationSeconds: completed.durationSeconds,
                transform: ElementTransform(center: CGPoint(x: 410, y: 180), size: CGSize(width: 290, height: 76)),
                accentColorHex: "#DC2626",
                markers: completed.markers,
                zIndex: originOverlay.nextZIndex()
            )
            originOverlay.audioElements.append(element)
            try? storage.saveOverlayState(originOverlay, for: completed.originPageID, in: completed.originNotebookID)
            router.activePageID = completed.originPageID
        }

        router.showToast("已嵌入同步录音（含 \(completed.markers.count) 个页码节点）")
    }

    private func insertStickerImageOntoCanvas(_ image: UIImage, name: String) {
        guard let page = activePage else { return }
        do {
            let fileName = try NoteStorageManager.shared.saveImage(
                image,
                compressionQuality: 1.0,
                preserveAlpha: true,
                for: page.id,
                in: notebook.id
            )
            let center = visibleInsertionCenter()
            var element = canvasViewModel.addImageElement(
                mediaFileName: fileName,
                naturalSize: image.size,
                center: center
            )
            element.showsShadow = false
            element.cornerRadius = 0
            canvasViewModel.commitOverlayMutation(recordUndo: false) { state in
                if let idx = state.imageElements.firstIndex(where: { $0.id == element.id }) {
                    state.imageElements[idx] = element
                }
            }
            HapticFeedbackEngine.shared.toolSelected()
            router.showToast("已插入图元「\(name)」")
        } catch {
            importErrorMessage = "图元插入失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Finger Page-Flip & Auto-Add-Page (Hand-Pencil Coordination)

    private func handleFingerSwipeNextPage() {
        let pages = orderedPages
        guard let current = activePage,
              let idx = pages.firstIndex(where: { $0.id == current.id }) else {
            return
        }

        canvasViewModel.flushPendingSavesImmediately()
        canvasViewModel.pendingPageFlipDirection = .next

        if idx + 1 < pages.count {
            let nextPage = pages[idx + 1]
            router.activePageID = nextPage.id
            notebook.lastOpenedPageIndex = nextPage.pageIndex
            try? modelContext.save()
            HapticFeedbackEngine.shared.toolSelected()
            router.showToast("第 \(nextPage.pageIndex + 1) / \(pages.count) 页")
        } else {
            appendNewPageAtEnd()
        }
    }

    private func handleFingerSwipePreviousPage() {
        let pages = orderedPages
        guard let current = activePage,
              let idx = pages.firstIndex(where: { $0.id == current.id }),
              idx > 0 else {
            return
        }

        canvasViewModel.flushPendingSavesImmediately()
        canvasViewModel.pendingPageFlipDirection = .previous
        let prevPage = pages[idx - 1]
        router.activePageID = prevPage.id
        notebook.lastOpenedPageIndex = prevPage.pageIndex
        try? modelContext.save()
        HapticFeedbackEngine.shared.toolSelected()
        router.showToast("第 \(prevPage.pageIndex + 1) / \(pages.count) 页")
    }

    private func appendNewPageAtEnd() {
        let pages = orderedPages
        let now = Date()
        let newPage = NotePage(
            pageIndex: pages.count,
            title: "",
            isBookmarked: false,
            paperTemplate: notebook.defaultPaperTemplate,
            paperColor: notebook.defaultPaperColor,
            size: notebook.defaultPageSize.size,
            notebook: notebook,
            createdAt: now,
            updatedAt: now
        )
        modelContext.insert(newPage)
        var updatedOrder = pages
        updatedOrder.append(newPage)
        notebook.reindexPages(using: updatedOrder)
        notebook.lastOpenedPageIndex = newPage.pageIndex
        notebook.updatedAt = now
        try? modelContext.save()

        PageThumbnailGenerator.generateAndSaveThumbnail(for: newPage)
        router.activePageID = newPage.id
        canvasViewModel.thumbnailRefreshToken = UUID()
        HapticFeedbackEngine.shared.tapePathCompleted(at: .zero)
        router.showToast("已自动新建第 \(newPage.pageIndex + 1) 页")
    }

    private func applyCustomTemplateToCurrentPage(_ template: CustomPaperTemplate) {
        guard let page = activePage else { return }
        page.customTemplateID = template.id
        page.pdfBackgroundFileName = nil
        page.pdfBackgroundPageIndex = nil
        page.pageSize = template.pageSize
        page.updatedAt = Date()
        notebook.updatedAt = Date()
        NoteStorageManager.shared.invalidateThumbnailCache(
            for: page.id,
            in: notebook.id,
            fileName: page.thumbnailFileName
        )
        try? modelContext.save()
        PageThumbnailGenerator.generateAndSaveThumbnail(for: page)
        canvasViewModel.thumbnailRefreshToken = UUID()
        router.showToast("已将「\(template.name)」应用为当前页模板")
    }

    private func insertNewPageWithCustomTemplate(_ template: CustomPaperTemplate) {
        let now = Date()
        var ordered = orderedPages
        let anchorIdx = activePage.flatMap { cur in ordered.firstIndex(where: { $0.id == cur.id }) } ?? max(0, ordered.count - 1)
        let insertionIndex = ordered.isEmpty ? 0 : min(ordered.count, anchorIdx + 1)

        let newPage = NotePage(
            pageIndex: insertionIndex,
            title: template.name,
            isBookmarked: false,
            paperTemplate: .blank,
            paperColor: .white,
            size: template.pageSize,
            notebook: notebook,
            createdAt: now,
            updatedAt: now
        )
        newPage.customTemplateID = template.id
        modelContext.insert(newPage)
        ordered.insert(newPage, at: insertionIndex)
        notebook.reindexPages(using: ordered)
        notebook.lastOpenedPageIndex = newPage.pageIndex
        notebook.updatedAt = now
        try? modelContext.save()

        PageThumbnailGenerator.generateAndSaveThumbnail(for: newPage)
        canvasViewModel.pendingPageFlipDirection = .next
        router.activePageID = newPage.id
        canvasViewModel.thumbnailRefreshToken = UUID()
        router.showToast("已用自定义模板「\(template.name)」新建第 \(newPage.pageIndex + 1) 页")
    }

    // MARK: - Media Insertion Handlers

    private func visibleInsertionCenter() -> CGPoint {
        if let container = canvasContainerBox.container {
            return container.visiblePageCenterPoint()
        }
        let size = activePage?.pageSize ?? PageSizePreset.a4Portrait.size
        return CGPoint(x: size.width * 0.5, y: size.height * 0.45)
    }

    private func insertRichTextAtVisibleCenter() {
        let center = visibleInsertionCenter()
        canvasViewModel.interactionMode = .richText
        _ = canvasViewModel.createRichTextElement(at: center, initialText: "")
        HapticFeedbackEngine.shared.toolSelected()
    }

    private func handlePickedPhotoItem(_ item: PhotosPickerItem) async {
        guard let page = activePage else { return }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                importErrorMessage = "无法读取所选相册图片。"
                return
            }

            let fileName = try NoteStorageManager.shared.saveImage(
                image,
                compressionQuality: 0.88,
                preserveAlpha: false,
                for: page.id,
                in: notebook.id
            )

            let center = visibleInsertionCenter()
            canvasViewModel.addImageElement(
                mediaFileName: fileName,
                naturalSize: image.size,
                center: center
            )
            HapticFeedbackEngine.shared.toolSelected()
            router.showToast("已插入图片（双击或点裁剪可调节裁剪与透明度）")
        } catch {
            importErrorMessage = "图片导入失败：\(error.localizedDescription)"
        }
    }

    private func handleDroppedPDF(from tempURL: URL) {
        defer {
            let stagingDir = tempURL.deletingLastPathComponent()
            if stagingDir.lastPathComponent.hasPrefix("NoteAppDrops-") {
                try? FileManager.default.removeItem(at: stagingDir)
            } else {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }
        handleImportedPDF(from: tempURL)
    }

    private func handleImportedPDF(from url: URL) {
        do {
            let info = try NoteStorageManager.shared.importPDFDocument(
                from: url,
                into: notebook.id
            )

            canvasViewModel.flushPendingSavesImmediately()

            let now = Date()
            var ordered = orderedPages
            let anchorIdx = activePage.flatMap { current in
                ordered.firstIndex(where: { $0.id == current.id })
            } ?? max(0, ordered.count - 1)
            let insertionBase = ordered.isEmpty ? 0 : min(ordered.count, anchorIdx + 1)

            var createdPages: [NotePage] = []
            for pdfIdx in 0..<info.pageCount {
                let pageSize = (pdfIdx < info.normalizedPageSizes.count)
                    ? info.normalizedPageSizes[pdfIdx]
                    : PageSizePreset.a4Portrait.size
                let title = info.pageCount > 1
                    ? "\(info.originalTitle) (\(pdfIdx + 1)/\(info.pageCount))"
                    : info.originalTitle

                let newPage = NotePage(
                    pageIndex: insertionBase + pdfIdx,
                    title: title,
                    isBookmarked: false,
                    paperTemplate: .blank,
                    paperColor: .white,
                    size: pageSize,
                    pdfBackgroundFileName: info.fileName,
                    pdfBackgroundPageIndex: pdfIdx,
                    notebook: notebook,
                    createdAt: now,
                    updatedAt: now
                )
                modelContext.insert(newPage)
                createdPages.append(newPage)
            }

            ordered.insert(contentsOf: createdPages, at: insertionBase)
            notebook.reindexPages(using: ordered)
            notebook.updatedAt = now
            try? modelContext.save()

            if let firstImported = createdPages.first {
                router.activePageID = firstImported.id
                notebook.lastOpenedPageIndex = firstImported.pageIndex
                PageThumbnailGenerator.generateAndSaveThumbnail(for: firstImported)
            }

            canvasViewModel.thumbnailRefreshToken = UUID()
            HapticFeedbackEngine.shared.toolSelected()
            router.showToast("已导入 PDF《\(info.originalTitle)》（共 \(info.pageCount) 页）")
        } catch {
            importErrorMessage = error.localizedDescription
        }
    }

    private func handleImportedAudio(from url: URL) async {
        guard let page = activePage else { return }
        do {
            let info = try await NoteStorageManager.shared.importAudioFile(
                from: url,
                for: page.id,
                in: notebook.id
            )
            let center = visibleInsertionCenter()
            canvasViewModel.addAudioElement(
                mediaFileName: info.fileName,
                title: info.originalTitle,
                durationSeconds: info.durationSeconds,
                center: center
            )
            HapticFeedbackEngine.shared.toolSelected()
            router.showToast("已插入音频「\(info.originalTitle)」")
        } catch {
            importErrorMessage = error.localizedDescription
        }
    }

    private func toggleAudioPlayback(for element: AudioElement, on page: NotePage) {
        let url = NoteStorageManager.shared.audioURL(
            fileName: element.mediaFileName,
            for: page.id,
            in: notebook.id
        )
        audioManager.togglePlayback(for: element, fileURL: url)
        if let err = audioManager.lastErrorMessage {
            importErrorMessage = err
        }
    }

    private func handleTappedHyperlink(_ url: URL) {
        if let internalLink = InternalPageLink.parse(from: url) {
            canvasViewModel.editingRichTextID = nil
            canvasViewModel.flushPendingSavesImmediately()
            router.navigateToInternalLink(
                internalLink,
                currentNotebookTitle: notebook.title,
                currentPageLabel: activePage?.displayTitle,
                in: modelContext
            )
        } else {
            router.externalPreviewURL = url
        }
    }
}

/// Weak reference box holding the live UIKit `HybridCanvasContainerView` without creating retain cycles.
private final class WeakCanvasContainerBox {
    weak var container: HybridCanvasContainerView?
}
