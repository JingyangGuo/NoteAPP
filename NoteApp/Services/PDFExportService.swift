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

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .allPages: return "全部页面"
        case .currentPageOnly: return "仅当前页"
        case .bookmarkedOnly: return "仅书签页"
        }
    }
}

/// Multi-layer high-resolution PDF exporter (#10 导出标准高清 PDF).
/// Composites vector paper templates / original PDF backgrounds, high-DPI `PKDrawing` ink,
/// and all top-layer interactive objects (`ImageElement`, `RichTextElement`, `AudioElement`, `StudyTapeItem`).
public enum PDFExportService {

    @MainActor
    public static func exportNotebookToPDF(
        notebook: Notebook,
        pages: [NotePage],
        tapeMode: PDFExportTapeMode,
        storage: NoteStorageManager = .shared
    ) throws -> URL {
        let snapshots = pages.compactMap { PageThumbnailSnapshot(page: $0) }
        guard !snapshots.isEmpty else {
            throw NoteStorageError.invalidSourceFile(URL(fileURLWithPath: "EmptyNotebook"))
        }

        let sanitizedTitle = notebook.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = (sanitizedTitle.isEmpty ? "NoteApp-Export" : sanitizedTitle) + ".pdf"
        let exportDir = FileManager.default.temporaryDirectory.appendingPathComponent("PDFExports", isDirectory: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
        let outputURL = exportDir.appendingPathComponent(fileName, isDirectory: false)

        let metadata: [String: Any] = [
            kCGPDFContextCreator as String: "NoteApp for iPadOS",
            kCGPDFContextTitle as String: notebook.title
        ]
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = metadata

        let firstSize = snapshots[0].pageSize
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: firstSize), format: format)

        try renderer.writePDF(to: outputURL) { pdfContext in
            for snapshot in snapshots {
                let pageRect = CGRect(origin: .zero, size: snapshot.pageSize)
                pdfContext.beginPage(withBounds: pageRect, pageInfo: [:])
                let ctx = pdfContext.cgContext

                let pdfDoc: PDFDocument? = snapshot.pdfBackgroundFileName.flatMap {
                    storage.loadPDFDocument(fileName: $0, in: snapshot.notebookID)
                }

                // 1. Vector paper template / custom template / imported PDF background
                PaperTemplateRenderer.drawPageBackground(
                    in: ctx,
                    rect: pageRect,
                    template: snapshot.paperTemplate,
                    paperColor: snapshot.paperColor,
                    pdfDocument: pdfDoc,
                    pdfPageIndex: snapshot.pdfBackgroundPageIndex,
                    customTemplateID: snapshot.customTemplateID
                )

                // 2. High-DPI PencilKit ink layer (3.0x crisp print quality)
                let drawing = storage.loadDrawing(
                    for: snapshot.pageID,
                    in: snapshot.notebookID,
                    fileName: snapshot.drawingFileName
                )
                if !drawing.strokes.isEmpty {
                    let inkStyle: UIUserInterfaceStyle = (snapshot.paperColor.isDark && pdfDoc == nil && snapshot.customTemplateID == nil) ? .dark : .light
                    let traits = UITraitCollection(userInterfaceStyle: inkStyle)
                    var inkImage: UIImage?
                    traits.performAsCurrent {
                        inkImage = drawing.image(from: pageRect, scale: 3.0)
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
                switch tapeMode {
                case .asCurrentlyDisplayed:
                    break
                case .allOpaque:
                    overlay.setAllTapesRevealed(false)
                case .hideAllTapes:
                    overlay.tapes = []
                }

                renderOverlayElementsForPDF(overlay, snapshot: snapshot, storage: storage, in: ctx)
            }
        }

        return outputURL
    }

    @MainActor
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
