import Foundation
import PDFKit
import CoreGraphics

public enum NotebookSearchMatchSource: String, Sendable {
    case pdfText = "PDF 文本"
    case richText = "富文本框"
    case handwritingOCR = "手写识别"
    case pageTitleOrTag = "标题 / 标签"

    public var symbolName: String {
        switch self {
        case .pdfText: return "doc.text.magnifyingglass"
        case .richText: return "textbox"
        case .handwritingOCR: return "pencil.and.scribble"
        case .pageTitleOrTag: return "tag.fill"
        }
    }
}

public struct NotebookSearchResult: Identifiable, Sendable {
    public let id: UUID = UUID()
    public let pageID: UUID
    public let pageNumber: Int
    public let pageTitle: String
    public let source: NotebookSearchMatchSource
    public let snippet: String
    /// Highlight bounding rects converted directly into `NotePage.pageSize` canvas coordinates.
    public let highlightRectsInPageSpace: [CGRect]
}

/// Full-text search engine across an entire notebook (#11 PDF 文本关键词搜索与高亮 + #15 OCR + 富文本).
public enum NotebookSearchService {

    @MainActor
    public static func search(
        query rawQuery: String,
        in notebook: Notebook,
        storage: NoteStorageManager = .shared
    ) -> [NotebookSearchResult] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }

        var results: [NotebookSearchResult] = []
        var loadedPDFCache: [String: PDFDocument] = [:]

        for page in notebook.sortedPages {
            let pageNum = page.pageIndex + 1

            // 1. Page title & tags
            if page.title.localizedCaseInsensitiveContains(query)
                || page.tags.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
                let tagText = page.tags.map { "#\($0)" }.joined(separator: " ")
                let snippet = [page.displayTitle, tagText].filter { !$0.isEmpty }.joined(separator: " · ")
                results.append(
                    NotebookSearchResult(
                        pageID: page.id,
                        pageNumber: pageNum,
                        pageTitle: page.displayTitle,
                        source: .pageTitleOrTag,
                        snippet: snippet,
                        highlightRectsInPageSpace: []
                    )
                )
            }

            // 2. Imported PDF full-text search with exact canvas-space highlight coordinates
            if let pdfName = page.pdfBackgroundFileName,
               let pdfIdx = page.pdfBackgroundPageIndex {
                let pdfDoc: PDFDocument?
                if let cached = loadedPDFCache[pdfName] {
                    pdfDoc = cached
                } else {
                    pdfDoc = storage.loadPDFDocument(fileName: pdfName, in: notebook.id)
                    if let pdfDoc { loadedPDFCache[pdfName] = pdfDoc }
                }

                if let pdfDoc, let pdfPage = pdfDoc.page(at: pdfIdx) {
                    let selections = pdfDoc.findString(query, withOptions: [.caseInsensitive])
                        .filter { $0.pages.contains(pdfPage) }

                    if !selections.isEmpty {
                        var highlightRects: [CGRect] = []
                        for selection in selections {
                            let pdfRect = selection.bounds(for: pdfPage)
                            let converted = convertPDFRectToPageCanvasSpace(
                                pdfRect,
                                pdfPage: pdfPage,
                                targetCanvasSize: page.pageSize
                            )
                            if converted.width > 1 && converted.height > 1 {
                                highlightRects.append(converted)
                            }
                        }

                        let fullPageText = pdfPage.string ?? ""
                        let snippet = extractSnippet(containing: query, from: fullPageText)
                        results.append(
                            NotebookSearchResult(
                                pageID: page.id,
                                pageNumber: pageNum,
                                pageTitle: page.displayTitle,
                                source: .pdfText,
                                snippet: snippet.isEmpty ? "匹配到 \(selections.count) 处 PDF 文字" : snippet,
                                highlightRectsInPageSpace: highlightRects
                            )
                        )
                    }
                }
            }

            // 3. Rich Text overlay containers
            let overlay = storage.loadOverlayState(for: page.id, in: notebook.id, fileName: page.elementsFileName)
            var matchedTextRects: [CGRect] = []
            var matchedSnippet = ""
            for textItem in overlay.textElements {
                let content = textItem.plainTextPreview.isEmpty
                    ? textItem.decodedAttributedString().string
                    : textItem.plainTextPreview
                if content.localizedCaseInsensitiveContains(query) {
                    matchedTextRects.append(textItem.transform.unrotatedFrame)
                    if matchedSnippet.isEmpty {
                        matchedSnippet = extractSnippet(containing: query, from: content)
                    }
                }
            }
            if !matchedTextRects.isEmpty {
                results.append(
                    NotebookSearchResult(
                        pageID: page.id,
                        pageNumber: pageNum,
                        pageTitle: page.displayTitle,
                        source: .richText,
                        snippet: matchedSnippet,
                        highlightRectsInPageSpace: matchedTextRects
                    )
                )
            }

            // 4. Offline Vision Handwriting OCR text index
            if !page.recognizedTextIndex.isEmpty,
               page.recognizedTextIndex.localizedCaseInsensitiveContains(query) {
                let snippet = extractSnippet(containing: query, from: page.recognizedTextIndex)
                results.append(
                    NotebookSearchResult(
                        pageID: page.id,
                        pageNumber: pageNum,
                        pageTitle: page.displayTitle,
                        source: .handwritingOCR,
                        snippet: snippet,
                        highlightRectsInPageSpace: []
                    )
                )
            }
        }

        return results
    }

    /// Extracts selectable plain text from an imported PDF page so users can copy/quote text cleanly.
    @MainActor
    public static func extractPDFPlainText(for page: NotePage, storage: NoteStorageManager = .shared) -> String? {
        guard let notebookID = page.notebook?.id,
              let pdfName = page.pdfBackgroundFileName,
              let pdfIdx = page.pdfBackgroundPageIndex,
              let pdfDoc = storage.loadPDFDocument(fileName: pdfName, in: notebookID),
              let pdfPage = pdfDoc.page(at: pdfIdx) else {
            return nil
        }
        return pdfPage.string?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Maps a PDF-space `CGRect` (bottom-left origin) through the exact same `CGPDFPage.getDrawingTransform`
    /// used by `PaperTemplateRenderer` into top-left `NotePage.pageSize` canvas coordinates!
    private static func convertPDFRectToPageCanvasSpace(
        _ pdfRect: CGRect,
        pdfPage: PDFPage,
        targetCanvasSize: CGSize
    ) -> CGRect {
        let localRect = CGRect(origin: .zero, size: targetCanvasSize)
        if let cgPage = pdfPage.pageRef {
            let drawTransform = cgPage.getDrawingTransform(
                .cropBox,
                rect: localRect,
                rotate: 0,
                preserveAspectRatio: true
            )
            let inFlippedPDF = pdfRect.applying(drawTransform)
            // Unflip vertically into UIKit top-left canvas space
            return CGRect(
                x: inFlippedPDF.minX,
                y: targetCanvasSize.height - inFlippedPDF.maxY,
                width: inFlippedPDF.width,
                height: inFlippedPDF.height
            ).insetBy(dx: -3, dy: -2)
        }
        return .zero
    }

    private static func extractSnippet(containing query: String, from fullText: String) -> String {
        let cleaned = fullText
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        guard let range = cleaned.range(of: query, options: [.caseInsensitive]) else {
            return String(cleaned.prefix(70))
        }

        let startOffset = cleaned.index(range.lowerBound, offsetBy: -22, limitedBy: cleaned.startIndex) ?? cleaned.startIndex
        let endOffset = cleaned.index(range.upperBound, offsetBy: 42, limitedBy: cleaned.endIndex) ?? cleaned.endIndex
        let prefixDots = startOffset > cleaned.startIndex ? "…" : ""
        let suffixDots = endOffset < cleaned.endIndex ? "…" : ""
        return prefixDots + String(cleaned[startOffset..<endOffset]) + suffixDots
    }
}
