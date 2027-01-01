import UIKit
import PencilKit
import PDFKit

// MARK: - Upper Page Draggable Target Reticle (Page-Space Coordinates)

/// Translucent blue target rectangle rendered on the main page showing the exact region
/// currently magnified inside `ZoomWritingWindowView`. Supports dragging directly on the page
/// while passing all touches outside the reticle cleanly through to the canvas below.
public final class ZoomTargetReticleView: UIView {

    public var onTargetOriginDragged: ((CGPoint) -> Void)?

    public private(set) var targetRect: CGRect = CGRect(x: 64, y: 92, width: 320, height: 110)

    private let borderLayer = CAShapeLayer()
    private let advanceShadeLayer = CAShapeLayer()
    private let advanceDividerLayer = CAShapeLayer()
    private let badgeView = UIView()
    private let badgeLabel = UILabel()

    private lazy var panGesture = UIPanGestureRecognizer(target: self, action: #selector(handleReticlePan(_:)))
    private var dragInitialOrigin: CGPoint = .zero

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isHidden = true

        borderLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.08).cgColor
        borderLayer.strokeColor = UIColor.systemBlue.cgColor
        borderLayer.lineWidth = 2.0
        layer.addSublayer(borderLayer)

        advanceShadeLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.14).cgColor
        layer.addSublayer(advanceShadeLayer)

        advanceDividerLayer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.75).cgColor
        advanceDividerLayer.lineWidth = 1.2
        advanceDividerLayer.lineDashPattern = [4, 3]
        layer.addSublayer(advanceDividerLayer)

        badgeView.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.92)
        badgeView.layer.cornerRadius = 6
        badgeView.isUserInteractionEnabled = false
        addSubview(badgeView)

        badgeLabel.text = "放大书写区 · 可拖动"
        badgeLabel.font = .systemFont(ofSize: 9.5, weight: .bold)
        badgeLabel.textColor = .white
        badgeLabel.textAlignment = .center
        badgeView.addSubview(badgeLabel)

        panGesture.minimumNumberOfTouches = 1
        panGesture.maximumNumberOfTouches = 1
        addGestureRecognizer(panGesture)
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func update(targetRect: CGRect, showsAutoAdvanceShade: Bool) {
        self.targetRect = targetRect

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        borderLayer.path = UIBezierPath(roundedRect: targetRect, cornerRadius: 5).cgPath

        if showsAutoAdvanceShade {
            let zoneW = targetRect.width * 0.22
            let zoneRect = CGRect(
                x: targetRect.maxX - zoneW,
                y: targetRect.minY,
                width: zoneW,
                height: targetRect.height
            )
            advanceShadeLayer.path = UIBezierPath(rect: zoneRect).cgPath
            let divider = UIBezierPath()
            divider.move(to: CGPoint(x: zoneRect.minX, y: zoneRect.minY))
            divider.addLine(to: CGPoint(x: zoneRect.minX, y: zoneRect.maxY))
            advanceDividerLayer.path = divider.cgPath
        } else {
            advanceShadeLayer.path = nil
            advanceDividerLayer.path = nil
        }

        let badgeW: CGFloat = 104
        let badgeH: CGFloat = 17
        let badgeY = (targetRect.minY >= badgeH + 4) ? (targetRect.minY - badgeH - 3) : (targetRect.minY + 3)
        badgeView.frame = CGRect(
            x: max(4, min(max(4, bounds.width - badgeW - 4), targetRect.minX)),
            y: badgeY,
            width: badgeW,
            height: badgeH
        )
        badgeLabel.frame = badgeView.bounds

        CATransaction.commit()
    }

    /// Pass all touches outside the blue target box through to the underlying canvas / scroll view.
    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled else { return nil }
        let interactiveArea = targetRect.insetBy(dx: -12, dy: -18)
        if interactiveArea.contains(point) || badgeView.frame.insetBy(dx: -6, dy: -6).contains(point) {
            return self
        }
        return nil
    }

    @objc private func handleReticlePan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            dragInitialOrigin = targetRect.origin
            HapticFeedbackEngine.shared.toolSelected()
        case .changed:
            let translation = recognizer.translation(in: self)
            let maxX = max(0, bounds.width - targetRect.width)
            let maxY = max(0, bounds.height - targetRect.height)
            let nextX = max(0, min(maxX, dragInitialOrigin.x + translation.x))
            let nextY = max(0, min(maxY, dragInitialOrigin.y + translation.y))
            onTargetOriginDragged?(CGPoint(x: nextX, y: nextY))
        default:
            break
        }
    }
}

// MARK: - GoodNotes-Style Magnified Writing Window (Docked Bottom Panel)

/// Docked high-magnification handwriting window (1.6x–3.2x) synchronized 1:1 with the active page's
/// vector paper template / PDF background and `PKDrawing`. Includes a GoodNotes-style blue
/// Auto-Advance Zone on the right edge that smoothly glides along the line (and wraps to the next line)
/// after finishing strokes near the right margin.
public final class ZoomWritingWindowView: UIView, PKCanvasViewDelegate {

    public var canvasView: PKCanvasView { zoomPKCanvasView }

    public var onDrawingCommitted: ((PKDrawing) -> Void)?
    public var onTargetRectChanged: ((CGRect, Bool) -> Void)?
    public var onRequestClose: (() -> Void)?

    public private(set) var targetRect: CGRect = CGRect(x: 64, y: 92, width: 320, height: 110)
    public private(set) var magnification: CGFloat = 2.2
    public private(set) var isAutoAdvanceEnabled: Bool = true

    private let magnificationSteps: [CGFloat] = [1.6, 2.0, 2.2, 2.6, 3.0, 3.4]
    private let controlBarHeight: CGFloat = 44

    // Top control bar chrome
    private let controlBarBlur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let topBorderLayer = CALayer()
    private let stepLeftButton = UIButton(type: .system)
    private let stepRightButton = UIButton(type: .system)
    private let carriageReturnButton = UIButton(type: .system)
    private let zoomOutButton = UIButton(type: .system)
    private let zoomLevelLabel = UILabel()
    private let zoomInButton = UIButton(type: .system)
    private let autoAdvanceButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)

    // Magnified writing stage
    private let zoomScrollView = UIScrollView()
    private let stageContentView = UIView()
    private let paperBackgroundView = PaperBackgroundView()
    private let zoomPKCanvasView = PKCanvasView()

    // Right-edge GoodNotes Auto-Advance Zone overlay
    private let autoAdvanceZoneView = UIView()
    private let autoAdvanceDivider = CAShapeLayer()
    private let autoAdvanceLabel = UILabel()

    // Internal synchronization & geometry state
    private var pageSize: CGSize = PageSizePreset.a4Portrait.size
    private var paperTemplate: PaperTemplate = .ruled
    private var lineStartX: CGFloat = 64
    private var isSyncingFromMain: Bool = false
    private var lastKnownStrokeCount: Int = 0
    private var lastStageBounds: CGRect = .zero
    private var autoAdvanceTimer: Timer?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            cancelAutoAdvanceTimer()
        }
    }

    // MARK: - Setup

    private func setupHierarchy() {
        backgroundColor = UIColor.secondarySystemBackground
        layer.cornerRadius = 16
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 16
        layer.shadowOffset = CGSize(width: 0, height: -4)

        // Control bar
        controlBarBlur.layer.cornerRadius = 16
        controlBarBlur.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        controlBarBlur.layer.masksToBounds = true
        addSubview(controlBarBlur)

        topBorderLayer.backgroundColor = UIColor.separator.withAlphaComponent(0.45).cgColor
        controlBarBlur.layer.addSublayer(topBorderLayer)

        configureControlButtons()

        // Magnified writing stage (UIScrollView locked programmatically to targetRect)
        zoomScrollView.delegate = self
        zoomScrollView.isScrollEnabled = false
        zoomScrollView.pinchGestureRecognizer?.isEnabled = false
        zoomScrollView.minimumZoomScale = 1.0
        zoomScrollView.maximumZoomScale = 4.0
        zoomScrollView.bounces = false
        zoomScrollView.bouncesZoom = false
        zoomScrollView.clipsToBounds = true
        zoomScrollView.contentInsetAdjustmentBehavior = .never
        zoomScrollView.backgroundColor = UIColor.systemGroupedBackground
        addSubview(zoomScrollView)

        stageContentView.backgroundColor = .white
        zoomScrollView.addSubview(stageContentView)

        stageContentView.addSubview(paperBackgroundView)

        zoomPKCanvasView.isScrollEnabled = false
        zoomPKCanvasView.minimumZoomScale = 1.0
        zoomPKCanvasView.maximumZoomScale = 1.0
        zoomPKCanvasView.bouncesZoom = false
        zoomPKCanvasView.pinchGestureRecognizer?.isEnabled = false
        zoomPKCanvasView.panGestureRecognizer.isEnabled = false
        zoomPKCanvasView.backgroundColor = .clear
        zoomPKCanvasView.isOpaque = false
        zoomPKCanvasView.isRulerActive = false
        zoomPKCanvasView.drawingPolicy = .pencilOnly
        zoomPKCanvasView.delegate = self
        stageContentView.addSubview(zoomPKCanvasView)

        // Auto-Advance Zone indicator on rightmost 22% of writing stage
        autoAdvanceZoneView.isUserInteractionEnabled = false
        autoAdvanceZoneView.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.09)
        addSubview(autoAdvanceZoneView)

        autoAdvanceDivider.strokeColor = UIColor.systemBlue.withAlphaComponent(0.55).cgColor
        autoAdvanceDivider.lineWidth = 1.5
        autoAdvanceDivider.lineDashPattern = [5, 4]
        autoAdvanceZoneView.layer.addSublayer(autoAdvanceDivider)

        autoAdvanceLabel.text = "自动前进区"
        autoAdvanceLabel.font = .systemFont(ofSize: 10.5, weight: .semibold)
        autoAdvanceLabel.textColor = UIColor.systemBlue.withAlphaComponent(0.85)
        autoAdvanceLabel.textAlignment = .center
        autoAdvanceZoneView.addSubview(autoAdvanceLabel)

        refreshControlBarStates()
    }

    private func configureControlButtons() {
        let content = controlBarBlur.contentView
        let iconCfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)

        func stylePillButton(_ button: UIButton, symbol: String? = nil, title: String? = nil, tint: UIColor = .label) {
            if let symbol {
                button.setImage(UIImage(systemName: symbol, withConfiguration: iconCfg), for: .normal)
            }
            if let title {
                button.setTitle(title, for: .normal)
                button.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
            }
            button.tintColor = tint
            button.setTitleColor(tint, for: .normal)
            button.backgroundColor = UIColor.secondarySystemFill.withAlphaComponent(0.75)
            button.layer.cornerRadius = 8
            content.addSubview(button)
        }

        stylePillButton(stepLeftButton, symbol: "chevron.left")
        stepLeftButton.addTarget(self, action: #selector(handleStepLeft), for: .touchUpInside)

        stylePillButton(stepRightButton, symbol: "chevron.right")
        stepRightButton.addTarget(self, action: #selector(handleStepRight), for: .touchUpInside)

        stylePillButton(carriageReturnButton, symbol: "arrow.turn.down.left", title: " 换行", tint: .systemBlue)
        carriageReturnButton.addTarget(self, action: #selector(handleCarriageReturn), for: .touchUpInside)

        stylePillButton(zoomOutButton, symbol: "minus")
        zoomOutButton.addTarget(self, action: #selector(handleZoomOut), for: .touchUpInside)

        zoomLevelLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        zoomLevelLabel.textColor = .label
        zoomLevelLabel.textAlignment = .center
        content.addSubview(zoomLevelLabel)

        stylePillButton(zoomInButton, symbol: "plus")
        zoomInButton.addTarget(self, action: #selector(handleZoomIn), for: .touchUpInside)

        stylePillButton(autoAdvanceButton, symbol: "arrow.right.to.line", title: " 自动前进", tint: .systemBlue)
        autoAdvanceButton.addTarget(self, action: #selector(handleToggleAutoAdvance), for: .touchUpInside)

        let closeCfg = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        closeButton.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: closeCfg), for: .normal)
        closeButton.tintColor = .secondaryLabel
        closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)
        content.addSubview(closeButton)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 80 && bounds.height > controlBarHeight + 30 else { return }

        controlBarBlur.frame = CGRect(x: 0, y: 0, width: bounds.width, height: controlBarHeight)
        topBorderLayer.frame = CGRect(x: 0, y: controlBarHeight - 0.5, width: bounds.width, height: 0.5)
        layoutControlBarButtons()

        let stageFrame = CGRect(
            x: 0,
            y: controlBarHeight,
            width: bounds.width,
            height: max(60, bounds.height - controlBarHeight)
        )
        if stageFrame != lastStageBounds {
            lastStageBounds = stageFrame
            zoomScrollView.frame = stageFrame
            applyStageGeometryAndViewport(animated: false)
        }
        layoutAutoAdvanceOverlay(in: stageFrame)
    }

    private func layoutControlBarButtons() {
        let h: CGFloat = 28
        let y: CGFloat = (controlBarHeight - h) * 0.5
        let compact = bounds.width < 520

        stepLeftButton.frame = CGRect(x: 12, y: y, width: 32, height: h)
        stepRightButton.frame = CGRect(x: stepLeftButton.frame.maxX + 6, y: y, width: 32, height: h)
        let crWidth: CGFloat = compact ? 58 : 74
        carriageReturnButton.frame = CGRect(x: stepRightButton.frame.maxX + 8, y: y, width: crWidth, height: h)

        closeButton.frame = CGRect(x: bounds.width - 42, y: (controlBarHeight - 32) * 0.5, width: 32, height: 32)

        let autoW: CGFloat = compact ? 34 : 92
        autoAdvanceButton.setTitle(compact ? nil : " 自动前进", for: .normal)
        autoAdvanceButton.frame = CGRect(x: closeButton.frame.minX - autoW - 10, y: y, width: autoW, height: h)

        let zoomGroupW: CGFloat = 112
        let centerAreaMinX = carriageReturnButton.frame.maxX + 8
        let centerAreaMaxX = autoAdvanceButton.frame.minX - 8
        if centerAreaMaxX - centerAreaMinX >= zoomGroupW {
            let startX = (centerAreaMinX + centerAreaMaxX - zoomGroupW) * 0.5
            zoomOutButton.isHidden = false
            zoomLevelLabel.isHidden = false
            zoomInButton.isHidden = false
            zoomOutButton.frame = CGRect(x: startX, y: y, width: 28, height: h)
            zoomLevelLabel.frame = CGRect(x: zoomOutButton.frame.maxX + 4, y: y, width: 48, height: h)
            zoomInButton.frame = CGRect(x: zoomLevelLabel.frame.maxX + 4, y: y, width: 28, height: h)
        } else {
            zoomOutButton.isHidden = true
            zoomLevelLabel.isHidden = true
            zoomInButton.isHidden = true
        }
    }

    private func layoutAutoAdvanceOverlay(in stageFrame: CGRect) {
        autoAdvanceZoneView.isHidden = !isAutoAdvanceEnabled
        guard isAutoAdvanceEnabled else { return }

        let zoneW = max(56, stageFrame.width * 0.22)
        autoAdvanceZoneView.frame = CGRect(
            x: stageFrame.maxX - zoneW,
            y: stageFrame.minY,
            width: zoneW,
            height: stageFrame.height
        )
        let linePath = UIBezierPath()
        linePath.move(to: CGPoint(x: 0.5, y: 0))
        linePath.addLine(to: CGPoint(x: 0.5, y: stageFrame.height))
        autoAdvanceDivider.path = linePath.cgPath
        autoAdvanceLabel.frame = CGRect(x: 4, y: 6, width: zoneW - 8, height: 16)
    }

    // MARK: - Synchronization API

    public func configurePage(
        size: CGSize,
        template: PaperTemplate,
        paperColor: PaperColor,
        customTemplateID: String?,
        pdfDocument: PDFDocument?,
        pdfPageIndex: Int?,
        resetTargetOrigin: Bool
    ) {
        let sizeChanged = (pageSize != size)
        pageSize = size
        paperTemplate = template

        paperBackgroundView.paperTemplate = template
        paperBackgroundView.paperColor = paperColor
        paperBackgroundView.customTemplateID = customTemplateID
        if paperBackgroundView.pdfDocument !== pdfDocument {
            paperBackgroundView.pdfDocument = pdfDocument
        }
        if paperBackgroundView.pdfPageIndex != pdfPageIndex {
            paperBackgroundView.pdfPageIndex = pdfPageIndex
        }

        if resetTargetOrigin {
            cancelAutoAdvanceTimer()
            let defaultOrigin = defaultWritingOrigin(for: template, pageSize: size)
            lineStartX = defaultOrigin.x
            targetRect.origin = defaultOrigin
        }

        if sizeChanged || resetTargetOrigin {
            applyStageGeometryAndViewport(animated: false)
        }
    }

    public func syncDrawing(_ drawing: PKDrawing) {
        isSyncingFromMain = true
        zoomPKCanvasView.drawing = drawing
        zoomPKCanvasView.undoManager?.removeAllActions()
        lastKnownStrokeCount = drawing.strokes.count
        isSyncingFromMain = false
    }

    public func syncTool(_ tool: PKTool) {
        zoomPKCanvasView.tool = tool
        if zoomPKCanvasView.isRulerActive {
            zoomPKCanvasView.isRulerActive = false
        }
    }

    public func syncInputPolicy(allowsFingerDrawing: Bool, isDarkPaper: Bool) {
        let desiredPolicy: PKCanvasViewDrawingPolicy = allowsFingerDrawing ? .anyInput : .pencilOnly
        if zoomPKCanvasView.drawingPolicy != desiredPolicy {
            zoomPKCanvasView.drawingPolicy = desiredPolicy
        }
        let desiredStyle: UIUserInterfaceStyle = isDarkPaper ? .dark : .light
        if zoomPKCanvasView.overrideUserInterfaceStyle != desiredStyle {
            zoomPKCanvasView.overrideUserInterfaceStyle = desiredStyle
        }
    }

    /// Updates target origin smoothly when the user drags `ZoomTargetReticleView` on the main page.
    public func setTargetOriginFromReticle(_ origin: CGPoint) {
        cancelAutoAdvanceTimer()
        lineStartX = origin.x
        let clamped = clampOrigin(origin, forSize: targetRect.size)
        targetRect.origin = clamped
        applyScrollOffset(animated: false)
        onTargetRectChanged?(targetRect, isAutoAdvanceEnabled)
    }

    public func cancelAutoAdvanceTimer() {
        autoAdvanceTimer?.invalidate()
        autoAdvanceTimer = nil
    }

    // MARK: - Geometry & Viewport Math

    private func applyStageGeometryAndViewport(animated: Bool) {
        let stageW = max(120, zoomScrollView.bounds.width)
        let stageH = max(60, zoomScrollView.bounds.height)

        zoomScrollView.zoomScale = 1.0
        let fullPageRect = CGRect(origin: .zero, size: pageSize)
        stageContentView.frame = fullPageRect
        paperBackgroundView.frame = fullPageRect
        zoomPKCanvasView.frame = fullPageRect
        zoomScrollView.contentSize = pageSize
        zoomScrollView.zoomScale = magnification

        let visibleW = min(pageSize.width, stageW / magnification)
        let visibleH = min(pageSize.height, stageH / magnification)
        let newSize = CGSize(width: visibleW, height: visibleH)
        let clampedOrigin = clampOrigin(targetRect.origin, forSize: newSize)
        targetRect = CGRect(origin: clampedOrigin, size: newSize)

        paperBackgroundView.updateRenderScale(forZoomScale: magnification)
        applyScrollOffset(animated: animated)
        onTargetRectChanged?(targetRect, isAutoAdvanceEnabled)
    }

    private func applyScrollOffset(animated: Bool) {
        let offset = CGPoint(
            x: targetRect.origin.x * magnification,
            y: targetRect.origin.y * magnification
        )
        zoomScrollView.setContentOffset(offset, animated: animated)
    }

    private func clampOrigin(_ origin: CGPoint, forSize size: CGSize) -> CGPoint {
        let maxX = max(0, pageSize.width - size.width)
        let maxY = max(0, pageSize.height - size.height)
        return CGPoint(
            x: max(0, min(maxX, origin.x)),
            y: max(0, min(maxY, origin.y))
        )
    }

    private func defaultWritingOrigin(for template: PaperTemplate, pageSize: CGSize) -> CGPoint {
        let scaleFactor = max(0.25, pageSize.width / 820.0)
        switch template {
        case .ruled:
            return CGPoint(x: 86.0 * scaleFactor, y: 80.0 * scaleFactor)
        case .cornell:
            let cueX = max(180.0 * scaleFactor, pageSize.width * 0.28)
            return CGPoint(x: cueX + 12.0 * scaleFactor, y: 112.0 * scaleFactor)
        case .grid, .dotted:
            return CGPoint(x: 32.0 * scaleFactor, y: 36.0 * scaleFactor)
        case .blank:
            return CGPoint(x: 40.0 * scaleFactor, y: 48.0 * scaleFactor)
        }
    }

    private func lineAdvanceStepY() -> CGFloat {
        let scaleFactor = max(0.25, pageSize.width / 820.0)
        switch paperTemplate {
        case .ruled:
            return 32.0 * scaleFactor
        case .cornell:
            return 30.0 * scaleFactor
        case .grid, .dotted:
            return 48.0 * scaleFactor
        case .blank:
            return max(36.0, targetRect.height * 0.55)
        }
    }

    // MARK: - Navigation & Auto-Advance Controls

    private func advanceRightOrWrap(animated: Bool) {
        let maxX = max(0, pageSize.width - targetRect.width)
        let remainingRight = maxX - targetRect.origin.x
        if remainingRight > 24 {
            let stepX = max(48, targetRect.width * 0.62)
            let nextOrigin = clampOrigin(CGPoint(x: targetRect.origin.x + stepX, y: targetRect.origin.y), forSize: targetRect.size)
            targetRect.origin = nextOrigin
            applyScrollOffset(animated: animated)
            onTargetRectChanged?(targetRect, isAutoAdvanceEnabled)
            HapticFeedbackEngine.shared.alignmentSnap(at: CGPoint(x: bounds.midX, y: bounds.midY))
        } else {
            performCarriageReturn(animated: animated)
        }
    }

    private func performCarriageReturn(animated: Bool) {
        let nextY = targetRect.origin.y + lineAdvanceStepY()
        let nextOrigin = clampOrigin(CGPoint(x: lineStartX, y: nextY), forSize: targetRect.size)
        targetRect.origin = nextOrigin
        applyScrollOffset(animated: animated)
        onTargetRectChanged?(targetRect, isAutoAdvanceEnabled)
        HapticFeedbackEngine.shared.alignmentSnap(at: CGPoint(x: bounds.midX, y: bounds.midY))
    }

    @objc private func handleStepLeft() {
        cancelAutoAdvanceTimer()
        let stepX = max(44, targetRect.width * 0.55)
        targetRect.origin = clampOrigin(CGPoint(x: targetRect.origin.x - stepX, y: targetRect.origin.y), forSize: targetRect.size)
        applyScrollOffset(animated: true)
        onTargetRectChanged?(targetRect, isAutoAdvanceEnabled)
        HapticFeedbackEngine.shared.toolSelected()
    }

    @objc private func handleStepRight() {
        cancelAutoAdvanceTimer()
        advanceRightOrWrap(animated: true)
    }

    @objc private func handleCarriageReturn() {
        cancelAutoAdvanceTimer()
        performCarriageReturn(animated: true)
    }

    @objc private func handleZoomOut() {
        cancelAutoAdvanceTimer()
        if let prev = magnificationSteps.last(where: { $0 < magnification - 0.05 }) {
            magnification = prev
            applyStageGeometryAndViewport(animated: false)
            refreshControlBarStates()
            HapticFeedbackEngine.shared.toolSelected()
        }
    }

    @objc private func handleZoomIn() {
        cancelAutoAdvanceTimer()
        if let next = magnificationSteps.first(where: { $0 > magnification + 0.05 }) {
            magnification = next
            applyStageGeometryAndViewport(animated: false)
            refreshControlBarStates()
            HapticFeedbackEngine.shared.toolSelected()
        }
    }

    @objc private func handleToggleAutoAdvance() {
        isAutoAdvanceEnabled.toggle()
        if !isAutoAdvanceEnabled {
            cancelAutoAdvanceTimer()
        }
        refreshControlBarStates()
        layoutAutoAdvanceOverlay(in: zoomScrollView.frame)
        onTargetRectChanged?(targetRect, isAutoAdvanceEnabled)
        HapticFeedbackEngine.shared.toolSelected()
    }

    @objc private func handleClose() {
        cancelAutoAdvanceTimer()
        onRequestClose?()
    }

    private func refreshControlBarStates() {
        zoomLevelLabel.text = String(format: "%.1fx", magnification)
        zoomOutButton.isEnabled = magnification > (magnificationSteps.first ?? 1.6) + 0.05
        zoomInButton.isEnabled = magnification < (magnificationSteps.last ?? 3.4) - 0.05
        zoomOutButton.alpha = zoomOutButton.isEnabled ? 1.0 : 0.4
        zoomInButton.alpha = zoomInButton.isEnabled ? 1.0 : 0.4

        if isAutoAdvanceEnabled {
            autoAdvanceButton.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.18)
            autoAdvanceButton.tintColor = .systemBlue
            autoAdvanceButton.setTitleColor(.systemBlue, for: .normal)
        } else {
            autoAdvanceButton.backgroundColor = UIColor.secondarySystemFill.withAlphaComponent(0.75)
            autoAdvanceButton.tintColor = .secondaryLabel
            autoAdvanceButton.setTitleColor(.secondaryLabel, for: .normal)
        }
    }

    // MARK: - UIScrollViewDelegate

    public func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        stageContentView
    }

    // MARK: - PKCanvasViewDelegate

    public func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !isSyncingFromMain else { return }

        cancelAutoAdvanceTimer()

        let updatedDrawing = canvasView.drawing
        let newCount = updatedDrawing.strokes.count
        let addedStroke = (newCount > lastKnownStrokeCount) ? updatedDrawing.strokes.last : nil
        lastKnownStrokeCount = newCount

        // Main PKCanvasView owns unified Undo/Redo; clear local zoom-view undo stack cleanly.
        canvasView.undoManager?.removeAllActions()
        onDrawingCommitted?(updatedDrawing)

        // GoodNotes-style Smart Auto-Advance when a new stroke reaches the rightmost 22% zone
        if isAutoAdvanceEnabled, let stroke = addedStroke {
            let strokeMaxX = stroke.renderBounds.maxX
            let advanceStartX = targetRect.minX + targetRect.width * 0.78
            if strokeMaxX >= advanceStartX {
                autoAdvanceTimer = Timer.scheduledTimer(withTimeInterval: 0.62, repeats: false) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.advanceRightOrWrap(animated: true)
                    }
                }
            }
        }
    }
}
