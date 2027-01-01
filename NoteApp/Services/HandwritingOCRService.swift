import Foundation
import UIKit
import PencilKit
import Vision

/// On-device offline Vision OCR service (#15 手写识别搜索 + 便签式手写识别笔).
/// Supports Simplified Chinese + English with accurate neural handwriting recognition.
public enum HandwritingOCRService {

    /// Maximum bitmap edge rendered for Vision OCR so stray/off-page strokes never trigger an OOM allocation.
    private static let maxOCRBitmapDimension: CGFloat = 2048

    /// Recognizes handwritten text from a `PKDrawing` completely offline via Apple Vision.
    public static func recognizeText(
        from drawing: PKDrawing,
        bounds: CGRect? = nil,
        scale: CGFloat = 2.0
    ) async -> String {
        guard !drawing.strokes.isEmpty else { return "" }

        let rawBounds = bounds ?? drawing.bounds
        guard !rawBounds.isNull, !rawBounds.isInfinite,
              rawBounds.origin.x.isFinite, rawBounds.origin.y.isFinite,
              rawBounds.width.isFinite, rawBounds.height.isFinite else {
            return ""
        }

        let targetBounds = rawBounds.insetBy(dx: -20, dy: -20)
        guard targetBounds.width > 4 && targetBounds.height > 4 else { return "" }

        let longestEdge = max(targetBounds.width, targetBounds.height)
        let effectiveScale = max(0.5, min(scale, maxOCRBitmapDimension / max(1, longestEdge)))

        // Render strokes in crisp light-mode contrast on solid white canvas for maximum Vision OCR accuracy.
        let image: UIImage? = await MainActor.run {
            let traits = UITraitCollection(userInterfaceStyle: .light)
            var rendered: UIImage?
            traits.performAsCurrent {
                let inkImg = drawing.image(from: targetBounds, scale: effectiveScale)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1.0
                format.opaque = true
                let pixelSize = CGSize(
                    width: max(32, min(maxOCRBitmapDimension, round(targetBounds.width * effectiveScale))),
                    height: max(32, min(maxOCRBitmapDimension, round(targetBounds.height * effectiveScale)))
                )
                rendered = UIGraphicsImageRenderer(size: pixelSize, format: format).image { ctx in
                    UIColor.white.setFill()
                    ctx.fill(CGRect(origin: .zero, size: pixelSize))
                    inkImg.draw(in: CGRect(origin: .zero, size: pixelSize))
                }
            }
            return rendered
        }

        guard let cgImage = image?.cgImage else { return "" }
        return await recognizeText(in: cgImage)
    }

    /// Recognizes handwritten text from a `CGImage` off the main thread.
    public static func recognizeText(in cgImage: CGImage) async -> String {
        await Task.detached(priority: .utility) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["zh-Hans", "en-US"]

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
                guard let observations = request.results, !observations.isEmpty else {
                    return ""
                }
                let lines = observations.compactMap { obs -> String? in
                    obs.topCandidates(1).first?.string
                }
                return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                return ""
            }
        }.value
    }

    /// Renders a list of freehand stroke point paths (used by the Scribble-to-Text Pen) and recognizes them offline.
    public static func recognizeScribbleStrokes(_ strokes: [[CGPoint]]) async -> (text: String, boundingRect: CGRect) {
        let flat = strokes.flatMap { $0 }
        guard let first = flat.first else { return ("", .zero) }

        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in flat.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }

        let bbox = CGRect(x: minX, y: minY, width: max(20, maxX - minX), height: max(20, maxY - minY))
        let padded = bbox.insetBy(dx: -24, dy: -24)

        let cgImage: CGImage? = await MainActor.run {
            let longestEdge = max(padded.width, padded.height)
            let scale = max(0.5, min(2.0, maxOCRBitmapDimension / max(1, longestEdge)))
            let renderSize = CGSize(
                width: max(64, min(maxOCRBitmapDimension, round(padded.width * scale))),
                height: max(64, min(maxOCRBitmapDimension, round(padded.height * scale)))
            )
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            let uiImg = UIGraphicsImageRenderer(size: renderSize, format: format).image { rendererCtx in
                let ctx = rendererCtx.cgContext
                ctx.setFillColor(UIColor.white.cgColor)
                ctx.fill(CGRect(origin: .zero, size: renderSize))
                ctx.scaleBy(x: scale, y: scale)
                ctx.translateBy(x: -padded.minX, y: -padded.minY)

                ctx.setStrokeColor(UIColor.black.cgColor)
                ctx.setFillColor(UIColor.black.cgColor)
                ctx.setLineWidth(3.8)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)

                for stroke in strokes where !stroke.isEmpty {
                    if stroke.count == 1 {
                        let p = stroke[0]
                        ctx.fillEllipse(in: CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4))
                    } else {
                        ctx.move(to: stroke[0])
                        for pt in stroke.dropFirst() {
                            ctx.addLine(to: pt)
                        }
                        ctx.strokePath()
                    }
                }
            }
            return uiImg.cgImage
        }

        guard let cgImage else { return ("", bbox) }
        let recognized = await recognizeText(in: cgImage)
        return (recognized, bbox)
    }
}
