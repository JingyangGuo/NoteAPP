import Foundation
import CoreGraphics
import PencilKit
import UIKit

/// Recognized geometric primitive produced by `ShapeRecognitionEngine` (#1 一笔成型 Draw & Hold).
public enum RecognizedShapeKind: Sendable {
    case straightLine(start: CGPoint, end: CGPoint)
    case arrow(start: CGPoint, end: CGPoint, headLeft: CGPoint, headRight: CGPoint)
    case circle(center: CGPoint, radius: CGFloat)
    case ellipse(center: CGPoint, rx: CGFloat, ry: CGFloat)
    case triangle(p1: CGPoint, p2: CGPoint, p3: CGPoint)
    case rectangle(rect: CGRect)

    public var displayName: String {
        switch self {
        case .straightLine: return "直线"
        case .arrow: return "箭头"
        case .circle: return "正圆"
        case .ellipse: return "椭圆"
        case .triangle: return "三角形"
        case .rectangle: return "矩形"
        }
    }
}

/// Pure geometric classifier & native `PKStroke` synthesizer for Draw & Hold (#1 一笔成型).
public enum ShapeRecognitionEngine {

    /// Analyzes `stroke` and, if it closely matches a geometric primitive (line, arrow, circle,
    /// ellipse, triangle, rectangle), returns a crisp idealized `PKStroke` preserving the original `PKInk`.
    public static func recognizeAndSynthesizeStroke(from stroke: PKStroke) -> (stroke: PKStroke, kind: RecognizedShapeKind)? {
        let sampledPoints = extractPoints(from: stroke)
        guard sampledPoints.count >= 4 else { return nil }

        guard let shape = classify(points: sampledPoints) else { return nil }
        let baseWidth = averageStrokeSize(of: stroke)
        let idealPoints = sampleIdealPoints(for: shape)
        guard idealPoints.count >= 2 else { return nil }

        let now = Date()
        let pkPoints: [PKStrokePoint] = idealPoints.enumerated().map { idx, pt in
            PKStrokePoint(
                location: pt,
                timeOffset: TimeInterval(idx) * 0.004,
                size: baseWidth,
                opacity: 1.0,
                force: 1.0,
                azimuth: 0,
                altitude: .pi / 2
            )
        }

        let newPath = PKStrokePath(controlPoints: pkPoints, creationDate: now)
        let newStroke = PKStroke(ink: stroke.ink, path: newPath, transform: .identity, mask: nil)
        return (newStroke, shape)
    }

    // MARK: - Stroke Extraction

    private static func extractPoints(from stroke: PKStroke, maxSamples: Int = 256) -> [CGPoint] {
        let path = stroke.path
        let count = path.count
        guard count >= 2 else { return [] }

        let t = stroke.transform
        let strideStep = max(1, count / max(2, maxSamples))
        var pts: [CGPoint] = []
        pts.reserveCapacity(min(count, maxSamples + 2))

        var idx = 0
        while idx < count {
            let pt = path[idx].location.applying(t)
            if pt.x.isFinite && pt.y.isFinite {
                pts.append(pt)
            }
            idx += strideStep
        }
        let lastPt = path[count - 1].location.applying(t)
        if lastPt.x.isFinite && lastPt.y.isFinite && pts.last != lastPt {
            pts.append(lastPt)
        }
        return pts
    }

    private static func averageStrokeSize(of stroke: PKStroke) -> CGSize {
        let path = stroke.path
        let count = path.count
        guard count > 0 else { return CGSize(width: 4, height: 4) }
        let strideStep = max(1, count / 128)
        var totalW: CGFloat = 0
        var totalH: CGFloat = 0
        var samples: CGFloat = 0
        var idx = 0
        while idx < count {
            let size = path[idx].size
            if size.width.isFinite && size.height.isFinite {
                totalW += size.width
                totalH += size.height
                samples += 1
            }
            idx += strideStep
        }
        guard samples > 0 else { return CGSize(width: 4, height: 4) }
        return CGSize(
            width: max(2, min(80, totalW / samples)),
            height: max(2, min(80, totalH / samples))
        )
    }

    // MARK: - Geometric Classification

    private static func classify(points: [CGPoint]) -> RecognizedShapeKind? {
        guard let first = points.first, let last = points.last else { return nil }

        let bbox = boundingBox(of: points)
        let diag = hypot(bbox.width, bbox.height)
        guard diag >= 28 else { return nil }

        let totalLen = polylineLength(points)
        guard totalLen >= 28 else { return nil }

        let endToEnd = hypot(last.x - first.x, last.y - first.y)

        // 1. Check Straight Line (open path closely following chord)
        if endToEnd > diag * 0.72 && (totalLen / max(1, endToEnd)) < 1.14 {
            let maxDev = points.map { distanceFromPoint($0, toSegmentA: first, b: last) }.max() ?? 0
            if maxDev / max(1, endToEnd) < 0.085 {
                let snappedEnd = snapLineAngle(from: first, to: last)
                return .straightLine(start: first, end: snappedEnd)
            }
        }

        // 2. Check Closed Shapes (Circle, Ellipse, Triangle, Rectangle)
        let closureRatio = endToEnd / max(1, diag)
        if closureRatio < 0.34 && bbox.width >= 20 && bbox.height >= 20 {
            // 2a. Check Circle / Ellipse via radial uniformity around bounding-box center
            let center = CGPoint(x: bbox.midX, y: bbox.midY)
            let rx = max(1, bbox.width * 0.5)
            let ry = max(1, bbox.height * 0.5)

            var radialErrors: [CGFloat] = []
            radialErrors.reserveCapacity(points.count)
            for p in points {
                let nx = (p.x - center.x) / rx
                let ny = (p.y - center.y) / ry
                let r = hypot(nx, ny)
                radialErrors.append(abs(r - 1.0))
            }
            let meanRadialErr = radialErrors.reduce(0, +) / CGFloat(max(1, radialErrors.count))
            let maxRadialErr = radialErrors.max() ?? 1.0

            // Simplify polygon to compare polygon vs ellipse fit
            var closed = points
            closed.append(first)
            let simplified = rdpSimplify(closed, epsilon: max(8, diag * 0.055))
            let corners = deduplicateClosedCorners(simplified, minCornerDist: diag * 0.14)

            // Prefer Circle/Ellipse when radial fit is very tight and not clearly a sharp 3/4-gon
            if meanRadialErr < 0.115 && maxRadialErr < 0.28 {
                let aspectDiff = abs(rx - ry) / max(rx, ry)
                if aspectDiff < 0.16 {
                    return .circle(center: center, radius: (rx + ry) * 0.5)
                } else {
                    return .ellipse(center: center, rx: rx, ry: ry)
                }
            }

            // 2b. Check Triangle (3 distinct corners)
            if corners.count == 3 {
                return .triangle(p1: corners[0], p2: corners[1], p3: corners[2])
            }

            // 2c. Check Rectangle / Square (4 corners or high rectangularity)
            if corners.count == 4 || corners.count == 5 {
                let aspectDiff = abs(bbox.width - bbox.height) / max(bbox.width, bbox.height)
                if aspectDiff < 0.12 {
                    let side = (bbox.width + bbox.height) * 0.5
                    let square = CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
                    return .rectangle(rect: square)
                }
                return .rectangle(rect: bbox)
            }

            // Fallback looser ellipse check
            if meanRadialErr < 0.165 {
                let aspectDiff = abs(rx - ry) / max(rx, ry)
                if aspectDiff < 0.16 {
                    return .circle(center: center, radius: (rx + ry) * 0.5)
                } else {
                    return .ellipse(center: center, rx: rx, ry: ry)
                }
            }
        }

        // 3. Check Single-Stroke Arrow (straight main shaft + short backward hook at end)
        if points.count >= 8 && endToEnd >= 40 {
            let splitIndex = Int(Double(points.count) * 0.72)
            let shaftSlice = Array(points[0..<splitIndex])
            if let shaftEnd = shaftSlice.last {
                let shaftLen = hypot(shaftEnd.x - first.x, shaftEnd.y - first.y)
                let shaftMaxDev = shaftSlice.map { distanceFromPoint($0, toSegmentA: first, b: shaftEnd) }.max() ?? 999
                if shaftLen >= 36 && (shaftMaxDev / shaftLen) < 0.10 {
                    let tailDist = hypot(last.x - shaftEnd.x, last.y - shaftEnd.y)
                    if tailDist >= 10 && tailDist <= shaftLen * 0.5 {
                        let snappedTip = snapLineAngle(from: first, to: shaftEnd)
                        let angle = atan2(snappedTip.y - first.y, snappedTip.x - first.x)
                        let headLen = max(14, min(32, shaftLen * 0.18))
                        let wingAngle: CGFloat = 0.52 // ~30 deg
                        let leftWing = CGPoint(
                            x: snappedTip.x - cos(angle - wingAngle) * headLen,
                            y: snappedTip.y - sin(angle - wingAngle) * headLen
                        )
                        let rightWing = CGPoint(
                            x: snappedTip.x - cos(angle + wingAngle) * headLen,
                            y: snappedTip.y - sin(angle + wingAngle) * headLen
                        )
                        return .arrow(start: first, end: snappedTip, headLeft: leftWing, headRight: rightWing)
                    }
                }
            }
        }

        return nil
    }

    // MARK: - Ideal Point Sampling

    private static func sampleIdealPoints(for shape: RecognizedShapeKind) -> [CGPoint] {
        switch shape {
        case .straightLine(let start, let end):
            return interpolateSegment(from: start, to: end, steps: 24)

        case .arrow(let start, let end, let headLeft, let headRight):
            var pts = interpolateSegment(from: start, to: end, steps: 22)
            pts.append(contentsOf: interpolateSegment(from: end, to: headLeft, steps: 8).dropFirst())
            pts.append(contentsOf: interpolateSegment(from: headLeft, to: end, steps: 6).dropFirst())
            pts.append(contentsOf: interpolateSegment(from: end, to: headRight, steps: 8).dropFirst())
            return pts

        case .circle(let center, let radius):
            return sampleEllipse(center: center, rx: radius, ry: radius, steps: 72)

        case .ellipse(let center, let rx, let ry):
            return sampleEllipse(center: center, rx: rx, ry: ry, steps: 72)

        case .triangle(let p1, let p2, let p3):
            var pts = interpolateSegment(from: p1, to: p2, steps: 18)
            pts.append(contentsOf: interpolateSegment(from: p2, to: p3, steps: 18).dropFirst())
            pts.append(contentsOf: interpolateSegment(from: p3, to: p1, steps: 18).dropFirst())
            return pts

        case .rectangle(let rect):
            let tl = CGPoint(x: rect.minX, y: rect.minY)
            let tr = CGPoint(x: rect.maxX, y: rect.minY)
            let br = CGPoint(x: rect.maxX, y: rect.maxY)
            let bl = CGPoint(x: rect.minX, y: rect.maxY)
            var pts = interpolateSegment(from: tl, to: tr, steps: 16)
            pts.append(contentsOf: interpolateSegment(from: tr, to: br, steps: 16).dropFirst())
            pts.append(contentsOf: interpolateSegment(from: br, to: bl, steps: 16).dropFirst())
            pts.append(contentsOf: interpolateSegment(from: bl, to: tl, steps: 16).dropFirst())
            return pts
        }
    }

    private static func sampleEllipse(center: CGPoint, rx: CGFloat, ry: CGFloat, steps: Int) -> [CGPoint] {
        (0...steps).map { i in
            let theta = (CGFloat(i) / CGFloat(steps)) * 2.0 * .pi
            return CGPoint(x: center.x + cos(theta) * rx, y: center.y + sin(theta) * ry)
        }
    }

    private static func interpolateSegment(from a: CGPoint, to b: CGPoint, steps: Int) -> [CGPoint] {
        (0...steps).map { i in
            let t = CGFloat(i) / CGFloat(steps)
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
    }

    // MARK: - Math Utilities

    private static func snapLineAngle(from origin: CGPoint, to end: CGPoint) -> CGPoint {
        let dx = end.x - origin.x
        let dy = end.y - origin.y
        let len = hypot(dx, dy)
        guard len > 1 else { return end }
        let angle = atan2(dy, dx)
        let step = CGFloat.pi / 4.0
        let nearest = round(angle / step) * step
        if abs(angle - nearest) <= (6.0 * .pi / 180.0) {
            return CGPoint(x: origin.x + cos(nearest) * len, y: origin.y + sin(nearest) * len)
        }
        return end
    }

    private static func boundingBox(of points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func polylineLength(_ points: [CGPoint]) -> CGFloat {
        guard points.count >= 2 else { return 0 }
        var total: CGFloat = 0
        for idx in 1..<points.count {
            total += hypot(points[idx].x - points[idx - 1].x, points[idx].y - points[idx - 1].y)
        }
        return total
    }

    private static func distanceFromPoint(_ p: CGPoint, toSegmentA a: CGPoint, b: CGPoint) -> CGFloat {
        let vx = b.x - a.x, vy = b.y - a.y
        let wx = p.x - a.x, wy = p.y - a.y
        let lenSq = vx * vx + vy * vy
        guard lenSq > 0.0001 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, (wx * vx + wy * vy) / lenSq))
        return hypot(p.x - (a.x + t * vx), p.y - (a.y + t * vy))
    }

    /// Iterative stack-based Douglas-Peucker simplification (zero recursion stack overflow or O(N²) array slicing).
    private static func rdpSimplify(_ points: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        let n = points.count
        guard n > 2 else { return points }

        var keep = [Bool](repeating: false, count: n)
        keep[0] = true
        keep[n - 1] = true

        var stack: [(Int, Int)] = [(0, n - 1)]
        while let (startIdx, endIdx) = stack.popLast() {
            guard endIdx - startIdx > 1 else { continue }
            let a = points[startIdx]
            let b = points[endIdx]

            var maxDist: CGFloat = 0
            var maxIndex = startIdx
            for idx in (startIdx + 1)..<endIdx {
                let d = distanceFromPoint(points[idx], toSegmentA: a, b: b)
                if d > maxDist {
                    maxDist = d
                    maxIndex = idx
                }
            }

            if maxDist > epsilon && maxIndex > startIdx && maxIndex < endIdx {
                keep[maxIndex] = true
                stack.append((startIdx, maxIndex))
                stack.append((maxIndex, endIdx))
            }
        }

        var result: [CGPoint] = []
        result.reserveCapacity(n)
        for idx in 0..<n where keep[idx] {
            result.append(points[idx])
        }
        return result
    }

    private static func deduplicateClosedCorners(_ simplified: [CGPoint], minCornerDist: CGFloat) -> [CGPoint] {
        var result: [CGPoint] = []
        for pt in simplified {
            if let last = result.last, hypot(pt.x - last.x, pt.y - last.y) < minCornerDist {
                continue
            }
            result.append(pt)
        }
        if result.count > 1,
           let first = result.first,
           let last = result.last,
           hypot(first.x - last.x, first.y - last.y) < minCornerDist {
            result.removeLast()
        }
        return result
    }
}
