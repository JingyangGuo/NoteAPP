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

        // Populate RAM cache synchronously BEFORE dispatching disk write so immediate reads
        // never race against an older `thumb.png` on disk.
        let bucket = Int(round(maxDimension))
        storage.cacheThumbnailInMemory(
            image,
            for: snapshot.pageID,
            in: snapshot.notebookID,
            fileName: snapshot.thumbnailFileName,
            resolutionBucket: bucket
        )
        if maxDimension <= 480 {
            storage.cacheThumbnailInMemory(
                image,
                for: snapshot.pageID,
                in: snapshot.notebookID,
                fileName: snapshot.thumbnailFileName
            )
            Task.detached(priority: .utility) {
                try? storage.saveThumbnail(
                    image,
                    for: snapshot.pageID,
                    in: snapshot.notebookID,
                    fileName: snapshot.thumbnailFileName
                )
            }
        }

        return image
    }

    /// Schedules off-main-thread thumbnail generation & disk caching without hitching the UI
    /// (ideal for newly created, duplicated, or batch-transferred pages).
    @MainActor
    public static func generateAndSaveThumbnailInBackground(
        for page: NotePage,
        maxDimension: CGFloat = 360,
        storage: NoteStorageManager = .shared
    ) {
        guard let snapshot = PageThumbnailSnapshot(page: page) else { return }
        Task.detached(priority: .utility) {
            let drawing = storage.loadDrawing(
                for: snapshot.pageID,
                in: snapshot.notebookID,
                fileName: snapshot.drawingFileName
            )
            let overlay = storage.loadOverlayState(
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
            try? storage.saveThumbnail(
                image,
                for: snapshot.pageID,
                in: snapshot.notebookID,
                fileName: snapshot.thumbnailFileName
            )
        }
    }

    /// Loads a cached thumbnail from memory/disk, generating one immediately if missing
    /// or if the caller requests a higher resolution (e.g., 1100/1200pt for continuous/spread views)
    /// than the compact 360pt disk thumbnail.
    @MainActor
    public static func loadOrGenerateThumbnail(
        for page: NotePage,
        maxDimension: CGFloat = 360,
        storage: NoteStorageManager = .shared
    ) -> UIImage? {
        guard let snapshot = PageThumbnailSnapshot(page: page) else { return nil }
        let bucket = Int(round(maxDimension))

        if let bucketCached = storage.cachedThumbnailInMemory(
            for: snapshot.pageID,
            in: snapshot.notebookID,
            fileName: snapshot.thumbnailFileName,
            resolutionBucket: bucket
        ) {
            return bucketCached
        }

        let neededMinSide = min(maxDimension, max(snapshot.pageSize.width, snapshot.pageSize.height)) * 0.82
        if maxDimension <= 480,
           let diskOrMem = storage.loadThumbnail(
               for: snapshot.pageID,
               in: snapshot.notebookID,
               fileName: snapshot.thumbnailFileName
           ),
           max(diskOrMem.size.width, diskOrMem.size.height) >= neededMinSide {
            return diskOrMem
        }

        return generateAndSaveThumbnail(for: page, maxDimension: maxDimension, storage: storage)
    }

    /// Async off-main-thread thumbnail loader for smooth 120Hz scrolling in sidebars and bookmark lists.
    /// Fast-paths instant in-memory cache hits on `@MainActor`, and performs disk decoding / compositing
    /// inside a cooperatively cancellable detached task on cache misses.
    @MainActor
    public static func loadOrGenerateThumbnailAsync(
        for page: NotePage,
        maxDimension: CGFloat = 360,
        storage: NoteStorageManager = .shared
    ) async -> UIImage? {
        guard let snapshot = PageThumbnailSnapshot(page: page) else { return nil }
        let bucket = Int(round(maxDimension))

        if let bucketCached = storage.cachedThumbnailInMemory(
            for: snapshot.pageID,
            in: snapshot.notebookID,
            fileName: snapshot.thumbnailFileName,
            resolutionBucket: bucket
        ) {
            return bucketCached
        }

        let neededMinSide = min(maxDimension, max(snapshot.pageSize.width, snapshot.pageSize.height)) * 0.82
        if maxDimension <= 480,
           let memCached = storage.cachedThumbnailInMemory(
               for: snapshot.pageID,
               in: snapshot.notebookID,
               fileName: snapshot.thumbnailFileName
           ),
           max(memCached.size.width, memCached.size.height) >= neededMinSide {
            return memCached
        }

        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            if Task.isCancelled { return nil }
            if maxDimension <= 480,
               let diskCached = storage.loadThumbnail(
                   for: snapshot.pageID,
                   in: snapshot.notebookID,
                   fileName: snapshot.thumbnailFileName
               ),
               max(diskCached.size.width, diskCached.size.height) >= neededMinSide {
                storage.cacheThumbnailInMemory(
                    diskCached,
                    for: snapshot.pageID,
                    in: snapshot.notebookID,
                    fileName: snapshot.thumbnailFileName,
                    resolutionBucket: bucket
                )
                return diskCached
            }
            if Task.isCancelled { return nil }

            let drawing = storage.loadDrawing(
                for: snapshot.pageID,
                in: snapshot.notebookID,
                fileName: snapshot.drawingFileName
            )
            let overlay = storage.loadOverlayState(
                for: snapshot.pageID,
                in: snapshot.notebookID,
                fileName: snapshot.elementsFileName
            )
            if Task.isCancelled { return nil }

            let rendered = compositeThumbnail(
                snapshot: snapshot,
                drawing: drawing,
                overlayState: overlay,
                maxDimension: maxDimension,
                storage: storage
            )
            storage.cacheThumbnailInMemory(
                rendered,
                for: snapshot.pageID,
                in: snapshot.notebookID,
                fileName: snapshot.thumbnailFileName,
                resolutionBucket: bucket
            )
            if maxDimension <= 480 {
                try? storage.saveThumbnail(
                    rendered,
                    for: snapshot.pageID,
                    in: snapshot.notebookID,
                    fileName: snapshot.thumbnailFileName
                )
            }
            return rendered
        }.value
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
            return storage.loadUncachedPDFDocument(fileName: pdfName, in: snapshot.notebookID)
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
                let inkStyle: UIUserInterfaceStyle = (
                    snapshot.paperColor.isDark
                        && pdfDoc == nil
                        && snapshot.customTemplateID == nil
                ) ? .dark : .light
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
            ctx.scaleBy(
                x: targetSize.width / max(1, pageSize.width),
                y: targetSize.height / max(1, pageSize.height)
            )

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
        context.setFillColor(UIColor(hex: "#F1F5F9").cgColor)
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
            .foregroundColor: UIColor(hex: "#1E293B")
        ]
        (item.title as NSString).draw(in: titleRect, withAttributes: attrs)
        UIGraphicsPopContext()

        context.restoreGState()
    }

    /// Reusable CoreGraphics Study Tape stroke & pattern painter (shared by thumbnails and live overlay).
    public static func drawStudyTape(_ tape: StudyTapeItem, in context: CGContext) {
        let validPoints = tape.points.filter { $0.x.isFinite && $0.y.isFinite }
        guard !validPoints.isEmpty else { return }

        var safeTape = tape
        safeTape.points = validPoints

        context.saveGState()
        defer { context.restoreGState() }

        let path = buildTapeCGPath(for: safeTape)
        let baseColor = UIColor(hex: safeTape.colorHex)
        let tapeWidth = max(1, min(200, CGFloat(safeTape.width.isFinite ? safeTape.width : 30)))

        context.setAlpha(CGFloat(safeTape.displayOpacity))

        // Create stroked outline so patterns can be clipped inside the tape body cleanly.
        let strokedPath = path.copy(
            strokingWithWidth: tapeWidth,
            lineCap: safeTape.mode == .straightLine ? .butt : .round,
            lineJoin: .round,
            miterLimit: 4
        )

        let rawBounds = strokedPath.boundingBoxOfPath
        guard !rawBounds.isNull,
              !rawBounds.isInfinite,
              rawBounds.origin.x.isFinite,
              rawBounds.origin.y.isFinite,
              rawBounds.width.isFinite,
              rawBounds.height.isFinite,
              rawBounds.width > 0,
              rawBounds.height > 0,
              rawBounds.width < 20_000,
              rawBounds.height < 20_000 else {
            return
        }

        context.addPath(strokedPath)
        context.clip()

        let bounds = rawBounds.insetBy(dx: -4, dy: -4)
        context.setFillColor(baseColor.cgColor)
        context.fill(bounds)

        let safeRoll = safeTape.points.first?.rollAngle ?? 0
        drawTapePattern(
            safeTape.pattern,
            baseColor: baseColor,
            in: bounds,
            rollAngle: safeRoll.isFinite ? safeRoll : 0,
            context: context
        )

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

    /// Crops a `UIImage` using a normalized `[0,1]x[0,1]` rectangle cleanly,
    /// normalizing non-`.up` EXIF orientations first so cropped pixels match display orientation.
    public static func applyNormalizedCrop(_ normalizedRect: CGRect, to image: UIImage) -> UIImage {
        let clampedX = max(0, min(0.95, normalizedRect.origin.x))
        let clampedY = max(0, min(0.95, normalizedRect.origin.y))
        let clampedW = max(0.05, min(1.0 - clampedX, normalizedRect.size.width))
        let clampedH = max(0.05, min(1.0 - clampedY, normalizedRect.size.height))

        if clampedX <= 0.001 && clampedY <= 0.001 && clampedW >= 0.999 && clampedH >= 0.999 {
            return image
        }

        let uprightImage: UIImage
        if image.imageOrientation != .up, image.size.width > 0, image.size.height > 0 {
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = image.scale
            uprightImage = UIGraphicsImageRenderer(size: image.size, format: fmt).image { _ in
                image.draw(in: CGRect(origin: .zero, size: image.size))
            }
        } else {
            uprightImage = image
        }

        guard let cgImage = uprightImage.cgImage else { return uprightImage }
        let pixelRect = CGRect(
            x: clampedX * CGFloat(cgImage.width),
            y: clampedY * CGFloat(cgImage.height),
            width: clampedW * CGFloat(cgImage.width),
            height: clampedH * CGFloat(cgImage.height)
        ).integral

        guard pixelRect.width >= 1, pixelRect.height >= 1,
              let cropped = cgImage.cropping(to: pixelRect) else {
            return uprightImage
        }
        return UIImage(cgImage: cropped, scale: uprightImage.scale, orientation: .up)
    }
}
