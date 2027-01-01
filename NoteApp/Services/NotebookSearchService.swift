import Foundation
import PDFKit
import CoreGraphics

public enum NotebookSearchMatchSource: String, CaseIterable, Identifiable, Sendable {
    case pdfText = "PDF 文本"
    case richText = "富文本框"
    case handwritingOCR = "手写识别"
    case pageTitleOrTag = "标题 / 书签 / 标签"

    public var id: String { rawValue }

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

/// Cross-notebook full-text search hit returned by `NotebookSearchService.searchLibrary(...)`.
public struct GlobalSearchResult: Identifiable, Sendable {
    public let id: UUID = UUID()
    public let notebookID: UUID
    public let notebookTitle: String
    public let notebookCoverColorHex: String
    public let pageID: UUID
    public let pageNumber: Int
    public let pageTitle: String
    public let source: NotebookSearchMatchSource
    public let snippet: String
    public let highlightRectsInPageSpace: [CGRect]
}

/// Thread-safe value snapshot of a `NotePage` for background off-MainActor full-text scanning.
private struct SearchablePageSnapshot: Sendable {
    let id: UUID
    let pageNumber: Int
    let title: String
    let displayTitle: String
    let isBookmarked: Bool
    let bookmarkLabel: String
    let tags: [String]
    let recognizedTextIndex: String
    let elementsFileName: String
    let pdfBackgroundFileName: String?
    let pdfBackgroundPageIndex: Int?
    let pageSize: CGSize
}

private struct SearchableNotebookSnapshot: Sendable {
    let id: UUID
    let title: String
    let coverColorHex: String
    let tags: [String]
    let pages: [SearchablePageSnapshot]
}

/// Full-text search engine across a single notebook or the entire bookshelf library
/// (#11 PDF 文本关键词搜索与高亮 + #15 OCR + 富文本 + 书签 + 标签).
public enum NotebookSearchService {

    @MainActor
    public static func search(
        query rawQuery: String,
        in notebook: Notebook,
        storage: NoteStorageManager = .shared
    ) -> [NotebookSearchResult] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }

        let snapshot = makeNotebookSnapshot(notebook)
        return scanNotebookSnapshot(snapshot, query: query, sourceFilter: nil, storage: storage)
    }

    /// Asynchronously searches a single notebook off `@MainActor` with cooperative cancellation
    /// so live typing in `NotebookSearchSheet` never stalls the keyboard on large PDFs.
    @MainActor
    public static func searchAsync(
        query rawQuery: String,
        in notebook: Notebook,
        storage: NoteStorageManager = .shared
    ) async -> [NotebookSearchResult] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }

        let snapshot = makeNotebookSnapshot(notebook)
        return await Task.detached(priority: .userInitiated) {
            scanNotebookSnapshot(snapshot, query: query, sourceFilter: nil, storage: storage)
        }.value
    }

    /// Asynchronously searches across all provided active notebooks off `@MainActor`
    /// with PDF `findString` caching and cooperative cancellation.
    @MainActor
    public static func searchLibrary(
        query rawQuery: String,
        notebooks: [Notebook],
        sourceFilter: NotebookSearchMatchSource? = nil,
        storage: NoteStorageManager = .shared
    ) async -> [GlobalSearchResult] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }

        let snapshots: [SearchableNotebookSnapshot] = notebooks
            .filter { $0.deletedAt == nil }
            .map { makeNotebookSnapshot($0) }

        return await Task.detached(priority: .userInitiated) {
            var aggregated: [GlobalSearchResult] = []
            for nb in snapshots {
                if Task.isCancelled { return [] }

                // Notebook title / tag match mapped cleanly onto its first active page (when not already matched)
                let nbHits = scanNotebookSnapshot(nb, query: query, sourceFilter: sourceFilter, storage: storage)
                if !nbHits.isEmpty {
                    for hit in nbHits {
                        aggregated.append(
                            GlobalSearchResult(
                                notebookID: nb.id,
                                notebookTitle: nb.title,
                                notebookCoverColorHex: nb.coverColorHex,
                                pageID: hit.pageID,
                                pageNumber: hit.pageNumber,
                                pageTitle: hit.pageTitle,
                                source: hit.source,
                                snippet: hit.snippet,
                                highlightRectsInPageSpace: hit.highlightRectsInPageSpace
                            )
                        )
                    }
                } else if (sourceFilter == nil || sourceFilter == .pageTitleOrTag),
                          let firstPage = nb.pages.first,
                          (nb.title.localizedCaseInsensitiveContains(query)
                           || nb.tags.contains(where: { $0.localizedCaseInsensitiveContains(query) })) {
                    let tagSuffix = nb.tags.map { "#\($0)" }.joined(separator: " ")
                    let snippet = tagSuffix.isEmpty ? "笔记本标题匹配：《\(nb.title)》" : "《\(nb.title)》 · \(tagSuffix)"
                    aggregated.append(
                        GlobalSearchResult(
                            notebookID: nb.id,
                            notebookTitle: nb.title,
                            notebookCoverColorHex: nb.coverColorHex,
                            pageID: firstPage.id,
                            pageNumber: firstPage.pageNumber,
                            pageTitle: firstPage.displayTitle,
                            source: .pageTitleOrTag,
                            snippet: snippet,
                            highlightRectsInPageSpace: []
                        )
                    )
                }

                if aggregated.count >= 250 {
                    break
                }
            }
            return aggregated
        }.value
    }

    @MainActor
    private static func makeNotebookSnapshot(_ notebook: Notebook) -> SearchableNotebookSnapshot {
        let pages = notebook.sortedPages.map { page in
            SearchablePageSnapshot(
                id: page.id,
                pageNumber: page.pageIndex + 1,
                title: page.title,
                displayTitle: page.displayTitle,
                isBookmarked: page.isBookmarked,
                bookmarkLabel: page.bookmarkLabel,
                tags: page.tags,
                recognizedTextIndex: page.recognizedTextIndex,
                elementsFileName: page.elementsFileName,
                pdfBackgroundFileName: page.pdfBackgroundFileName,
                pdfBackgroundPageIndex: page.pdfBackgroundPageIndex,
                pageSize: page.pageSize
            )
        }
        return SearchableNotebookSnapshot(
            id: notebook.id,
            title: notebook.title,
            coverColorHex: notebook.coverColorHex,
            tags: notebook.tags,
            pages: pages
        )
    }

    private static func scanNotebookSnapshot(
        _ notebook: SearchableNotebookSnapshot,
        query: String,
        sourceFilter: NotebookSearchMatchSource?,
        storage: NoteStorageManager
    ) -> [NotebookSearchResult] {
        var results: [NotebookSearchResult] = []
        var loadedPDFCache: [String: PDFDocument] = [:]
        // Cache `findString` results once per PDFDocument so scanning a P-page PDF stays O(P) instead of O(P²).
        var pdfSelectionsCache: [String: [PDFSelection]] = [:]

        for page in notebook.pages {
            if Task.isCancelled { return results }
            let pageNum = page.pageNumber

            // 1. Page title, bookmark label & tags
            if sourceFilter == nil || sourceFilter == .pageTitleOrTag {
                let matchesTitle = page.title.localizedCaseInsensitiveContains(query)
                let matchesBookmark = page.isBookmarked && page.bookmarkLabel.localizedCaseInsensitiveContains(query)
                let matchesTag = page.tags.contains(where: { $0.localizedCaseInsensitiveContains(query) })

                if matchesTitle || matchesBookmark || matchesTag {
                    let tagText = page.tags.map { "#\($0)" }.joined(separator: " ")
                    let bookmarkText = matchesBookmark ? "书签：\(page.bookmarkLabel)" : ""
                    let snippet = [page.displayTitle, bookmarkText, tagText]
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")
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
            }

            // 2. Imported PDF full-text search with exact canvas-space highlight coordinates
            if (sourceFilter == nil || sourceFilter == .pdfText),
               let pdfName = page.pdfBackgroundFileName,
               let pdfIdx = page.pdfBackgroundPageIndex {
                let pdfDoc: PDFDocument?
                if let cached = loadedPDFCache[pdfName] {
                    pdfDoc = cached
                } else {
                    pdfDoc = storage.loadUncachedPDFDocument(fileName: pdfName, in: notebook.id)
                    if let pdfDoc { loadedPDFCache[pdfName] = pdfDoc }
                }

                if let pdfDoc, let pdfPage = pdfDoc.page(at: pdfIdx) {
                    let docSelections: [PDFSelection]
                    if let cachedSelections = pdfSelectionsCache[pdfName] {
                        docSelections = cachedSelections
                    } else {
                        let found = pdfDoc.findString(query, withOptions: [.caseInsensitive])
                        pdfSelectionsCache[pdfName] = found
                        docSelections = found
                    }

                    let pageSelections = docSelections.filter { $0.pages.contains(pdfPage) }
                    if !pageSelections.isEmpty {
                        var highlightRects: [CGRect] = []
                        for selection in pageSelections {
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
                                snippet: snippet.isEmpty ? "匹配到 \(pageSelections.count) 处 PDF 文字" : snippet,
                                highlightRectsInPageSpace: highlightRects
                            )
                        )
                    }
                }
            }

            // 3. Rich Text overlay containers
            if sourceFilter == nil || sourceFilter == .richText {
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
            }

            // 4. Offline Vision Handwriting OCR text index
            if (sourceFilter == nil || sourceFilter == .handwritingOCR),
               !page.recognizedTextIndex.isEmpty,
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

    /// Delegates directly to `PaperTemplateRenderer.convertPDFRectToCanvasRect` so search highlight rects
    /// match `drawPDFPage` 1:1 (including scale-up on A4/Letter PDFs, rotation, and cropBox offsets).
    private static func convertPDFRectToPageCanvasSpace(
        _ pdfRect: CGRect,
        pdfPage: PDFPage,
        targetCanvasSize: CGSize
    ) -> CGRect {
        guard targetCanvasSize.width > 1, targetCanvasSize.height > 1 else { return .zero }
        let canvasRect = CGRect(origin: .zero, size: targetCanvasSize)
        let mapped = PaperTemplateRenderer.convertPDFRectToCanvasRect(pdfRect, on: pdfPage, in: canvasRect)
        guard mapped.width > 0.5, mapped.height > 0.5 else { return .zero }
        return mapped.insetBy(dx: -3, dy: -2)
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
