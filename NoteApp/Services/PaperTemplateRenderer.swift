import UIKit
import PDFKit
import SwiftUI

/// High-precision CoreGraphics rendering engine for paper templates and PDF page backgrounds.
/// All drawing routines operate directly in vector `CGContext` space so pages stay razor sharp at any zoom level.
public enum PaperTemplateRenderer {

    // MARK: - CoreGraphics Vector Drawing

    /// Draws the complete page background (PDF background, imported custom template, or vector paper template).
    public static func drawPageBackground(
        in context: CGContext,
        rect: CGRect,
        template: PaperTemplate,
        paperColor: PaperColor,
        pdfDocument: PDFDocument? = nil,
        pdfPageIndex: Int? = nil,
        customTemplateID: String? = nil
    ) {
        if let pdfDocument,
           let pdfPageIndex,
           pdfPageIndex >= 0,
           pdfPageIndex < pdfDocument.pageCount,
           let pdfPage = pdfDocument.page(at: pdfPageIndex) {
            drawPDFPage(pdfPage, in: context, rect: rect)
            return
        }

        if let customTemplateID,
           !customTemplateID.isEmpty,
           CustomTemplateManager.drawCustomTemplateByID(customTemplateID, in: context, rect: rect) {
            return
        }

        drawPaperTemplate(template, paperColor: paperColor, in: context, rect: rect)
    }

    /// Draws a `PDFPage` properly oriented and aspect-fitted into a UIKit-flipped (top-left origin) `CGContext`.
    public static func drawPDFPage(_ pdfPage: PDFPage, in context: CGContext, rect: CGRect) {
        context.saveGState()
        defer { context.restoreGState() }

        // PDF pages often have transparent backgrounds; render over crisp white paper.
        context.setFillColor(UIColor.white.cgColor)
        context.fill(rect)
        context.clip(to: rect)

        // Flip UIKit top-left coordinates to PDF bottom-left coordinates.
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1.0, y: -1.0)

        let localRect = CGRect(origin: .zero, size: rect.size)
        context.interpolationQuality = .high

        if let cgPage = pdfPage.pageRef {
            let transform = cgPage.getDrawingTransform(
                .cropBox,
                rect: localRect,
                rotate: 0,
                preserveAspectRatio: true
            )
            context.concatenate(transform)
            context.drawPDFPage(cgPage)
        } else {
            let pageBounds = pdfPage.bounds(for: .cropBox)
            if pageBounds.width > 0 && pageBounds.height > 0 {
                let scale = min(localRect.width / pageBounds.width, localRect.height / pageBounds.height)
                let offsetX = (localRect.width - pageBounds.width * scale) * 0.5
                let offsetY = (localRect.height - pageBounds.height * scale) * 0.5
                context.translateBy(x: offsetX, y: offsetY)
                context.scaleBy(x: scale, y: scale)
            }
            pdfPage.draw(with: .cropBox, to: context)
        }
    }

    /// Draws any of the 5 built-in stationery paper templates directly with vector precision.
    public static func drawPaperTemplate(
        _ template: PaperTemplate,
        paperColor: PaperColor,
        in context: CGContext,
        rect: CGRect
    ) {
        context.saveGState()
        defer { context.restoreGState() }

        let bgColor = UIColor(hex: paperColor.backgroundHex)
        let primaryLineColor = UIColor(hex: paperColor.primaryLineHex)
        let secondaryLineColor = UIColor(hex: paperColor.secondaryLineHex)
        let accentLineColor = UIColor(hex: paperColor.accentLineHex)

        context.setFillColor(bgColor.cgColor)
        context.fill(rect)
        context.clip(to: rect)

        // Scale spacing proportionally to canvas width (reference width 820pt).
        let scaleFactor = max(0.25, rect.width / 820.0)

        switch template {
        case .blank:
            drawBlankPaper(in: context, rect: rect, secondaryLineColor: secondaryLineColor, scaleFactor: scaleFactor)

        case .ruled:
            drawRuledPaper(
                in: context,
                rect: rect,
                primaryLineColor: primaryLineColor,
                accentLineColor: accentLineColor,
                scaleFactor: scaleFactor
            )

        case .grid:
            drawGridPaper(
                in: context,
                rect: rect,
                primaryLineColor: primaryLineColor,
                secondaryLineColor: secondaryLineColor,
                scaleFactor: scaleFactor
            )

        case .dotted:
            drawDottedPaper(
                in: context,
                rect: rect,
                primaryLineColor: primaryLineColor,
                scaleFactor: scaleFactor
            )

        case .cornell:
            drawCornellPaper(
                in: context,
                rect: rect,
                primaryLineColor: primaryLineColor,
                secondaryLineColor: secondaryLineColor,
                accentLineColor: accentLineColor,
                scaleFactor: scaleFactor
            )
        }
    }

    // MARK: - Individual Template Routines

    private static func drawBlankPaper(
        in context: CGContext,
        rect: CGRect,
        secondaryLineColor: UIColor,
        scaleFactor: CGFloat
    ) {
        // Subtle perimeter framing hairline for tactile page clarity.
        let inset = 1.0 * scaleFactor
        context.setStrokeColor(secondaryLineColor.withAlphaComponent(0.35).cgColor)
        context.setLineWidth(max(0.5, 1.0 * scaleFactor))
        context.stroke(rect.insetBy(dx: inset, dy: inset))
    }

    private static func drawRuledPaper(
        in context: CGContext,
        rect: CGRect,
        primaryLineColor: UIColor,
        accentLineColor: UIColor,
        scaleFactor: CGFloat
    ) {
        let topMargin = 88.0 * scaleFactor
        let bottomMargin = 48.0 * scaleFactor
        let horizontalInset = 32.0 * scaleFactor
        let lineSpacing = 32.0 * scaleFactor
        let leftMarginRuleX = rect.minX + 86.0 * scaleFactor

        // Horizontal ruling lines
        context.setStrokeColor(primaryLineColor.cgColor)
        context.setLineWidth(max(0.5, 1.0 * scaleFactor))

        var y = rect.minY + topMargin
        let maxY = rect.maxY - bottomMargin
        while y <= maxY {
            context.move(to: CGPoint(x: rect.minX + horizontalInset, y: y))
            context.addLine(to: CGPoint(x: rect.maxX - horizontalInset, y: y))
            y += lineSpacing
        }
        context.strokePath()

        // Top header double hairline
        let headerY = rect.minY + topMargin - 6.0 * scaleFactor
        context.setStrokeColor(primaryLineColor.withAlphaComponent(0.85).cgColor)
        context.setLineWidth(max(0.6, 1.4 * scaleFactor))
        context.move(to: CGPoint(x: rect.minX + horizontalInset, y: headerY))
        context.addLine(to: CGPoint(x: rect.maxX - horizontalInset, y: headerY))
        context.strokePath()

        // Vertical left margin accent rule
        context.setStrokeColor(accentLineColor.withAlphaComponent(0.55).cgColor)
        context.setLineWidth(max(0.5, 1.15 * scaleFactor))
        context.move(to: CGPoint(x: leftMarginRuleX, y: rect.minY + 18.0 * scaleFactor))
        context.addLine(to: CGPoint(x: leftMarginRuleX, y: rect.maxY - 18.0 * scaleFactor))
        context.strokePath()
    }

    private static func drawGridPaper(
        in context: CGContext,
        rect: CGRect,
        primaryLineColor: UIColor,
        secondaryLineColor: UIColor,
        scaleFactor: CGFloat
    ) {
        let step = 24.0 * scaleFactor
        let margin = 24.0 * scaleFactor
        let gridRect = rect.insetBy(dx: margin, dy: margin)

        // Minor grid lines
        context.setStrokeColor(secondaryLineColor.cgColor)
        context.setLineWidth(max(0.4, 0.75 * scaleFactor))

        var col = 0
        var x = gridRect.minX
        while x <= gridRect.maxX + 0.5 {
            if col % 5 != 0 {
                context.move(to: CGPoint(x: x, y: gridRect.minY))
                context.addLine(to: CGPoint(x: x, y: gridRect.maxY))
            }
            x += step
            col += 1
        }

        var row = 0
        var y = gridRect.minY
        while y <= gridRect.maxY + 0.5 {
            if row % 5 != 0 {
                context.move(to: CGPoint(x: gridRect.minX, y: y))
                context.addLine(to: CGPoint(x: gridRect.maxX, y: y))
            }
            y += step
            row += 1
        }
        context.strokePath()

        // Major grid lines (every 5 cells)
        context.setStrokeColor(primaryLineColor.cgColor)
        context.setLineWidth(max(0.6, 1.1 * scaleFactor))

        col = 0
        x = gridRect.minX
        while x <= gridRect.maxX + 0.5 {
            if col % 5 == 0 {
                context.move(to: CGPoint(x: x, y: gridRect.minY))
                context.addLine(to: CGPoint(x: x, y: gridRect.maxY))
            }
            x += step
            col += 1
        }

        row = 0
        y = gridRect.minY
        while y <= gridRect.maxY + 0.5 {
            if row % 5 == 0 {
                context.move(to: CGPoint(x: gridRect.minX, y: y))
                context.addLine(to: CGPoint(x: gridRect.maxX, y: y))
            }
            y += step
            row += 1
        }
        context.strokePath()
    }

    private static func drawDottedPaper(
        in context: CGContext,
        rect: CGRect,
        primaryLineColor: UIColor,
        scaleFactor: CGFloat
    ) {
        let step = 24.0 * scaleFactor
        let margin = 32.0 * scaleFactor
        let dotRadius = max(0.75, 1.45 * scaleFactor)

        context.setFillColor(primaryLineColor.cgColor)

        var y = rect.minY + margin
        while y <= rect.maxY - margin + 0.5 {
            var x = rect.minX + margin
            while x <= rect.maxX - margin + 0.5 {
                let dotRect = CGRect(
                    x: x - dotRadius,
                    y: y - dotRadius,
                    width: dotRadius * 2,
                    height: dotRadius * 2
                )
                context.fillEllipse(in: dotRect)
                x += step
            }
            y += step
        }
    }

    private static func drawCornellPaper(
        in context: CGContext,
        rect: CGRect,
        primaryLineColor: UIColor,
        secondaryLineColor: UIColor,
        accentLineColor: UIColor,
        scaleFactor: CGFloat
    ) {
        let horizontalMargin = 32.0 * scaleFactor
        let topHeaderBottomY = rect.minY + 112.0 * scaleFactor
        let summaryTopY = rect.maxY - max(150.0 * scaleFactor, rect.height * 0.17)
        let cueColumnX = rect.minX + max(180.0 * scaleFactor, rect.width * 0.28)
        let lineSpacing = 30.0 * scaleFactor

        // 1. Subtle ruling lines inside Main Notes column (right of cueColumnX)
        context.setStrokeColor(secondaryLineColor.cgColor)
        context.setLineWidth(max(0.5, 0.9 * scaleFactor))

        var y = topHeaderBottomY + lineSpacing
        while y < summaryTopY - 8.0 * scaleFactor {
            context.move(to: CGPoint(x: cueColumnX + 12.0 * scaleFactor, y: y))
            context.addLine(to: CGPoint(x: rect.maxX - horizontalMargin, y: y))
            y += lineSpacing
        }

        // Ruling lines inside Bottom Summary section
        var summaryY = summaryTopY + 34.0 * scaleFactor
        while summaryY < rect.maxY - 24.0 * scaleFactor {
            context.move(to: CGPoint(x: rect.minX + horizontalMargin, y: summaryY))
            context.addLine(to: CGPoint(x: rect.maxX - horizontalMargin, y: summaryY))
            summaryY += lineSpacing
        }
        context.strokePath()

        // 2. Subtle dot guides inside Left Cue column for bullet prompts
        context.setFillColor(primaryLineColor.withAlphaComponent(0.75).cgColor)
        let cueDotRadius = max(0.7, 1.3 * scaleFactor)
        var cueY = topHeaderBottomY + lineSpacing
        while cueY < summaryTopY - 8.0 * scaleFactor {
            let dotRect = CGRect(
                x: rect.minX + horizontalMargin + 6.0 * scaleFactor - cueDotRadius,
                y: cueY - cueDotRadius,
                width: cueDotRadius * 2,
                height: cueDotRadius * 2
            )
            context.fillEllipse(in: dotRect)
            cueY += lineSpacing
        }

        // 3. Structural Cornell dividers (Header horizontal, Cue vertical, Summary horizontal)
        context.setStrokeColor(accentLineColor.withAlphaComponent(0.72).cgColor)
        context.setLineWidth(max(0.8, 1.6 * scaleFactor))

        // Top header bottom border
        context.move(to: CGPoint(x: rect.minX + horizontalMargin, y: topHeaderBottomY))
        context.addLine(to: CGPoint(x: rect.maxX - horizontalMargin, y: topHeaderBottomY))

        // Vertical Cue / Notes divider
        context.move(to: CGPoint(x: cueColumnX, y: topHeaderBottomY))
        context.addLine(to: CGPoint(x: cueColumnX, y: summaryTopY))

        // Bottom summary top border
        context.move(to: CGPoint(x: rect.minX + horizontalMargin, y: summaryTopY))
        context.addLine(to: CGPoint(x: rect.maxX - horizontalMargin, y: summaryTopY))
        context.strokePath()

        // Header Date divider line
        let dateLineX = rect.maxX - 210.0 * scaleFactor
        context.setStrokeColor(primaryLineColor.cgColor)
        context.setLineWidth(max(0.5, 1.0 * scaleFactor))
        context.move(to: CGPoint(x: dateLineX, y: rect.minY + 32.0 * scaleFactor))
        context.addLine(to: CGPoint(x: dateLineX, y: topHeaderBottomY - 12.0 * scaleFactor))
        context.strokePath()

        // 4. Crisp faint section guide labels (only when scale is large enough to remain legible)
        if scaleFactor >= 0.35 {
            drawGuideLabel(
                "主题 / TOPIC",
                at: CGPoint(x: rect.minX + horizontalMargin + 4.0 * scaleFactor, y: rect.minY + 30.0 * scaleFactor),
                color: primaryLineColor,
                fontSize: 11.0 * scaleFactor,
                in: context
            )
            drawGuideLabel(
                "日期 / DATE",
                at: CGPoint(x: dateLineX + 12.0 * scaleFactor, y: rect.minY + 30.0 * scaleFactor),
                color: primaryLineColor,
                fontSize: 11.0 * scaleFactor,
                in: context
            )
            drawGuideLabel(
                "线索 / CUES",
                at: CGPoint(x: rect.minX + horizontalMargin + 4.0 * scaleFactor, y: topHeaderBottomY + 8.0 * scaleFactor),
                color: accentLineColor.withAlphaComponent(0.75),
                fontSize: 10.5 * scaleFactor,
                in: context
            )
            drawGuideLabel(
                "笔记 / NOTES",
                at: CGPoint(x: cueColumnX + 14.0 * scaleFactor, y: topHeaderBottomY + 8.0 * scaleFactor),
                color: primaryLineColor,
                fontSize: 10.5 * scaleFactor,
                in: context
            )
            drawGuideLabel(
                "总结 / SUMMARY",
                at: CGPoint(x: rect.minX + horizontalMargin + 4.0 * scaleFactor, y: summaryTopY + 8.0 * scaleFactor),
                color: accentLineColor.withAlphaComponent(0.75),
                fontSize: 10.5 * scaleFactor,
                in: context
            )
        }
    }

    private static func drawGuideLabel(
        _ text: String,
        at origin: CGPoint,
        color: UIColor,
        fontSize: CGFloat,
        in context: CGContext
    ) {
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: max(6, fontSize), weight: .semibold),
            .foregroundColor: color.withAlphaComponent(0.85),
            .kern: max(0.3, fontSize * 0.08)
        ]
        (text as NSString).draw(at: origin, withAttributes: attributes)
    }

    // MARK: - Rasterized Convenience Image

    /// Renders a paper template (or PDF page) into a crisp `UIImage` for previews or thumbnails.
    public static func renderBackgroundImage(
        size: CGSize,
        scale: CGFloat = 2.0,
        template: PaperTemplate,
        paperColor: PaperColor,
        pdfDocument: PDFDocument? = nil,
        pdfPageIndex: Int? = nil
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { rendererContext in
            drawPageBackground(
                in: rendererContext.cgContext,
                rect: CGRect(origin: .zero, size: size),
                template: template,
                paperColor: paperColor,
                pdfDocument: pdfDocument,
                pdfPageIndex: pdfPageIndex
            )
        }
    }
}

// MARK: - Reusable UIKit Vector Paper Background View (Used by HybridCanvasContainerView in Stage 3)

/// High-sharpness UIKit view that renders vector paper templates and PDF page backgrounds directly in `draw(_:)`.
public final class PaperBackgroundView: UIView {
    public var paperTemplate: PaperTemplate = .ruled {
        didSet {
            if oldValue != paperTemplate { setNeedsDisplay() }
        }
    }

    public var paperColor: PaperColor = .warmCream {
        didSet {
            if oldValue != paperColor { setNeedsDisplay() }
        }
    }

    public var pdfDocument: PDFDocument? {
        didSet { setNeedsDisplay() }
    }

    public var pdfPageIndex: Int? {
        didSet { setNeedsDisplay() }
    }

    public var customTemplateID: String? {
        didSet {
            if oldValue != customTemplateID { setNeedsDisplay() }
        }
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        isOpaque = true
        isUserInteractionEnabled = false
        contentMode = .redraw
        backgroundColor = .white
    }

    /// Updates layer rasterization scale after pinch-zoom settles so vector lines & PDF text stay crisp up to 5x zoom.
    public func updateRenderScale(forZoomScale zoomScale: CGFloat) {
        let baseScale = window?.windowScene?.screen.scale ?? max(2.0, traitCollection.displayScale)
        let desiredScale = min(max(baseScale, baseScale * zoomScale), baseScale * 3.0)
        if abs(contentScaleFactor - desiredScale) > 0.2 {
            contentScaleFactor = desiredScale
            setNeedsDisplay()
        }
    }

    public override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        PaperTemplateRenderer.drawPageBackground(
            in: context,
            rect: bounds,
            template: paperTemplate,
            paperColor: paperColor,
            pdfDocument: pdfDocument,
            pdfPageIndex: pdfPageIndex,
            customTemplateID: customTemplateID
        )
    }
}

// MARK: - SwiftUI Paper Template Preview Component

/// Lightweight live preview of any `PaperTemplate` + `PaperColor` for pickers and sheets.
public struct PaperTemplatePreviewView: View {
    public let template: PaperTemplate
    public let paperColor: PaperColor
    public var aspectRatio: CGFloat

    public init(
        template: PaperTemplate,
        paperColor: PaperColor,
        aspectRatio: CGFloat = 820.0 / 1160.0
    ) {
        self.template = template
        self.paperColor = paperColor
        self.aspectRatio = aspectRatio
    }

    public var body: some View {
        GeometryReader { proxy in
            let renderSize = CGSize(
                width: max(60, proxy.size.width),
                height: max(80, proxy.size.height)
            )
            let image = PaperTemplateRenderer.renderBackgroundImage(
                size: renderSize,
                scale: 2.0,
                template: template,
                paperColor: paperColor
            )
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 4, x: 0, y: 2)
    }
}
