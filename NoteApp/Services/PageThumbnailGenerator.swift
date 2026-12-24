import UIKit
import PencilKit
import PDFKit

/// Thread-safe value snapshot extracted from a SwiftData `NotePage` on `@MainActor`
/// so thumbnail compositing and disk caching never touch SwiftData models off-thread.
public struct PageThumbnailSnapshot: Sendable {
    public let notebookID: UUID
    public let pageID: UUID
    public let pageSize: CGSize
    public let paperTemplate: PaperTemplate
    public let paperColor: PaperColor
    public let drawingFileName: String
    public let elementsFileName: String
    public let thumbnailFileName: String
    public let pdfBackgroundFileName: String?
    public let pdfBackgroundPageIndex: Int?
    public let customTemplateID: String?

    @MainActor
    public init?(page: NotePage) {
        guard let notebookID = page.notebook?.id else { return nil }
        self.notebookID = notebookID
        self.pageID = page.id
        self.pageSize = page.pageSize
        self.paperTemplate = page.paperTemplate
        self.paperColor = page.paperColor
        self.drawingFileName = page.drawingFileName
        self.elementsFileName = page.elementsFileName
        self.thumbnailFileName = page.thumbnailFileName
        self.pdfBackgroundFileName = page.pdfBackgroundFileName
        self.pdfBackgroundPageIndex = page.pdfBackgroundPageIndex
        self.customTemplateID = page.customTemplateID
    }
}

/// Composites a complete miniature page preview combining:
/// 1. Paper template or imported PDF background
/// 2. Bottom `PKDrawing` ink layer (trait-matched to paper lightness)
/// 3. Top interactive layer (Images, Rich Text, Study Tapes, Audio mini-cards) sorted by `zIndex`.
public enum PageThumbnailGenerator {

    /// Generates and persists a fresh thumbnail for `page` using live in-memory `drawing` / `overlayState`
    /// if provided, or loading them from `NoteStorageManager` otherwise.
    @MainActor
    @discardableResult
    public static func generateAndSaveThumbnail(
        for page: NotePage,
        drawing overrideDrawing: PKDrawing? = nil,
        overlayState overrideOverlay: PageOverlayState? = nil,
        maxDimension: CGFloat = 360,
        storage: NoteStorageManager = .shared
    ) -> UIImage? {
        guard let snapshot = PageThumbnailSnapshot(page: page) else { return nil }

        let drawing = overrideDrawing ?? storage.loadDrawing(
            for: snapshot.pageID,
            in: snapshot.notebookID,
            fileName: snapshot.drawingFileName
        )
        let overlay = overrideOverlay ?? storage.loadOverlayState(
            for: snapshot.pageID,
            in: snapshot.notebookID,
            fileName: snapshot.elementsFileName
        )

        let image = compositeThumbnail(
            snapshot: snapshot,
            drawing: drawing,
            overlayState: overlay,
            maxDimension: maxDimension,
            storage: storage
        )

        Task.detached(priority: .utility) {
            try? storage.saveThumbnail(
                image,
                for: snapshot.pageID,
                in: snapshot.notebookID,
                fileName: snapshot.thumbnailFileName
            )
        }

        return image
    }

    /// Loads a cached thumbnail from memory/disk, generating one immediately if missing.
    @MainActor
    public static func loadOrGenerateThumbnail(
        for page: NotePage,
        maxDimension: CGFloat = 360,
        storage: NoteStorageManager = .shared
    ) -> UIImage? {
        guard let notebookID = page.notebook?.id else { return nil }
        if let cached = storage.loadThumbnail(
            for: page.id,
            in: notebookID,
            fileName: page.thumbnailFileName
        ) {
            return cached
        }
        return generateAndSaveThumbnail(for: page, maxDimension: maxDimension, storage: storage)
    }

    /// Composites all page layers into a crisp thumbnail `UIImage`.
    public static func compositeThumbnail(
        snapshot: PageThumbnailSnapshot,
        drawing: PKDrawing,
        overlayState: PageOverlayState,
        maxDimension: CGFloat = 360,
        storage: NoteStorageManager = .shared
    ) -> UIImage {
        let pageSize = snapshot.pageSize
        let longestSide = max(1, max(pageSize.width, pageSize.height))
        let scaleDown = min(1.0, maxDimension / longestSide)
        let targetSize = CGSize(
            width: max(40, round(pageSize.width * scaleDown)),
            height: max(40, round(pageSize.height * scaleDown))
        )

        let pdfDoc: PDFDocument? = {
            guard let pdfName = snapshot.pdfBackgroundFileName else { return nil }
            return storage.loadPDFDocument(fileName: pdfName, in: snapshot.notebookID)
        }()

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { rendererCtx in
            let ctx = rendererCtx.cgContext
            let targetRect = CGRect(origin: .zero, size: targetSize)

            // 1. Background layer (PDF, Custom Imported Template, or Vector Paper Template)
            PaperTemplateRenderer.drawPageBackground(
                in: ctx,
                rect: targetRect,
                template: snapshot.paperTemplate,
                paperColor: snapshot.paperColor,
                pdfDocument: pdfDoc,
                pdfPageIndex: snapshot.pdfBackgroundPageIndex,
                customTemplateID: snapshot.customTemplateID
            )

            // 2. PencilKit ink layer (matched to light/dark paper polarity so dark ink stays visible in Dark Mode)
            if !drawing.strokes.isEmpty {
                let inkStyle: UIUserInterfaceStyle = (snapshot.paperColor.isDark && pdfDoc == nil) ? .dark : .light
                let traits = UITraitCollection(userInterfaceStyle: inkStyle)
                var inkImage: UIImage?
                traits.performAsCurrent {
                    let fullPageRect = CGRect(origin: .zero, size: pageSize)
                    inkImage = drawing.image(from: fullPageRect, scale: max(1.0, scaleDown * 2.0))
                }
                if let inkImage {
                    inkImage.draw(in: targetRect)
                }
            }

            // 3. Top Interactive Overlay Elements in exact Z-order
            guard !overlayState.isEmpty else { return }

            ctx.saveGState()
            ctx.scaleBy(x: targetSize.width / pageSize.width, y: targetSize.height / pageSize.height)

            for entry in overlayState.orderedEntries {
                switch entry.kind {
                case .image:
                    if let item = overlayState.imageElements.first(where: { $0.id == entry.id }) {
                        drawImageElement(item, snapshot: snapshot, storage: storage, in: ctx)
                    }
                case .richText:
                    if let item = overlayState.textElements.first(where: { $0.id == entry.id }) {
                        drawRichTextElement(item, in: ctx)
                    }
                case .audio:
                    if let item = overlayState.audioElements.first(where: { $0.id == entry.id }) {
                        drawAudioElement(item, in: ctx)
                    }
                case .studyTape:
                    if let item = overlayState.tapes.first(where: { $0.id == entry.id }) {
                        drawStudyTape(item, in: ctx)
                    }
                }
            }

            ctx.restoreGState()
        }
    }

    // MARK: - Overlay Element Rendering Helpers

    private static func drawImageElement(
        _ item: ImageElement,
        snapshot: PageThumbnailSnapshot,
        storage: NoteStorageManager,
        in context: CGContext
    ) {
        guard let sourceImage = storage.loadImage(
            fileName: item.mediaFileName,
            for: snapshot.pageID,
            in: snapshot.notebookID
        ) else { return }

        let croppedImage = applyNormalizedCrop(item.cropRectNormalized.cgRect, to: sourceImage)
        let w = CGFloat(item.transform.size.width * item.transform.scale)
        let h = CGFloat(item.transform.size.height * item.transform.scale)
        let localRect = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)

        context.saveGState()
        context.translateBy(x: CGFloat(item.transform.center.x), y: CGFloat(item.transform.center.y))
        context.rotate(by: CGFloat(item.transform.rotationRadians))
        context.setAlpha(CGFloat(item.transform.opacity))

        let clipPath = UIBezierPath(roundedRect: localRect, cornerRadius: CGFloat(item.cornerRadius))
        context.addPath(clipPath.cgPath)
        context.clip()

        UIGraphicsPushContext(context)
        croppedImage.draw(in: localRect)
        UIGraphicsPopContext()

        context.restoreGState()
    }

    private static func drawRichTextElement(_ item: RichTextElement, in context: CGContext) {
        let w = CGFloat(item.transform.size.width * item.transform.scale)
        let h = CGFloat(item.transform.size.height * item.transform.scale)
        let localRect = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)

        context.saveGState()
        context.translateBy(x: CGFloat(item.transform.center.x), y: CGFloat(item.transform.center.y))
        context.rotate(by: CGFloat(item.transform.rotationRadians))
        context.setAlpha(CGFloat(item.transform.opacity))

        let roundedPath = UIBezierPath(roundedRect: localRect, cornerRadius: CGFloat(item.cornerRadius))
        if let bgHex = item.backgroundColorHex, !bgHex.isEmpty {
            context.setFillColor(UIColor(hex: bgHex).cgColor)
            context.addPath(roundedPath.cgPath)
            context.fillPath()
        }
        if let borderHex = item.borderColorHex, !borderHex.isEmpty {
            context.setStrokeColor(UIColor(hex: borderHex).cgColor)
            context.setLineWidth(1.5)
            context.addPath(roundedPath.cgPath)
            context.strokePath()
        }

        let inset = CGFloat(item.padding)
        let textRect = localRect.insetBy(dx: inset, dy: inset)
        let attributed = item.decodedAttributedString()

        UIGraphicsPushContext(context)
        attributed.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        UIGraphicsPopContext()

        context.restoreGState()
    }

    private static func drawAudioElement(_ item: AudioElement, in context: CGContext) {
        let w = CGFloat(item.transform.size.width * item.transform.scale)
        let h = CGFloat(item.transform.size.height * item.transform.scale)
        let localRect = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)

        context.saveGState()
        context.translateBy(x: CGFloat(item.transform.center.x), y: CGFloat(item.transform.center.y))
        context.rotate(by: CGFloat(item.transform.rotationRadians))
        context.setAlpha(CGFloat(item.transform.opacity))

        let pill = UIBezierPath(roundedRect: localRect, cornerRadius: 14)
        context.setFillColor(UIColor.secondarySystemBackground.cgColor)
        context.addPath(pill.cgPath)
        context.fillPath()

        let accent = UIColor(hex: item.accentColorHex)
        context.setStrokeColor(accent.withAlphaComponent(0.6).cgColor)
        context.setLineWidth(2)
        context.addPath(pill.cgPath)
        context.strokePath()

        // Play circle indicator
        let circleSize = min(h * 0.62, 34)
        let circleRect = CGRect(
            x: localRect.minX + 12,
            y: localRect.midY - circleSize / 2,
            width: circleSize,
            height: circleSize
        )
        context.setFillColor(accent.cgColor)
        context.fillEllipse(in: circleRect)

        // Title label
        UIGraphicsPushContext(context)
        let titleRect = CGRect(
            x: circleRect.maxX + 10,
            y: localRect.midY - 10,
            width: max(20, localRect.width - circleSize - 32),
            height: 20
        )
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: UIColor.label
        ]
        (item.title as NSString).draw(in: titleRect, withAttributes: attrs)
        UIGraphicsPopContext()

        context.restoreGState()
    }

    /// Reusable CoreGraphics Study Tape stroke & pattern painter (shared by thumbnails and live overlay).
    public static func drawStudyTape(_ tape: StudyTapeItem, in context: CGContext) {
        guard !tape.points.isEmpty else { return }

        context.saveGState()
        defer { context.restoreGState() }

        let path = buildTapeCGPath(for: tape)
        let baseColor = UIColor(hex: tape.colorHex)
        let tapeWidth = CGFloat(tape.width)

        context.setAlpha(CGFloat(tape.displayOpacity))

        // Create stroked outline so patterns can be clipped inside the tape body cleanly.
        let strokedPath = path.copy(
            strokingWithWidth: tapeWidth,
            lineCap: tape.mode == .straightLine ? .butt : .round,
            lineJoin: .round,
            miterLimit: 4
        )

        context.addPath(strokedPath)
        context.clip()

        let bounds = strokedPath.boundingBoxOfPath.insetBy(dx: -4, dy: -4)
        context.setFillColor(baseColor.cgColor)
        context.fill(bounds)

        drawTapePattern(tape.pattern, baseColor: baseColor, in: bounds, rollAngle: tape.points.first?.rollAngle ?? 0, context: context)

        // Crisp subtle edge highlight so stacked tapes stay visually distinct
        context.setStrokeColor(UIColor.black.withAlphaComponent(0.12).cgColor)
        context.setLineWidth(1.2)
        context.addPath(strokedPath)
        context.strokePath()
    }

    public static func buildTapeCGPath(for tape: StudyTapeItem) -> CGPath {
        let path = CGMutablePath()
        guard let first = tape.points.first else { return path }

        if tape.points.count == 1 {
            let p = first.cgPoint
            path.move(to: CGPoint(x: p.x - 1, y: p.y))
            path.addLine(to: CGPoint(x: p.x + 1, y: p.y))
            return path
        }

        path.move(to: first.cgPoint)
        if tape.mode == .straightLine, let last = tape.points.last {
            path.addLine(to: last.cgPoint)
        } else {
            for idx in 1..<tape.points.count {
                let prev = tape.points[idx - 1].cgPoint
                let curr = tape.points[idx].cgPoint
                let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
                path.addQuadCurve(to: mid, control: prev)
            }
            if let last = tape.points.last {
                path.addLine(to: last.cgPoint)
            }
        }
        return path
    }

    private static func drawTapePattern(
        _ pattern: TapePattern,
        baseColor: UIColor,
        in bounds: CGRect,
        rollAngle: Double,
        context: CGContext
    ) {
        guard pattern != .solid else { return }

        context.saveGState()
        defer { context.restoreGState() }

        let patternColor = UIColor.white.withAlphaComponent(0.32)
        context.setStrokeColor(patternColor.cgColor)
        context.setFillColor(patternColor.cgColor)

        switch pattern {
        case .solid:
            break

        case .diagonalStripes:
            context.setLineWidth(4.0)
            let spacing: CGFloat = 14
            let diagonal = hypot(bounds.width, bounds.height)
            context.translateBy(x: bounds.midX, y: bounds.midY)
            context.rotate(by: CGFloat.pi / 4 + CGFloat(rollAngle) * 0.25)
            var x = -diagonal
            while x <= diagonal {
                context.move(to: CGPoint(x: x, y: -diagonal))
                context.addLine(to: CGPoint(x: x, y: diagonal))
                x += spacing
            }
            context.strokePath()

        case .dots:
            let spacing: CGFloat = 12
            let radius: CGFloat = 2.4
            var y = bounds.minY
            var rowIndex = 0
            while y <= bounds.maxY {
                let xOffset: CGFloat = (rowIndex % 2 == 0) ? 0 : spacing * 0.5
                var x = bounds.minX - spacing + xOffset
                while x <= bounds.maxX + spacing {
                    context.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                    x += spacing
                }
                y += spacing
                rowIndex += 1
            }

        case .washiGrid:
            context.setLineWidth(1.4)
            let spacing: CGFloat = 12
            var x = bounds.minX
            while x <= bounds.maxX {
                context.move(to: CGPoint(x: x, y: bounds.minY))
                context.addLine(to: CGPoint(x: x, y: bounds.maxY))
                x += spacing
            }
            var y = bounds.minY
            while y <= bounds.maxY {
                context.move(to: CGPoint(x: bounds.minX, y: y))
                context.addLine(to: CGPoint(x: bounds.maxX, y: y))
                y += spacing
            }
            context.strokePath()

        case .crosshatch:
            context.setLineWidth(1.8)
            let spacing: CGFloat = 14
            let diagonal = hypot(bounds.width, bounds.height)
            context.translateBy(x: bounds.midX, y: bounds.midY)
            for angle in [CGFloat.pi / 4, -CGFloat.pi / 4] {
                context.saveGState()
                context.rotate(by: angle)
                var x = -diagonal
                while x <= diagonal {
                    context.move(to: CGPoint(x: x, y: -diagonal))
                    context.addLine(to: CGPoint(x: x, y: diagonal))
                    x += spacing
                }
                context.strokePath()
                context.restoreGState()
            }

        case .stars:
            let spacing: CGFloat = 18
            var y = bounds.minY + 6
            var row = 0
            while y <= bounds.maxY {
                let shift: CGFloat = (row % 2 == 0) ? 0 : spacing * 0.5
                var x = bounds.minX + shift
                while x <= bounds.maxX {
                    drawTinyDiamondStar(at: CGPoint(x: x, y: y), radius: 3.8, in: context)
                    x += spacing
                }
                y += spacing
                row += 1
            }
        }
    }

    private static func drawTinyDiamondStar(at center: CGPoint, radius: CGFloat, in context: CGContext) {
        let inner = radius * 0.35
        context.beginPath()
        context.move(to: CGPoint(x: center.x, y: center.y - radius))
        context.addLine(to: CGPoint(x: center.x + inner, y: center.y - inner))
        context.addLine(to: CGPoint(x: center.x + radius, y: center.y))
        context.addLine(to: CGPoint(x: center.x + inner, y: center.y + inner))
        context.addLine(to: CGPoint(x: center.x, y: center.y + radius))
        context.addLine(to: CGPoint(x: center.x - inner, y: center.y + inner))
        context.addLine(to: CGPoint(x: center.x - radius, y: center.y))
        context.addLine(to: CGPoint(x: center.x - inner, y: center.y - inner))
        context.closePath()
        context.fillPath()
    }

    /// Crops a `UIImage` using a normalized `[0,1]x[0,1]` rectangle cleanly.
    public static func applyNormalizedCrop(_ normalizedRect: CGRect, to image: UIImage) -> UIImage {
        let clampedX = max(0, min(0.95, normalizedRect.origin.x))
        let clampedY = max(0, min(0.95, normalizedRect.origin.y))
        let clampedW = max(0.05, min(1.0 - clampedX, normalizedRect.size.width))
        let clampedH = max(0.05, min(1.0 - clampedY, normalizedRect.size.height))

        if clampedX <= 0.001 && clampedY <= 0.001 && clampedW >= 0.999 && clampedH >= 0.999 {
            return image
        }

        guard let cgImage = image.cgImage else { return image }
        let pixelRect = CGRect(
            x: clampedX * CGFloat(cgImage.width),
            y: clampedY * CGFloat(cgImage.height),
            width: clampedW * CGFloat(cgImage.width),
            height: clampedH * CGFloat(cgImage.height)
        ).integral

        guard let cropped = cgImage.cropping(to: pixelRect) else { return image }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }
}
