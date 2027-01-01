import UIKit

/// Visual representation style of the live Apple Pencil Pro hover preview cursor.
public enum PencilHoverCursorStyle: Equatable {
    case pen(color: UIColor, width: CGFloat)
    case chiselHighlighter(color: UIColor, width: CGFloat)
    case eraser(width: CGFloat)
    case lasso
    case studyTape(color: UIColor, width: CGFloat, pattern: TapePattern)
    case pointer
}

/// Real-time GPU-composited Apple Pencil Pro hover preview cursor.
/// Responds smoothly at display refresh rate to `rollAngle` (Barrel Roll), `altitudeAngle` (Tilt),
/// `azimuthAngle`, and `zOffset` (height above glass) without triggering SwiftUI layout passes.
public final class PencilHoverCursorView: UIView {

    public var cursorStyle: PencilHoverCursorStyle = .pen(color: .label, width: 4) {
        didSet {
            if oldValue != cursorStyle {
                updateShapeAppearance()
            }
        }
    }

    /// Current `UIScrollView` zoom scale so stroke width & tape width previews match true canvas size.
    public var canvasZoomScale: CGFloat = 1.0 {
        didSet {
            if abs(oldValue - canvasZoomScale) > 0.01 {
                updateShapeAppearance()
            }
        }
    }

    private let shadowLayer = CAShapeLayer()
    private let nibFillLayer = CAShapeLayer()
    private let nibStrokeLayer = CAShapeLayer()
    private let stripeDetailLayer = CAShapeLayer()
    private let centerDotLayer = CAShapeLayer()

    private var lastLocation: CGPoint = .zero
    private var lastRollAngle: CGFloat = 0
    private var lastAltitudeAngle: CGFloat = .pi / 2
    private var lastAzimuthAngle: CGFloat = 0
    private var lastZOffset: CGFloat = 1.0

    public override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        isUserInteractionEnabled = false
        backgroundColor = .clear
        alpha = 0
        isHidden = true

        layer.addSublayer(shadowLayer)
        layer.addSublayer(nibFillLayer)
        layer.addSublayer(stripeDetailLayer)
        layer.addSublayer(nibStrokeLayer)
        layer.addSublayer(centerDotLayer)

        shadowLayer.fillColor = UIColor.black.withAlphaComponent(0.14).cgColor
        centerDotLayer.fillColor = UIColor.label.withAlphaComponent(0.8).cgColor

        updateShapeAppearance()
    }

    // MARK: - Live Hardware Pose Updates

    public func updateHoverPose(
        location: CGPoint,
        zOffset: CGFloat,
        altitudeAngle: CGFloat,
        azimuthAngle: CGFloat,
        rollAngle: CGFloat
    ) {
        lastLocation = location
        lastZOffset = max(0, min(1, zOffset))
        lastAltitudeAngle = max(0.05, min(.pi / 2, altitudeAngle))
        lastAzimuthAngle = azimuthAngle
        lastRollAngle = rollAngle

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // Position cursor directly beneath Pencil tip
        bounds = CGRect(x: 0, y: 0, width: 140, height: 140)
        center = location

        // Hover height feedback: scales smoothly down to 1.0x as tip nears glass
        let proximityScale: CGFloat = 1.0 + lastZOffset * 0.16
        // Tilt projection factor: flat tilt subtly stretches chisel / directional preview
        let tiltFactor = max(0, min(1, 1.0 - (lastAltitudeAngle / (.pi / 2))))

        // Directional hover shadow offset driven by azimuth + altitude tilt + zOffset
        let shadowDistance = (3.0 + lastZOffset * 10.0) + tiltFactor * 8.0
        let shadowDX = cos(lastAzimuthAngle) * shadowDistance
        let shadowDY = sin(lastAzimuthAngle) * shadowDistance
        shadowLayer.position = CGPoint(x: bounds.midX + shadowDX, y: bounds.midY + shadowDY)
        shadowLayer.opacity = Float(max(0.12, 0.42 - lastZOffset * 0.25))

        // Rotate chisel highlighter & Study Tape nozzle dynamically with Apple Pencil Pro Barrel Roll!
        let rotationTransform: CATransform3D
        switch cursorStyle {
        case .chiselHighlighter, .studyTape:
            let effectiveAngle = lastRollAngle
            var t = CATransform3DIdentity
            t = CATransform3DScale(t, proximityScale, proximityScale * (1.0 + tiltFactor * 0.22), 1.0)
            t = CATransform3DRotate(t, effectiveAngle, 0, 0, 1)
            rotationTransform = t
        default:
            var t = CATransform3DIdentity
            t = CATransform3DScale(t, proximityScale, proximityScale, 1.0)
            t = CATransform3DRotate(t, lastAzimuthAngle, 0, 0, 1)
            rotationTransform = t
        }

        nibFillLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        nibStrokeLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        stripeDetailLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        centerDotLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)

        nibFillLayer.transform = rotationTransform
        nibStrokeLayer.transform = rotationTransform
        stripeDetailLayer.transform = rotationTransform
        shadowLayer.transform = rotationTransform

        CATransaction.commit()

        let targetAlpha = max(0.45, 1.0 - lastZOffset * 0.35)
        if isHidden {
            isHidden = false
            alpha = 0
            UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.alpha = targetAlpha
            }
        } else {
            alpha = targetAlpha
        }
    }

    public func hideCursor(animated: Bool = true) {
        guard !isHidden else { return }
        if animated {
            UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.alpha = 0
            } completion: { finished in
                if finished && self.alpha == 0 {
                    self.isHidden = true
                }
            }
        } else {
            alpha = 0
            isHidden = true
        }
    }

    // MARK: - Shape Geometry Construction

    private func updateShapeAppearance() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        stripeDetailLayer.path = nil
        nibStrokeLayer.lineDashPattern = nil

        switch cursorStyle {
        case .pen(let color, let width):
            let diameter = max(8, min(42, width * canvasZoomScale))
            let rect = CGRect(x: -diameter / 2, y: -diameter / 2, width: diameter, height: diameter)
            let circle = UIBezierPath(ovalIn: rect).cgPath

            shadowLayer.path = circle
            nibFillLayer.path = circle
            nibFillLayer.fillColor = color.withAlphaComponent(0.28).cgColor

            nibStrokeLayer.path = circle
            nibStrokeLayer.fillColor = UIColor.clear.cgColor
            nibStrokeLayer.strokeColor = color.withAlphaComponent(0.9).cgColor
            nibStrokeLayer.lineWidth = 1.5

            let dot = UIBezierPath(ovalIn: CGRect(x: -2, y: -2, width: 4, height: 4)).cgPath
            centerDotLayer.path = dot
            centerDotLayer.fillColor = color.cgColor

        case .chiselHighlighter(let color, let width):
            // Flat-tip chisel nib rotated dynamically by Apple Pencil Pro Barrel Roll
            let nibLength = max(18, min(72, width * canvasZoomScale))
            let nibThickness = max(6, min(14, nibLength * 0.28))
            let rect = CGRect(x: -nibThickness / 2, y: -nibLength / 2, width: nibThickness, height: nibLength)
            let capsule = UIBezierPath(roundedRect: rect, cornerRadius: nibThickness * 0.45).cgPath

            shadowLayer.path = capsule
            nibFillLayer.path = capsule
            nibFillLayer.fillColor = color.withAlphaComponent(0.45).cgColor

            nibStrokeLayer.path = capsule
            nibStrokeLayer.fillColor = UIColor.clear.cgColor
            nibStrokeLayer.strokeColor = UIColor.label.withAlphaComponent(0.55).cgColor
            nibStrokeLayer.lineWidth = 1.25

            // Center orientation tick so user can clearly feel Barrel Roll rotation
            let axisPath = UIBezierPath()
            axisPath.move(to: CGPoint(x: 0, y: -nibLength * 0.36))
            axisPath.addLine(to: CGPoint(x: 0, y: nibLength * 0.36))
            stripeDetailLayer.path = axisPath.cgPath
            stripeDetailLayer.strokeColor = UIColor.white.withAlphaComponent(0.75).cgColor
            stripeDetailLayer.lineWidth = 1.2

            centerDotLayer.path = UIBezierPath(ovalIn: CGRect(x: -1.8, y: -1.8, width: 3.6, height: 3.6)).cgPath
            centerDotLayer.fillColor = UIColor.label.withAlphaComponent(0.75).cgColor

        case .studyTape(let color, let width, let pattern):
            // Live Study Tape dispenser preview rotating dynamically with Barrel Roll
            let tapeHeight = max(18, min(96, width * canvasZoomScale))
            let dispenserLength: CGFloat = max(24, min(48, tapeHeight * 0.72))
            let rect = CGRect(x: -dispenserLength / 2, y: -tapeHeight / 2, width: dispenserLength, height: tapeHeight)
            let tapeRectPath = UIBezierPath(roundedRect: rect, cornerRadius: 4).cgPath

            shadowLayer.path = tapeRectPath
            nibFillLayer.path = tapeRectPath
            nibFillLayer.fillColor = color.withAlphaComponent(0.58).cgColor

            nibStrokeLayer.path = tapeRectPath
            nibStrokeLayer.fillColor = UIColor.clear.cgColor
            nibStrokeLayer.strokeColor = UIColor.label.withAlphaComponent(0.65).cgColor
            nibStrokeLayer.lineWidth = 1.4

            // Pattern orientation preview stripes inside nozzle
            let stripes = UIBezierPath()
            if pattern != .solid {
                let count = 3
                for idx in 0..<count {
                    let frac = CGFloat(idx + 1) / CGFloat(count + 1)
                    let y = rect.minY + rect.height * frac
                    stripes.move(to: CGPoint(x: rect.minX + 4, y: y))
                    stripes.addLine(to: CGPoint(x: rect.maxX - 4, y: y))
                }
            } else {
                stripes.move(to: CGPoint(x: 0, y: rect.minY + 3))
                stripes.addLine(to: CGPoint(x: 0, y: rect.maxY - 3))
            }
            stripeDetailLayer.path = stripes.cgPath
            stripeDetailLayer.strokeColor = UIColor.white.withAlphaComponent(0.8).cgColor
            stripeDetailLayer.lineWidth = 1.4

            centerDotLayer.path = UIBezierPath(ovalIn: CGRect(x: -2.2, y: -2.2, width: 4.4, height: 4.4)).cgPath
            centerDotLayer.fillColor = UIColor.white.cgColor

        case .eraser(let width):
            let diameter = max(20, min(64, width * canvasZoomScale))
            let rect = CGRect(x: -diameter / 2, y: -diameter / 2, width: diameter, height: diameter)
            let circle = UIBezierPath(ovalIn: rect).cgPath

            shadowLayer.path = circle
            nibFillLayer.path = circle
            nibFillLayer.fillColor = UIColor.systemPink.withAlphaComponent(0.14).cgColor

            nibStrokeLayer.path = circle
            nibStrokeLayer.fillColor = UIColor.clear.cgColor
            nibStrokeLayer.strokeColor = UIColor.systemPink.withAlphaComponent(0.85).cgColor
            nibStrokeLayer.lineWidth = 1.6

            centerDotLayer.path = UIBezierPath(ovalIn: CGRect(x: -1.8, y: -1.8, width: 3.6, height: 3.6)).cgPath
            centerDotLayer.fillColor = UIColor.systemPink.cgColor

        case .lasso:
            let diameter: CGFloat = 24
            let circle = UIBezierPath(ovalIn: CGRect(x: -diameter / 2, y: -diameter / 2, width: diameter, height: diameter)).cgPath
            shadowLayer.path = nil
            nibFillLayer.path = circle
            nibFillLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.10).cgColor

            nibStrokeLayer.path = circle
            nibStrokeLayer.fillColor = UIColor.clear.cgColor
            nibStrokeLayer.strokeColor = UIColor.systemBlue.cgColor
            nibStrokeLayer.lineWidth = 1.6
            nibStrokeLayer.lineDashPattern = [4, 3]

            centerDotLayer.path = UIBezierPath(ovalIn: CGRect(x: -2, y: -2, width: 4, height: 4)).cgPath
            centerDotLayer.fillColor = UIColor.systemBlue.cgColor

        case .pointer:
            let diameter: CGFloat = 14
            let circle = UIBezierPath(ovalIn: CGRect(x: -diameter / 2, y: -diameter / 2, width: diameter, height: diameter)).cgPath
            shadowLayer.path = nil
            nibFillLayer.path = circle
            nibFillLayer.fillColor = UIColor.tintColor.withAlphaComponent(0.15).cgColor

            nibStrokeLayer.path = circle
            nibStrokeLayer.fillColor = UIColor.clear.cgColor
            nibStrokeLayer.strokeColor = UIColor.tintColor.cgColor
            nibStrokeLayer.lineWidth = 1.4

            centerDotLayer.path = UIBezierPath(ovalIn: CGRect(x: -2, y: -2, width: 4, height: 4)).cgPath
            centerDotLayer.fillColor = UIColor.tintColor.cgColor
        }
    }
}
