import UIKit
import PencilKit
import PDFKit

/// Core dual-layer hybrid canvas container implementing GoodNotes-grade zoom/pan (`UIScrollView`),
/// native Apple Notes ink rendering (`PKCanvasView` + `PKToolPicker`), top interactive object layer
/// (`InteractiveOverlayView`), Study Tape engine (`StudyTapeDrawingOverlayView`),
/// and full Apple Pencil Pro hardware integration (Squeeze Radial Palette, Barrel Roll & Tilt Hover Cursor, Haptics).
public final class HybridCanvasContainerView: UIView {

    // MARK: - Connected ViewModel & Handlers

    public weak var viewModel: CanvasViewModel?
    /// Direct audio toggle bridge wired by `HybridCanvasRepresentable` -> Stage 4 `AudioPlayerManager`.
    public var onToggleAudioHandler: ((AudioElement) -> Void)?
    /// Finger-only swipe callbacks for hand-pencil coordination (flip page / auto-add page on last page).
    public var onSwipeNextPage: (() -> Void)?
    public var onSwipePreviousPage: (() -> Void)?
    /// Invoked when a PDF document is dropped onto the canvas via iPadOS Drag & Drop.
    public var onDropPDFURL: ((URL) -> Void)?

    // MARK: - Nested Layer Hierarchy

    private let outerScrollView = UIScrollView()
    private let pageContentView = UIView()
    private let paperBackgroundView = PaperBackgroundView()
    private let searchHighlightLayer = CAShapeLayer()
    private let pkCanvasView = PKCanvasView()
    public let interactiveOverlayView = InteractiveOverlayView()
    private let zoomTargetReticleView = ZoomTargetReticleView()
    private let tapeDrawingOverlay = StudyTapeDrawingOverlayView()
    private let laserPointerOverlay = LaserPointerOverlayView()
    private let scribbleToTextOverlay = ScribbleToTextOverlayView()

    // Floating Apple Pencil Pro hardware chrome, Drag & Drop reticle, and Zoom Writing Window (viewport space)
    private let zoomWritingWindowView = ZoomWritingWindowView()
    private let dropTargetIndicatorView = CanvasDropTargetIndicatorView()
    private let dropCoordinator = CanvasDropCoordinator()
    private let radialPaletteView = RadialToolPaletteView()
    private let pencilController = PencilProInteractionController()

    // Procreate / GoodNotes muscle-memory multi-touch Undo / Redo gestures (direct finger taps only)
    private lazy var twoFingerTapUndo = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerUndoTap(_:)))
    private lazy var threeFingerTapRedo = UITapGestureRecognizer(target: self, action: #selector(handleThreeFingerRedoTap(_:)))

    // GoodNotes-style edge-pull page-turn indicator pill & state (replaces overly sensitive UISwipeGestureRecognizer)
    private let pagePullIndicatorView = EdgePagePullIndicatorView()
    private var armedEdgePullDirection: PageFlipDirection?
    private var didFireEdgePullHaptic: Bool = false
    private var lastPullIndicatorTitle: String = ""
    private var lastPullIndicatorDirection: PageFlipDirection?
    private var lastPullIndicatorArmed: Bool = false
    private var isHidingPullIndicator: Bool = false

    // Draw & Hold stillness detector (concurrent non-cancelling gesture on PKCanvasView)
    private lazy var shapeHoldTracker = UIPanGestureRecognizer(target: self, action: #selector(handleShapeHoldTracking(_:)))
    private var shapeHoldTimer: Timer?
    private var shapeHoldStartLocation: CGPoint = .zero
    private var shapeHoldAnchorLocation: CGPoint = .zero
    private var shapeHoldMaxDistance: CGFloat = 0
    private var isArmedForShapeSnap: Bool = false

    // Native Apple PencilKit Tool Picker
    private let toolPicker = PKToolPicker()

    // MARK: - Internal State Tracking

    private var loadedPageID: UUID?
    private var loadedPageSize: CGSize = PageSizePreset.a4Portrait.size
    private var loadedPDFSignature: String?
    private var lastAppliedToolToken: UUID?
    private var lastAppliedFavoriteToken: UUID?
    private var lastAppliedInkCommandToken: UUID?
    private var lastAppliedFitToken: UUID?
    private var lastAppliedZoomStepToken: UUID?
    private var lastAppliedInkUndoToken: UUID?
    private var lastAppliedInkRedoToken: UUID?
    private var isProgrammaticallyUpdatingDrawing: Bool = false
    private var isExecutingInkUndoRedo: Bool = false
    private var isZoomWindowVisible: Bool = false
    private var previousNonEraserTool: PKTool = PKInkingTool(.pen, color: UIColor(hex: "#1D2433"), width: 4.0)
    private var hasPerformedInitialFit: Bool = false
    private var lastFitZoomScale: CGFloat = 1.0
    private var lastBoundsSize: CGSize = .zero
    private weak var activeFlipOverlayView: UIView?
    private let audioProgressObserverID = UUID()
    private var isAudioProgressObserverRegistered: Bool = false
    private var lastSearchHighlightPageID: UUID?
    private var lastSearchHighlightRects: [CGRect] = []

    // MARK: - Init

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
        setupPencilProHardware()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupHierarchy()
        setupPencilProHardware()
    }

    // MARK: - Hierarchy & Configuration

    private func setupHierarchy() {
        backgroundColor = UIColor.systemGroupedBackground
        isMultipleTouchEnabled = true

        // 1. Outer UIScrollView handles ALL pinch zooming (0.40x - 5.0x) and two-finger panning
        // CRITICAL: `canCancelContentTouches = true` is required so 2-finger pinch can take over cleanly
        // when fingers land on PKCanvasView or overlay subviews!
        outerScrollView.delegate = self
        outerScrollView.minimumZoomScale = 0.40
        outerScrollView.maximumZoomScale = 5.0
        outerScrollView.bouncesZoom = true
        outerScrollView.isMultipleTouchEnabled = true
        outerScrollView.showsHorizontalScrollIndicator = true
        outerScrollView.showsVerticalScrollIndicator = true
        outerScrollView.alwaysBounceVertical = true
        outerScrollView.alwaysBounceHorizontal = true
        outerScrollView.delaysContentTouches = false
        outerScrollView.canCancelContentTouches = true
        outerScrollView.contentInsetAdjustmentBehavior = .never
        outerScrollView.backgroundColor = .clear
        addSubview(outerScrollView)

        // 2. Page content container (zoomed as one atomic unit so all layers stay pixel-locked)
        pageContentView.backgroundColor = .white
        pageContentView.isMultipleTouchEnabled = true
        pageContentView.layer.cornerRadius = 6
        pageContentView.layer.masksToBounds = false
        pageContentView.layer.shadowColor = UIColor.black.cgColor
        pageContentView.layer.shadowOpacity = 0.14
        pageContentView.layer.shadowRadius = 16
        pageContentView.layer.shadowOffset = CGSize(width: 0, height: 6)
        outerScrollView.addSubview(pageContentView)

        // 2a. Vector paper template / PDF background
        paperBackgroundView.layer.cornerRadius = 6
        paperBackgroundView.layer.masksToBounds = true
        pageContentView.addSubview(paperBackgroundView)

        // 2a-bis. Live PDF / RichText keyword search highlight layer (#11)
        searchHighlightLayer.fillColor = UIColor.systemYellow.withAlphaComponent(0.42).cgColor
        searchHighlightLayer.strokeColor = UIColor.systemOrange.withAlphaComponent(0.85).cgColor
        searchHighlightLayer.lineWidth = 1.6
        pageContentView.layer.addSublayer(searchHighlightLayer)

        // 2b. Bottom native Apple Notes handwriting layer (PKCanvasView)
        // CRITICAL: Disable PKCanvasView's internal pinch & pan gesture recognizers so two-finger
        // pinch zoom and panning pass directly to `outerScrollView` with zero gesture stealing!
        pkCanvasView.isScrollEnabled = false
        pkCanvasView.isMultipleTouchEnabled = true
        pkCanvasView.minimumZoomScale = 1.0
        pkCanvasView.maximumZoomScale = 1.0
        pkCanvasView.bouncesZoom = false
        disableInternalPKScrollAndPinchGestures()
        pkCanvasView.backgroundColor = .clear
        pkCanvasView.isOpaque = false
        pkCanvasView.delegate = self
        pkCanvasView.drawingPolicy = .pencilOnly
        pkCanvasView.tool = previousNonEraserTool
        pageContentView.addSubview(pkCanvasView)

        // 2c. Top unified interactive overlay layer (Study Tapes, Rich Text, Images, Audio)
        interactiveOverlayView.delegate = self
        pageContentView.addSubview(interactiveOverlayView)

        // 2c-bis. Draggable blue target reticle for GoodNotes-style Magnified Writing Window
        zoomTargetReticleView.onTargetOriginDragged = { [weak self] newOrigin in
            self?.zoomWritingWindowView.setTargetOriginFromReticle(newOrigin)
        }
        pageContentView.addSubview(zoomTargetReticleView)

        // 2d. Dedicated live Study Tape drawing surface (only enabled in .studyTape mode)
        tapeDrawingOverlay.isUserInteractionEnabled = false
        tapeDrawingOverlay.onFinishTapeStroke = { [weak self] points in
            guard let self, let vm = self.viewModel else { return }
            vm.addStudyTape(points: points)
        }
        tapeDrawingOverlay.onTapExistingPoint = { [weak self] point in
            guard let self, let vm = self.viewModel else { return }
            if let hitTape = self.interactiveOverlayView.hitTestStudyTape(at: point) {
                if let revealed = vm.toggleStudyTape(id: hitTape.id) {
                    let ptInSelf = self.pageContentView.convert(point, to: self)
                    HapticFeedbackEngine.shared.studyTapeToggled(isRevealed: revealed, at: ptInSelf)
                }
            }
        }
        pageContentView.addSubview(tapeDrawingOverlay)

        // 2e. Ephemeral Laser Pointer overlay (#2)
        laserPointerOverlay.isUserInteractionEnabled = false
        pageContentView.addSubview(laserPointerOverlay)

        // 2f. Scribble-to-Text Smart Handwriting OCR Pen overlay (#15B)
        scribbleToTextOverlay.isUserInteractionEnabled = false
        scribbleToTextOverlay.onStatusChanged = { [weak self] status in
            self?.viewModel?.ocrPenStatusMessage = status
        }
        scribbleToTextOverlay.onRecognizedText = { [weak self] text, bbox in
            guard let self, let vm = self.viewModel else { return }
            let center = CGPoint(x: bbox.midX, y: bbox.midY)
            var created = vm.createRichTextElement(at: center, initialText: text)
            let desiredW = max(180, min(520, bbox.width + 64))
            let desiredH = max(68, min(360, bbox.height + 44))
            created.transform.size = CodableSize(width: Double(desiredW), height: Double(desiredH))
            vm.commitOverlayMutation(recordUndo: false) { state in
                if let idx = state.textElements.firstIndex(where: { $0.id == created.id }) {
                    state.textElements[idx] = created
                }
            }
            // Keep editing closed so the user can keep writing more words continuously like Apple Notes!
            vm.editingRichTextID = nil
            vm.selectedElementID = created.id
            vm.onToastMessage?("识字笔已转换：「\(text.prefix(18))」")
        }
        pageContentView.addSubview(scribbleToTextOverlay)

        // Draw & Hold non-interfering stillness observer on PKCanvasView (#1) — Pencil ONLY so fingers never conflict
        shapeHoldTracker.cancelsTouchesInView = false
        shapeHoldTracker.delaysTouchesBegan = false
        shapeHoldTracker.delaysTouchesEnded = false
        shapeHoldTracker.maximumNumberOfTouches = 1
        shapeHoldTracker.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        shapeHoldTracker.delegate = self
        pkCanvasView.addGestureRecognizer(shapeHoldTracker)

        // 3. Viewport-space Edge-Pull Indicator, Magnified Writing Window, Drag & Drop Reticle, and Radial Squeeze Palette
        pagePullIndicatorView.isHidden = true
        addSubview(pagePullIndicatorView)

        zoomWritingWindowView.isHidden = true
        zoomWritingWindowView.onDrawingCommitted = { [weak self] updatedDrawing in
            guard let self, let vm = self.viewModel else { return }
            self.applyProgrammaticDrawingWithUndo(updatedDrawing, vm: vm, syncZoomWindow: false)
        }
        zoomWritingWindowView.onTargetRectChanged = { [weak self] rect, showsAutoAdvance in
            guard let self else { return }
            self.zoomTargetReticleView.update(targetRect: rect, showsAutoAdvanceShade: showsAutoAdvance)
            self.ensureZoomTargetVisibleAboveZoomWindow(rect)
        }
        zoomWritingWindowView.onRequestClose = { [weak self] in
            guard let self, let vm = self.viewModel else { return }
            vm.isZoomWindowActive = false
            self.syncZoomWindowVisibility(from: vm, animated: true)
        }
        addSubview(zoomWritingWindowView)

        addSubview(dropTargetIndicatorView)
        addSubview(radialPaletteView)

        radialPaletteView.onSelectAction = { [weak self] action in
            guard let self, let vm = self.viewModel else { return }
            vm.applyRadialAction(action)
            self.executeToolRequestIfNeeded(from: vm)
            self.syncModeAndToolPicker(from: vm)
        }

        // 2-finger tap Undo / 3-finger tap Redo (direct finger touches only — zero Pencil conflict)
        twoFingerTapUndo.numberOfTouchesRequired = 2
        twoFingerTapUndo.numberOfTapsRequired = 1
        twoFingerTapUndo.cancelsTouchesInView = false
        twoFingerTapUndo.delaysTouchesBegan = false
        twoFingerTapUndo.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        twoFingerTapUndo.delegate = self

        threeFingerTapRedo.numberOfTouchesRequired = 3
        threeFingerTapRedo.numberOfTapsRequired = 1
        threeFingerTapRedo.cancelsTouchesInView = false
        threeFingerTapRedo.delaysTouchesBegan = false
        threeFingerTapRedo.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        threeFingerTapRedo.delegate = self

        twoFingerTapUndo.require(toFail: threeFingerTapRedo)
        addGestureRecognizer(twoFingerTapUndo)
        addGestureRecognizer(threeFingerTapRedo)

        setupDropInteraction()

        // Attach PencilKit ToolPicker observers to main canvas + self only (never zoom canvas directly,
        // otherwise toggling PencilKit's ruler mirrors the ruler into the compact zoom writing window!).
        toolPicker.addObserver(pkCanvasView)
        toolPicker.addObserver(self)
    }

    private func setupDropInteraction() {
        dropCoordinator.convertViewportPointToPage = { [weak self] viewportPoint in
            guard let self else { return viewportPoint }
            let raw = self.convert(viewportPoint, to: self.pageContentView)
            let clampedX = max(48, min(max(48, self.loadedPageSize.width - 48), raw.x))
            let clampedY = max(48, min(max(48, self.loadedPageSize.height - 48), raw.y))
            return CGPoint(x: clampedX, y: clampedY)
        }
        dropCoordinator.onHoverLocationChanged = { [weak self] viewportPoint in
            self?.dropTargetIndicatorView.update(location: viewportPoint)
        }
        dropCoordinator.onDropImage = { [weak self] image, pagePoint in
            guard let self, let vm = self.viewModel,
                  let pageID = vm.pageID, let notebookID = vm.notebookID else { return }
            if let fileName = try? NoteStorageManager.shared.saveImage(
                image,
                compressionQuality: 0.90,
                preserveAlpha: true,
                for: pageID,
                in: notebookID
            ) {
                vm.addImageElement(mediaFileName: fileName, naturalSize: image.size, center: pagePoint)
                let ptInSelf = self.pageContentView.convert(pagePoint, to: self)
                HapticFeedbackEngine.shared.tapePathCompleted(at: ptInSelf)
                vm.onToastMessage?("已拖放插入图片")
            }
        }
        dropCoordinator.onDropText = { [weak self] text, pagePoint in
            guard let self, let vm = self.viewModel else { return }
            var created = vm.createRichTextElement(at: pagePoint, initialText: text)
            let measured = created.decodedAttributedString().boundingRect(
                with: CGSize(width: 300, height: 480),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            )
            let desiredW = max(180, min(360, ceil(measured.width) + 36))
            let desiredH = max(64, min(420, ceil(measured.height) + 32))
            created.transform.size = CodableSize(width: Double(desiredW), height: Double(desiredH))
            vm.commitOverlayMutation(recordUndo: false) { state in
                if let idx = state.textElements.firstIndex(where: { $0.id == created.id }) {
                    state.textElements[idx] = created
                }
            }
            vm.editingRichTextID = nil
            vm.selectedElementID = created.id
            let ptInSelf = self.pageContentView.convert(pagePoint, to: self)
            HapticFeedbackEngine.shared.tapePathCompleted(at: ptInSelf)
            vm.onToastMessage?("已拖放插入文本卡片")
        }
        dropCoordinator.onDropURL = { [weak self] url, title, pagePoint in
            guard let self, let vm = self.viewModel else { return }
            _ = vm.createRichTextWithHyperlink(at: pagePoint, url: url, title: title)
            let ptInSelf = self.pageContentView.convert(pagePoint, to: self)
            HapticFeedbackEngine.shared.tapePathCompleted(at: ptInSelf)
            vm.onToastMessage?("已拖放插入可点击链接")
        }
        dropCoordinator.onDropPDFFileURL = { [weak self] tempURL in
            guard let self else { return }
            HapticFeedbackEngine.shared.tapePathCompleted(at: CGPoint(x: self.bounds.midX, y: self.bounds.midY))
            self.onDropPDFURL?(tempURL)
        }
        addInteraction(UIDropInteraction(delegate: dropCoordinator))
    }

    private func setupPencilProHardware() {
        HapticFeedbackEngine.shared.attach(to: self)
        pencilController.delegate = self
        pencilController.attach(to: self)
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            HapticFeedbackEngine.shared.attach(to: self)
            pencilController.attach(to: self)
            syncAudioProgressObserverRegistration()
            if let vm = viewModel {
                syncModeAndToolPicker(from: vm)
            }
        } else {
            cancelShapeHoldTimer()
            zoomWritingWindowView.cancelAutoAdvanceTimer()
            scribbleToTextOverlay.clearPendingStrokes()
            laserPointerOverlay.clearTrails()
            unregisterAudioProgressObserver()
            toolPicker.setVisible(false, forFirstResponder: pkCanvasView)
            HapticFeedbackEngine.shared.detach(from: self)
        }
    }

    /// Invoked from `HybridCanvasRepresentable.dismantleUIView` on `@MainActor` to release all observers & timers.
    public func prepareForTeardown() {
        cancelShapeHoldTimer()
        zoomWritingWindowView.cancelAutoAdvanceTimer()
        scribbleToTextOverlay.clearPendingStrokes()
        laserPointerOverlay.clearTrails()
        unregisterAudioProgressObserver()
        pencilController.detach()
        toolPicker.setVisible(false, forFirstResponder: pkCanvasView)
        toolPicker.removeObserver(pkCanvasView)
        toolPicker.removeObserver(self)
        HapticFeedbackEngine.shared.detach(from: self)
    }

    private func syncAudioProgressObserverRegistration() {
        let shouldObserve = (window != nil) && interactiveOverlayView.hasAudioElements
        if shouldObserve && !isAudioProgressObserverRegistered {
            isAudioProgressObserverRegistered = true
            AudioPlayerManager.shared.addProgressObserver(id: audioProgressObserverID) { [weak self] activeID, playing, progress in
                self?.interactiveOverlayView.updateAudioPlaybackUI(
                    activeAudioID: activeID,
                    isPlaying: playing,
                    progress: progress
                )
            }
        } else if !shouldObserve && isAudioProgressObserverRegistered {
            unregisterAudioProgressObserver()
        }
    }

    private func unregisterAudioProgressObserver() {
        guard isAudioProgressObserverRegistered else { return }
        isAudioProgressObserverRegistered = false
        AudioPlayerManager.shared.removeProgressObserver(id: audioProgressObserverID)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()

        // CRITICAL: Only reposition outerScrollView when container bounds actually change,
        // and use bounds+center (never .frame) so active 3D layer transforms or scroll rubber-banding
        // NEVER trigger a 120Hz layoutSubviews -> scrollViewDidScroll jitter loop!
        if bounds.size != lastBoundsSize && bounds.width > 10 && bounds.height > 10 {
            let previousWidth = lastBoundsSize.width
            lastBoundsSize = bounds.size
            // Preserve outerScrollView.bounds.origin (contentOffset) so toggling sidebar while zoomed never jumps to top-left!
            let viewportBounds = CGRect(origin: outerScrollView.bounds.origin, size: bounds.size)
            let viewportCenter = CGPoint(x: bounds.midX, y: bounds.midY)

            outerScrollView.bounds = viewportBounds
            outerScrollView.center = viewportCenter
            radialPaletteView.frame = bounds
            layoutZoomWindowFrame()

            if bounds.width > 100 && bounds.height > 100 {
                let widthDelta = abs(bounds.width - previousWidth)
                let wasNearFitWidth = abs(outerScrollView.zoomScale - lastFitZoomScale) <= 0.12
                if !hasPerformedInitialFit || (previousWidth > 100 && widthDelta > 48 && wasNearFitWidth) {
                    // Smoothly re-fit page across Split View resize, Stage Manager drag, rotation, or Duo fold/unfold
                    fitPageToViewportWidth(animated: false)
                    hasPerformedInitialFit = true
                } else {
                    centerPageContentIfNeeded()
                }
            }
        }
    }

    // MARK: - SwiftUI State Synchronization

    public func synchronize(
        with viewModel: CanvasViewModel,
        page: NotePage,
        activeAudioID: UUID?,
        isAudioPlaying: Bool,
        audioProgress: Double
    ) {
        self.viewModel = viewModel

        // 1. Load new page if active page changed
        let pageChanged = (loadedPageID != page.id)
        if pageChanged {
            let flipDirection = viewModel.pendingPageFlipDirection
            viewModel.pendingPageFlipDirection = nil

            // Capture crisp outgoing snapshot BEFORE swapping content for true dual-page 3D flip animation
            var outgoingSnapshot: UIView?
            if flipDirection != nil, loadedPageID != nil, bounds.width > 100, bounds.height > 100 {
                outgoingSnapshot = outerScrollView.snapshotView(afterScreenUpdates: false)
            }

            let drawing = viewModel.loadPage(page)
            loadedPageID = page.id
            loadedPageSize = page.pageSize
            configurePageGeometry(size: page.pageSize)

            isProgrammaticallyUpdatingDrawing = true
            pkCanvasView.drawing = drawing
            pkCanvasView.undoManager?.removeAllActions()
            isProgrammaticallyUpdatingDrawing = false

            viewModel.updateInkUndoState(
                canUndo: pkCanvasView.undoManager?.canUndo ?? false,
                canRedo: pkCanvasView.undoManager?.canRedo ?? false
            )
            hasPerformedInitialFit = false
            if bounds.width > 100 {
                fitPageToViewportWidth(animated: false)
                hasPerformedInitialFit = true
            }

            if let flipDirection {
                play3DPageFlipAnimation(direction: flipDirection, outgoingSnapshot: outgoingSnapshot)
            }
        } else if loadedPageSize != page.pageSize {
            loadedPageSize = page.pageSize
            configurePageGeometry(size: page.pageSize)
        }

        // 2. Sync Paper Template, Custom Template & PDF Background
        paperBackgroundView.paperTemplate = page.paperTemplate
        paperBackgroundView.paperColor = page.paperColor
        paperBackgroundView.customTemplateID = page.customTemplateID

        let pdfSignature = "\(page.notebook?.id.uuidString ?? "")-\(page.pdfBackgroundFileName ?? "")-\(page.pdfBackgroundPageIndex ?? -1)"
        if pdfSignature != loadedPDFSignature {
            loadedPDFSignature = pdfSignature
            if let notebookID = page.notebook?.id,
               let pdfName = page.pdfBackgroundFileName,
               let pdfIdx = page.pdfBackgroundPageIndex {
                paperBackgroundView.pdfDocument = NoteStorageManager.shared.loadPDFDocument(
                    fileName: pdfName,
                    in: notebookID
                )
                paperBackgroundView.pdfPageIndex = pdfIdx
            } else {
                paperBackgroundView.pdfDocument = nil
                paperBackgroundView.pdfPageIndex = nil
            }
        }

        // Match PencilKit's ink polarity to paper brightness so dark ink never vanishes in system Dark Mode
        let isDarkPaper = page.paperColor.isDark && !page.hasPDFBackground
        pkCanvasView.overrideUserInterfaceStyle = isDarkPaper ? .dark : .light

        // Keep Magnified Writing Window synchronized with paper, PDF, drawing, and input polarity
        zoomWritingWindowView.configurePage(
            size: page.pageSize,
            template: page.paperTemplate,
            paperColor: page.paperColor,
            customTemplateID: page.customTemplateID,
            pdfDocument: paperBackgroundView.pdfDocument,
            pdfPageIndex: paperBackgroundView.pdfPageIndex,
            resetTargetOrigin: pageChanged
        )
        if pageChanged || isZoomWindowVisible || viewModel.isZoomWindowActive {
            zoomWritingWindowView.syncInputPolicy(allowsFingerDrawing: viewModel.allowsFingerDrawing, isDarkPaper: isDarkPaper)
        }
        if pageChanged {
            zoomWritingWindowView.syncDrawing(pkCanvasView.drawing)
        }
        syncZoomWindowVisibility(from: viewModel, animated: !pageChanged)

        // 3. Sync Top Interactive Overlay & Audio UI
        interactiveOverlayView.interactionMode = viewModel.interactionMode
        interactiveOverlayView.editingRichTextID = viewModel.editingRichTextID
        interactiveOverlayView.apply(
            overlayState: viewModel.overlayState,
            selectedID: viewModel.selectedElementID,
            notebookID: page.notebook?.id,
            pageID: page.id,
            animatedTapes: !pageChanged
        )
        syncAudioProgressObserverRegistration()
        let resolvedProgress = (activeAudioID == AudioPlayerManager.shared.activeAudioID)
            ? AudioPlayerManager.shared.progress
            : audioProgress
        interactiveOverlayView.updateAudioPlaybackUI(
            activeAudioID: activeAudioID,
            isPlaying: isAudioPlaying,
            progress: resolvedProgress
        )

        // 4. Sync Study Tape, Laser Pointer & OCR Pen settings
        tapeDrawingOverlay.drawMode = viewModel.tapeDrawMode
        tapeDrawingOverlay.tapeWidth = viewModel.tapeWidth
        tapeDrawingOverlay.tapeColorHex = viewModel.tapeColorHex
        tapeDrawingOverlay.tapePattern = viewModel.tapePattern
        tapeDrawingOverlay.allowsFingerDrawing = viewModel.allowsFingerDrawing

        laserPointerOverlay.laserStyle = viewModel.laserStyle
        laserPointerOverlay.laserColorHex = viewModel.laserColorHex
        scribbleToTextOverlay.allowsFingerDrawing = viewModel.allowsFingerDrawing

        // 5. Sync Pending Explicit Tool / Favorite Pen / Ink Command / Undo / Fit Requests
        executeToolRequestIfNeeded(from: viewModel)
        executeFavoritePenRequestIfNeeded(from: viewModel)
        executeInkCommandIfNeeded(from: viewModel)
        executeUndoRedoRequestsIfNeeded(from: viewModel)

        if viewModel.fitToWidthRequestToken != lastAppliedFitToken {
            lastAppliedFitToken = viewModel.fitToWidthRequestToken
            fitPageToViewportWidth(animated: true)
        }
        executeZoomStepRequestIfNeeded(from: viewModel)

        // Avoid touching scrollView / gesture properties while the user is actively pinching, panning, or decelerating!
        if !outerScrollView.isZooming
            && !outerScrollView.isZoomBouncing
            && !outerScrollView.isDragging
            && !outerScrollView.isDecelerating {
            syncModeAndToolPicker(from: viewModel)
        }
        syncSearchHighlightRects(from: viewModel, pageID: page.id)
    }

    private func syncSearchHighlightRects(from vm: CanvasViewModel, pageID: UUID) {
        let effectiveRects = (vm.searchHighlightPageID == pageID) ? vm.activeSearchHighlightRects : []
        if lastSearchHighlightPageID == pageID && lastSearchHighlightRects == effectiveRects {
            return
        }
        lastSearchHighlightPageID = pageID
        lastSearchHighlightRects = effectiveRects

        guard !effectiveRects.isEmpty else {
            searchHighlightLayer.path = nil
            return
        }
        let combined = UIBezierPath()
        for rect in effectiveRects {
            combined.append(UIBezierPath(roundedRect: rect, cornerRadius: 4))
        }
        searchHighlightLayer.frame = pageContentView.bounds
        searchHighlightLayer.path = combined.cgPath
    }

    /// Returns the page-space coordinates currently centered in the user's visible viewport.
    public func visiblePageCenterPoint() -> CGPoint {
        let viewportCenter = CGPoint(x: outerScrollView.bounds.midX, y: outerScrollView.bounds.midY)
        let pagePoint = outerScrollView.convert(viewportCenter, to: pageContentView)
        let clampedX = max(80, min(max(80, loadedPageSize.width - 80), pagePoint.x))
        let clampedY = max(80, min(max(80, loadedPageSize.height - 80), pagePoint.y))
        return CGPoint(x: clampedX, y: clampedY)
    }

    // MARK: - Page Geometry & Zoom Helpers

    private func configurePageGeometry(size: CGSize) {
        let currentZoom = outerScrollView.zoomScale
        outerScrollView.zoomScale = 1.0

        let rect = CGRect(origin: .zero, size: size)
        pageContentView.frame = rect
        paperBackgroundView.frame = rect
        pkCanvasView.frame = rect
        interactiveOverlayView.frame = rect
        zoomTargetReticleView.frame = rect
        tapeDrawingOverlay.frame = rect
        laserPointerOverlay.frame = rect
        scribbleToTextOverlay.frame = rect

        outerScrollView.contentSize = size
        outerScrollView.zoomScale = max(outerScrollView.minimumZoomScale, min(outerScrollView.maximumZoomScale, currentZoom))
        centerPageContentIfNeeded()
    }

    public func fitPageToViewportWidth(animated: Bool) {
        guard bounds.width > 120, loadedPageSize.width > 1 else { return }
        // Match horizontalPadding (72 = 36*2) to insetX so there is zero horizontal wobble at fit-width.
        let horizontalPadding: CGFloat = 72
        let targetScale = (bounds.width - horizontalPadding) / loadedPageSize.width
        let clamped = max(outerScrollView.minimumZoomScale, min(1.35, targetScale))
        lastFitZoomScale = clamped

        if animated {
            UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseInOut]) {
                self.outerScrollView.zoomScale = clamped
                self.centerPageContentIfNeeded()
                self.outerScrollView.contentOffset = CGPoint(
                    x: -self.outerScrollView.contentInset.left,
                    y: -self.outerScrollView.contentInset.top
                )
            } completion: { _ in
                self.applyHighResolutionScale(for: clamped)
            }
        } else {
            outerScrollView.zoomScale = clamped
            centerPageContentIfNeeded()
            // Use setContentOffset(_:animated:false) to cleanly cancel any residual scroll/bounce momentum
            outerScrollView.setContentOffset(
                CGPoint(
                    x: -outerScrollView.contentInset.left,
                    y: -outerScrollView.contentInset.top
                ),
                animated: false
            )
            applyHighResolutionScale(for: clamped)
        }
        viewModel?.currentZoomScale = clamped
    }

    private func centerPageContentIfNeeded() {
        let scrollSize = outerScrollView.bounds.size
        let contentW = pageContentView.frame.width
        let contentH = pageContentView.frame.height

        let insetX = max(36, (scrollSize.width - contentW) * 0.5)
        let insetY = max(48, (scrollSize.height - contentH) * 0.5)
        let extraBottom: CGFloat = isZoomWindowVisible ? (zoomWindowHeight() + 48) : 80
        let targetInset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY + extraBottom, right: insetX)
        let current = outerScrollView.contentInset
        if abs(current.top - targetInset.top) > 0.5
            || abs(current.left - targetInset.left) > 0.5
            || abs(current.bottom - targetInset.bottom) > 0.5
            || abs(current.right - targetInset.right) > 0.5 {
            outerScrollView.contentInset = targetInset
        }
    }

    private func disableInternalPKScrollAndPinchGestures() {
        pkCanvasView.pinchGestureRecognizer?.isEnabled = false
        pkCanvasView.panGestureRecognizer.isEnabled = false
        disableRoguePinchRecognizers(in: pkCanvasView)
    }

    private func disableRoguePinchRecognizers(in view: UIView) {
        if let recognizers = view.gestureRecognizers {
            for gr in recognizers {
                if gr === pkCanvasView.drawingGestureRecognizer || gr === shapeHoldTracker {
                    continue
                }
                if gr is UIPinchGestureRecognizer {
                    gr.isEnabled = false
                }
            }
        }
        for subview in view.subviews {
            disableRoguePinchRecognizers(in: subview)
        }
    }

    private func applyHighResolutionScale(for zoomScale: CGFloat) {
        paperBackgroundView.updateRenderScale(forZoomScale: zoomScale)
        interactiveOverlayView.updateRenderScale(forZoomScale: zoomScale)
    }

    // MARK: - Mode Routing & PKTool Synchronization

    private func syncModeAndToolPicker(from vm: CanvasViewModel) {
        let isHandwriting = (vm.interactionMode == .handwriting)
        let isOCRPen = (vm.interactionMode == .ocrPen)
        let isTape = (vm.interactionMode == .studyTape)
        let isLaser = (vm.interactionMode == .laserPointer)
        let isReview = (vm.interactionMode == .review)
        let isEditingText = (vm.editingRichTextID != nil)

        pkCanvasView.isUserInteractionEnabled = isHandwriting
        pkCanvasView.drawingPolicy = vm.allowsFingerDrawing ? .anyInput : .pencilOnly
        tapeDrawingOverlay.isUserInteractionEnabled = isTape
        laserPointerOverlay.isUserInteractionEnabled = isLaser
        if !isLaser {
            laserPointerOverlay.clearTrails()
        }
        scribbleToTextOverlay.isUserInteractionEnabled = isOCRPen
        if !isOCRPen {
            scribbleToTextOverlay.clearPendingStrokes()
        }

        // Always keep PKCanvasView's internal pinch/pan disabled so outerScrollView owns 2-finger zoom
        disableInternalPKScrollAndPinchGestures()

        // Sync native PencilKit precision ruler (angle readout + straight-edge snapping)
        let desiredRuler = isHandwriting && vm.isRulerActive
        if pkCanvasView.isRulerActive != desiredRuler {
            pkCanvasView.isRulerActive = desiredRuler
        }

        // Gate Draw & Hold touch types with allowsFingerDrawing
        let allowedHoldTypes: [NSNumber] = vm.allowsFingerDrawing
            ? [NSNumber(value: UITouch.TouchType.pencil.rawValue), NSNumber(value: UITouch.TouchType.direct.rawValue)]
            : [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        if shapeHoldTracker.allowedTouchTypes != allowedHoldTypes {
            shapeHoldTracker.allowedTouchTypes = allowedHoldTypes
        }

        // Route pan/pinch cleanly (respecting Zoom Lock / Palm Guard without aborting active zoom!)
        let isManipulatingSelectedObject = ((vm.interactionMode == .objectSelect || vm.interactionMode == .richText) && vm.selectedElementID != nil)
        let shouldEnableOuterPinch = !isManipulatingSelectedObject && !vm.isZoomLocked
        if let outerPinch = outerScrollView.pinchGestureRecognizer, outerPinch.isEnabled != shouldEnableOuterPinch {
            outerPinch.isEnabled = shouldEnableOuterPinch
        }

        let desiredMinTouches: Int
        if vm.isZoomLocked {
            desiredMinTouches = 2
        } else if isReview {
            desiredMinTouches = 1
        } else if isHandwriting || isTape || isOCRPen {
            desiredMinTouches = vm.allowsFingerDrawing ? 2 : 1
        } else {
            desiredMinTouches = 2
        }
        if outerScrollView.panGestureRecognizer.minimumNumberOfTouches != desiredMinTouches {
            outerScrollView.panGestureRecognizer.minimumNumberOfTouches = desiredMinTouches
        }

        // Show native Apple PKToolPicker exclusively in handwriting mode (and never over active keyboard/text editor)
        if window != nil {
            let shouldShowPicker = isHandwriting && !isEditingText
            toolPicker.setVisible(shouldShowPicker, forFirstResponder: pkCanvasView)
            if shouldShowPicker && !pkCanvasView.isFirstResponder {
                pkCanvasView.becomeFirstResponder()
            } else if !shouldShowPicker && pkCanvasView.isFirstResponder {
                pkCanvasView.resignFirstResponder()
            }
        }
    }

    private func executeToolRequestIfNeeded(from vm: CanvasViewModel) {
        guard let req = vm.pendingToolRequest, req.token != lastAppliedToolToken else { return }
        lastAppliedToolToken = req.token

        switch req.action {
        case .pen:
            let tool = PKInkingTool(.pen, color: UIColor(hex: vm.activeInkColorHex), width: vm.activeInkWidth)
            previousNonEraserTool = tool
            pkCanvasView.tool = tool

        case .highlighter:
            let tool = PKInkingTool(
                .marker,
                color: UIColor(hex: vm.activeHighlighterColorHex).withAlphaComponent(0.75),
                width: vm.activeHighlighterWidth
            )
            previousNonEraserTool = tool
            pkCanvasView.tool = tool

        case .eraser:
            pkCanvasView.tool = PKEraserTool(.vector)

        case .lasso:
            pkCanvasView.tool = PKLassoTool()

        case .studyTape, .richText, .objectSelect, .undo:
            break
        }
        zoomWritingWindowView.syncTool(pkCanvasView.tool)
    }

    private func executeFavoritePenRequestIfNeeded(from vm: CanvasViewModel) {
        guard let req = vm.pendingFavoritePreset, req.token != lastAppliedFavoriteToken else { return }
        lastAppliedFavoriteToken = req.token
        let tool = req.preset.makePKTool()
        previousNonEraserTool = tool
        pkCanvasView.tool = tool
        zoomWritingWindowView.syncTool(tool)
    }

    private func executeZoomStepRequestIfNeeded(from vm: CanvasViewModel) {
        guard let req = vm.pendingZoomStepRequest, req.token != lastAppliedZoomStepToken else { return }
        lastAppliedZoomStepToken = req.token
        let nextScale = max(
            outerScrollView.minimumZoomScale,
            min(outerScrollView.maximumZoomScale, outerScrollView.zoomScale * req.factor)
        )
        outerScrollView.setZoomScale(nextScale, animated: true)
        vm.currentZoomScale = nextScale
        applyHighResolutionScale(for: nextScale)
    }

    // MARK: - Magnified Writing Window Layout & Visibility

    private func zoomWindowHeight() -> CGFloat {
        min(272, max(196, round(bounds.height * 0.31)))
    }

    private func layoutZoomWindowFrame() {
        guard bounds.width > 120 && bounds.height > 240 else { return }
        let h = zoomWindowHeight()
        let y = isZoomWindowVisible ? (bounds.height - h) : bounds.height
        zoomWritingWindowView.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
    }

    private func syncZoomWindowVisibility(from vm: CanvasViewModel, animated: Bool) {
        let shouldShow = vm.isZoomWindowActive && vm.interactionMode == .handwriting && vm.editingRichTextID == nil
        guard shouldShow != isZoomWindowVisible else { return }
        isZoomWindowVisible = shouldShow

        if shouldShow {
            zoomWritingWindowView.syncDrawing(pkCanvasView.drawing)
            zoomWritingWindowView.syncTool(pkCanvasView.tool)
            zoomTargetReticleView.update(
                targetRect: zoomWritingWindowView.targetRect,
                showsAutoAdvanceShade: zoomWritingWindowView.isAutoAdvanceEnabled
            )
            zoomTargetReticleView.isHidden = false
            zoomWritingWindowView.isHidden = false

            let h = zoomWindowHeight()
            zoomWritingWindowView.frame = CGRect(x: 0, y: bounds.height, width: bounds.width, height: h)
            centerPageContentIfNeeded()

            if animated {
                UIView.animate(
                    withDuration: 0.28,
                    delay: 0,
                    usingSpringWithDamping: 0.86,
                    initialSpringVelocity: 0.4,
                    options: [.beginFromCurrentState, .allowUserInteraction]
                ) {
                    self.layoutZoomWindowFrame()
                } completion: { _ in
                    self.ensureZoomTargetVisibleAboveZoomWindow(self.zoomWritingWindowView.targetRect)
                }
            } else {
                layoutZoomWindowFrame()
                ensureZoomTargetVisibleAboveZoomWindow(zoomWritingWindowView.targetRect)
            }
        } else {
            zoomWritingWindowView.cancelAutoAdvanceTimer()
            zoomTargetReticleView.isHidden = true
            centerPageContentIfNeeded()

            if animated {
                UIView.animate(
                    withDuration: 0.22,
                    delay: 0,
                    options: [.curveEaseIn, .beginFromCurrentState]
                ) {
                    self.layoutZoomWindowFrame()
                } completion: { _ in
                    if !self.isZoomWindowVisible {
                        self.zoomWritingWindowView.isHidden = true
                    }
                }
            } else {
                layoutZoomWindowFrame()
                zoomWritingWindowView.isHidden = true
            }
        }
    }

    private func ensureZoomTargetVisibleAboveZoomWindow(_ targetRectInPage: CGRect) {
        guard isZoomWindowVisible, bounds.height > 260 else { return }
        let rectInScroll = pageContentView.convert(targetRectInPage, to: outerScrollView)
        let visibleTop = outerScrollView.contentOffset.y + 18
        let visibleBottom = outerScrollView.contentOffset.y + outerScrollView.bounds.height - zoomWindowHeight() - 24
        guard visibleBottom > visibleTop + 20 else { return }

        var desiredOffsetY = outerScrollView.contentOffset.y
        if rectInScroll.maxY > visibleBottom {
            desiredOffsetY += (rectInScroll.maxY - visibleBottom)
        } else if rectInScroll.minY < visibleTop {
            desiredOffsetY -= (visibleTop - rectInScroll.minY)
        } else {
            return
        }

        let minY = -outerScrollView.contentInset.top
        let maxY = max(minY, outerScrollView.contentSize.height - outerScrollView.bounds.height + outerScrollView.contentInset.bottom)
        let clampedY = max(minY, min(maxY, desiredOffsetY))
        outerScrollView.setContentOffset(CGPoint(x: outerScrollView.contentOffset.x, y: clampedY), animated: true)
    }

    // MARK: - Multi-Touch Undo / Redo (2-Finger Tap / 3-Finger Tap)

    @objc private func handleTwoFingerUndoTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended,
              let vm = viewModel,
              vm.editingRichTextID == nil,
              !radialPaletteView.isPresented,
              !outerScrollView.isZooming,
              !outerScrollView.isDragging,
              !outerScrollView.isDecelerating,
              vm.canUndo else { return }

        vm.performUndo()
        executeUndoRedoRequestsIfNeeded(from: vm)
        HapticFeedbackEngine.shared.toolSelected(at: recognizer.location(in: self))
        vm.onToastMessage?("双指撤销")
    }

    @objc private func handleThreeFingerRedoTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended,
              let vm = viewModel,
              vm.editingRichTextID == nil,
              !radialPaletteView.isPresented,
              !outerScrollView.isZooming,
              !outerScrollView.isDragging,
              !outerScrollView.isDecelerating,
              vm.canRedo else { return }

        vm.performRedo()
        executeUndoRedoRequestsIfNeeded(from: vm)
        HapticFeedbackEngine.shared.toolSelected(at: recognizer.location(in: self))
        vm.onToastMessage?("三指重做")
    }

    private func play3DPageFlipAnimation(direction: PageFlipDirection, outgoingSnapshot: UIView?) {
        // Cancel any previous in-flight page turn cleanly
        activeFlipOverlayView?.removeFromSuperview()
        activeFlipOverlayView = nil
        outerScrollView.layer.removeAllAnimations()
        outerScrollView.layer.transform = CATransform3DIdentity
        outerScrollView.alpha = 1.0

        let viewportW = max(320, bounds.width)
        var perspective = CATransform3DIdentity
        perspective.m34 = -1.0 / 1200.0

        if let snapshot = outgoingSnapshot {
            snapshot.frame = CGRect(origin: .zero, size: bounds.size)
            snapshot.isUserInteractionEnabled = false
            snapshot.layer.shadowColor = UIColor.black.cgColor
            snapshot.layer.shadowOpacity = 0.28
            snapshot.layer.shadowRadius = 22
            snapshot.layer.shadowOffset = CGSize(width: 8, height: 6)

            // Subtle turning-edge gradient shadow across the turning sheet
            let edgeShadow = CAGradientLayer()
            edgeShadow.frame = CGRect(x: snapshot.bounds.width - 36, y: 0, width: 36, height: snapshot.bounds.height)
            edgeShadow.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.16).cgColor]
            edgeShadow.startPoint = CGPoint(x: 0, y: 0.5)
            edgeShadow.endPoint = CGPoint(x: 1, y: 0.5)
            snapshot.layer.addSublayer(edgeShadow)

            activeFlipOverlayView = snapshot

            switch direction {
            case .next:
                // Outgoing page sits ON TOP and peels/glides off to the left with 3D perspective;
                // incoming page rises smoothly from underneath the stack.
                insertSubview(snapshot, aboveSubview: outerScrollView)

                let dimCurtain = UIView(frame: outerScrollView.bounds)
                dimCurtain.backgroundColor = UIColor.black.withAlphaComponent(0.16)
                dimCurtain.isUserInteractionEnabled = false
                outerScrollView.addSubview(dimCurtain)

                var incomingStart = perspective
                incomingStart = CATransform3DTranslate(incomingStart, 42, 0, -40)
                incomingStart = CATransform3DScale(incomingStart, 0.955, 0.955, 1.0)
                outerScrollView.layer.transform = incomingStart
                outerScrollView.alpha = 0.82

                var outgoingEnd = perspective
                outgoingEnd = CATransform3DTranslate(outgoingEnd, -viewportW * 0.96, 0, 30)
                outgoingEnd = CATransform3DRotate(outgoingEnd, -0.40, 0, 1, 0)
                outgoingEnd = CATransform3DScale(outgoingEnd, 0.94, 0.96, 1.0)

                UIView.animate(
                    withDuration: 0.44,
                    delay: 0,
                    usingSpringWithDamping: 0.88,
                    initialSpringVelocity: 0.45,
                    options: [.curveEaseInOut, .allowUserInteraction]
                ) {
                    snapshot.layer.transform = outgoingEnd
                    snapshot.alpha = 0.15
                    self.outerScrollView.layer.transform = CATransform3DIdentity
                    self.outerScrollView.alpha = 1.0
                    dimCurtain.alpha = 0
                } completion: { _ in
                    snapshot.removeFromSuperview()
                    dimCurtain.removeFromSuperview()
                    self.outerScrollView.layer.transform = CATransform3DIdentity
                    self.outerScrollView.alpha = 1.0
                    if self.activeFlipOverlayView === snapshot {
                        self.activeFlipOverlayView = nil
                    }
                }

            case .previous:
                // Outgoing page recedes underneath while incoming previous page sweeps smoothly back
                // from the left with 3D book-page lift and shadow!
                insertSubview(snapshot, belowSubview: outerScrollView)

                var incomingStart = perspective
                incomingStart = CATransform3DTranslate(incomingStart, -viewportW * 0.92, 0, 40)
                incomingStart = CATransform3DRotate(incomingStart, -0.36, 0, 1, 0)
                incomingStart = CATransform3DScale(incomingStart, 0.95, 0.97, 1.0)
                outerScrollView.layer.transform = incomingStart
                outerScrollView.layer.shadowColor = UIColor.black.cgColor
                outerScrollView.layer.shadowOpacity = 0.26
                outerScrollView.layer.shadowRadius = 20
                outerScrollView.layer.shadowOffset = CGSize(width: 10, height: 4)

                var outgoingEnd = perspective
                outgoingEnd = CATransform3DTranslate(outgoingEnd, 36, 0, -40)
                outgoingEnd = CATransform3DScale(outgoingEnd, 0.955, 0.955, 1.0)

                UIView.animate(
                    withDuration: 0.44,
                    delay: 0,
                    usingSpringWithDamping: 0.86,
                    initialSpringVelocity: 0.50,
                    options: [.curveEaseOut, .allowUserInteraction]
                ) {
                    self.outerScrollView.layer.transform = CATransform3DIdentity
                    self.outerScrollView.layer.shadowOpacity = 0
                    snapshot.layer.transform = outgoingEnd
                    snapshot.alpha = 0.35
                } completion: { _ in
                    snapshot.removeFromSuperview()
                    self.outerScrollView.layer.transform = CATransform3DIdentity
                    self.outerScrollView.layer.shadowOpacity = 0
                    if self.activeFlipOverlayView === snapshot {
                        self.activeFlipOverlayView = nil
                    }
                }
            }
        } else {
            // Fallback smooth 3D slide when no outgoing snapshot was available
            let startX: CGFloat = (direction == .next) ? viewportW * 0.35 : -viewportW * 0.35
            var startT = perspective
            startT = CATransform3DTranslate(startT, startX, 0, 0)
            startT = CATransform3DRotate(startT, (direction == .next) ? 0.16 : -0.16, 0, 1, 0)
            outerScrollView.layer.transform = startT
            outerScrollView.alpha = 0.4

            UIView.animate(
                withDuration: 0.38,
                delay: 0,
                usingSpringWithDamping: 0.86,
                initialSpringVelocity: 0.5,
                options: [.curveEaseOut, .allowUserInteraction]
            ) {
                self.outerScrollView.layer.transform = CATransform3DIdentity
                self.outerScrollView.alpha = 1.0
            }
        }
    }

    private func executeInkCommandIfNeeded(from vm: CanvasViewModel) {
        guard let req = vm.pendingInkCommand, req.token != lastAppliedInkCommandToken else { return }
        lastAppliedInkCommandToken = req.token

        switch req.command {
        case .copyLassoSelection:
            // Trigger native PKCanvasView copy (captures active native PKLassoTool selection onto UIPasteboard)
            pkCanvasView.copy(nil)
            if let extracted = CanvasClipboardManager.shared.extractDrawingFromSystemPasteboard() {
                CanvasClipboardManager.shared.copyDrawing(extracted)
                vm.onToastMessage?("已复制选中笔迹（翻页后点粘贴即可跨页复制）")
            } else if !pkCanvasView.drawing.strokes.isEmpty {
                CanvasClipboardManager.shared.copyDrawing(pkCanvasView.drawing)
                vm.onToastMessage?("已复制当前页全部笔迹（共 \(pkCanvasView.drawing.strokes.count) 笔）")
            } else {
                vm.onToastMessage?("请先用原生套索圈选笔迹后再复制")
            }
            HapticFeedbackEngine.shared.toolSelected()

        case .cutLassoSelection:
            pkCanvasView.cut(nil)
            if let extracted = CanvasClipboardManager.shared.extractDrawingFromSystemPasteboard() {
                CanvasClipboardManager.shared.copyDrawing(extracted)
                vm.onToastMessage?("已剪切选中笔迹（翻页后点粘贴即可跨页移动）")
            } else {
                vm.onToastMessage?("已执行剪切")
            }
            HapticFeedbackEngine.shared.toolSelected()

        case .pasteIntoPage:
            let center = visiblePageCenterPoint()
            if vm.pasteOverlayClipboardIfAvailable(at: center) {
                HapticFeedbackEngine.shared.toolSelected()
                return
            }
            if let copiedDrawing = CanvasClipboardManager.shared.extractCopiedDrawing(), !copiedDrawing.strokes.isEmpty {
                let srcBounds = copiedDrawing.bounds
                let offset = CGAffineTransform(
                    translationX: center.x - srcBounds.midX,
                    y: center.y - srcBounds.midY
                )
                let shifted = copiedDrawing.transformed(using: offset)
                var merged = pkCanvasView.drawing
                merged.strokes.append(contentsOf: shifted.strokes)
                applyProgrammaticDrawingWithUndo(merged, vm: vm)
                vm.onToastMessage?("已粘贴 \(shifted.strokes.count) 条笔迹到当前页")
                HapticFeedbackEngine.shared.toolSelected()
            } else if let pastedImage = CanvasClipboardManager.shared.extractImageFromSystemPasteboard(),
                      let pageID = vm.pageID,
                      let notebookID = vm.notebookID,
                      let fileName = try? NoteStorageManager.shared.saveImage(
                          pastedImage,
                          compressionQuality: 0.90,
                          preserveAlpha: true,
                          for: pageID,
                          in: notebookID
                      ) {
                vm.addImageElement(mediaFileName: fileName, naturalSize: pastedImage.size, center: center)
                vm.onToastMessage?("已从剪贴板粘贴图片")
                HapticFeedbackEngine.shared.toolSelected()
            } else {
                pkCanvasView.paste(nil)
                HapticFeedbackEngine.shared.toolSelected()
            }

        case .recolorStrokes(let colorHex):
            guard !pkCanvasView.drawing.strokes.isEmpty else { return }
            let targetColor = UIColor(hex: colorHex)
            let updatedStrokes: [PKStroke] = pkCanvasView.drawing.strokes.map { stroke in
                let originalAlpha = stroke.ink.color.cgColor.alpha
                let recolored: UIColor
                if stroke.ink.inkType == .marker {
                    recolored = targetColor.withAlphaComponent(min(0.75, max(0.35, originalAlpha)))
                } else {
                    recolored = targetColor.withAlphaComponent(max(0.15, originalAlpha))
                }
                let newInk = PKInk(stroke.ink.inkType, color: recolored)
                return PKStroke(ink: newInk, path: stroke.path, transform: stroke.transform, mask: stroke.mask)
            }
            applyProgrammaticDrawingWithUndo(PKDrawing(strokes: updatedStrokes), vm: vm)
            vm.onToastMessage?("已将当前页笔迹一键改色（保留荧光笔透明度）")
            HapticFeedbackEngine.shared.toolSelected()

        case .snapLastStrokeToShape:
            snapLastStrokeIfRecognized(vm: vm, notifyOnMiss: true)
        }
    }

    /// Applies a programmatic `PKDrawing` mutation with full recursive Undo & Redo registration.
    private func applyProgrammaticDrawingWithUndo(
        _ newDrawing: PKDrawing,
        vm: CanvasViewModel,
        syncZoomWindow: Bool = true
    ) {
        let previousDrawing = pkCanvasView.drawing
        registerDrawingUndo(from: previousDrawing, to: newDrawing, vm: vm)

        isProgrammaticallyUpdatingDrawing = true
        pkCanvasView.drawing = newDrawing
        isProgrammaticallyUpdatingDrawing = false
        if syncZoomWindow && isZoomWindowVisible {
            zoomWritingWindowView.syncDrawing(newDrawing)
        }
        vm.handleInkDrawingChanged(
            newDrawing,
            canUndo: pkCanvasView.undoManager?.canUndo ?? false,
            canRedo: pkCanvasView.undoManager?.canRedo ?? false,
            recordUndoEntry: true
        )
    }

    private func registerDrawingUndo(from oldDrawing: PKDrawing, to newDrawing: PKDrawing, vm: CanvasViewModel) {
        pkCanvasView.undoManager?.registerUndo(withTarget: pkCanvasView) { [weak self] canvas in
            guard let self else { return }
            self.registerDrawingUndo(from: newDrawing, to: oldDrawing, vm: vm)
            self.isProgrammaticallyUpdatingDrawing = true
            canvas.drawing = oldDrawing
            self.isProgrammaticallyUpdatingDrawing = false
            if self.isZoomWindowVisible {
                self.zoomWritingWindowView.syncDrawing(oldDrawing)
            }
            vm.handleInkDrawingChanged(
                oldDrawing,
                canUndo: canvas.undoManager?.canUndo ?? false,
                canRedo: canvas.undoManager?.canRedo ?? false,
                recordUndoEntry: false
            )
        }
    }

    private func snapLastStrokeIfRecognized(vm: CanvasViewModel, notifyOnMiss: Bool) {
        var strokes = pkCanvasView.drawing.strokes
        guard let lastStroke = strokes.last else { return }
        if let result = ShapeRecognitionEngine.recognizeAndSynthesizeStroke(from: lastStroke) {
            strokes[strokes.count - 1] = result.stroke
            applyProgrammaticDrawingWithUndo(PKDrawing(strokes: strokes), vm: vm)
            HapticFeedbackEngine.shared.tapePathCompleted(at: visiblePageCenterPoint())
            vm.onToastMessage?("一笔成型：已规整为\(result.kind.displayName)")
        } else if notifyOnMiss {
            vm.onToastMessage?("未识别到规则几何图形（支持直线/箭头/圆/椭圆/三角形/矩形）")
        }
    }

    // MARK: - Draw & Hold Stillness Detector (#1)

    @objc private func handleShapeHoldTracking(_ recognizer: UIPanGestureRecognizer) {
        guard let vm = viewModel,
              vm.isDrawAndHoldEnabled,
              vm.interactionMode == .handwriting,
              pkCanvasView.tool is PKInkingTool else {
            cancelShapeHoldTimer()
            return
        }

        let location = recognizer.location(in: pkCanvasView)

        switch recognizer.state {
        case .began:
            isArmedForShapeSnap = false
            shapeHoldStartLocation = location
            shapeHoldAnchorLocation = location
            shapeHoldMaxDistance = 0
            restartShapeHoldTimer()

        case .changed:
            let distFromStart = hypot(location.x - shapeHoldStartLocation.x, location.y - shapeHoldStartLocation.y)
            shapeHoldMaxDistance = max(shapeHoldMaxDistance, distFromStart)

            let distFromAnchor = hypot(location.x - shapeHoldAnchorLocation.x, location.y - shapeHoldAnchorLocation.y)
            if distFromAnchor > 10.0 {
                shapeHoldAnchorLocation = location
                isArmedForShapeSnap = false
                restartShapeHoldTimer()
            }

        case .ended, .cancelled, .failed:
            cancelShapeHoldTimer()

        default:
            break
        }
    }

    private func restartShapeHoldTimer() {
        shapeHoldTimer?.invalidate()
        shapeHoldTimer = Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.shapeHoldMaxDistance >= 30 else { return }
                self.isArmedForShapeSnap = true
                let ptInSelf = self.pkCanvasView.convert(self.shapeHoldAnchorLocation, to: self)
                HapticFeedbackEngine.shared.alignmentSnap(at: ptInSelf)
            }
        }
    }

    private func cancelShapeHoldTimer() {
        shapeHoldTimer?.invalidate()
        shapeHoldTimer = nil
    }

    private func executeUndoRedoRequestsIfNeeded(from vm: CanvasViewModel) {
        if let undoToken = vm.pendingInkUndoToken, undoToken != lastAppliedInkUndoToken {
            lastAppliedInkUndoToken = undoToken
            if pkCanvasView.undoManager?.canUndo == true {
                isExecutingInkUndoRedo = true
                pkCanvasView.undoManager?.undo()
                isExecutingInkUndoRedo = false
            }
        }
        if let redoToken = vm.pendingInkRedoToken, redoToken != lastAppliedInkRedoToken {
            lastAppliedInkRedoToken = redoToken
            if pkCanvasView.undoManager?.canRedo == true {
                isExecutingInkUndoRedo = true
                pkCanvasView.undoManager?.redo()
                isExecutingInkUndoRedo = false
            }
        }
    }

    private func canPerformEdgePullPageTurn() -> Bool {
        guard let vm = viewModel else { return false }
        if vm.isZoomLocked { return false }
        if vm.editingRichTextID != nil || radialPaletteView.isPresented { return false }
        if (vm.interactionMode == .objectSelect || vm.interactionMode == .richText) && vm.selectedElementID != nil { return false }
        if outerScrollView.isZooming || outerScrollView.isZoomBouncing { return false }
        return true
    }

    private func edgePullTriggerThreshold() -> CGFloat {
        // When zoomed in, require a much more deliberate edge pull so panning around zoomed details never flips pages!
        let isZoomedIn = outerScrollView.zoomScale > (lastFitZoomScale * 1.15)
        return isZoomedIn ? 142.0 : 88.0
    }

    private func updateEdgePullPageTurnFeedback(for scrollView: UIScrollView) {
        guard scrollView.isDragging, canPerformEdgePullPageTurn() else {
            resetEdgePullIndicator(animated: true)
            return
        }

        // Require clearly horizontal drag dominance so vertical/diagonal scrolling NEVER triggers page flip
        let translation = scrollView.panGestureRecognizer.translation(in: self)
        let absX = abs(translation.x)
        let absY = abs(translation.y)
        guard absX > 22 && absX > absY * 1.75 else {
            resetEdgePullIndicator(animated: true)
            return
        }

        let minOffsetX = -scrollView.adjustedContentInset.left
        let maxOffsetX = max(minOffsetX, scrollView.contentSize.width - scrollView.bounds.width + scrollView.adjustedContentInset.right)
        let pullNextDistance = scrollView.contentOffset.x - maxOffsetX
        let pullPrevDistance = minOffsetX - scrollView.contentOffset.x

        let threshold = edgePullTriggerThreshold()
        let disarmThreshold = max(32.0, threshold - 12.0)
        let showThreshold: CGFloat = 20.0

        if pullNextDistance > showThreshold && translation.x < 0 {
            let progress = min(1.0, (pullNextDistance - showThreshold) / max(1, threshold - showThreshold))
            let wasArmedNext = (armedEdgePullDirection == .next)
            let isArmed = wasArmedNext ? (pullNextDistance >= disarmThreshold) : (pullNextDistance >= threshold)
            updateEdgePullPill(direction: .next, progress: progress, isArmed: isArmed)
        } else if pullPrevDistance > showThreshold && translation.x > 0 {
            let progress = min(1.0, (pullPrevDistance - showThreshold) / max(1, threshold - showThreshold))
            let wasArmedPrev = (armedEdgePullDirection == .previous)
            let isArmed = wasArmedPrev ? (pullPrevDistance >= disarmThreshold) : (pullPrevDistance >= threshold)
            updateEdgePullPill(direction: .previous, progress: progress, isArmed: isArmed)
        } else {
            resetEdgePullIndicator(animated: true)
        }
    }

    private func updateEdgePullPill(direction: PageFlipDirection, progress: CGFloat, isArmed: Bool) {
        if isArmed {
            if armedEdgePullDirection != direction || !didFireEdgePullHaptic {
                armedEdgePullDirection = direction
                didFireEdgePullHaptic = true
                let anchor = CGPoint(
                    x: direction == .next ? bounds.width - 36 : 36,
                    y: bounds.midY
                )
                HapticFeedbackEngine.shared.alignmentSnap(at: anchor)
            }
        } else {
            armedEdgePullDirection = nil
            didFireEdgePullHaptic = false
        }

        let isLastPage: Bool = {
            guard let page = viewModel?.activePage, let nb = page.notebook else { return false }
            return page.pageIndex >= max(0, nb.pageCount - 1)
        }()
        let isFirstPage: Bool = {
            guard let page = viewModel?.activePage else { return true }
            return page.pageIndex <= 0
        }()

        // Do not show previous-page trigger when already on page 1
        if direction == .previous && isFirstPage {
            armedEdgePullDirection = nil
            resetEdgePullIndicator(animated: false)
            return
        }

        let title: String
        let symbol: String
        if direction == .next {
            if isLastPage {
                title = isArmed ? "松手新建下一页" : "继续左拉新建页"
                symbol = "plus.circle.fill"
            } else {
                title = isArmed ? "松手翻到下一页" : "继续左拉下一页"
                symbol = "chevron.right.circle.fill"
            }
        } else {
            title = isArmed ? "松手返回上一页" : "继续右拉上一页"
            symbol = "chevron.left.circle.fill"
        }

        if isHidingPullIndicator {
            pagePullIndicatorView.layer.removeAllAnimations()
            isHidingPullIndicator = false
        }
        let needsGeometryUpdate = (title != lastPullIndicatorTitle)
            || (direction != lastPullIndicatorDirection)
            || (isArmed != lastPullIndicatorArmed)
            || pagePullIndicatorView.isHidden

        if needsGeometryUpdate {
            lastPullIndicatorTitle = title
            lastPullIndicatorDirection = direction
            lastPullIndicatorArmed = isArmed

            pagePullIndicatorView.configure(title: title, symbolName: symbol, progress: progress, isArmed: isArmed)
            let pillSize = pagePullIndicatorView.preferredSize()
            let centerX: CGFloat = (direction == .next)
                ? (bounds.width - pillSize.width * 0.5 - 18)
                : (18 + pillSize.width * 0.5)
            // Use bounds + center (never .frame) so layout of superview is never invalidated during scroll!
            pagePullIndicatorView.bounds = CGRect(origin: .zero, size: pillSize)
            pagePullIndicatorView.center = CGPoint(x: centerX, y: bounds.midY)
            pagePullIndicatorView.layoutContent(for: pillSize)
            pagePullIndicatorView.isHidden = false
        } else {
            pagePullIndicatorView.updateProgressScale(progress: progress, isArmed: isArmed)
        }

        pagePullIndicatorView.alpha = max(0.35, min(1.0, progress * 1.35))
    }

    private func resetEdgePullIndicator(animated: Bool) {
        armedEdgePullDirection = nil
        didFireEdgePullHaptic = false
        guard !pagePullIndicatorView.isHidden && !isHidingPullIndicator else { return }
        if animated {
            isHidingPullIndicator = true
            UIView.animate(withDuration: 0.16, delay: 0, options: [.beginFromCurrentState]) {
                self.pagePullIndicatorView.alpha = 0
            } completion: { _ in
                self.isHidingPullIndicator = false
                if self.pagePullIndicatorView.alpha == 0 {
                    self.pagePullIndicatorView.isHidden = true
                }
            }
        } else {
            pagePullIndicatorView.alpha = 0
            pagePullIndicatorView.isHidden = true
        }
    }

    private func currentRadialAction(for vm: CanvasViewModel) -> RadialQuickAction {
        switch vm.interactionMode {
        case .studyTape: return .studyTape
        case .objectSelect: return .objectSelect
        case .richText, .ocrPen: return .richText
        case .review, .laserPointer: return .objectSelect
        case .handwriting:
            if pkCanvasView.tool is PKEraserTool { return .eraser }
            if pkCanvasView.tool is PKLassoTool { return .lasso }
            if let inking = pkCanvasView.tool as? PKInkingTool, inking.inkType == .marker {
                return .highlighter
            }
            return .pen
        }
    }
}

// MARK: - UIScrollViewDelegate

extension HybridCanvasContainerView: UIScrollViewDelegate {
    public func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        pageContentView
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateEdgePullPageTurnFeedback(for: scrollView)
    }

    public func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        guard canPerformEdgePullPageTurn() else {
            resetEdgePullIndicator(animated: true)
            return
        }

        let translation = scrollView.panGestureRecognizer.translation(in: self)
        let isStrictlyHorizontal = abs(translation.x) > abs(translation.y) * 2.0
        let minOffsetX = -scrollView.adjustedContentInset.left
        let maxOffsetX = max(minOffsetX, scrollView.contentSize.width - scrollView.bounds.width + scrollView.adjustedContentInset.right)
        let pullNext = scrollView.contentOffset.x - maxOffsetX
        let pullPrev = minOffsetX - scrollView.contentOffset.x

        var triggeredDirection = armedEdgePullDirection

        // Also allow a deliberate fast horizontal flick ONLY when already pulled past the page edge (not mid-page!)
        if triggeredDirection == nil && isStrictlyHorizontal && outerScrollView.zoomScale <= lastFitZoomScale * 1.12 {
            if pullNext >= 34 && velocity.x >= 1.35 {
                triggeredDirection = .next
            } else if pullPrev >= 34 && velocity.x <= -1.35 {
                let isFirstPage = (viewModel?.activePage?.pageIndex ?? 0) <= 0
                if !isFirstPage {
                    triggeredDirection = .previous
                }
            }
        }

        resetEdgePullIndicator(animated: true)

        if let direction = triggeredDirection {
            // Clamp resting offset cleanly within valid scroll bounds before launching the 3D flip
            targetContentOffset.pointee.x = max(minOffsetX, min(maxOffsetX, scrollView.contentOffset.x))
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                switch direction {
                case .next:
                    self.onSwipeNextPage?()
                case .previous:
                    self.onSwipePreviousPage?()
                }
            }
        }
    }

    public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            resetEdgePullIndicator(animated: true)
        }
    }

    public func scrollViewDidZoom(_ scrollView: UIScrollView) {
        resetEdgePullIndicator(animated: false)
        centerPageContentIfNeeded()
        interactiveOverlayView.updateZoomScaleForChrome(scrollView.zoomScale)
        // CRITICAL: Do NOT mutate `@Observable viewModel.currentZoomScale` mid-pinch,
        // otherwise SwiftUI triggers `updateUIView` on every pinch frame and can interrupt zoom!
    }

    public func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        centerPageContentIfNeeded()
        applyHighResolutionScale(for: scale)
        viewModel?.currentZoomScale = scale
    }
}

// MARK: - UIGestureRecognizerDelegate

extension HybridCanvasContainerView: UIGestureRecognizerDelegate {
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === twoFingerTapUndo || gestureRecognizer === threeFingerTapRedo {
            if let touchedView = touch.view {
                if touchedView.isDescendant(of: zoomWritingWindowView) || touchedView.isDescendant(of: radialPaletteView) {
                    return false
                }
                var cursor: UIView? = touchedView
                while let current = cursor, current !== self {
                    if current is UIControl {
                        return false
                    }
                    cursor = current.superview
                }
            }
        }
        return true
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === shapeHoldTracker
            || gestureRecognizer === twoFingerTapUndo
            || gestureRecognizer === threeFingerTapRedo {
            return true
        }
        return false
    }
}

// MARK: - PKCanvasViewDelegate & PKToolPickerObserver

extension HybridCanvasContainerView: PKCanvasViewDelegate, PKToolPickerObserver {
    public func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !isProgrammaticallyUpdatingDrawing, let vm = viewModel else { return }

        if isArmedForShapeSnap && vm.isDrawAndHoldEnabled && pkCanvasView.tool is PKInkingTool {
            isArmedForShapeSnap = false
            snapLastStrokeIfRecognized(vm: vm, notifyOnMiss: false)
            return
        }

        if isZoomWindowVisible {
            zoomWritingWindowView.syncDrawing(canvasView.drawing)
        }

        vm.handleInkDrawingChanged(
            canvasView.drawing,
            canUndo: canvasView.undoManager?.canUndo ?? false,
            canRedo: canvasView.undoManager?.canRedo ?? false,
            recordUndoEntry: !isExecutingInkUndoRedo
        )
    }

    public func toolPickerIsRulerActiveDidChange(_ toolPicker: PKToolPicker) {
        viewModel?.isRulerActive = pkCanvasView.isRulerActive
    }

    public func toolPickerSelectedToolDidChange(_ toolPicker: PKToolPicker) {
        guard let vm = viewModel else { return }
        let selected = pkCanvasView.tool
        zoomWritingWindowView.syncTool(selected)

        if let inking = selected as? PKInkingTool {
            previousNonEraserTool = inking
            vm.isUsingEraser = false
            vm.isUsingLasso = false
            vm.isUsingHighlighter = (inking.inkType == .marker)
            if inking.inkType == .marker {
                vm.activeHighlighterColorHex = inking.color.toHexString()
                vm.activeHighlighterWidth = inking.width
            } else {
                vm.activeInkColorHex = inking.color.toHexString()
                vm.activeInkWidth = inking.width
            }
        } else if selected is PKEraserTool {
            vm.isUsingEraser = true
            vm.isUsingLasso = false
            vm.isUsingHighlighter = false
        } else if selected is PKLassoTool {
            vm.isUsingEraser = false
            vm.isUsingLasso = true
            vm.isUsingHighlighter = false
        }
    }
}

// MARK: - PencilProInteractionControllerDelegate (Squeeze, Tap, Hover & Barrel Roll)

extension HybridCanvasContainerView: PencilProInteractionControllerDelegate {
    public func pencilController(
        _ controller: PencilProInteractionController,
        didReceiveSqueezePhase phase: UIPencilInteraction.Phase,
        at location: CGPoint
    ) {
        guard let vm = viewModel else { return }

        switch phase {
        case .began:
            // Summon Radial Tool Palette right at the Pencil Pro tip when Squeeze engages
            if !radialPaletteView.isPresented {
                HapticFeedbackEngine.shared.pencilSqueezePaletteSummoned(at: location)
                radialPaletteView.present(at: location, activeAction: currentRadialAction(for: vm))
            }

        case .ended:
            // If the user hovered onto a segment during squeeze-and-hold, commit immediately on release;
            // otherwise keep the palette open for comfortable tap selection (or toggle off if already open without hover).
            if radialPaletteView.isPresented {
                _ = radialPaletteView.commitHoveredActionIfAny()
            } else {
                HapticFeedbackEngine.shared.pencilSqueezePaletteSummoned(at: location)
                radialPaletteView.present(at: location, activeAction: currentRadialAction(for: vm))
            }

        case .cancelled:
            radialPaletteView.dismiss(animated: true)

        default:
            break
        }
    }

    public func pencilControllerDidReceiveDoubleTap(_ controller: PencilProInteractionController) {
        guard let vm = viewModel else { return }
        let location = controller.lastKnownLocation

        if vm.interactionMode == .handwriting && pkCanvasView.tool is PKEraserTool {
            pkCanvasView.tool = previousNonEraserTool
            vm.isUsingEraser = false
        } else {
            vm.interactionMode = .handwriting
            pkCanvasView.tool = PKEraserTool(.vector)
            vm.isUsingEraser = true
            vm.isUsingLasso = false
        }

        syncModeAndToolPicker(from: vm)
        zoomWritingWindowView.syncTool(pkCanvasView.tool)
        HapticFeedbackEngine.shared.toolSelected(at: location)
    }

    public func pencilController(_ controller: PencilProInteractionController, didUpdateHover pose: PencilHoverPoseUpdate) {
        tapeDrawingOverlay.latestHoverRollAngle = pose.rollAngle

        if radialPaletteView.isPresented {
            radialPaletteView.updateHoverLocation(pose.location)
        }
    }

    public func pencilControllerDidEndHover(_ controller: PencilProInteractionController) {
        // Hover ended cleanly; no floating cursor to dismiss.
    }
}

// MARK: - InteractiveOverlayViewDelegate

extension HybridCanvasContainerView: InteractiveOverlayViewDelegate {
    public func overlayView(_ overlayView: InteractiveOverlayView, didSelectElementID elementID: UUID?) {
        viewModel?.selectedElementID = elementID
        if let vm = viewModel {
            syncModeAndToolPicker(from: vm)
        }
    }

    public func overlayView(_ overlayView: InteractiveOverlayView, didToggleTape id: UUID, at location: CGPoint) {
        guard let vm = viewModel else { return }
        if let isRevealed = vm.toggleStudyTape(id: id) {
            let pointInSelf = pageContentView.convert(location, to: self)
            HapticFeedbackEngine.shared.studyTapeToggled(isRevealed: isRevealed, at: pointInSelf)
        }
    }

    public func overlayViewDidBeginContinuousTransform(_ overlayView: InteractiveOverlayView) {
        viewModel?.beginContinuousOverlayEdit()
    }

    public func overlayView(_ overlayView: InteractiveOverlayView, didApplyLiveMutation mutate: @escaping (inout PageOverlayState) -> Void) {
        viewModel?.applyLiveOverlayUpdate(mutate)
    }

    public func overlayViewDidEndContinuousTransform(_ overlayView: InteractiveOverlayView) {
        viewModel?.endContinuousOverlayEdit()
    }

    public func overlayView(_ overlayView: InteractiveOverlayView, didRequestDelete id: UUID) {
        viewModel?.deleteElement(id)
        HapticFeedbackEngine.shared.toolSelected()
    }

    public func overlayView(_ overlayView: InteractiveOverlayView, didRequestBringToFront id: UUID) {
        viewModel?.bringElementToFront(id)
        HapticFeedbackEngine.shared.toolSelected()
    }

    public func overlayView(_ overlayView: InteractiveOverlayView, didRequestSendToBack id: UUID) {
        viewModel?.sendElementToBack(id)
        HapticFeedbackEngine.shared.toolSelected()
    }

    public func overlayView(_ overlayView: InteractiveOverlayView, didRequestBringForward id: UUID) {
        viewModel?.bringElementForward(id)
        HapticFeedbackEngine.shared.toolSelected()
    }

    public func overlayView(_ overlayView: InteractiveOverlayView, didRequestSendBackward id: UUID) {
        viewModel?.sendElementBackward(id)
        HapticFeedbackEngine.shared.toolSelected()
    }

    public func overlayView(_ overlayView: InteractiveOverlayView, didRequestToggleLock id: UUID) {
        viewModel?.commitOverlayMutation { state in
            if let idx = state.tapes.firstIndex(where: { $0.id == id }) {
                state.tapes[idx].isLocked.toggle()
            } else if let idx = state.textElements.firstIndex(where: { $0.id == id }) {
                state.textElements[idx].isLocked.toggle()
            } else if let idx = state.imageElements.firstIndex(where: { $0.id == id }) {
                state.imageElements[idx].isLocked.toggle()
            } else if let idx = state.audioElements.firstIndex(where: { $0.id == id }) {
                state.audioElements[idx].isLocked.toggle()
            }
        }
        HapticFeedbackEngine.shared.toolSelected()
    }

    public func overlayView(_ overlayView: InteractiveOverlayView, didRequestCopyElement id: UUID) {
        viewModel?.copyOverlayElementToClipboard(id: id)
        HapticFeedbackEngine.shared.toolSelected()
    }

    public func overlayView(_ overlayView: InteractiveOverlayView, didRequestCreateRichTextAt point: CGPoint) {
        guard let vm = viewModel else { return }
        let created = vm.createRichTextElement(at: point)
        vm.onRequestEditRichText?(created)
    }

    public func overlayView(_ overlayView: InteractiveOverlayView, didRequestEditRichText element: RichTextElement) {
        guard let vm = viewModel else { return }
        vm.editingRichTextID = element.id
        vm.onRequestEditRichText?(element)
    }

    public func overlayView(_ overlayView: InteractiveOverlayView, didRequestEditImage element: ImageElement) {
        viewModel?.onRequestEditImage?(element)
    }

    public func overlayView(_ overlayView: InteractiveOverlayView, didTapHyperlink url: URL) {
        guard let vm = viewModel else { return }
        if let internalLink = InternalPageLink.parse(from: url) {
            vm.onNavigateInternalLink?(internalLink)
        } else {
            vm.onOpenExternalURL?(url)
        }
    }

    public func overlayView(_ overlayView: InteractiveOverlayView, didToggleAudioPlayback element: AudioElement) {
        onToggleAudioHandler?(element)
    }
}

// MARK: - Tactile Edge-Pull Page Turn Indicator Pill

/// Pure manual-layout indicator pill (zero Auto Layout, zero UIStackView, zero UIVisualEffectView transform)
/// so updating it inside `scrollViewDidScroll` NEVER triggers superview layout passes or UIScrollView jitter.
private final class EdgePagePullIndicatorView: UIView {
    private let pillSurfaceView = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false

        pillSurfaceView.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.96)
        pillSurfaceView.layer.cornerRadius = 18
        pillSurfaceView.layer.borderWidth = 1.2
        pillSurfaceView.layer.borderColor = UIColor.separator.withAlphaComponent(0.42).cgColor
        pillSurfaceView.layer.shadowColor = UIColor.black.cgColor
        pillSurfaceView.layer.shadowOpacity = 0.16
        pillSurfaceView.layer.shadowRadius = 10
        pillSurfaceView.layer.shadowOffset = CGSize(width: 0, height: 4)
        addSubview(pillSurfaceView)

        iconView.contentMode = .scaleAspectFit
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byClipping

        pillSurfaceView.addSubview(iconView)
        pillSurfaceView.addSubview(titleLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func preferredSize() -> CGSize {
        let textW = (titleLabel.text as NSString?)?.size(withAttributes: [.font: titleLabel.font as Any]).width ?? 80
        return CGSize(width: ceil(textW) + 48, height: 36)
    }

    func layoutContent(for size: CGSize) {
        pillSurfaceView.bounds = CGRect(origin: .zero, size: size)
        pillSurfaceView.center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)

        let iconSide: CGFloat = 16
        let paddingX: CGFloat = 12
        let spacing: CGFloat = 6
        iconView.frame = CGRect(
            x: paddingX,
            y: (size.height - iconSide) * 0.5,
            width: iconSide,
            height: iconSide
        )
        let labelX = paddingX + iconSide + spacing
        titleLabel.frame = CGRect(
            x: labelX,
            y: 0,
            width: max(0, size.width - labelX - paddingX),
            height: size.height
        )
    }

    func configure(title: String, symbolName: String, progress: CGFloat, isArmed: Bool) {
        titleLabel.text = title
        let cfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        iconView.image = UIImage(systemName: symbolName, withConfiguration: cfg)

        if isArmed {
            pillSurfaceView.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.95)
            pillSurfaceView.layer.borderColor = UIColor.systemBlue.cgColor
            iconView.tintColor = .white
            titleLabel.textColor = .white
        } else {
            pillSurfaceView.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.96)
            pillSurfaceView.layer.borderColor = UIColor.separator.withAlphaComponent(0.42).cgColor
            iconView.tintColor = .secondaryLabel
            titleLabel.textColor = .label
        }
        updateProgressScale(progress: progress, isArmed: isArmed)
    }

    func updateProgressScale(progress: CGFloat, isArmed: Bool) {
        let s: CGFloat = isArmed ? 1.04 : (0.92 + 0.08 * progress)
        // Mutating CALayer transform directly is GPU-composited and never invalidates UIKit layout.
        pillSurfaceView.layer.transform = CATransform3DMakeScale(s, s, 1.0)
    }
}
