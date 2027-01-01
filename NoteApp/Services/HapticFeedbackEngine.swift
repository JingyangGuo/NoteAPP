import UIKit
import CoreHaptics

/// Unified haptic feedback engine optimized for iPad Air (M4) + Apple Pencil Pro.
/// Routes canvas snap, path completion, radial palette summon, and study tape toggles
/// through iPadOS 18's view-anchored `UICanvasFeedbackGenerator` and feedback generators
/// so tactile clicks fire directly inside Apple Pencil Pro (and CoreHaptics when supported).
@MainActor
public final class HapticFeedbackEngine {
    public static let shared = HapticFeedbackEngine()

    private weak var boundView: UIView?
    private var canvasGenerator: UICanvasFeedbackGenerator?
    private var lightImpactGenerator: UIImpactFeedbackGenerator?
    private var mediumImpactGenerator: UIImpactFeedbackGenerator?
    private var rigidImpactGenerator: UIImpactFeedbackGenerator?
    private var selectionGenerator: UISelectionFeedbackGenerator?
    private var coreHapticsEngine: CHHapticEngine?

    public var isEnabled: Bool = true

    private init() {
        prepareCoreHapticsIfAvailable()
    }

    /// Binds feedback generators to the active canvas `UIView` so Apple Pencil Pro receives
    /// spatially anchored haptics on iPadOS 18.
    public func attach(to view: UIView) {
        if boundView === view { return }
        boundView = view
        canvasGenerator = UICanvasFeedbackGenerator(view: view)
        lightImpactGenerator = UIImpactFeedbackGenerator(style: .light, view: view)
        mediumImpactGenerator = UIImpactFeedbackGenerator(style: .medium, view: view)
        rigidImpactGenerator = UIImpactFeedbackGenerator(style: .rigid, view: view)
        selectionGenerator = UISelectionFeedbackGenerator(view: view)

        canvasGenerator?.prepare()
        lightImpactGenerator?.prepare()
        mediumImpactGenerator?.prepare()
        rigidImpactGenerator?.prepare()
        selectionGenerator?.prepare()
    }

    /// Releases view-anchored feedback generators when a canvas container leaves the window hierarchy
    /// so torn-down canvas views can deallocate cleanly.
    public func detach(from view: UIView) {
        guard boundView === view || boundView == nil else { return }
        boundView = nil
        canvasGenerator = nil
        lightImpactGenerator = nil
        mediumImpactGenerator = nil
        rigidImpactGenerator = nil
        selectionGenerator = nil
    }

    // MARK: - Domain-Specific Tactile Events

    /// Triggered when Apple Pencil Pro Squeeze summons or dismisses the Radial Palette.
    public func pencilSqueezePaletteSummoned(at location: CGPoint) {
        guard isEnabled else { return }
        ensureGeneratorsReady()
        mediumImpactGenerator?.impactOccurred(intensity: 0.85, at: location)
        playTransientCoreHaptic(intensity: 0.78, sharpness: 0.65)
    }

    /// Subtle click when hovering or switching active segments on the Radial Palette.
    public func radialSegmentChanged(at location: CGPoint) {
        guard isEnabled else { return }
        ensureGeneratorsReady()
        selectionGenerator?.selectionChanged(at: location)
        playTransientCoreHaptic(intensity: 0.42, sharpness: 0.80)
    }

    /// Crisp tactile confirmation when selecting a tool or confirming an action.
    public func toolSelected(at location: CGPoint? = nil) {
        guard isEnabled else { return }
        ensureGeneratorsReady()
        if let location {
            lightImpactGenerator?.impactOccurred(intensity: 0.8, at: location)
        } else {
            lightImpactGenerator?.impactOccurred(intensity: 0.8)
        }
        playTransientCoreHaptic(intensity: 0.55, sharpness: 0.70)
    }

    /// Native Apple Pencil Pro alignment detent when snapping tape angle, object rotation, or canvas guides.
    public func alignmentSnap(at location: CGPoint) {
        guard isEnabled else { return }
        ensureGeneratorsReady()
        canvasGenerator?.alignmentOccurred(at: location)
        lightImpactGenerator?.impactOccurred(intensity: 0.65, at: location)
        playTransientCoreHaptic(intensity: 0.50, sharpness: 0.90)
    }

    /// Native Apple Pencil Pro path-completion pulse when finishing a Study Tape strip.
    public func tapePathCompleted(at location: CGPoint) {
        guard isEnabled else { return }
        ensureGeneratorsReady()
        canvasGenerator?.pathCompleted(at: location)
        playTransientCoreHaptic(intensity: 0.60, sharpness: 0.55)
    }

    /// Distinct tactile pulse when tapping a Study Tape in Review Mode to reveal or hide an answer.
    public func studyTapeToggled(isRevealed: Bool, at location: CGPoint) {
        guard isEnabled else { return }
        ensureGeneratorsReady()
        if isRevealed {
            lightImpactGenerator?.impactOccurred(intensity: 0.72, at: location)
            playTransientCoreHaptic(intensity: 0.52, sharpness: 0.75)
        } else {
            rigidImpactGenerator?.impactOccurred(intensity: 0.62, at: location)
            playTransientCoreHaptic(intensity: 0.65, sharpness: 0.45)
        }
    }

    // MARK: - Internal Helpers

    private func ensureGeneratorsReady() {
        if let view = boundView, canvasGenerator == nil {
            attach(to: view)
        }
        if lightImpactGenerator == nil {
            lightImpactGenerator = UIImpactFeedbackGenerator(style: .light)
        }
        if mediumImpactGenerator == nil {
            mediumImpactGenerator = UIImpactFeedbackGenerator(style: .medium)
        }
        if rigidImpactGenerator == nil {
            rigidImpactGenerator = UIImpactFeedbackGenerator(style: .rigid)
        }
        if selectionGenerator == nil {
            selectionGenerator = UISelectionFeedbackGenerator()
        }
    }

    private func prepareCoreHapticsIfAvailable() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            let engine = try CHHapticEngine()
            engine.isAutoShutdownEnabled = true
            engine.resetHandler = { [weak self] in
                Task { @MainActor in
                    try? self?.coreHapticsEngine?.start()
                }
            }
            try engine.start()
            coreHapticsEngine = engine
        } catch {
            coreHapticsEngine = nil
        }
    }

    private func playTransientCoreHaptic(intensity: Float, sharpness: Float) {
        guard let engine = coreHapticsEngine else { return }
        let intensityParam = CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity)
        let sharpnessParam = CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [intensityParam, sharpnessParam],
            relativeTime: 0
        )
        do {
            let pattern = try CHHapticPattern(events: [event], parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try engine.start()
            try player.start(atTime: 0)
        } catch {
            // Silently ignore transient CoreHaptics playback interruptions.
        }
    }
}
