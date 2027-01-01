import UIKit

// MARK: - Committed Study Tape Strip View (Hardware-Accelerated Animated Opacity)

/// Renders a single committed `StudyTapeItem` in exact page coordinates.
/// Supports smooth Core Animation toggling between opaque mask (hiding answer)
/// and translucent preview (revealing answer underneath) in Review Mode.
public final class StudyTapeStripView: UIView {

    public private(set) var tape: StudyTapeItem

    public init(tape: StudyTapeItem) {
        self.tape = tape
        let rect = tape.boundingRect
        super.init(frame: .zero)
        bounds = CGRect(origin: .zero, size: rect.size)
        center = CGPoint(x: rect.midX, y: rect.midY)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
        alpha = CGFloat(tape.displayOpacity)
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func update(with newTape: StudyTapeItem, animatedRevealChange: Bool = true) {
        let wasRevealed = tape.isRevealed
        let geometryChanged = (tape.points != newTape.points)
            || (tape.width != newTape.width)
            || (tape.colorHex != newTape.colorHex)
            || (tape.pattern != newTape.pattern)
            || (tape.mode != newTape.mode)

        tape = newTape

        if geometryChanged {
            // Update bounds + center (never .frame) so an in-flight spring scale transform never corrupts geometry.
            let newRect = newTape.boundingRect
            bounds = CGRect(origin: .zero, size: newRect.size)
            center = CGPoint(x: newRect.midX, y: newRect.midY)
            setNeedsDisplay()
        }

        let targetAlpha = CGFloat(newTape.displayOpacity)
        if wasRevealed != newTape.isRevealed && animatedRevealChange {
            setNeedsDisplay()
            UIView.animate(
                withDuration: 0.24,
                delay: 0,
                usingSpringWithDamping: 0.84,
                initialSpringVelocity: 0.4,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.alpha = targetAlpha
                self.transform = CGAffineTransform(scaleX: 0.985, y: 0.985)
            } completion: { _ in
                UIView.animate(withDuration: 0.12) {
                    self.transform = .identity
                }
            }
        } else if abs(alpha - targetAlpha) > 0.01 {
            alpha = targetAlpha
            setNeedsDisplay()
        }
    }

    public func updateRenderScale(forZoomScale zoomScale: CGFloat) {
        let baseScale = window?.windowScene?.screen.scale ?? max(2.0, traitCollection.displayScale)
        let desired = min(max(baseScale, baseScale * zoomScale), baseScale * 2.5)
        if abs(contentScaleFactor - desired) > 0.2 {
            contentScaleFactor = desired
            setNeedsDisplay()
        }
    }

    public override func draw(_ rect: CGRect) {
        guard bounds.width > 1, bounds.height > 1,
              let context = UIGraphicsGetCurrentContext(), !tape.points.isEmpty else { return }

        // Translate using logical boundingRect.origin (not transformed frame.origin) so animated reveal scales never jump.
        var opaqueCopy = tape
        opaqueCopy.isRevealed = false
        let origin = tape.boundingRect.origin
        opaqueCopy.translate(dx: -Double(origin.x), dy: -Double(origin.y))

        context.saveGState()
        PageThumbnailGenerator.drawStudyTape(opaqueCopy, in: context)

        // When revealed, draw a crisp dashed outline so the user can still locate & re-hide the tape easily.
        if tape.isRevealed {
            let localPath = PageThumbnailGenerator.buildTapeCGPath(for: opaqueCopy)
            let stroked = localPath.copy(
                strokingWithWidth: CGFloat(tape.width),
                lineCap: tape.mode == .straightLine ? .butt : .round,
                lineJoin: .round,
                miterLimit: 4
            )
            context.setStrokeColor(UIColor(hex: tape.colorHex).cgColor)
            context.setLineWidth(2.0)
            context.setLineDash(phase: 0, lengths: [6, 4])
            context.addPath(stroked)
            context.strokePath()
        }
        context.restoreGState()
    }
}

// MARK: - Live Study Tape Drawing Canvas

/// Transparent drawing overlay active during `.studyTape` mode.
/// Captures Apple Pencil Pro / touch drag gestures to lay down straight-line (with magnetic angle snapping)
/// or freehand Study Tape strips with live Barrel Roll orientation support.
public final class StudyTapeDrawingOverlayView: UIView {

    public var drawMode: TapeDrawMode = .straightLine
    public var tapeWidth: Double = 32
    public var tapeColorHex: String = "#F6C945"
    public var tapePattern: TapePattern = .diagonalStripes
    public var allowsFingerDrawing: Bool = false

    /// Latest Apple Pencil Pro hover `rollAngle` fallback if touch event lacks roll telemetry.
    public var latestHoverRollAngle: CGFloat = 0

    /// Invoked when the user finishes drawing a tape strip (`points` in page coordinates).
    public var onFinishTapeStroke: (([TapeControlPoint]) -> Void)?
    /// Invoked when the user performs a crisp tap (< 8pt movement) while in tape mode,
    /// allowing instant peek-toggle on an existing tape underneath.
    public var onTapExistingPoint: ((CGPoint) -> Void)?

    private var activePoints: [TapeControlPoint] = []
    private var startPoint: CGPoint?
    private var maxDragDistance: CGFloat = 0
    private var lastSnappedAngleIndex: Int?
    private var isDrawingActive: Bool = false

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isMultipleTouchEnabled = true
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Touch Handling (Apple Pencil Pro & Optional Finger)

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Yield immediately to two-finger pinch zoom / pan
        if (event?.allTouches?.count ?? touches.count) >= 2 {
            resetActiveStroke()
            return
        }
        guard let touch = touches.first else { return }
        if !allowsFingerDrawing && touch.type != .pencil {
            return
        }

        let location = touch.preciseLocation(in: self)
        let roll = resolvedRollAngle(for: touch)

        isDrawingActive = true
        startPoint = location
        maxDragDistance = 0
        lastSnappedAngleIndex = nil
        activePoints = [TapeControlPoint(location, rollAngle: Double(roll))]
        setNeedsDisplay()
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if (event?.allTouches?.count ?? touches.count) >= 2 {
            resetActiveStroke()
            return
        }
        guard isDrawingActive, let touch = touches.first, let origin = startPoint else { return }

        let current = touch.preciseLocation(in: self)
        let distanceFromStart = hypot(current.x - origin.x, current.y - origin.y)
        maxDragDistance = max(maxDragDistance, distanceFromStart)

        let roll = resolvedRollAngle(for: touch)

        switch drawMode {
        case .straightLine:
            let snapped = snapStraightLineEnd(from: origin, to: current)
            activePoints = [
                TapeControlPoint(origin, rollAngle: Double(roll)),
                TapeControlPoint(snapped, rollAngle: Double(roll))
            ]

        case .freehand:
            var didAppend = false
            if let coalesced = event?.coalescedTouches(for: touch), !coalesced.isEmpty {
                for sample in coalesced {
                    let pt = sample.preciseLocation(in: self)
                    if let last = activePoints.last {
                        let stepDist = hypot(pt.x - CGFloat(last.x), pt.y - CGFloat(last.y))
                        if stepDist < 3.0 { continue }
                    }
                    activePoints.append(TapeControlPoint(pt, rollAngle: Double(resolvedRollAngle(for: sample))))
                    didAppend = true
                }
            } else {
                if let last = activePoints.last {
                    let stepDist = hypot(current.x - CGFloat(last.x), current.y - CGFloat(last.y))
                    if stepDist >= 3.0 {
                        activePoints.append(TapeControlPoint(current, rollAngle: Double(roll)))
                        didAppend = true
                    }
                }
            }
            if !didAppend { return }
        }

        setNeedsDisplay()
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isDrawingActive else { return }
        let finalPoint = touches.first?.preciseLocation(in: self) ?? startPoint ?? .zero

        if maxDragDistance < 8.0 {
            // Crisp tap rather than drag: let overlay toggle reveal on any tape underneath
            resetActiveStroke()
            onTapExistingPoint?(finalPoint)
            return
        }

        let committedPoints = activePoints
        resetActiveStroke()

        if committedPoints.count >= 2 {
            HapticFeedbackEngine.shared.tapePathCompleted(at: finalPoint)
            onFinishTapeStroke?(committedPoints)
        }
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        resetActiveStroke()
    }

    private func resetActiveStroke() {
        isDrawingActive = false
        startPoint = nil
        maxDragDistance = 0
        lastSnappedAngleIndex = nil
        activePoints.removeAll()
        setNeedsDisplay()
    }

    /// Reads live Apple Pencil Pro barrel roll from `UITouch.rollAngle` (iPadOS 17.5+)
    /// with graceful fallback to the hover controller's latest roll angle.
    private func resolvedRollAngle(for touch: UITouch) -> CGFloat {
        if touch.type == .pencil {
            let touchRoll = touch.rollAngle
            if abs(touchRoll) > 0.0001 {
                return touchRoll
            }
        }
        return latestHoverRollAngle
    }

    /// Magnetically snaps straight-line Study Tape to 0°, 45°, 90°, 135°, 180° when within ±5°.
    private func snapStraightLineEnd(from origin: CGPoint, to current: CGPoint) -> CGPoint {
        let dx = current.x - origin.x
        let dy = current.y - origin.y
        let length = hypot(dx, dy)
        guard length >= 18 else {
            lastSnappedAngleIndex = nil
            return current
        }

        let rawAngle = atan2(dy, dx)
        let snapStep = CGFloat.pi / 4.0 // 45-degree increments
        let nearestIndex = Int(round(rawAngle / snapStep))
        let snappedAngle = CGFloat(nearestIndex) * snapStep
        let angularDelta = abs(rawAngle - snappedAngle)
        let thresholdRadians: CGFloat = 5.0 * .pi / 180.0

        if angularDelta <= thresholdRadians {
            if lastSnappedAngleIndex != nearestIndex {
                lastSnappedAngleIndex = nearestIndex
                HapticFeedbackEngine.shared.alignmentSnap(at: current)
            }
            return CGPoint(
                x: origin.x + cos(snappedAngle) * length,
                y: origin.y + sin(snappedAngle) * length
            )
        } else {
            lastSnappedAngleIndex = nil
            return current
        }
    }

    // MARK: - Live Drawing Render

    public override func draw(_ rect: CGRect) {
        guard isDrawingActive, activePoints.count >= 2, let context = UIGraphicsGetCurrentContext() else {
            return
        }

        let previewItem = StudyTapeItem(
            mode: drawMode,
            points: activePoints,
            width: tapeWidth,
            colorHex: tapeColorHex,
            pattern: tapePattern,
            isRevealed: false
        )

        PageThumbnailGenerator.drawStudyTape(previewItem, in: context)

        // Draw subtle magnetic snap guide line when straight-line tape locks onto an axis
        if drawMode == .straightLine,
           lastSnappedAngleIndex != nil,
           let first = activePoints.first?.cgPoint,
           let last = activePoints.last?.cgPoint {
            context.saveGState()
            context.setStrokeColor(UIColor.systemBlue.withAlphaComponent(0.75).cgColor)
            context.setLineWidth(1.5)
            context.setLineDash(phase: 0, lengths: [6, 4])
            context.move(to: first)
            context.addLine(to: last)
            context.strokePath()
            context.restoreGState()
        }
    }
}
