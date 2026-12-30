import UIKit

// MARK: - Interactive Overlay Delegate

@MainActor
public protocol InteractiveOverlayViewDelegate: AnyObject {
    func overlayView(_ overlayView: InteractiveOverlayView, didSelectElementID elementID: UUID?)
    func overlayView(_ overlayView: InteractiveOverlayView, didToggleTape id: UUID, at location: CGPoint)
    func overlayViewDidBeginContinuousTransform(_ overlayView: InteractiveOverlayView)
    func overlayView(_ overlayView: InteractiveOverlayView, didApplyLiveMutation mutate: @escaping (inout PageOverlayState) -> Void)
    func overlayViewDidEndContinuousTransform(_ overlayView: InteractiveOverlayView)
    func overlayView(_ overlayView: InteractiveOverlayView, didRequestDelete id: UUID)
    func overlayView(_ overlayView: InteractiveOverlayView, didRequestBringToFront id: UUID)
    func overlayView(_ overlayView: InteractiveOverlayView, didRequestSendToBack id: UUID)
    func overlayView(_ overlayView: InteractiveOverlayView, didRequestBringForward id: UUID)
    func overlayView(_ overlayView: InteractiveOverlayView, didRequestSendBackward id: UUID)
    func overlayView(_ overlayView: InteractiveOverlayView, didRequestToggleLock id: UUID)
    func overlayView(_ overlayView: InteractiveOverlayView, didRequestCopyElement id: UUID)
    func overlayView(_ overlayView: InteractiveOverlayView, didRequestCreateRichTextAt point: CGPoint)
    func overlayView(_ overlayView: InteractiveOverlayView, didRequestEditRichText element: RichTextElement)
    func overlayView(_ overlayView: InteractiveOverlayView, didRequestEditImage element: ImageElement)
    func overlayView(_ overlayView: InteractiveOverlayView, didTapHyperlink url: URL)
    func overlayView(_ overlayView: InteractiveOverlayView, didToggleAudioPlayback element: AudioElement)
}

// MARK: - Interactive Overlay Layer View

/// Top-layer interactive object host positioned 1:1 over `PKCanvasView` inside `pageContentView`.
/// Manages Study Tapes, Rich Text cards, Image cards, and Audio mini-cards in unified Z-index order
/// with tap selection, single-drag + magnetic page-center snap guides, 4-corner resize,
/// two-finger pinch/rotate, floating quick action bar, and Review Mode tap-to-reveal.
public final class InteractiveOverlayView: UIView, UIGestureRecognizerDelegate {

    public weak var delegate: InteractiveOverlayViewDelegate?

    public var notebookID: UUID?
    public var pageID: UUID?
    public var interactionMode: CanvasInteractionMode = .handwriting {
        didSet {
            updateModeInteractivity()
        }
    }

    /// Currently active audio ID and playback progress (fed by Stage 4 `AudioPlayerManager`).
    public var activeAudioID: UUID?
    public var isAudioPlaying: Bool = false
    public var activeAudioProgress: Double = 0

    /// Optional Stage 4 hook: lets Stage 4 mount a live editable `UITextView` over `editingRichTextID`.
    public var editingRichTextID: UUID? {
        didSet {
            syncRichTextEditingVisibility()
        }
    }

    public private(set) var overlayState: PageOverlayState = .empty
    public private(set) var selectedElementID: UUID?

    // Child views keyed by element UUID
    private var tapeViews: [UUID: StudyTapeStripView] = [:]
    private var textViews: [UUID: RichTextOverlayCardView] = [:]
    private var imageViews: [UUID: ImageOverlayCardView] = [:]
    private var audioViews: [UUID: AudioOverlayCardView] = [:]

    // Selection chrome & alignment guides
    private let snapGuideLayer = CAShapeLayer()
    private let selectionChromeView = SelectionChromeOverlayView()
    private let floatingToolbar = OverlaySelectionActionBar()

    // Gestures
    private lazy var tapGesture = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
    private lazy var doubleTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
    private lazy var panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
    private lazy var pinchGesture = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
    private lazy var rotationGesture = UIRotationGestureRecognizer(target: self, action: #selector(handleRotation(_:)))

    // Active drag/transform state
    private enum ResizeEdge {
        case left, right, top, bottom
    }

    private enum ActiveDragKind {
        case none
        case moveElement(id: UUID, lastPoint: CGPoint)
        case resizeCorner(id: UUID, cornerIndex: Int, lastPoint: CGPoint)
        case resizeEdge(id: UUID, edge: ResizeEdge, lastPoint: CGPoint)
        case rotateKnob(id: UUID, center: CGPoint, lastAngle: CGFloat)
    }

    private var activeDrag: ActiveDragKind = .none
    private var snappedCenterX = false
    private var snappedCenterY = false
    private var lastRotationSnapQuadrant: Int?
    private var activePinchElementID: UUID?
    private var activeRotateElementID: UUID?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        isOpaque = false
        backgroundColor = .clear
        clipsToBounds = false
        isMultipleTouchEnabled = true

        // Magnetic center snap guide layer
        snapGuideLayer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.7).cgColor
        snapGuideLayer.lineWidth = 1.5
        snapGuideLayer.lineDashPattern = [6, 4]
        snapGuideLayer.fillColor = nil
        layer.addSublayer(snapGuideLayer)

        selectionChromeView.isHidden = true
        addSubview(selectionChromeView)

        floatingToolbar.isHidden = true
        floatingToolbar.onAction = { [weak self] action in
            self?.handleFloatingToolbarAction(action)
        }
        addSubview(floatingToolbar)

        doubleTapGesture.numberOfTapsRequired = 2
        doubleTapGesture.delegate = self
        addGestureRecognizer(doubleTapGesture)

        tapGesture.numberOfTapsRequired = 1
        tapGesture.delegate = self
        addGestureRecognizer(tapGesture)

        panGesture.minimumNumberOfTouches = 1
        panGesture.maximumNumberOfTouches = 1
        panGesture.delegate = self
        addGestureRecognizer(panGesture)

        pinchGesture.delegate = self
        addGestureRecognizer(pinchGesture)

        rotationGesture.delegate = self
        addGestureRecognizer(rotationGesture)

        updateModeInteractivity()
    }

    // MARK: - Public Sync API

    public func apply(
        overlayState newState: PageOverlayState,
        selectedID: UUID?,
        notebookID: UUID?,
        pageID: UUID?,
        animatedTapes: Bool = true
    ) {
        self.notebookID = notebookID
        self.pageID = pageID
        self.overlayState = newState
        self.selectedElementID = selectedID

        syncElementSubviews(animatedTapes: animatedTapes)
        applyUnifiedZOrder()
        syncRichTextEditingVisibility()
        refreshSelectionChrome()
    }

    public func updateAudioPlaybackUI(activeAudioID: UUID?, isPlaying: Bool, progress: Double) {
        self.activeAudioID = activeAudioID
        self.isAudioPlaying = isPlaying
        self.activeAudioProgress = progress

        for (id, view) in audioViews {
            let playingThis = (id == activeAudioID) && isPlaying
            let barProgress = (id == activeAudioID) ? progress : 0
            view.updatePlaybackState(isPlaying: playingThis, progress: barProgress)
        }
    }

    public func updateRenderScale(forZoomScale zoomScale: CGFloat) {
        for view in tapeViews.values {
            view.updateRenderScale(forZoomScale: zoomScale)
        }
    }

    /// Exposes hit-testing of Study Tapes at a page-coordinate point (also used when tapping in Study Tape mode).
    public func hitTestStudyTape(at point: CGPoint) -> StudyTapeItem? {
        for entry in overlayState.orderedEntries.reversed() where entry.kind == .studyTape {
            if let tape = overlayState.tapes.first(where: { $0.id == entry.id }),
               tape.hitTest(point: point, extraTolerance: 10) {
                return tape
            }
        }
        return nil
    }

    // MARK: - Subview Synchronization & Z-Order

    private func syncElementSubviews(animatedTapes: Bool) {
        // 1. Study Tapes
        let tapeIDs = Set(overlayState.tapes.map(\.id))
        for (id, view) in tapeViews where !tapeIDs.contains(id) {
            view.removeFromSuperview()
            tapeViews.removeValue(forKey: id)
        }
        for tape in overlayState.tapes {
            if let existing = tapeViews[tape.id] {
                existing.update(with: tape, animatedRevealChange: animatedTapes)
            } else {
                let view = StudyTapeStripView(tape: tape)
                addSubview(view)
                tapeViews[tape.id] = view
            }
        }

        // 2. Rich Text Cards
        let textIDs = Set(overlayState.textElements.map(\.id))
        for (id, view) in textViews where !textIDs.contains(id) {
            view.removeFromSuperview()
            textViews.removeValue(forKey: id)
        }
        for item in overlayState.textElements {
            if let existing = textViews[item.id] {
                existing.configure(with: item, interactionMode: interactionMode)
            } else {
                let view = RichTextOverlayCardView()
                view.onTapLink = { [weak self] url in
                    guard let self else { return }
                    self.delegate?.overlayView(self, didTapHyperlink: url)
                }
                view.configure(with: item, interactionMode: interactionMode)
                addSubview(view)
                textViews[item.id] = view
            }
        }

        // 3. Image Cards
        let imageIDs = Set(overlayState.imageElements.map(\.id))
        for (id, view) in imageViews where !imageIDs.contains(id) {
            view.removeFromSuperview()
            imageViews.removeValue(forKey: id)
        }
        for item in overlayState.imageElements {
            let loadedImage: UIImage? = {
                guard let pageID, let notebookID else { return nil }
                return NoteStorageManager.shared.loadImage(
                    fileName: item.mediaFileName,
                    for: pageID,
                    in: notebookID
                )
            }()
            if let existing = imageViews[item.id] {
                existing.configure(with: item, sourceImage: loadedImage)
            } else {
                let view = ImageOverlayCardView()
                view.configure(with: item, sourceImage: loadedImage)
                addSubview(view)
                imageViews[item.id] = view
            }
        }

        // 4. Audio Cards
        let audioIDs = Set(overlayState.audioElements.map(\.id))
        for (id, view) in audioViews where !audioIDs.contains(id) {
            view.removeFromSuperview()
            audioViews.removeValue(forKey: id)
        }
        for item in overlayState.audioElements {
            if let existing = audioViews[item.id] {
                existing.configure(with: item)
            } else {
                let view = AudioOverlayCardView()
                view.onTapPlayToggle = { [weak self] in
                    guard let self,
                          let latest = self.overlayState.audioElements.first(where: { $0.id == item.id }) else {
                        return
                    }
                    self.delegate?.overlayView(self, didToggleAudioPlayback: latest)
                }
                view.configure(with: item)
                addSubview(view)
                audioViews[item.id] = view
            }
            let playingThis = (item.id == activeAudioID) && isAudioPlaying
            audioViews[item.id]?.updatePlaybackState(
                isPlaying: playingThis,
                progress: (item.id == activeAudioID) ? activeAudioProgress : 0
            )
        }
    }

    private func applyUnifiedZOrder() {
        for entry in overlayState.orderedEntries {
            switch entry.kind {
            case .studyTape:
                if let view = tapeViews[entry.id] { bringSubviewToFront(view) }
            case .richText:
                if let view = textViews[entry.id] { bringSubviewToFront(view) }
            case .image:
                if let view = imageViews[entry.id] { bringSubviewToFront(view) }
            case .audio:
                if let view = audioViews[entry.id] { bringSubviewToFront(view) }
            }
        }
        // Keep selection chrome & floating action bar above all canvas objects
        bringSubviewToFront(selectionChromeView)
        bringSubviewToFront(floatingToolbar)
        layer.addSublayer(snapGuideLayer)
    }

    private func syncRichTextEditingVisibility() {
        for (id, view) in textViews {
            // Hide the static card while Stage 4's live inline UITextView editor is mounted directly over it.
            view.isHidden = (id == editingRichTextID)
        }
    }

    private func updateModeInteractivity() {
        let shouldHandleTouches: Bool
        switch interactionMode {
        case .handwriting, .ocrPen, .studyTape, .laserPointer:
            shouldHandleTouches = false
        case .objectSelect, .richText, .review:
            shouldHandleTouches = true
        }
        isUserInteractionEnabled = shouldHandleTouches

        // Enable direct link clicks inside text cards only in Review mode
        for view in textViews.values {
            view.setLinkInteractionEnabled(interactionMode == .review)
        }
        // Enable direct play/pause clicks on Audio cards in Review & Object modes
        for view in audioViews.values {
            view.setPlayButtonEnabled(interactionMode == .review || interactionMode == .objectSelect)
        }

        panGesture.isEnabled = (interactionMode == .objectSelect || interactionMode == .richText)
        pinchGesture.isEnabled = (interactionMode == .objectSelect || interactionMode == .richText)
        rotationGesture.isEnabled = (interactionMode == .objectSelect || interactionMode == .richText)
        doubleTapGesture.isEnabled = (interactionMode == .objectSelect || interactionMode == .richText)

        refreshSelectionChrome()
    }

    // MARK: - Selection Chrome & Floating Toolbar

    private var canShowSelectionChromeInCurrentMode: Bool {
        interactionMode == .objectSelect || interactionMode == .richText
    }

    private func refreshSelectionChrome() {
        guard canShowSelectionChromeInCurrentMode,
              let selectedID = selectedElementID,
              let kind = overlayState.kind(for: selectedID) else {
            selectionChromeView.isHidden = true
            floatingToolbar.isHidden = true
            return
        }

        // In Rich Text mode, only show manipulation chrome for Rich Text boxes
        if interactionMode == .richText && kind != .richText {
            selectionChromeView.isHidden = true
            floatingToolbar.isHidden = true
            return
        }

        let isLocked: Bool
        let isTapeRevealed: Bool
        let showsEdgeHandles: Bool

        switch kind {
        case .studyTape:
            guard let tape = overlayState.tapes.first(where: { $0.id == selectedID }) else { return }
            selectionChromeView.configure(
                center: CGPoint(x: tape.boundingRect.midX, y: tape.boundingRect.midY),
                size: tape.boundingRect.size,
                rotationRadians: 0,
                isLocked: tape.isLocked,
                showsEdgeHandles: false
            )
            isLocked = tape.isLocked
            isTapeRevealed = tape.isRevealed
            showsEdgeHandles = false

        case .richText:
            guard let item = overlayState.textElements.first(where: { $0.id == selectedID }) else { return }
            let size = CGSize(width: item.transform.size.width * item.transform.scale, height: item.transform.size.height * item.transform.scale)
            selectionChromeView.configure(
                center: item.transform.center.cgPoint,
                size: size,
                rotationRadians: CGFloat(item.transform.rotationRadians),
                isLocked: item.isLocked,
                showsEdgeHandles: true
            )
            isLocked = item.isLocked
            isTapeRevealed = false
            showsEdgeHandles = true

        case .image:
            guard let item = overlayState.imageElements.first(where: { $0.id == selectedID }) else { return }
            let size = CGSize(width: item.transform.size.width * item.transform.scale, height: item.transform.size.height * item.transform.scale)
            selectionChromeView.configure(
                center: item.transform.center.cgPoint,
                size: size,
                rotationRadians: CGFloat(item.transform.rotationRadians),
                isLocked: item.isLocked,
                showsEdgeHandles: true
            )
            isLocked = item.isLocked
            isTapeRevealed = false
            showsEdgeHandles = true

        case .audio:
            guard let item = overlayState.audioElements.first(where: { $0.id == selectedID }) else { return }
            let size = CGSize(width: item.transform.size.width * item.transform.scale, height: item.transform.size.height * item.transform.scale)
            selectionChromeView.configure(
                center: item.transform.center.cgPoint,
                size: size,
                rotationRadians: CGFloat(item.transform.rotationRadians),
                isLocked: item.isLocked,
                showsEdgeHandles: false
            )
            isLocked = item.isLocked
            isTapeRevealed = false
            showsEdgeHandles = false
        }
        _ = showsEdgeHandles

        selectionChromeView.isHidden = false
        floatingToolbar.configure(for: kind, isLocked: isLocked, isTapeRevealed: isTapeRevealed)
        floatingToolbar.isHidden = false

        let barSize = floatingToolbar.intrinsicContentSize
        let boxFrame = selectionChromeView.frame
        let preferredY = (boxFrame.minY - barSize.height - 16 >= 12)
            ? (boxFrame.minY - barSize.height - 16)
            : min(bounds.height - barSize.height - 12, boxFrame.maxY + 14)
        let clampedX = max(12, min(bounds.width - barSize.width - 12, boxFrame.midX - barSize.width / 2))

        floatingToolbar.frame = CGRect(x: clampedX, y: max(12, preferredY), width: barSize.width, height: barSize.height)
    }

    private func handleFloatingToolbarAction(_ action: OverlaySelectionActionBar.Action) {
        guard let id = selectedElementID else { return }
        switch action {
        case .bringToFront:
            delegate?.overlayView(self, didRequestBringToFront: id)
        case .bringForward:
            delegate?.overlayView(self, didRequestBringForward: id)
        case .sendBackward:
            delegate?.overlayView(self, didRequestSendBackward: id)
        case .sendToBack:
            delegate?.overlayView(self, didRequestSendToBack: id)
        case .toggleLock:
            delegate?.overlayView(self, didRequestToggleLock: id)
        case .copyElement:
            delegate?.overlayView(self, didRequestCopyElement: id)
        case .toggleTapeReveal:
            delegate?.overlayView(self, didToggleTape: id, at: selectionChromeView.center)
        case .editContent:
            if let textItem = overlayState.textElements.first(where: { $0.id == id }) {
                delegate?.overlayView(self, didRequestEditRichText: textItem)
            } else if let imgItem = overlayState.imageElements.first(where: { $0.id == id }) {
                delegate?.overlayView(self, didRequestEditImage: imgItem)
            }
        case .delete:
            delegate?.overlayView(self, didRequestDelete: id)
        }
    }

    // MARK: - Hit Testing (Unified Reverse Z-Order)

    private func hitTestElement(at point: CGPoint) -> (id: UUID, kind: OverlayElementKind)? {
        for entry in overlayState.orderedEntries.reversed() {
            switch entry.kind {
            case .studyTape:
                if let tape = overlayState.tapes.first(where: { $0.id == entry.id }),
                   tape.hitTest(point: point, extraTolerance: 10) {
                    return (entry.id, .studyTape)
                }
            case .richText:
                if let item = overlayState.textElements.first(where: { $0.id == entry.id }),
                   pointHitsTransform(point, transform: item.transform, extraPadding: 6) {
                    return (entry.id, .richText)
                }
            case .image:
                if let item = overlayState.imageElements.first(where: { $0.id == entry.id }),
                   pointHitsTransform(point, transform: item.transform, extraPadding: 6) {
                    return (entry.id, .image)
                }
            case .audio:
                if let item = overlayState.audioElements.first(where: { $0.id == entry.id }),
                   pointHitsTransform(point, transform: item.transform, extraPadding: 6) {
                    return (entry.id, .audio)
                }
            }
        }
        return nil
    }

    private func pointHitsTransform(_ point: CGPoint, transform: ElementTransform, extraPadding: CGFloat) -> Bool {
        let dx = point.x - CGFloat(transform.center.x)
        let dy = point.y - CGFloat(transform.center.y)
        let cosR = cos(-CGFloat(transform.rotationRadians))
        let sinR = sin(-CGFloat(transform.rotationRadians))
        let localX = dx * cosR - dy * sinR
        let localY = dx * sinR + dy * cosR

        let halfW = CGFloat(transform.size.width * transform.scale) * 0.5 + extraPadding
        let halfH = CGFloat(transform.size.height * transform.scale) * 0.5 + extraPadding
        return abs(localX) <= halfW && abs(localY) <= halfH
    }

    private func isElementLocked(_ id: UUID) -> Bool {
        if let t = overlayState.tapes.first(where: { $0.id == id }) { return t.isLocked }
        if let t = overlayState.textElements.first(where: { $0.id == id }) { return t.isLocked }
        if let t = overlayState.imageElements.first(where: { $0.id == id }) { return t.isLocked }
        if let t = overlayState.audioElements.first(where: { $0.id == id }) { return t.isLocked }
        return false
    }

    // MARK: - Gesture Handlers

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: self)

        // Ignore taps inside floating action bar (handled by its buttons)
        if !floatingToolbar.isHidden && floatingToolbar.frame.contains(point) {
            return
        }

        switch interactionMode {
        case .review:
            // Prioritize Study Tape tap-to-reveal in Review Mode
            if let tape = hitTestStudyTape(at: point) {
                delegate?.overlayView(self, didToggleTape: tape.id, at: point)
                return
            }

        case .richText:
            if let hit = hitTestElement(at: point),
               hit.kind == .richText,
               let element = overlayState.textElements.first(where: { $0.id == hit.id }) {
                if selectedElementID == element.id {
                    // Already selected: tapping again opens the formatting editor (or double-tap anytime)
                    delegate?.overlayView(self, didRequestEditRichText: element)
                } else {
                    // First tap selects immediately so user can drag, resize 8 handles, or rotate right away!
                    delegate?.overlayView(self, didSelectElementID: element.id)
                    HapticFeedbackEngine.shared.toolSelected(at: point)
                }
            } else if selectedElementID != nil {
                // Tap empty space while a text box is selected -> deselect cleanly first
                delegate?.overlayView(self, didSelectElementID: nil)
            } else {
                delegate?.overlayView(self, didRequestCreateRichTextAt: point)
            }

        case .objectSelect:
            if let hit = hitTestElement(at: point) {
                delegate?.overlayView(self, didSelectElementID: hit.id)
                HapticFeedbackEngine.shared.toolSelected(at: point)
            } else {
                delegate?.overlayView(self, didSelectElementID: nil)
            }

        case .handwriting, .ocrPen, .studyTape, .laserPointer:
            break
        }
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: self)
        guard let hit = hitTestElement(at: point) else { return }

        switch hit.kind {
        case .richText:
            if let element = overlayState.textElements.first(where: { $0.id == hit.id }) {
                delegate?.overlayView(self, didRequestEditRichText: element)
            }
        case .image:
            if let element = overlayState.imageElements.first(where: { $0.id == hit.id }) {
                delegate?.overlayView(self, didRequestEditImage: element)
            }
        case .studyTape:
            delegate?.overlayView(self, didToggleTape: hit.id, at: point)
        case .audio:
            if let element = overlayState.audioElements.first(where: { $0.id == hit.id }) {
                delegate?.overlayView(self, didToggleAudioPlayback: element)
            }
        }
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        let point = recognizer.location(in: self)

        switch recognizer.state {
        case .began:
            snappedCenterX = false
            snappedCenterY = false
            lastRotationSnapQuadrant = nil

            // Check handles on currently selected element first
            if let selectedID = selectedElementID, !isElementLocked(selectedID), !selectionChromeView.isHidden {
                let pointInChrome = convert(point, to: selectionChromeView)
                if selectionChromeView.hitsRotationKnob(pointInChrome) {
                    let center = selectionChromeView.center
                    let angle = atan2(point.y - center.y, point.x - center.x)
                    activeDrag = .rotateKnob(id: selectedID, center: center, lastAngle: angle)
                    selectionChromeView.setRotationBadgeVisible(true)
                    delegate?.overlayViewDidBeginContinuousTransform(self)
                    return
                }
                if let edgeIdx = selectionChromeView.hitEdgeHandleIndex(pointInChrome) {
                    let edges: [ResizeEdge] = [.top, .right, .bottom, .left]
                    activeDrag = .resizeEdge(id: selectedID, edge: edges[edgeIdx], lastPoint: point)
                    delegate?.overlayViewDidBeginContinuousTransform(self)
                    return
                }
                if let cornerIdx = selectionChromeView.hitCornerHandleIndex(pointInChrome) {
                    activeDrag = .resizeCorner(id: selectedID, cornerIndex: cornerIdx, lastPoint: point)
                    delegate?.overlayViewDidBeginContinuousTransform(self)
                    return
                }
            }

            // Otherwise check if dragging an element body
            if let hit = hitTestElement(at: point) {
                if interactionMode == .richText && hit.kind != .richText {
                    activeDrag = .none
                    return
                }
                if selectedElementID != hit.id {
                    delegate?.overlayView(self, didSelectElementID: hit.id)
                }
                guard !isElementLocked(hit.id) else {
                    activeDrag = .none
                    return
                }
                activeDrag = .moveElement(id: hit.id, lastPoint: point)
                delegate?.overlayViewDidBeginContinuousTransform(self)
            } else {
                activeDrag = .none
            }

        case .changed:
            switch activeDrag {
            case .none:
                break

            case .moveElement(let id, let lastPoint):
                let dx = point.x - lastPoint.x
                let dy = point.y - lastPoint.y
                activeDrag = .moveElement(id: id, lastPoint: point)
                translateElement(id: id, dx: dx, dy: dy, anchorLocation: point)

            case .resizeCorner(let id, let cornerIndex, let lastPoint):
                let dx = point.x - lastPoint.x
                let dy = point.y - lastPoint.y
                activeDrag = .resizeCorner(id: id, cornerIndex: cornerIndex, lastPoint: point)
                if overlayState.kind(for: id) == .richText {
                    resizeRichTextBox(id: id, cornerIndex: cornerIndex, worldDelta: CGPoint(x: dx, y: dy))
                } else {
                    let center = selectionChromeView.center
                    let prevDist = max(16, hypot(lastPoint.x - center.x, lastPoint.y - center.y))
                    let currDist = max(16, hypot(point.x - center.x, point.y - center.y))
                    scaleElement(id: id, factor: currDist / prevDist)
                }

            case .resizeEdge(let id, let edge, let lastPoint):
                let dx = point.x - lastPoint.x
                let dy = point.y - lastPoint.y
                activeDrag = .resizeEdge(id: id, edge: edge, lastPoint: point)
                resizeElementEdge(id: id, edge: edge, worldDelta: CGPoint(x: dx, y: dy))

            case .rotateKnob(let id, let center, let lastAngle):
                let currAngle = atan2(point.y - center.y, point.x - center.x)
                let delta = currAngle - lastAngle
                activeDrag = .rotateKnob(id: id, center: center, lastAngle: currAngle)
                rotateElement(id: id, deltaRadians: delta, hapticPoint: point)
            }

        case .ended, .cancelled, .failed:
            selectionChromeView.setRotationBadgeVisible(false)
            if case .none = activeDrag {
                // Nothing to commit
            } else {
                delegate?.overlayViewDidEndContinuousTransform(self)
            }
            activeDrag = .none
            clearSnapGuides()

        default:
            break
        }
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            guard let id = selectedElementID, !isElementLocked(id) else {
                activePinchElementID = nil
                return
            }
            activePinchElementID = id
            delegate?.overlayViewDidBeginContinuousTransform(self)

        case .changed:
            guard let id = activePinchElementID else { return }
            let scaleDelta = recognizer.scale
            recognizer.scale = 1.0
            scaleElement(id: id, factor: scaleDelta)

        case .ended, .cancelled, .failed:
            if activePinchElementID != nil {
                delegate?.overlayViewDidEndContinuousTransform(self)
            }
            activePinchElementID = nil

        default:
            break
        }
    }

    @objc private func handleRotation(_ recognizer: UIRotationGestureRecognizer) {
        switch recognizer.state {
        case .began:
            guard let id = selectedElementID, !isElementLocked(id) else {
                activeRotateElementID = nil
                return
            }
            activeRotateElementID = id
            lastRotationSnapQuadrant = nil
            delegate?.overlayViewDidBeginContinuousTransform(self)

        case .changed:
            guard let id = activeRotateElementID else { return }
            let delta = recognizer.rotation
            recognizer.rotation = 0
            rotateElement(id: id, deltaRadians: delta, hapticPoint: recognizer.location(in: self))

        case .ended, .cancelled, .failed:
            if activeRotateElementID != nil {
                delegate?.overlayViewDidEndContinuousTransform(self)
            }
            activeRotateElementID = nil

        default:
            break
        }
    }

    // MARK: - Live Transform Mutations + Magnetic Alignment Guides

    private func translateElement(id: UUID, dx: CGFloat, dy: CGFloat, anchorLocation: CGPoint) {
        let pageMidX = bounds.midX
        let pageMidY = bounds.midY
        let snapTolerance: CGFloat = 7.0

        var showGuideX = false
        var showGuideY = false

        delegate?.overlayView(self) { state in
            if let idx = state.tapes.firstIndex(where: { $0.id == id }) {
                state.tapes[idx].translate(dx: Double(dx), dy: Double(dy))
                let mid = CGPoint(x: state.tapes[idx].boundingRect.midX, y: state.tapes[idx].boundingRect.midY)
                if abs(mid.x - pageMidX) < snapTolerance { showGuideX = true }
                if abs(mid.y - pageMidY) < snapTolerance { showGuideY = true }
            } else if let idx = state.textElements.firstIndex(where: { $0.id == id }) {
                state.textElements[idx].transform.center.x += Double(dx)
                state.textElements[idx].transform.center.y += Double(dy)
                if abs(CGFloat(state.textElements[idx].transform.center.x) - pageMidX) < snapTolerance {
                    state.textElements[idx].transform.center.x = Double(pageMidX)
                    showGuideX = true
                }
                if abs(CGFloat(state.textElements[idx].transform.center.y) - pageMidY) < snapTolerance {
                    state.textElements[idx].transform.center.y = Double(pageMidY)
                    showGuideY = true
                }
            } else if let idx = state.imageElements.firstIndex(where: { $0.id == id }) {
                state.imageElements[idx].transform.center.x += Double(dx)
                state.imageElements[idx].transform.center.y += Double(dy)
                if abs(CGFloat(state.imageElements[idx].transform.center.x) - pageMidX) < snapTolerance {
                    state.imageElements[idx].transform.center.x = Double(pageMidX)
                    showGuideX = true
                }
                if abs(CGFloat(state.imageElements[idx].transform.center.y) - pageMidY) < snapTolerance {
                    state.imageElements[idx].transform.center.y = Double(pageMidY)
                    showGuideY = true
                }
            } else if let idx = state.audioElements.firstIndex(where: { $0.id == id }) {
                state.audioElements[idx].transform.center.x += Double(dx)
                state.audioElements[idx].transform.center.y += Double(dy)
                if abs(CGFloat(state.audioElements[idx].transform.center.x) - pageMidX) < snapTolerance {
                    state.audioElements[idx].transform.center.x = Double(pageMidX)
                    showGuideX = true
                }
                if abs(CGFloat(state.audioElements[idx].transform.center.y) - pageMidY) < snapTolerance {
                    state.audioElements[idx].transform.center.y = Double(pageMidY)
                    showGuideY = true
                }
            }
        }

        if (showGuideX && !snappedCenterX) || (showGuideY && !snappedCenterY) {
            HapticFeedbackEngine.shared.alignmentSnap(at: anchorLocation)
        }
        snappedCenterX = showGuideX
        snappedCenterY = showGuideY
        drawSnapGuides(verticalCenter: showGuideX, horizontalCenter: showGuideY)
    }

    /// Independently resizes a rotated Rich Text box from any of its 4 corners while keeping the opposite corner anchored.
    private func resizeRichTextBox(id: UUID, cornerIndex: Int, worldDelta: CGPoint) {
        delegate?.overlayView(self) { state in
            guard let idx = state.textElements.firstIndex(where: { $0.id == id }) else { return }
            let rot = CGFloat(state.textElements[idx].transform.rotationRadians)
            let cosR = cos(-rot)
            let sinR = sin(-rot)
            // Project world delta into box's local unrotated axes
            let localDX = worldDelta.x * cosR - worldDelta.y * sinR
            let localDY = worldDelta.x * sinR + worldDelta.y * cosR

            // Corner indices: 0=TL, 1=TR, 2=BR, 3=BL
            let signX: CGFloat = (cornerIndex == 1 || cornerIndex == 2) ? 1.0 : -1.0
            let signY: CGFloat = (cornerIndex == 2 || cornerIndex == 3) ? 1.0 : -1.0

            let oldW = CGFloat(state.textElements[idx].transform.size.width)
            let oldH = CGFloat(state.textElements[idx].transform.size.height)
            let newW = max(110, min(780, oldW + localDX * signX))
            let newH = max(48, min(960, oldH + localDY * signY))
            let appliedDW = newW - oldW
            let appliedDH = newH - oldH

            // Shift center by half the applied delta along rotated axes so opposite corner stays pinned!
            let shiftLocalX = appliedDW * 0.5 * signX
            let shiftLocalY = appliedDH * 0.5 * signY
            let cosFwd = cos(rot)
            let sinFwd = sin(rot)
            let worldShiftX = shiftLocalX * cosFwd - shiftLocalY * sinFwd
            let worldShiftY = shiftLocalX * sinFwd + shiftLocalY * cosFwd

            state.textElements[idx].transform.size.width = Double(newW)
            state.textElements[idx].transform.size.height = Double(newH)
            state.textElements[idx].transform.center.x += Double(worldShiftX)
            state.textElements[idx].transform.center.y += Double(worldShiftY)
        }
    }

    /// Independently adjusts width or height from any of the 4 side midpoint handles while keeping the opposite edge anchored.
    private func resizeElementEdge(id: UUID, edge: ResizeEdge, worldDelta: CGPoint) {
        delegate?.overlayView(self) { state in
            func applyEdgeResize(transform: inout ElementTransform, minW: CGFloat, maxW: CGFloat, minH: CGFloat, maxH: CGFloat) {
                let rot = CGFloat(transform.rotationRadians)
                let cosR = cos(-rot)
                let sinR = sin(-rot)
                let localDX = worldDelta.x * cosR - worldDelta.y * sinR
                let localDY = worldDelta.x * sinR + worldDelta.y * cosR

                let oldW = CGFloat(transform.size.width)
                let oldH = CGFloat(transform.size.height)
                var newW = oldW
                var newH = oldH
                var shiftLocalX: CGFloat = 0
                var shiftLocalY: CGFloat = 0

                switch edge {
                case .right:
                    newW = max(minW, min(maxW, oldW + localDX))
                    shiftLocalX = (newW - oldW) * 0.5
                case .left:
                    newW = max(minW, min(maxW, oldW - localDX))
                    shiftLocalX = -(newW - oldW) * 0.5
                case .bottom:
                    newH = max(minH, min(maxH, oldH + localDY))
                    shiftLocalY = (newH - oldH) * 0.5
                case .top:
                    newH = max(minH, min(maxH, oldH - localDY))
                    shiftLocalY = -(newH - oldH) * 0.5
                }

                let cosFwd = cos(rot)
                let sinFwd = sin(rot)
                transform.size.width = Double(newW)
                transform.size.height = Double(newH)
                transform.center.x += Double(shiftLocalX * cosFwd - shiftLocalY * sinFwd)
                transform.center.y += Double(shiftLocalX * sinFwd + shiftLocalY * cosFwd)
            }

            if let idx = state.textElements.firstIndex(where: { $0.id == id }) {
                applyEdgeResize(transform: &state.textElements[idx].transform, minW: 110, maxW: 780, minH: 48, maxH: 960)
            } else if let idx = state.imageElements.firstIndex(where: { $0.id == id }) {
                applyEdgeResize(transform: &state.imageElements[idx].transform, minW: 60, maxW: 760, minH: 60, maxH: 960)
            }
        }
    }

    private func scaleElement(id: UUID, factor: CGFloat) {
        let clampedFactor = max(0.75, min(1.35, Double(factor)))
        delegate?.overlayView(self) { state in
            if let idx = state.tapes.firstIndex(where: { $0.id == id }) {
                let rect = state.tapes[idx].boundingRect
                let anchor = CGPoint(x: rect.midX, y: rect.midY)
                state.tapes[idx].transform(scale: clampedFactor, rotationRadians: 0, around: anchor)
            } else if let idx = state.textElements.firstIndex(where: { $0.id == id }) {
                state.textElements[idx].transform.size.width = max(120, min(780, state.textElements[idx].transform.size.width * clampedFactor))
                state.textElements[idx].transform.size.height = max(54, min(900, state.textElements[idx].transform.size.height * clampedFactor))
            } else if let idx = state.imageElements.firstIndex(where: { $0.id == id }) {
                state.imageElements[idx].transform.scale = max(0.25, min(4.0, state.imageElements[idx].transform.scale * clampedFactor))
            } else if let idx = state.audioElements.firstIndex(where: { $0.id == id }) {
                state.audioElements[idx].transform.scale = max(0.7, min(1.8, state.audioElements[idx].transform.scale * clampedFactor))
            }
        }
    }

    private func rotateElement(id: UUID, deltaRadians: CGFloat, hapticPoint: CGPoint) {
        var didSnap = false
        var snappedQuadrant: Int?

        func applySnap(_ raw: Double) -> Double {
            let step = Double.pi / 2.0
            let q = Int(round(raw / step))
            let target = Double(q) * step
            if abs(raw - target) < (3.0 * .pi / 180.0) {
                snappedQuadrant = q
                return target
            }
            return raw
        }

        delegate?.overlayView(self) { state in
            if let idx = state.tapes.firstIndex(where: { $0.id == id }) {
                let rect = state.tapes[idx].boundingRect
                state.tapes[idx].transform(
                    scale: 1.0,
                    rotationRadians: Double(deltaRadians),
                    around: CGPoint(x: rect.midX, y: rect.midY)
                )
            } else if let idx = state.textElements.firstIndex(where: { $0.id == id }) {
                state.textElements[idx].transform.rotationRadians = applySnap(state.textElements[idx].transform.rotationRadians + Double(deltaRadians))
            } else if let idx = state.imageElements.firstIndex(where: { $0.id == id }) {
                state.imageElements[idx].transform.rotationRadians = applySnap(state.imageElements[idx].transform.rotationRadians + Double(deltaRadians))
            } else if let idx = state.audioElements.firstIndex(where: { $0.id == id }) {
                state.audioElements[idx].transform.rotationRadians = applySnap(state.audioElements[idx].transform.rotationRadians + Double(deltaRadians))
            }
        }

        if let q = snappedQuadrant, q != lastRotationSnapQuadrant {
            lastRotationSnapQuadrant = q
            didSnap = true
        } else if snappedQuadrant == nil {
            lastRotationSnapQuadrant = nil
        }
        if didSnap {
            HapticFeedbackEngine.shared.alignmentSnap(at: hapticPoint)
        }
    }

    private func drawSnapGuides(verticalCenter: Bool, horizontalCenter: Bool) {
        guard verticalCenter || horizontalCenter else {
            clearSnapGuides()
            return
        }
        let path = UIBezierPath()
        if verticalCenter {
            path.move(to: CGPoint(x: bounds.midX, y: 0))
            path.addLine(to: CGPoint(x: bounds.midX, y: bounds.height))
        }
        if horizontalCenter {
            path.move(to: CGPoint(x: 0, y: bounds.midY))
            path.addLine(to: CGPoint(x: bounds.width, y: bounds.midY))
        }
        snapGuideLayer.path = path.cgPath
    }

    private func clearSnapGuides() {
        snapGuideLayer.path = nil
    }

    // MARK: - UIGestureRecognizerDelegate

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Never swallow taps on UIControls (floating toolbar buttons, embedded audio play/pause button).
        if let touchedView = touch.view {
            var cursor: UIView? = touchedView
            while let current = cursor, current !== self {
                if current is UIControl || current === floatingToolbar {
                    return false
                }
                cursor = current.superview
            }

            // In Review Mode, let UITextView handle direct hyperlink taps unless a Study Tape masks that point.
            if interactionMode == .review, touchedView is UITextView, gestureRecognizer == tapGesture {
                let pointInOverlay = touch.location(in: self)
                if hitTestStudyTape(at: pointInOverlay) == nil {
                    return false
                }
            }
        }
        return true
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Allow simultaneous pinch & rotate on a selected object
        if (gestureRecognizer == pinchGesture && otherGestureRecognizer == rotationGesture)
            || (gestureRecognizer == rotationGesture && otherGestureRecognizer == pinchGesture) {
            return true
        }
        return false
    }

    public override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer == pinchGesture || gestureRecognizer == rotationGesture {
            return canShowSelectionChromeInCurrentMode && selectedElementID != nil
        }
        if gestureRecognizer == panGesture {
            guard canShowSelectionChromeInCurrentMode else { return false }
            let loc = gestureRecognizer.location(in: self)
            if !floatingToolbar.isHidden && floatingToolbar.frame.contains(loc) { return false }
            if !selectionChromeView.isHidden {
                let pt = convert(loc, to: selectionChromeView)
                if selectionChromeView.hitsRotationKnob(pt)
                    || selectionChromeView.hitEdgeHandleIndex(pt) != nil
                    || selectionChromeView.hitCornerHandleIndex(pt) != nil {
                    return true
                }
            }
            if let hit = hitTestElement(at: loc) {
                if interactionMode == .richText {
                    return hit.kind == .richText
                }
                return true
            }
            return false
        }
        return true
    }
}

// MARK: - Rich Text Display Card (Clickable Links in Review Mode)

private final class RichTextOverlayCardView: UIView, UITextViewDelegate {
    var onTapLink: ((URL) -> Void)?

    private let textView = UITextView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        textView.backgroundColor = .clear
        textView.isEditable = false
        textView.isScrollEnabled = false
        textView.isSelectable = false
        textView.delegate = self
        textView.textContainer.lineFragmentPadding = 0
        textView.linkTextAttributes = [
            .foregroundColor: UIColor.systemBlue,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
        addSubview(textView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with element: RichTextElement, interactionMode: CanvasInteractionMode) {
        transform = .identity
        let w = CGFloat(element.transform.size.width * element.transform.scale)
        let h = CGFloat(element.transform.size.height * element.transform.scale)
        bounds = CGRect(x: 0, y: 0, width: w, height: h)
        center = element.transform.center.cgPoint
        transform = CGAffineTransform(rotationAngle: CGFloat(element.transform.rotationRadians))
        alpha = CGFloat(element.transform.opacity)

        layer.cornerRadius = CGFloat(element.cornerRadius)
        if let bgHex = element.backgroundColorHex, !bgHex.isEmpty {
            backgroundColor = UIColor(hex: bgHex).withAlphaComponent(0.94)
        } else {
            backgroundColor = .clear
        }
        if let borderHex = element.borderColorHex, !borderHex.isEmpty {
            layer.borderColor = UIColor(hex: borderHex).cgColor
            layer.borderWidth = 1.0
        } else {
            layer.borderWidth = 0
        }

        let inset = CGFloat(element.padding)
        textView.textContainerInset = UIEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        textView.frame = bounds

        let attributed = element.decodedAttributedString()
        if attributed.length == 0 {
            textView.attributedText = NSAttributedString(
                string: "双击编辑富文本…",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 16),
                    .foregroundColor: UIColor.tertiaryLabel
                ]
            )
        } else {
            textView.attributedText = attributed
        }

        setLinkInteractionEnabled(interactionMode == .review)
    }

    func setLinkInteractionEnabled(_ enabled: Bool) {
        textView.isSelectable = enabled
        textView.isUserInteractionEnabled = enabled
        isUserInteractionEnabled = enabled
    }

    func textView(
        _ textView: UITextView,
        primaryActionFor textItem: UITextItem,
        defaultAction: UIAction
    ) -> UIAction? {
        if case .link(let url) = textItem.content {
            return UIAction { [weak self] _ in
                self?.onTapLink?(url)
            }
        }
        return defaultAction
    }
}

// MARK: - Image Overlay Card (Non-Destructive Crop & Opacity)

private final class ImageOverlayCardView: UIView {
    private let imageView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        imageView.contentMode = .scaleToFill
        imageView.clipsToBounds = true
        addSubview(imageView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with element: ImageElement, sourceImage: UIImage?) {
        transform = .identity
        let w = CGFloat(element.transform.size.width * element.transform.scale)
        let h = CGFloat(element.transform.size.height * element.transform.scale)
        bounds = CGRect(x: 0, y: 0, width: w, height: h)
        center = element.transform.center.cgPoint
        transform = CGAffineTransform(rotationAngle: CGFloat(element.transform.rotationRadians))
        alpha = CGFloat(element.transform.opacity)

        imageView.frame = bounds
        imageView.layer.cornerRadius = CGFloat(element.cornerRadius)

        if let sourceImage {
            imageView.image = PageThumbnailGenerator.applyNormalizedCrop(
                element.cropRectNormalized.cgRect,
                to: sourceImage
            )
            imageView.backgroundColor = .clear
        } else {
            imageView.image = UIImage(systemName: "photo")
            imageView.contentMode = .scaleAspectFit
            imageView.tintColor = .secondaryLabel
            imageView.backgroundColor = .secondarySystemFill
        }

        if element.showsShadow {
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.18
            layer.shadowRadius = 8
            layer.shadowOffset = CGSize(width: 0, height: 4)
        } else {
            layer.shadowOpacity = 0
        }
    }
}

// MARK: - Embedded Mini Audio Player Card

private final class AudioOverlayCardView: UIView {
    var onTapPlayToggle: (() -> Void)?

    private let containerView = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let playButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let durationLabel = UILabel()
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private var accentColor: UIColor = UIColor(hex: "#2B59C3")

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        containerView.layer.cornerRadius = 14
        containerView.layer.masksToBounds = true
        containerView.layer.borderWidth = 1.2
        addSubview(containerView)

        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.14
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 3)

        playButton.layer.cornerRadius = 20
        playButton.tintColor = .white
        playButton.setImage(UIImage(systemName: "play.fill"), for: .normal)
        playButton.addTarget(self, action: #selector(handlePlayTap), for: .touchUpInside)
        containerView.contentView.addSubview(playButton)

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingMiddle
        containerView.contentView.addSubview(titleLabel)

        durationLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        durationLabel.textColor = .secondaryLabel
        containerView.contentView.addSubview(durationLabel)

        progressBar.progress = 0
        containerView.contentView.addSubview(progressBar)
    }

    func configure(with element: AudioElement) {
        transform = .identity
        let w = CGFloat(element.transform.size.width * element.transform.scale)
        let h = CGFloat(element.transform.size.height * element.transform.scale)
        bounds = CGRect(x: 0, y: 0, width: w, height: h)
        center = element.transform.center.cgPoint
        transform = CGAffineTransform(rotationAngle: CGFloat(element.transform.rotationRadians))
        alpha = CGFloat(element.transform.opacity)

        accentColor = UIColor(hex: element.accentColorHex)
        containerView.frame = bounds
        containerView.layer.borderColor = accentColor.withAlphaComponent(0.35).cgColor
        playButton.backgroundColor = accentColor
        progressBar.tintColor = accentColor

        titleLabel.text = element.title
        durationLabel.text = Self.formatDuration(element.durationSeconds)

        let btnSize: CGFloat = 40
        playButton.frame = CGRect(x: 14, y: (h - btnSize) / 2, width: btnSize, height: btnSize)

        let textX = playButton.frame.maxX + 12
        let textW = max(60, w - textX - 14)
        titleLabel.frame = CGRect(x: textX, y: 12, width: textW - 44, height: 18)
        durationLabel.frame = CGRect(x: w - 54, y: 12, width: 42, height: 18)
        durationLabel.textAlignment = .right
        progressBar.frame = CGRect(x: textX, y: h - 22, width: textW, height: 4)
    }

    func updatePlaybackState(isPlaying: Bool, progress: Double) {
        let iconName = isPlaying ? "pause.fill" : "play.fill"
        playButton.setImage(UIImage(systemName: iconName), for: .normal)
        progressBar.setProgress(Float(max(0, min(1, progress))), animated: false)
    }

    func setPlayButtonEnabled(_ enabled: Bool) {
        isUserInteractionEnabled = enabled
        playButton.isUserInteractionEnabled = enabled
    }

    @objc private func handlePlayTap() {
        onTapPlayToggle?()
    }

    private static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(round(seconds)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

// MARK: - Selection Bounding Box + 8 Resize Handles (4 Corners + 4 Side Pills) + Rotation Knob

private final class SelectionChromeOverlayView: UIView {
    private let borderLayer = CAShapeLayer()
    private let stemLayer = CAShapeLayer()
    private let rotationKnobView = UIImageView()
    private let angleBadgeLabel = UILabel()
    private var cornerViews: [UIView] = []
    private var edgeViews: [UIView] = []

    private let knobOffset: CGFloat = 34
    private let pad: CGFloat = 54

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear

        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.strokeColor = UIColor.systemBlue.cgColor
        borderLayer.lineWidth = 2.0
        layer.addSublayer(borderLayer)

        stemLayer.strokeColor = UIColor.systemBlue.cgColor
        stemLayer.lineWidth = 1.6
        layer.addSublayer(stemLayer)

        rotationKnobView.frame = CGRect(x: 0, y: 0, width: 28, height: 28)
        rotationKnobView.layer.cornerRadius = 14
        rotationKnobView.backgroundColor = .systemBlue
        rotationKnobView.tintColor = .white
        rotationKnobView.contentMode = .center
        let rotCfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        rotationKnobView.image = UIImage(systemName: "arrow.triangle.2.circlepath", withConfiguration: rotCfg)
        addSubview(rotationKnobView)

        angleBadgeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        angleBadgeLabel.textColor = .white
        angleBadgeLabel.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.92)
        angleBadgeLabel.textAlignment = .center
        angleBadgeLabel.layer.cornerRadius = 9
        angleBadgeLabel.layer.masksToBounds = true
        angleBadgeLabel.isHidden = true
        addSubview(angleBadgeLabel)

        for _ in 0..<4 {
            let dot = UIView(frame: CGRect(x: 0, y: 0, width: 15, height: 15))
            dot.layer.cornerRadius = 7.5
            dot.backgroundColor = .white
            dot.layer.borderColor = UIColor.systemBlue.cgColor
            dot.layer.borderWidth = 2.4
            addSubview(dot)
            cornerViews.append(dot)
        }

        // 4 side midpoint pill handles: 0=Top, 1=Right, 2=Bottom, 3=Left
        for idx in 0..<4 {
            let isHorizontal = (idx == 0 || idx == 2)
            let pill = UIView(
                frame: CGRect(
                    x: 0,
                    y: 0,
                    width: isHorizontal ? 24 : 10,
                    height: isHorizontal ? 10 : 24
                )
            )
            pill.layer.cornerRadius = 5
            pill.backgroundColor = .white
            pill.layer.borderColor = UIColor.systemBlue.cgColor
            pill.layer.borderWidth = 2.2
            addSubview(pill)
            edgeViews.append(pill)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setRotationBadgeVisible(_ visible: Bool) {
        angleBadgeLabel.isHidden = !visible
    }

    func configure(
        center: CGPoint,
        size: CGSize,
        rotationRadians: CGFloat,
        isLocked: Bool,
        showsEdgeHandles: Bool = false
    ) {
        transform = .identity
        let totalW = size.width + pad * 2
        let totalH = size.height + pad * 2
        bounds = CGRect(x: 0, y: 0, width: totalW, height: totalH)
        self.center = center

        let boxRect = CGRect(x: pad, y: pad, width: size.width, height: size.height)
        borderLayer.path = UIBezierPath(roundedRect: boxRect, cornerRadius: 4).cgPath
        borderLayer.strokeColor = (isLocked ? UIColor.systemOrange : UIColor.systemBlue).cgColor
        borderLayer.lineDashPattern = isLocked ? [5, 3] : nil

        let stem = UIBezierPath()
        stem.move(to: CGPoint(x: boxRect.midX, y: boxRect.minY))
        stem.addLine(to: CGPoint(x: boxRect.midX, y: boxRect.minY - knobOffset + 14))
        stemLayer.path = isLocked ? nil : stem.cgPath

        rotationKnobView.center = CGPoint(x: boxRect.midX, y: boxRect.minY - knobOffset)
        rotationKnobView.isHidden = isLocked

        let deg = Int(round((rotationRadians * 180.0 / .pi).truncatingRemainder(dividingBy: 360)))
        angleBadgeLabel.text = "\(deg)°"
        angleBadgeLabel.frame = CGRect(x: boxRect.midX + 18, y: boxRect.minY - knobOffset - 10, width: 42, height: 20)

        let corners = [
            CGPoint(x: boxRect.minX, y: boxRect.minY),
            CGPoint(x: boxRect.maxX, y: boxRect.minY),
            CGPoint(x: boxRect.maxX, y: boxRect.maxY),
            CGPoint(x: boxRect.minX, y: boxRect.maxY)
        ]
        for (idx, pt) in corners.enumerated() {
            cornerViews[idx].center = pt
            cornerViews[idx].isHidden = isLocked
        }

        let edges = [
            CGPoint(x: boxRect.midX, y: boxRect.minY), // Top
            CGPoint(x: boxRect.maxX, y: boxRect.midY), // Right
            CGPoint(x: boxRect.midX, y: boxRect.maxY), // Bottom
            CGPoint(x: boxRect.minX, y: boxRect.midY)  // Left
        ]
        for (idx, pt) in edges.enumerated() {
            edgeViews[idx].center = pt
            edgeViews[idx].isHidden = isLocked || !showsEdgeHandles
        }

        transform = CGAffineTransform(rotationAngle: rotationRadians)
    }

    func hitsRotationKnob(_ localPoint: CGPoint) -> Bool {
        guard !rotationKnobView.isHidden else { return false }
        return hypot(localPoint.x - rotationKnobView.center.x, localPoint.y - rotationKnobView.center.y) <= 26
    }

    func hitCornerHandleIndex(_ localPoint: CGPoint) -> Int? {
        for (idx, dot) in cornerViews.enumerated() where !dot.isHidden {
            if hypot(localPoint.x - dot.center.x, localPoint.y - dot.center.y) <= 22 {
                return idx
            }
        }
        return nil
    }

    func hitEdgeHandleIndex(_ localPoint: CGPoint) -> Int? {
        for (idx, pill) in edgeViews.enumerated() where !pill.isHidden {
            if hypot(localPoint.x - pill.center.x, localPoint.y - pill.center.y) <= 22 {
                return idx
            }
        }
        return nil
    }
}

// MARK: - Floating Selection Action Toolbar (Layering, Edit, Lock, Delete)

private final class OverlaySelectionActionBar: UIView {
    enum Action {
        case editContent
        case toggleTapeReveal
        case bringToFront
        case bringForward
        case sendBackward
        case sendToBack
        case copyElement
        case toggleLock
        case delete
    }

    var onAction: ((Action) -> Void)?

    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let stackView = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        blurView.layer.cornerRadius = 18
        blurView.layer.masksToBounds = true
        blurView.layer.borderWidth = 1
        blurView.layer.borderColor = UIColor.separator.withAlphaComponent(0.35).cgColor
        addSubview(blurView)

        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.16
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 4)

        stackView.axis = .horizontal
        stackView.alignment = .center
        stackView.spacing = 4
        blurView.contentView.addSubview(stackView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        let count = max(1, stackView.arrangedSubviews.count)
        return CGSize(width: CGFloat(count) * 38 + 16, height: 38)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        blurView.frame = bounds
        stackView.frame = bounds.insetBy(dx: 8, dy: 2)
    }

    func configure(for kind: OverlayElementKind, isLocked: Bool, isTapeRevealed: Bool) {
        stackView.arrangedSubviews.forEach {
            stackView.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        switch kind {
        case .studyTape:
            addIconButton(
                symbol: isTapeRevealed ? "eye.slash.fill" : "eye.fill",
                tint: .systemOrange,
                action: .toggleTapeReveal
            )
        case .richText:
            addIconButton(symbol: "pencil", tint: .systemBlue, action: .editContent)
        case .image:
            addIconButton(symbol: "crop", tint: .systemBlue, action: .editContent)
        case .audio:
            break
        }

        addIconButton(symbol: "square.3.layers.3d.top.filled", tint: .label, action: .bringToFront)
        addIconButton(symbol: "chevron.up", tint: .label, action: .bringForward)
        addIconButton(symbol: "chevron.down", tint: .label, action: .sendBackward)
        addIconButton(symbol: "square.3.layers.3d.bottom.filled", tint: .label, action: .sendToBack)
        addIconButton(symbol: "doc.on.doc", tint: .systemBlue, action: .copyElement)
        addIconButton(
            symbol: isLocked ? "lock.fill" : "lock.open",
            tint: isLocked ? .systemOrange : .secondaryLabel,
            action: .toggleLock
        )
        addIconButton(symbol: "trash", tint: .systemRed, action: .delete)
        setNeedsLayout()
    }

    private func addIconButton(symbol: String, tint: UIColor, action: Action) {
        let btn = UIButton(type: .system)
        let cfg = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        btn.setImage(UIImage(systemName: symbol, withConfiguration: cfg), for: .normal)
        btn.tintColor = tint
        btn.widthAnchor.constraint(equalToConstant: 34).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 34).isActive = true
        btn.addAction(UIAction { [weak self] _ in
            self?.onAction?(action)
        }, for: .touchUpInside)
        stackView.addArrangedSubview(btn)
    }
}
