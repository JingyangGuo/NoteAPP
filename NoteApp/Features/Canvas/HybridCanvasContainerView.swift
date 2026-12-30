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

    // MARK: - Nested Layer Hierarchy

    private let outerScrollView = UIScrollView()
    private let pageContentView = UIView()
    private let paperBackgroundView = PaperBackgroundView()
    private let searchHighlightLayer = CAShapeLayer()
    private let pkCanvasView = PKCanvasView()
    public let interactiveOverlayView = InteractiveOverlayView()
    private let tapeDrawingOverlay = StudyTapeDrawingOverlayView()
    private let laserPointerOverlay = LaserPointerOverlayView()
    private let scribbleToTextOverlay = ScribbleToTextOverlayView()

    // Floating Apple Pencil Pro hardware chrome (lives in viewport coordinates above scrollView)
    private let radialPaletteView = RadialToolPaletteView()
    private let pencilController = PencilProInteractionController()

    // GoodNotes-style edge-pull page-turn indicator pill & state (replaces overly sensitive UISwipeGestureRecognizer)
    private let pagePullIndicatorView = EdgePagePullIndicatorView()
    private var armedEdgePullDirection: PageFlipDirection?
    private var didFireEdgePullHaptic: Bool = false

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
    private var lastAppliedInkUndoToken: UUID?
    private var lastAppliedInkRedoToken: UUID?
    private var isProgrammaticallyUpdatingDrawing: Bool = false
    private var previousNonEraserTool: PKTool = PKInkingTool(.pen, color: UIColor(hex: "#1D2433"), width: 4.0)
    private var hasPerformedInitialFit: Bool = false
    private var lastFitZoomScale: CGFloat = 1.0
    private var lastBoundsSize: CGSize = .zero
    private weak var activeFlipOverlayView: UIView?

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

        // 3. Viewport-space Edge-Pull Page Turn Indicator & Apple Pencil Pro Radial Squeeze Palette
        pagePullIndicatorView.isHidden = true
        addSubview(pagePullIndicatorView)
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

        // Avoid touching scrollView / gesture properties while the user is actively pinching or panning!
        if !outerScrollView.isZooming && !outerScrollView.isZoomBouncing {
            syncModeAndToolPicker(from: viewModel)
        }
        syncSearchHighlightRects(from: viewModel, pageID: page.id)
    }

    private func syncSearchHighlightRects(from vm: CanvasViewModel, pageID: UUID) {
        guard vm.searchHighlightPageID == pageID, !vm.activeSearchHighlightRects.isEmpty else {
            searchHighlightLayer.path = nil
            return
        }
        let combined = UIBezierPath()
        for rect in vm.activeSearchHighlightRects {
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
        tapeDrawingOverlay.frame = rect
        laserPointerOverlay.frame = rect
        scribbleToTextOverlay.frame = rect

        outerScrollView.contentSize = size
        outerScrollView.zoomScale = max(outerScrollView.minimumZoomScale, min(outerScrollView.maximumZoomScale, currentZoom))
        centerPageContentIfNeeded()
    }

    public func fitPageToViewportWidth(animated: Bool) {
        guard bounds.width > 120, loadedPageSize.width > 1 else { return }
        let horizontalPadding: CGFloat = 56
        let targetScale = (bounds.width - horizontalPadding) / loadedPageSize.width
        let clamped = max(outerScrollView.minimumZoomScale, min(1.35, targetScale))
        lastFitZoomScale = clamped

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
    }

    private func centerPageContentIfNeeded() {
        let scrollSize = outerScrollView.bounds.size
        let contentW = pageContentView.frame.width
        let contentH = pageContentView.frame.height

        let insetX = max(36, (scrollSize.width - contentW) * 0.5)
        let insetY = max(48, (scrollSize.height - contentH) * 0.5)
        let targetInset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY + 80, right: insetX)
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
        scribbleToTextOverlay.isUserInteractionEnabled = isOCRPen
        if !isOCRPen {
            scribbleToTextOverlay.clearPendingStrokes()
        }

        // Always keep PKCanvasView's internal pinch/pan disabled so outerScrollView owns 2-finger zoom
        disableInternalPKScrollAndPinchGestures()

        // Route pan/pinch cleanly (ONLY mutate gesture properties when changed, never aborting active zoom!)
        let isManipulatingSelectedObject = ((vm.interactionMode == .objectSelect || vm.interactionMode == .richText) && vm.selectedElementID != nil)
        let shouldEnableOuterPinch = !isManipulatingSelectedObject
        if let outerPinch = outerScrollView.pinchGestureRecognizer, outerPinch.isEnabled != shouldEnableOuterPinch {
            outerPinch.isEnabled = shouldEnableOuterPinch
        }

        let desiredMinTouches: Int
        if isReview {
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
    }

    private func executeFavoritePenRequestIfNeeded(from vm: CanvasViewModel) {
        guard let req = vm.pendingFavoritePreset, req.token != lastAppliedFavoriteToken else { return }
        lastAppliedFavoriteToken = req.token
        let tool = req.preset.makePKTool()
        previousNonEraserTool = tool
        pkCanvasView.tool = tool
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
            snapshot.frame = outerScrollView.frame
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
            if let extracted = CanvasClipboardManager.shared.extractCopiedDrawing() {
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
            if let extracted = CanvasClipboardManager.shared.extractCopiedDrawing() {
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
            } else {
                pkCanvasView.paste(nil)
                HapticFeedbackEngine.shared.toolSelected()
            }

        case .recolorStrokes(let colorHex):
            guard !pkCanvasView.drawing.strokes.isEmpty else { return }
            let targetColor = UIColor(hex: colorHex)
            let updatedStrokes: [PKStroke] = pkCanvasView.drawing.strokes.map { stroke in
                let newInk = PKInk(stroke.ink.inkType, color: targetColor)
                return PKStroke(ink: newInk, path: stroke.path, transform: stroke.transform, mask: stroke.mask)
            }
            applyProgrammaticDrawingWithUndo(PKDrawing(strokes: updatedStrokes), vm: vm)
            vm.onToastMessage?("已将当前页笔迹一键改色")
            HapticFeedbackEngine.shared.toolSelected()

        case .snapLastStrokeToShape:
            snapLastStrokeIfRecognized(vm: vm, notifyOnMiss: true)
        }
    }

    private func applyProgrammaticDrawingWithUndo(_ newDrawing: PKDrawing, vm: CanvasViewModel) {
        let previousDrawing = pkCanvasView.drawing
        pkCanvasView.undoManager?.registerUndo(withTarget: pkCanvasView) { [weak self] canvas in
            guard let self else { return }
            self.isProgrammaticallyUpdatingDrawing = true
            canvas.drawing = previousDrawing
            self.isProgrammaticallyUpdatingDrawing = false
            vm.handleInkDrawingChanged(
                previousDrawing,
                canUndo: canvas.undoManager?.canUndo ?? false,
                canRedo: canvas.undoManager?.canRedo ?? false,
                recordUndoEntry: false
            )
        }
        isProgrammaticallyUpdatingDrawing = true
        pkCanvasView.drawing = newDrawing
        isProgrammaticallyUpdatingDrawing = false
        vm.handleInkDrawingChanged(
            newDrawing,
            canUndo: pkCanvasView.undoManager?.canUndo ?? false,
            canRedo: pkCanvasView.undoManager?.canRedo ?? false,
            recordUndoEntry: true
        )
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

    private func canPerformEdgePullPageTurn() -> Bool {
        guard let vm = viewModel else { return false }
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
        let showThreshold: CGFloat = 20.0

        if pullNextDistance > showThreshold && translation.x < 0 {
            let progress = min(1.0, (pullNextDistance - showThreshold) / max(1, threshold - showThreshold))
            let isArmed = pullNextDistance >= threshold
            updateEdgePullPill(direction: .next, progress: progress, isArmed: isArmed)
        } else if pullPrevDistance > showThreshold && translation.x > 0 {
            let progress = min(1.0, (pullPrevDistance - showThreshold) / max(1, threshold - showThreshold))
            let isArmed = pullPrevDistance >= threshold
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

        pagePullIndicatorView.configure(title: title, symbolName: symbol, progress: progress, isArmed: isArmed)
        let pillSize = pagePullIndicatorView.intrinsicContentSize
        let xPos: CGFloat = (direction == .next)
            ? (bounds.width - pillSize.width - 18)
            : 18
        pagePullIndicatorView.frame = CGRect(
            x: xPos,
            y: bounds.midY - pillSize.height * 0.5,
            width: pillSize.width,
            height: pillSize.height
        )
        pagePullIndicatorView.isHidden = false
        pagePullIndicatorView.alpha = max(0.35, min(1.0, progress * 1.35))
    }

    private func resetEdgePullIndicator(animated: Bool) {
        armedEdgePullDirection = nil
        didFireEdgePullHaptic = false
        guard !pagePullIndicatorView.isHidden else { return }
        if animated {
            UIView.animate(withDuration: 0.16, delay: 0, options: [.beginFromCurrentState]) {
                self.pagePullIndicatorView.alpha = 0
            } completion: { _ in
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
            // Stop bounce inertia smoothly as the 3D page-turn begins
            targetContentOffset.pointee = scrollView.contentOffset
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
    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === shapeHoldTracker {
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

private final class EdgePagePullIndicatorView: UIView {
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let stackView = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false

        blurView.layer.cornerRadius = 18
        blurView.layer.masksToBounds = true
        blurView.layer.borderWidth = 1.2
        blurView.layer.borderColor = UIColor.separator.withAlphaComponent(0.35).cgColor
        addSubview(blurView)

        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.16
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 4)

        iconView.contentMode = .scaleAspectFit
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .label

        stackView.axis = .horizontal
        stackView.alignment = .center
        stackView.spacing = 6
        stackView.addArrangedSubview(iconView)
        stackView.addArrangedSubview(titleLabel)
        blurView.contentView.addSubview(stackView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        let textW = (titleLabel.text as NSString?)?.size(withAttributes: [.font: titleLabel.font as Any]).width ?? 80
        return CGSize(width: ceil(textW) + 46, height: 36)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        blurView.frame = bounds
        stackView.frame = bounds.insetBy(dx: 12, dy: 4)
    }

    func configure(title: String, symbolName: String, progress: CGFloat, isArmed: Bool) {
        titleLabel.text = title
        let cfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        iconView.image = UIImage(systemName: symbolName, withConfiguration: cfg)

        if isArmed {
            blurView.contentView.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.90)
            blurView.layer.borderColor = UIColor.systemBlue.cgColor
            iconView.tintColor = .white
            titleLabel.textColor = .white
            transform = CGAffineTransform(scaleX: 1.04, y: 1.04)
        } else {
            blurView.contentView.backgroundColor = .clear
            blurView.layer.borderColor = UIColor.separator.withAlphaComponent(0.4).cgColor
            iconView.tintColor = .secondaryLabel
            titleLabel.textColor = .label
            let s = 0.92 + 0.08 * progress
            transform = CGAffineTransform(scaleX: s, y: s)
        }
        setNeedsLayout()
    }
}
