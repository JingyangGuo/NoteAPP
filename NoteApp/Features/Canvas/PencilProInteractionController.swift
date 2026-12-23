import UIKit

/// Hardware pose telemetry captured from Apple Pencil Pro `UIHoverGestureRecognizer` and `UIPencilInteraction`.
public struct PencilHoverPoseUpdate: Sendable {
    public let location: CGPoint
    public let zOffset: CGFloat
    public let altitudeAngle: CGFloat
    public let azimuthAngle: CGFloat
    public let rollAngle: CGFloat
}

/// Delegate protocol connecting Apple Pencil Pro hardware gestures to the Hybrid Canvas.
@MainActor
public protocol PencilProInteractionControllerDelegate: AnyObject {
    func pencilController(_ controller: PencilProInteractionController, didReceiveSqueezePhase phase: UIPencilInteraction.Phase, at location: CGPoint)
    func pencilControllerDidReceiveDoubleTap(_ controller: PencilProInteractionController)
    func pencilController(_ controller: PencilProInteractionController, didUpdateHover pose: PencilHoverPoseUpdate)
    func pencilControllerDidEndHover(_ controller: PencilProInteractionController)
}

/// Explicitly manages iPadOS 18 Apple Pencil Pro hardware APIs:
/// - `UIPencilInteraction` (`pencilInteraction(_:didReceiveSqueeze:)` and `pencilInteraction(_:didReceiveTap:)`)
/// - `UIHoverGestureRecognizer` (`rollAngle`, `altitudeAngle`, `azimuthAngle`, `zOffset`)
@MainActor
public final class PencilProInteractionController: NSObject, UIPencilInteractionDelegate, UIGestureRecognizerDelegate {

    public weak var delegate: PencilProInteractionControllerDelegate?
    private weak var hostView: UIView?

    private var pencilInteraction: UIPencilInteraction?
    private var hoverGestureRecognizer: UIHoverGestureRecognizer?

    /// Last known Pencil tip position in `hostView` coordinates (fallback if user squeezes outside hover range).
    public private(set) var lastKnownLocation: CGPoint = .zero
    public private(set) var latestRollAngle: CGFloat = 0
    public private(set) var latestAltitudeAngle: CGFloat = .pi / 2

    public override init() {
        super.init()
    }

    public func attach(to view: UIView) {
        detach()
        hostView = view
        lastKnownLocation = CGPoint(x: view.bounds.midX, y: view.bounds.midY)

        // 1. Register Apple Pencil Pro Squeeze & Double-Tap Interaction
        let interaction = UIPencilInteraction()
        interaction.delegate = self
        interaction.isEnabled = true
        view.addInteraction(interaction)
        pencilInteraction = interaction

        // 2. Register Hover Gesture Recognizer for Roll Angle (Barrel Roll) & Altitude Angle (Tilt)
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHoverGesture(_:)))
        hover.delegate = self
        view.addGestureRecognizer(hover)
        hoverGestureRecognizer = hover
    }

    public func detach() {
        if let hostView, let pencilInteraction {
            hostView.removeInteraction(pencilInteraction)
        }
        if let hostView, let hoverGestureRecognizer {
            hostView.removeGestureRecognizer(hoverGestureRecognizer)
        }
        pencilInteraction = nil
        hoverGestureRecognizer = nil
        hostView = nil
    }

    // MARK: - UIPencilInteractionDelegate (Apple Pencil Pro Squeeze & Tap)

    public func pencilInteraction(
        _ interaction: UIPencilInteraction,
        didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze
    ) {
        guard let hostView else { return }

        let resolvedLocation: CGPoint
        if let hoverPose = squeeze.hoverPose {
            resolvedLocation = hoverPose.location
            lastKnownLocation = hoverPose.location
            latestRollAngle = hoverPose.rollAngle
            latestAltitudeAngle = hoverPose.altitudeAngle
        } else if lastKnownLocation != .zero {
            resolvedLocation = lastKnownLocation
        } else {
            resolvedLocation = CGPoint(x: hostView.bounds.midX, y: hostView.bounds.midY)
        }

        delegate?.pencilController(self, didReceiveSqueezePhase: squeeze.phase, at: resolvedLocation)
    }

    public func pencilInteraction(
        _ interaction: UIPencilInteraction,
        didReceiveTap tap: UIPencilInteraction.Tap
    ) {
        if let hoverPose = tap.hoverPose {
            lastKnownLocation = hoverPose.location
        }
        delegate?.pencilControllerDidReceiveDoubleTap(self)
    }

    // MARK: - UIHoverGestureRecognizer (Barrel Roll, Tilt, Hover Height)

    @objc private func handleHoverGesture(_ recognizer: UIHoverGestureRecognizer) {
        guard let hostView else { return }

        switch recognizer.state {
        case .began, .changed:
            let location = recognizer.location(in: hostView)
            let zOffset = recognizer.zOffset
            let altitudeAngle = recognizer.altitudeAngle
            let azimuthAngle = recognizer.azimuthAngle(in: hostView)
            let rollAngle = recognizer.rollAngle

            lastKnownLocation = location
            latestRollAngle = rollAngle
            latestAltitudeAngle = altitudeAngle

            let pose = PencilHoverPoseUpdate(
                location: location,
                zOffset: zOffset,
                altitudeAngle: altitudeAngle,
                azimuthAngle: azimuthAngle,
                rollAngle: rollAngle
            )
            delegate?.pencilController(self, didUpdateHover: pose)

        case .ended, .cancelled, .failed:
            delegate?.pencilControllerDidEndHover(self)

        default:
            break
        }
    }

    // MARK: - UIGestureRecognizerDelegate

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Hover telemetry must never interfere with PKCanvasView ink or UIScrollView gestures.
        true
    }
}
