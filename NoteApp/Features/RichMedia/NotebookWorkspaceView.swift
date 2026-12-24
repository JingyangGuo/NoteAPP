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

    public let notebook: Notebook
    public let router: NavigationRouter

    @State private var canvasViewModel = CanvasViewModel()
    @State private var audioManager = AudioPlayerManager.shared
    @State private var isSidebarVisible: Bool = true
    @State private var canvasContainerBox = WeakCanvasContainerBox()

    // Media pickers & editors
    @State private var isPresentingPhotoPicker: Bool = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var activeDocumentImport: DocumentImportKind?
    @State private var editingImageElement: ImageElement?
    @State private var isEditingNotebookCover: Bool = false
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

    // MARK: - Body

    public var body: some View {
        VStack(spacing: 0) {
            CanvasToolbarView(
                viewModel: canvasViewModel,
                pageNumber: activePageNumber,
                totalPages: orderedPages.count,
                isSidebarVisible: isSidebarVisible,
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
                onEditNotebookCover: {
                    isEditingNotebookCover = true
                }
            )

            HStack(spacing: 0) {
                if isSidebarVisible {
                    PageThumbnailSidebarView(
                        notebook: notebook,
                        selectedPageID: Binding(
                            get: { activePage?.id },
                            set: { newID in
                                guard newID != router.activePageID else { return }
                                canvasViewModel.flushPendingSavesImmediately()
                                router.activePageID = newID
                            }
                        ),
                        thumbnailRefreshToken: canvasViewModel.thumbnailRefreshToken,
                        onRequestImportPDF: {
                            activeDocumentImport = .pdfBackground
                        }
                    )
                    .frame(width: 196)
                    .transition(.move(edge: .leading))

                    Divider()
                }

                // Center Hybrid Canvas Stage + Floating Overlays
                ZStack {
                    if let page = activePage {
                        HybridCanvasRepresentable(
                            page: page,
                            viewModel: canvasViewModel,
                            activeAudioID: audioManager.activeAudioID,
                            isAudioPlaying: audioManager.isPlaying,
                            audioProgress: audioManager.progress,
                            onToggleAudioPlayback: { audioElement in
                                toggleAudioPlayback(for: audioElement, on: page)
                            },
                            onSwipeNextPage: {
                                handleFingerSwipeNextPage()
                            },
                            onSwipePreviousPage: {
                                handleFingerSwipePreviousPage()
                            },
                            onContainerReady: { container in
                                canvasContainerBox.container = container
                            }
                        )
                        .ignoresSafeArea(.container, edges: .bottom)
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
                    .allowsHitTesting(router.backHistory.last != nil)

                    // Floating Docked Rich Text Editor Panel (NSAttributedString + Hyperlinks)
                    if let editingText = activeEditingRichTextElement {
                        Color.black.opacity(0.16)
                            .ignoresSafeArea()
                            .onTapGesture {
                                canvasViewModel.editingRichTextID = nil
                            }
                            .transition(.opacity)

                        VStack {
                            Spacer(minLength: 16)
                            RichTextFormattingBar(
                                element: editingText,
                                currentNotebookID: notebook.id,
                                onCommit: { updatedElement in
                                    canvasViewModel.commitOverlayMutation { state in
                                        if let idx = state.textElements.firstIndex(where: { $0.id == updatedElement.id }) {
                                            state.textElements[idx] = updatedElement
                                        }
                                    }
                                    canvasViewModel.editingRichTextID = nil
                                    canvasViewModel.selectedElementID = updatedElement.id
                                    HapticFeedbackEngine.shared.toolSelected()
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
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    // Bottom Docked Mini Audio Player Bar
                    if audioManager.activeAudioID != nil && activeEditingRichTextElement == nil {
                        VStack {
                            Spacer()
                            AudioMiniPlayerOverlayView(playerManager: audioManager)
                                .padding(.bottom, 18)
                                .padding(.horizontal, 20)
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.28, dampingFraction: 0.86), value: activeEditingRichTextElement?.id)
                .animation(.spring(response: 0.28, dampingFraction: 0.86), value: audioManager.activeAudioID)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .onAppear {
            ensureNotebookHasAtLeastOnePage()
            bindCanvasViewModelCallbacks()
        }
        .onDisappear {
            canvasViewModel.flushPendingSavesImmediately()
            try? modelContext.save()
        }
        .onChange(of: notebook.id) { _, _ in
            ensureNotebookHasAtLeastOnePage()
            bindCanvasViewModelCallbacks()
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
        .sheet(isPresented: $isEditingNotebookCover) {
            CreateNotebookSheet(editingNotebook: notebook) { _ in
                canvasViewModel.thumbnailRefreshToken = UUID()
                router.showToast("已更新笔记本封面与默认模板")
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

    // MARK: - Wiring & Initialization

    private func ensureNotebookHasAtLeastOnePage() {
        if notebook.pages.isEmpty {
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
    }

    // MARK: - Finger Page-Flip & Auto-Add-Page (Hand-Pencil Coordination)

    private func handleFingerSwipeNextPage() {
        let pages = orderedPages
        guard let current = activePage,
              let idx = pages.firstIndex(where: { $0.id == current.id }) else {
            return
        }

        canvasViewModel.flushPendingSavesImmediately()

        if idx + 1 < pages.count {
            let nextPage = pages[idx + 1]
            router.activePageID = nextPage.id
            notebook.lastOpenedPageIndex = nextPage.pageIndex
            try? modelContext.save()
            HapticFeedbackEngine.shared.toolSelected()
            router.showToast("第 \(nextPage.pageIndex + 1) / \(pages.count) 页")
        } else {
            // Swiping left on the last page automatically appends a fresh page (GoodNotes behavior)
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
    }

    private func handleFingerSwipePreviousPage() {
        let pages = orderedPages
        guard let current = activePage,
              let idx = pages.firstIndex(where: { $0.id == current.id }),
              idx > 0 else {
            return
        }

        canvasViewModel.flushPendingSavesImmediately()
        let prevPage = pages[idx - 1]
        router.activePageID = prevPage.id
        notebook.lastOpenedPageIndex = prevPage.pageIndex
        try? modelContext.save()
        HapticFeedbackEngine.shared.toolSelected()
        router.showToast("第 \(prevPage.pageIndex + 1) / \(pages.count) 页")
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
