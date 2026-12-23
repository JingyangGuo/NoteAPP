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

    // MARK: - Nested Layer Hierarchy

    private let outerScrollView = UIScrollView()
    private let pageContentView = UIView()
    private let paperBackgroundView = PaperBackgroundView()
    private let pkCanvasView = PKCanvasView()
    public let interactiveOverlayView = InteractiveOverlayView()
    private let tapeDrawingOverlay = StudyTapeDrawingOverlayView()

    // Floating Apple Pencil Pro hardware chrome (lives in viewport coordinates above scrollView)
    private let hoverCursorView = PencilHoverCursorView()
    private let radialPaletteView = RadialToolPaletteView()
    private let pencilController = PencilProInteractionController()

    // Native Apple PencilKit Tool Picker
    private let toolPicker = PKToolPicker()

    // MARK: - Internal State Tracking

    private var loadedPageID: UUID?
    private var loadedPageSize: CGSize = PageSizePreset.a4Portrait.size
    private var loadedPDFSignature: String?
    private var lastAppliedToolToken: UUID?
    private var lastAppliedFitToken: UUID?
    private var lastAppliedInkUndoToken: UUID?
    private var lastAppliedInkRedoToken: UUID?
    private var isProgrammaticallyUpdatingDrawing: Bool = false
    private var previousNonEraserTool: PKTool = PKInkingTool(.pen, color: UIColor(hex: "#1D2433"), width: 4.0)
    private var hasPerformedInitialFit: Bool = false
    private var lastBoundsSize: CGSize = .zero
    private var lastTelemetryUpdateTime: CFTimeInterval = 0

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

        // 1. Outer UIScrollView handles ALL pinch zooming (0.45x - 5.0x) and two-finger panning
        outerScrollView.delegate = self
        outerScrollView.minimumZoomScale = 0.45
        outerScrollView.maximumZoomScale = 5.0
        outerScrollView.bouncesZoom = true
        outerScrollView.showsHorizontalScrollIndicator = true
        outerScrollView.showsVerticalScrollIndicator = true
        outerScrollView.alwaysBounceVertical = true
        outerScrollView.alwaysBounceHorizontal = true
        outerScrollView.delaysContentTouches = false
        outerScrollView.canCancelContentTouches = false
        outerScrollView.contentInsetAdjustmentBehavior = .never
        outerScrollView.backgroundColor = .clear
        addSubview(outerScrollView)

        // 2. Page content container (zoomed as one atomic unit so all 4 layers stay pixel-locked)
        pageContentView.backgroundColor = .white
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

        // 2b. Bottom native Apple Notes handwriting layer (PKCanvasView with internal scroll/zoom disabled)
        pkCanvasView.isScrollEnabled = false
        pkCanvasView.minimumZoomScale = 1.0
        pkCanvasView.maximumZoomScale = 1.0
        pkCanvasView.bouncesZoom = false
        pkCanvasView.backgroundColor = .clear
        pkCanvasView.isOpaque = false
        pkCanvasView.delegate = self
        pkCanvasView.drawingPolicy = .pencilOnly
        pkCanvasView.tool = previousNonEraserTool
        pageContentView.addSubview(pkCanvasView)

        // 2c. Top unified interactive overlay layer (Study Tapes, Rich Text, Images, Audio)
        interactiveOverlayView.delegate = self
        pageContentView.addSubview(interactiveOverlayView)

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

        // 3. Viewport-space Apple Pencil Pro Hover Cursor & Radial Squeeze Palette
        addSubview(hoverCursorView)
        addSubview(radialPaletteView)

        radialPaletteView.onSelectAction = { [weak self] action in
            guard let self, let vm = self.viewModel else { return }
            vm.applyRadialAction(action)
            self.executeToolRequestIfNeeded(from: vm)
            self.syncModeAndToolPicker(from: vm)
        }

        // Attach PencilKit ToolPicker observers
        toolPicker.addObserver(pkCanvasView)
        toolPicker.addObserver(self)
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
            if let vm = viewModel {
                syncModeAndToolPicker(from: vm)
            }
        } else {
            toolPicker.setVisible(false, forFirstResponder: pkCanvasView)
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        outerScrollView.frame = bounds
        radialPaletteView.frame = bounds

        if bounds.size != lastBoundsSize && bounds.width > 100 && bounds.height > 100 {
            lastBoundsSize = bounds.size
            if !hasPerformedInitialFit {
                fitPageToViewportWidth(animated: false)
                hasPerformedInitialFit = true
            } else {
                centerPageContentIfNeeded()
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
        } else if loadedPageSize != page.pageSize {
            loadedPageSize = page.pageSize
            configurePageGeometry(size: page.pageSize)
        }

        // 2. Sync Paper Template & PDF Background
        paperBackgroundView.paperTemplate = page.paperTemplate
        paperBackgroundView.paperColor = page.paperColor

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
        interactiveOverlayView.updateAudioPlaybackUI(
            activeAudioID: activeAudioID,
            isPlaying: isAudioPlaying,
            progress: audioProgress
        )

        // 4. Sync Study Tape live drawing brush settings
        tapeDrawingOverlay.drawMode = viewModel.tapeDrawMode
        tapeDrawingOverlay.tapeWidth = viewModel.tapeWidth
        tapeDrawingOverlay.tapeColorHex = viewModel.tapeColorHex
        tapeDrawingOverlay.tapePattern = viewModel.tapePattern
        tapeDrawingOverlay.allowsFingerDrawing = viewModel.allowsFingerDrawing

        // 5. Sync Pending Explicit Tool / Undo / Fit Requests
        executeToolRequestIfNeeded(from: viewModel)
        executeUndoRedoRequestsIfNeeded(from: viewModel)

        if viewModel.fitToWidthRequestToken != lastAppliedFitToken {
            lastAppliedFitToken = viewModel.fitToWidthRequestToken
            fitPageToViewportWidth(animated: true)
        }

        // 6. Sync Interaction Modes, ScrollView Pinch Policy & PKToolPicker visibility
        syncModeAndToolPicker(from: viewModel)
        syncHoverCursorStyle(from: viewModel)

        if !viewModel.showsPencilHoverCursor {
            hoverCursorView.hideCursor(animated: false)
        }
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
        tapeDrawingOverlay.frame = rect

        outerScrollView.contentSize = size
        outerScrollView.zoomScale = max(outerScrollView.minimumZoomScale, min(outerScrollView.maximumZoomScale, currentZoom))
        centerPageContentIfNeeded()
    }

    public func fitPageToViewportWidth(animated: Bool) {
        guard bounds.width > 120, loadedPageSize.width > 1 else { return }
        let horizontalPadding: CGFloat = 56
        let targetScale = (bounds.width - horizontalPadding) / loadedPageSize.width
        let clamped = max(outerScrollView.minimumZoomScale, min(1.35, targetScale))

        if animated {
            UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseInOut]) {
                self.outerScrollView.zoomScale = clamped
                self.centerPageContentIfNeeded()
            } completion: { _ in
                self.applyHighResolutionScale(for: clamped)
            }
        } else {
            outerScrollView.zoomScale = clamped
            centerPageContentIfNeeded()
            applyHighResolutionScale(for: clamped)
        }
        viewModel?.currentZoomScale = clamped
        hoverCursorView.canvasZoomScale = clamped
    }

    private func centerPageContentIfNeeded() {
        let scrollSize = outerScrollView.bounds.size
        let contentW = pageContentView.frame.width
        let contentH = pageContentView.frame.height

        let insetX = max(36, (scrollSize.width - contentW) * 0.5)
        let insetY = max(48, (scrollSize.height - contentH) * 0.5)
        outerScrollView.contentInset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY + 80, right: insetX)
    }

    private func applyHighResolutionScale(for zoomScale: CGFloat) {
        paperBackgroundView.updateRenderScale(forZoomScale: zoomScale)
        interactiveOverlayView.updateRenderScale(forZoomScale: zoomScale)
    }

    // MARK: - Mode Routing & PKTool Synchronization

    private func syncModeAndToolPicker(from vm: CanvasViewModel) {
        let isHandwriting = (vm.interactionMode == .handwriting)
        let isTape = (vm.interactionMode == .studyTape)
        let isReview = (vm.interactionMode == .review)
        let isEditingText = (vm.editingRichTextID != nil)

        pkCanvasView.isUserInteractionEnabled = isHandwriting
        pkCanvasView.drawingPolicy = vm.allowsFingerDrawing ? .anyInput : .pencilOnly
        tapeDrawingOverlay.isUserInteractionEnabled = isTape

        // Route pan/pinch cleanly so finger scroll & two-finger object transform never fight
        let isManipulatingSelectedObject = (vm.interactionMode == .objectSelect && vm.selectedElementID != nil)
        outerScrollView.pinchGestureRecognizer?.isEnabled = !isManipulatingSelectedObject

        if isReview {
            outerScrollView.panGestureRecognizer.minimumNumberOfTouches = 1
        } else if isHandwriting || isTape {
            outerScrollView.panGestureRecognizer.minimumNumberOfTouches = vm.allowsFingerDrawing ? 2 : 1
        } else {
            outerScrollView.panGestureRecognizer.minimumNumberOfTouches = 2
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
    }

    private func executeUndoRedoRequestsIfNeeded(from vm: CanvasViewModel) {
        if let undoToken = vm.pendingInkUndoToken, undoToken != lastAppliedInkUndoToken {
            lastAppliedInkUndoToken = undoToken
            if pkCanvasView.undoManager?.canUndo == true {
                pkCanvasView.undoManager?.undo()
            }
        }
        if let redoToken = vm.pendingInkRedoToken, redoToken != lastAppliedInkRedoToken {
            lastAppliedInkRedoToken = redoToken
            if pkCanvasView.undoManager?.canRedo == true {
                pkCanvasView.undoManager?.redo()
            }
        }
    }

    private func syncHoverCursorStyle(from vm: CanvasViewModel) {
        switch vm.interactionMode {
        case .studyTape:
            hoverCursorView.cursorStyle = .studyTape(
                color: UIColor(hex: vm.tapeColorHex),
                width: CGFloat(vm.tapeWidth),
                pattern: vm.tapePattern
            )

        case .handwriting:
            if let inking = pkCanvasView.tool as? PKInkingTool {
                switch inking.inkType {
                case .marker, .fountainPen:
                    hoverCursorView.cursorStyle = .chiselHighlighter(
                        color: inking.color,
                        width: max(12, inking.width)
                    )
                default:
                    hoverCursorView.cursorStyle = .pen(
                        color: inking.color,
                        width: max(4, inking.width)
                    )
                }
            } else if pkCanvasView.tool is PKEraserTool {
                hoverCursorView.cursorStyle = .eraser(width: 24)
            } else if pkCanvasView.tool is PKLassoTool {
                hoverCursorView.cursorStyle = .lasso
            } else {
                hoverCursorView.cursorStyle = .pointer
            }

        case .objectSelect, .richText, .review:
            hoverCursorView.cursorStyle = .pointer
        }
    }

    private func currentRadialAction(for vm: CanvasViewModel) -> RadialQuickAction {
        switch vm.interactionMode {
        case .studyTape: return .studyTape
        case .objectSelect: return .objectSelect
        case .richText: return .richText
        case .review: return .objectSelect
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

    public func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerPageContentIfNeeded()
        hoverCursorView.canvasZoomScale = scrollView.zoomScale
        viewModel?.currentZoomScale = scrollView.zoomScale
    }

    public func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        centerPageContentIfNeeded()
        applyHighResolutionScale(for: scale)
        hoverCursorView.canvasZoomScale = scale
        viewModel?.currentZoomScale = scale
    }
}

// MARK: - PKCanvasViewDelegate & PKToolPickerObserver

extension HybridCanvasContainerView: PKCanvasViewDelegate, PKToolPickerObserver {
    public func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !isProgrammaticallyUpdatingDrawing, let vm = viewModel else { return }
        vm.handleInkDrawingChanged(
            canvasView.drawing,
            canUndo: canvasView.undoManager?.canUndo ?? false,
            canRedo: canvasView.undoManager?.canRedo ?? false,
            recordUndoEntry: true
        )
    }

    public func toolPickerSelectedToolDidChange(_ toolPicker: PKToolPicker) {
        guard let vm = viewModel else { return }
        let selected = pkCanvasView.tool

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

        syncHoverCursorStyle(from: vm)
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
        syncHoverCursorStyle(from: vm)
        HapticFeedbackEngine.shared.toolSelected(at: location)
    }

    public func pencilController(_ controller: PencilProInteractionController, didUpdateHover pose: PencilHoverPoseUpdate) {
        tapeDrawingOverlay.latestHoverRollAngle = pose.rollAngle

        if radialPaletteView.isPresented {
            hoverCursorView.hideCursor(animated: false)
            radialPaletteView.updateHoverLocation(pose.location)
        } else if viewModel?.showsPencilHoverCursor == true {
            hoverCursorView.updateHoverPose(
                location: pose.location,
                zOffset: pose.zOffset,
                altitudeAngle: pose.altitudeAngle,
                azimuthAngle: pose.azimuthAngle,
                rollAngle: pose.rollAngle
            )
        }

        // Throttle SwiftUI telemetry badge updates to ~15Hz so 120Hz hover stays zero-overhead
        let now = CACurrentMediaTime()
        if now - lastTelemetryUpdateTime >= 0.065 {
            lastTelemetryUpdateTime = now
            viewModel?.telemetry = PencilTelemetryState(
                isHovering: true,
                rollAngleRadians: pose.rollAngle,
                altitudeAngleRadians: pose.altitudeAngle,
                azimuthAngleRadians: pose.azimuthAngle,
                zOffset: pose.zOffset
            )
        }
    }

    public func pencilControllerDidEndHover(_ controller: PencilProInteractionController) {
        hoverCursorView.hideCursor(animated: true)
        viewModel?.telemetry.isHovering = false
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
