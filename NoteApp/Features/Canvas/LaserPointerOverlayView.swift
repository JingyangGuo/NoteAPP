import UIKit

public enum LaserPointerStyle: String, CaseIterable, Identifiable, Sendable {
    case fadingTrail
    case spotlightDot

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fadingTrail: return "荧光拖尾"
        case .spotlightDot: return "聚光红点"
        }
    }

    public var symbolName: String {
        switch self {
        case .fadingTrail: return "scribble.variable"
        case .spotlightDot: return "dot.radiowaves.left.and.right"
        }
    }
}

public struct LaserColorPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let hex: String

    public static let allPresets: [LaserColorPreset] = [
        LaserColorPreset(id: "crimson", name: "激光红", hex: "#FF2D55"),
        LaserColorPreset(id: "emerald", name: "荧光绿", hex: "#00E676"),
        LaserColorPreset(id: "electric", name: "电光蓝", hex: "#00B0FF"),
        LaserColorPreset(id: "amber", name: "琥珀金", hex: "#FFB300")
    ]
}

/// Ephemeral presentation laser pointer overlay (#2 激光笔工具).
/// Renders a luminous white-core neon trail that smoothly fades out over 1.6s or a pulsing
/// spotlight dot without modifying any ink or overlay data on the page.
public final class LaserPointerOverlayView: UIView {

    public var laserStyle: LaserPointerStyle = .fadingTrail
    public var laserColorHex: String = LaserColorPreset.allPresets[0].hex

    private struct LaserSample {
        let point: CGPoint
        let timestamp: CFTimeInterval
    }

    private var activeTrail: [LaserSample] = []
    private var completedTrails: [[LaserSample]] = []
    private var currentDotPoint: CGPoint?
    private var isTouching: Bool = false
    private var displayLink: CADisplayLink?
    private let trailLifetime: CFTimeInterval = 1.6

    /// Weak proxy breaking `CADisplayLink`'s strong target retain cycle on `LaserPointerOverlayView`.
    @MainActor
    private final class WeakDisplayLinkProxy: NSObject {
        weak var owner: LaserPointerOverlayView?
        init(owner: LaserPointerOverlayView) {
            self.owner = owner
        }
        @objc func tick() {
            owner?.handleFrameTick()
        }
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isMultipleTouchEnabled = true
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var isHidden: Bool {
        didSet {
            if isHidden && !oldValue {
                clearTrails()
            }
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            clearTrails()
        }
    }

    public func clearTrails() {
        stopDisplayLink()
        isTouching = false
        currentDotPoint = nil
        activeTrail.removeAll()
        completedTrails.removeAll()
        setNeedsDisplay()
    }

    // MARK: - Touch Handling

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if (event?.allTouches?.count ?? touches.count) >= 2 {
            cancelActiveStroke()
            return
        }
        guard let touch = touches.first else { return }
        let pt = touch.preciseLocation(in: self)
        let now = CACurrentMediaTime()

        isTouching = true
        currentDotPoint = pt
        if laserStyle == .fadingTrail {
            activeTrail = [LaserSample(point: pt, timestamp: now)]
            startDisplayLinkIfNeeded()
        } else if !completedTrails.isEmpty {
            startDisplayLinkIfNeeded()
        }
        setNeedsDisplay()
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if (event?.allTouches?.count ?? touches.count) >= 2 {
            cancelActiveStroke()
            return
        }
        guard isTouching, let touch = touches.first else { return }
        let now = CACurrentMediaTime()
        let pt = touch.preciseLocation(in: self)
        currentDotPoint = pt

        if laserStyle == .fadingTrail {
            if let coalesced = event?.coalescedTouches(for: touch), !coalesced.isEmpty {
                for sample in coalesced {
                    let loc = sample.preciseLocation(in: self)
                    appendTrailSampleIfMoved(loc, timestamp: now)
                }
            } else {
                appendTrailSampleIfMoved(pt, timestamp: now)
            }
        }
        setNeedsDisplay()
    }

    private func appendTrailSampleIfMoved(_ point: CGPoint, timestamp: CFTimeInterval) {
        if let last = activeTrail.last {
            if hypot(point.x - last.point.x, point.y - last.point.y) < 1.5 {
                return
            }
        }
        activeTrail.append(LaserSample(point: point, timestamp: timestamp))
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishActiveStroke()
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishActiveStroke()
    }

    private func finishActiveStroke() {
        isTouching = false
        currentDotPoint = nil
        if !activeTrail.isEmpty {
            completedTrails.append(activeTrail)
            activeTrail.removeAll()
        }
        setNeedsDisplay()
    }

    private func cancelActiveStroke() {
        isTouching = false
        currentDotPoint = nil
        activeTrail.removeAll()
        setNeedsDisplay()
    }

    // MARK: - Animation Tick

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil else { return }
        let proxy = WeakDisplayLinkProxy(owner: self)
        let link = CADisplayLink(target: proxy, selector: #selector(WeakDisplayLinkProxy.tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    fileprivate func handleFrameTick() {
        let now = CACurrentMediaTime()
        let cutoff = now - trailLifetime
        let hadTrails = !activeTrail.isEmpty || !completedTrails.isEmpty

        activeTrail.removeAll { $0.timestamp < cutoff }
        completedTrails = completedTrails.compactMap { trail in
            let remaining = trail.filter { $0.timestamp >= cutoff }
            return remaining.count >= 2 ? remaining : nil
        }

        let hasTrails = !activeTrail.isEmpty || !completedTrails.isEmpty
        if !hasTrails {
            // Stop displayLink once no fading trails remain (spotlight dot redraws on touch move only!)
            stopDisplayLink()
        }
        if hadTrails || hasTrails {
            setNeedsDisplay()
        }
    }

    // MARK: - Neon Glow Rendering

    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let now = CACurrentMediaTime()
        let color = UIColor(hex: laserColorHex)

        ctx.saveGState()
        defer { ctx.restoreGState() }

        // Render completed + active fading trails
        for trail in completedTrails {
            drawNeonTrail(trail, color: color, now: now, in: ctx)
        }
        if !activeTrail.isEmpty {
            drawNeonTrail(activeTrail, color: color, now: now, in: ctx)
        }

        // Render luminous live laser head dot
        if let dot = currentDotPoint {
            let outerRadius: CGFloat = (laserStyle == .spotlightDot) ? 18 : 11
            let midRadius: CGFloat = (laserStyle == .spotlightDot) ? 10 : 6.5
            let coreRadius: CGFloat = (laserStyle == .spotlightDot) ? 5 : 3.2

            ctx.setFillColor(color.withAlphaComponent(0.24).cgColor)
            ctx.fillEllipse(in: CGRect(x: dot.x - outerRadius, y: dot.y - outerRadius, width: outerRadius * 2, height: outerRadius * 2))

            ctx.setFillColor(color.withAlphaComponent(0.75).cgColor)
            ctx.fillEllipse(in: CGRect(x: dot.x - midRadius, y: dot.y - midRadius, width: midRadius * 2, height: midRadius * 2))

            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fillEllipse(in: CGRect(x: dot.x - coreRadius, y: dot.y - coreRadius, width: coreRadius * 2, height: coreRadius * 2))
        }
    }

    private func drawNeonTrail(_ samples: [LaserSample], color: UIColor, now: CFTimeInterval, in ctx: CGContext) {
        guard samples.count >= 2 else { return }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        for idx in 1..<samples.count {
            let a = samples[idx - 1]
            let b = samples[idx]
            let age = max(0, now - b.timestamp)
            let life = max(0, min(1, 1.0 - (age / trailLifetime)))
            guard life > 0.02 else { continue }

            // Outer bloom glow
            ctx.setStrokeColor(color.withAlphaComponent(CGFloat(life) * 0.30).cgColor)
            ctx.setLineWidth(14.0 * CGFloat(life))
            ctx.move(to: a.point)
            ctx.addLine(to: b.point)
            ctx.strokePath()

            // Mid saturated beam
            ctx.setStrokeColor(color.withAlphaComponent(CGFloat(life) * 0.85).cgColor)
            ctx.setLineWidth(6.5 * CGFloat(life))
            ctx.move(to: a.point)
            ctx.addLine(to: b.point)
            ctx.strokePath()

            // White hot inner core
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(CGFloat(life) * 0.95).cgColor)
            ctx.setLineWidth(2.6 * CGFloat(life))
            ctx.move(to: a.point)
            ctx.addLine(to: b.point)
            ctx.strokePath()
        }
    }
}
