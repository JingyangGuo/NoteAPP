import Foundation
import UIKit
import PencilKit
import PDFKit

public enum PDFExportTapeMode: String, CaseIterable, Identifiable, Sendable {
    case asCurrentlyDisplayed
    case allOpaque
    case hideAllTapes

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .asCurrentlyDisplayed: return "保持当前胶带状态"
        case .allOpaque: return "全部胶带遮挡（复习空白卷）"
        case .hideAllTapes: return "隐藏全部胶带（完整答案版）"
        }
    }
}

public enum PDFExportPageRange: String, CaseIterable, Identifiable, Sendable {
    case allPages
    case currentPageOnly
    case bookmarkedOnly
    case customRange

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .allPages: return "全部页面"
        case .currentPageOnly: return "仅当前页"
        case .bookmarkedOnly: return "仅书签页"
        case .customRange: return "自定义页码"
        }
    }
}

public enum PDFExportQuality: String, CaseIterable, Identifiable, Sendable {
    case standard
    case highPrint

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standard: return "标准分享（2x 清晰 · 体积更小）"
        case .highPrint: return "高清打印（3x 超清 · 最佳细节）"
        }
    }

    public var inkRenderScale: CGFloat {
        switch self {
        case .standard: return 2.0
        case .highPrint: return 3.0
        }
    }
}

public struct PDFExportOptions: Sendable {
    public var tapeMode: PDFExportTapeMode
    public var includePaperTemplate: Bool
    public var includePageNumbersFooter: Bool
    public var embedBookmarkOutline: Bool
    public var quality: PDFExportQuality

    public init(
        tapeMode: PDFExportTapeMode = .asCurrentlyDisplayed,
        includePaperTemplate: Bool = true,
        includePageNumbersFooter: Bool = false,
        embedBookmarkOutline: Bool = true,
        quality: PDFExportQuality = .highPrint
    ) {
        self.tapeMode = tapeMode
        self.includePaperTemplate = includePaperTemplate
        self.includePageNumbersFooter = includePageNumbersFooter
        self.embedBookmarkOutline = embedBookmarkOutline
        self.quality = quality
    }
}

public struct PDFExportResult: Sendable {
    public let fileURL: URL
    public let pageCount: Int
    public let fileSizeBytes: Int64
    public let bookmarkOutlineCount: Int

    public var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }
}

private struct PDFExportPageDescriptor: Sendable {
    let snapshot: PageThumbnailSnapshot
    let isBookmarked: Bool
    let resolvedBookmarkTitle: String
    let pageIndex: Int
}

/// Multi-layer high-resolution PDF exporter (#10 导出标准高清 PDF).
/// Composites vector paper templates / original PDF backgrounds, high-DPI `PKDrawing` ink,
/// top-layer interactive objects (`ImageElement`, `RichTextElement`, `AudioElement`, `StudyTapeItem`),
/// optional page number footers, and native clickable PDF Table-of-Contents bookmarks (`PDFOutline`).
public enum PDFExportService {

    @MainActor
    public static func exportNotebookToPDF(
        notebook: Notebook,
        pages: [NotePage],
        tapeMode: PDFExportTapeMode,
        storage: NoteStorageManager = .shared
    ) throws -> URL {
        let result = try exportNotebook(
            notebook: notebook,
            pages: pages,
            options: PDFExportOptions(tapeMode: tapeMode),
            storage: storage
        )
        return result.fileURL
    }

    @MainActor
    public static func exportNotebook(
        notebook: Notebook,
        pages: [NotePage],
        options: PDFExportOptions,
        storage: NoteStorageManager = .shared
    ) throws -> PDFExportResult {
        let descriptors = extractDescriptors(from: pages)
        return try renderPDFDocument(
            notebookTitle: notebook.title,
            items: descriptors,
            options: options,
            storage: storage
        )
    }

    /// Off-main-thread high-DPI PDF exporter with per-page `autoreleasepool` and per-export PDF caching
    /// so large 3x exports never freeze the UI or trigger iPadOS Jetsam memory spikes.
    @MainActor
    public static func exportNotebookAsync(
        notebook: Notebook,
        pages: [NotePage],
        options: PDFExportOptions,
        storage: NoteStorageManager = .shared
    ) async throws -> PDFExportResult {
        let title = notebook.title
        let descriptors = extractDescriptors(from: pages)
        return try await Task.detached(priority: .userInitiated) {
            try renderPDFDocument(
                notebookTitle: title,
                items: descriptors,
                options: options,
                storage: storage
            )
        }.value
    }

    @MainActor
    private static func extractDescriptors(from pages: [NotePage]) -> [PDFExportPageDescriptor] {
        var result: [PDFExportPageDescriptor] = []
        result.reserveCapacity(pages.count)
        for page in pages where page.deletedAt == nil {
            if let snap = PageThumbnailSnapshot(page: page) {
                result.append(
                    PDFExportPageDescriptor(
                        snapshot: snap,
                        isBookmarked: page.isBookmarked,
                        resolvedBookmarkTitle: page.resolvedBookmarkTitle,
                        pageIndex: page.pageIndex
                    )
                )
            }
        }
        return result
    }

    private static func renderPDFDocument(
        notebookTitle: String,
        items exportItems: [PDFExportPageDescriptor],
        options: PDFExportOptions,
        storage: NoteStorageManager
    ) throws -> PDFExportResult {
        guard !exportItems.isEmpty else {
            throw NoteStorageError.invalidSourceFile(URL(fileURLWithPath: "EmptyNotebook"))
        }

        let sanitizedTitle = notebookTitle
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = (sanitizedTitle.isEmpty ? "NoteApp-Export" : sanitizedTitle) + ".pdf"
        let exportDir = FileManager.default.temporaryDirectory.appendingPathComponent("PDFExports", isDirectory: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
        let outputURL = exportDir.appendingPathComponent(fileName, isDirectory: false)
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }

        let metadata: [String: Any] = [
            kCGPDFContextCreator as String: "NoteApp for iPadOS",
            kCGPDFContextTitle as String: notebookTitle
        ]
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = metadata

        let firstSize = exportItems[0].snapshot.pageSize
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: firstSize), format: format)
        let totalExported = exportItems.count

        // Reuse task-local uncached PDFDocument handles across all pages in this export (O(1) parse per PDF)
        var loadedPDFCache: [String: PDFDocument] = [:]

        try renderer.writePDF(to: outputURL) { pdfContext in
            for (exportIdx, item) in exportItems.enumerated() {
                autoreleasepool {
                    let snapshot = item.snapshot
                    let pageRect = CGRect(origin: .zero, size: snapshot.pageSize)
                    pdfContext.beginPage(withBounds: pageRect, pageInfo: [:])
                    let ctx = pdfContext.cgContext

                    let pdfDoc: PDFDocument? = {
                        guard let pdfName = snapshot.pdfBackgroundFileName else { return nil }
                        let cacheKey = "\(snapshot.notebookID.uuidString)/\(pdfName)"
                        if let cached = loadedPDFCache[cacheKey] {
                            return cached
                        }
                        let loaded = storage.loadUncachedPDFDocument(fileName: pdfName, in: snapshot.notebookID)
                        if let loaded { loadedPDFCache[cacheKey] = loaded }
                        return loaded
                    }()

                    // 1. Vector paper template / custom template / imported PDF background (or clean white page)
                    if options.includePaperTemplate {
                        PaperTemplateRenderer.drawPageBackground(
                            in: ctx,
                            rect: pageRect,
                            template: snapshot.paperTemplate,
                            paperColor: snapshot.paperColor,
                            pdfDocument: pdfDoc,
                            pdfPageIndex: snapshot.pdfBackgroundPageIndex,
                            customTemplateID: snapshot.customTemplateID
                        )
                    } else {
                        ctx.setFillColor(UIColor.white.cgColor)
                        ctx.fill(pageRect)
                    }

                    // 2. High-DPI PencilKit ink layer
                    let drawing = storage.loadDrawing(
                        for: snapshot.pageID,
                        in: snapshot.notebookID,
                        fileName: snapshot.drawingFileName
                    )
                    if !drawing.strokes.isEmpty {
                        let isDarkBackground = options.includePaperTemplate
                            && snapshot.paperColor.isDark
                            && pdfDoc == nil
                            && snapshot.customTemplateID == nil
                        let inkStyle: UIUserInterfaceStyle = isDarkBackground ? .dark : .light
                        let traits = UITraitCollection(userInterfaceStyle: inkStyle)
                        var inkImage: UIImage?
                        traits.performAsCurrent {
                            inkImage = drawing.image(from: pageRect, scale: options.quality.inkRenderScale)
                        }
                        if let inkImage {
                            UIGraphicsPushContext(ctx)
                            inkImage.draw(in: pageRect)
                            UIGraphicsPopContext()
                        }
                    }

                    // 3. Top-layer interactive overlay elements in exact Z-order
                    var overlay = storage.loadOverlayState(
                        for: snapshot.pageID,
                        in: snapshot.notebookID,
                        fileName: snapshot.elementsFileName
                    )
                    switch options.tapeMode {
                    case .asCurrentlyDisplayed:
                        break
                    case .allOpaque:
                        overlay.setAllTapesRevealed(false)
                    case .hideAllTapes:
                        overlay.tapes = []
                    }

                    renderOverlayElementsForPDF(overlay, snapshot: snapshot, storage: storage, in: ctx)

                    // 4. Optional clean page number footer
                    if options.includePageNumbersFooter {
                        drawPageNumberFooter(
                            pageNumber: exportIdx + 1,
                            totalPages: totalExported,
                            isDarkBackground: options.includePaperTemplate
                                && snapshot.paperColor.isDark
                                && pdfDoc == nil
                                && snapshot.customTemplateID == nil,
                            in: pageRect,
                            ctx: ctx
                        )
                    }
                }
            }
        }

        // 5. Embed native clickable PDF Outline bookmarks for all bookmarked pages
        // Load into memory (Data) and write to a sibling temp URL before atomic replacement so PDFKit
        // never overwrites a lazily streamed source file in-place.
        var embeddedBookmarkCount = 0
        if options.embedBookmarkOutline {
            let bookmarkedEntries = exportItems.enumerated().filter { $0.element.isBookmarked }
            if !bookmarkedEntries.isEmpty,
               let rawPDFData = try? Data(contentsOf: outputURL),
               let pdfDocument = PDFDocument(data: rawPDFData) {
                let rootOutline = PDFOutline()
                var candidateCount = 0
                for (exportIndex, item) in bookmarkedEntries {
                    guard let pdfPage = pdfDocument.page(at: exportIndex) else { continue }
                    let child = PDFOutline()
                    child.label = "\(item.resolvedBookmarkTitle) (P\(item.pageIndex + 1))"
                    let topY = pdfPage.bounds(for: .mediaBox).height
                    child.destination = PDFDestination(page: pdfPage, at: CGPoint(x: 0, y: topY))
                    rootOutline.insertChild(child, at: rootOutline.numberOfChildren)
                    candidateCount += 1
                }
                if candidateCount > 0 {
                    pdfDocument.outlineRoot = rootOutline
                    let tempOutlineURL = exportDir.appendingPathComponent("outline-\(UUID().uuidString).pdf", isDirectory: false)
                    defer {
                        if FileManager.default.fileExists(atPath: tempOutlineURL.path) {
                            try? FileManager.default.removeItem(at: tempOutlineURL)
                        }
                    }
                    if pdfDocument.write(to: tempOutlineURL) {
                        do {
                            _ = try FileManager.default.replaceItemAt(outputURL, withItemAt: tempOutlineURL)
                            embeddedBookmarkCount = candidateCount
                        } catch {
                            // Fall back to keeping the intact rendered PDF without outline
                            embeddedBookmarkCount = 0
                        }
                    }
                }
            }
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: outputURL.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        return PDFExportResult(
            fileURL: outputURL,
            pageCount: totalExported,
            fileSizeBytes: fileSize,
            bookmarkOutlineCount: embeddedBookmarkCount
        )
    }

    private static func drawPageNumberFooter(
        pageNumber: Int,
        totalPages: Int,
        isDarkBackground: Bool,
        in pageRect: CGRect,
        ctx: CGContext
    ) {
        let footerText = "\(pageNumber) / \(totalPages)" as NSString
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: (isDarkBackground ? UIColor.white : UIColor.darkGray).withAlphaComponent(0.68),
            .paragraphStyle: paragraph
        ]
        let footerRect = CGRect(x: 24, y: pageRect.height - 26, width: pageRect.width - 48, height: 18)
        UIGraphicsPushContext(ctx)
        footerText.draw(in: footerRect, withAttributes: attrs)
        UIGraphicsPopContext()
    }

    private static func renderOverlayElementsForPDF(
        _ overlayState: PageOverlayState,
        snapshot: PageThumbnailSnapshot,
        storage: NoteStorageManager,
        in ctx: CGContext
    ) {
        for entry in overlayState.orderedEntries {
            switch entry.kind {
            case .image:
                if let item = overlayState.imageElements.first(where: { $0.id == entry.id }),
                   let sourceImage = storage.loadImage(
                       fileName: item.mediaFileName,
                       for: snapshot.pageID,
                       in: snapshot.notebookID
                   ) {
                    let cropped = PageThumbnailGenerator.applyNormalizedCrop(item.cropRectNormalized.cgRect, to: sourceImage)
                    let w = CGFloat(item.transform.size.width * item.transform.scale)
                    let h = CGFloat(item.transform.size.height * item.transform.scale)
                    let localRect = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)

                    ctx.saveGState()
                    ctx.translateBy(x: CGFloat(item.transform.center.x), y: CGFloat(item.transform.center.y))
                    ctx.rotate(by: CGFloat(item.transform.rotationRadians))
                    ctx.setAlpha(CGFloat(item.transform.opacity))
                    let clip = UIBezierPath(roundedRect: localRect, cornerRadius: CGFloat(item.cornerRadius))
                    ctx.addPath(clip.cgPath)
                    ctx.clip()
                    UIGraphicsPushContext(ctx)
                    cropped.draw(in: localRect)
                    UIGraphicsPopContext()
                    ctx.restoreGState()
                }

            case .richText:
                if let item = overlayState.textElements.first(where: { $0.id == entry.id }) {
                    let w = CGFloat(item.transform.size.width * item.transform.scale)
                    let h = CGFloat(item.transform.size.height * item.transform.scale)
                    let localRect = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)

                    ctx.saveGState()
                    ctx.translateBy(x: CGFloat(item.transform.center.x), y: CGFloat(item.transform.center.y))
                    ctx.rotate(by: CGFloat(item.transform.rotationRadians))
                    ctx.setAlpha(CGFloat(item.transform.opacity))

                    let rounded = UIBezierPath(roundedRect: localRect, cornerRadius: CGFloat(item.cornerRadius))
                    if let bgHex = item.backgroundColorHex, !bgHex.isEmpty {
                        ctx.setFillColor(UIColor(hex: bgHex).cgColor)
                        ctx.addPath(rounded.cgPath)
                        ctx.fillPath()
                    }
                    if let borderHex = item.borderColorHex, !borderHex.isEmpty {
                        ctx.setStrokeColor(UIColor(hex: borderHex).cgColor)
                        ctx.setLineWidth(1.2)
                        ctx.addPath(rounded.cgPath)
                        ctx.strokePath()
                    }

                    let inset = CGFloat(item.padding)
                    let textRect = localRect.insetBy(dx: inset, dy: inset)
                    let attributed = item.decodedAttributedString()
                    UIGraphicsPushContext(ctx)
                    attributed.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                    UIGraphicsPopContext()
                    ctx.restoreGState()
                }

            case .studyTape:
                if let tape = overlayState.tapes.first(where: { $0.id == entry.id }) {
                    PageThumbnailGenerator.drawStudyTape(tape, in: ctx)
                }

            case .audio:
                if let item = overlayState.audioElements.first(where: { $0.id == entry.id }) {
                    let w = CGFloat(item.transform.size.width * item.transform.scale)
                    let h = CGFloat(item.transform.size.height * item.transform.scale)
                    let localRect = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)

                    ctx.saveGState()
                    ctx.translateBy(x: CGFloat(item.transform.center.x), y: CGFloat(item.transform.center.y))
                    ctx.rotate(by: CGFloat(item.transform.rotationRadians))
                    let pill = UIBezierPath(roundedRect: localRect, cornerRadius: 12)
                    ctx.setFillColor(UIColor(hex: "#F1F5F9").cgColor)
                    ctx.addPath(pill.cgPath)
                    ctx.fillPath()
                    ctx.setStrokeColor(UIColor(hex: item.accentColorHex).withAlphaComponent(0.55).cgColor)
                    ctx.setLineWidth(1.5)
                    ctx.addPath(pill.cgPath)
                    ctx.strokePath()
                    UIGraphicsPushContext(ctx)
                    let titleAttrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
                        .foregroundColor: UIColor(hex: "#1E293B")
                    ]
                    ("♫ \(item.title) (\(AudioPlayerManager.formatTime(item.durationSeconds)))" as NSString)
                        .draw(in: localRect.insetBy(dx: 14, dy: max(8, (h - 18) / 2)), withAttributes: titleAttrs)
                    UIGraphicsPopContext()
                    ctx.restoreGState()
                }
            }
        }
    }
}
