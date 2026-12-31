import Foundation
import SwiftData
import CoreGraphics

/// Metadata for a single page inside a `Notebook`.
/// Heavy binary payloads (`PKDrawing`, overlay JSON, thumbnails, media, PDFs) are stored via `NoteStorageManager`.
@Model
public final class NotePage {
    public var id: UUID
    public var pageIndex: Int
    public var title: String
    public var isBookmarked: Bool

    public var paperTemplateRaw: String
    public var paperColorRaw: String
    public var widthPoints: Double
    public var heightPoints: Double

    public var createdAt: Date
    public var updatedAt: Date

    /// File names inside this page's storage directory managed by `NoteStorageManager`.
    public var drawingFileName: String
    public var elementsFileName: String
    public var thumbnailFileName: String

    /// Optional shared PDF document file name inside `Notebooks/<notebookID>/PDFs/`.
    public var pdfBackgroundFileName: String?
    /// 0-based page index inside `pdfBackgroundFileName`.
    public var pdfBackgroundPageIndex: Int?
    /// Optional ID referencing a reusable imported custom template in `CustomTemplateManager`.
    public var customTemplateID: String? = nil
    /// Soft-delete timestamp for 30-day Trash Bin recovery (`nil` = active page).
    public var deletedAt: Date? = nil
    /// Comma-separated tags (e.g. `高数,错题,期末`).
    public var tagsCSV: String = ""
    /// Offline Vision OCR recognized handwriting text index for instant search.
    public var recognizedTextIndex: String = ""
    /// Custom bookmark title / outline heading (lightweight-migration safe default).
    public var bookmarkLabel: String = ""
    /// Custom bookmark ribbon color hex (lightweight-migration safe default).
    public var bookmarkColorHex: String = "#F59E0B"
    /// Timestamp when this page was bookmarked.
    public var bookmarkedAt: Date? = nil

    public var notebook: Notebook?

    public init(
        id: UUID = UUID(),
        pageIndex: Int = 0,
        title: String = "",
        isBookmarked: Bool = false,
        paperTemplate: PaperTemplate = .ruled,
        paperColor: PaperColor = .warmCream,
        size: CGSize = PageSizePreset.a4Portrait.size,
        drawingFileName: String = "drawing.pkdrawing",
        elementsFileName: String = "elements.json",
        thumbnailFileName: String = "thumb.png",
        pdfBackgroundFileName: String? = nil,
        pdfBackgroundPageIndex: Int? = nil,
        notebook: Notebook? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.pageIndex = pageIndex
        self.title = title
        self.isBookmarked = isBookmarked
        self.paperTemplateRaw = paperTemplate.rawValue
        self.paperColorRaw = paperColor.rawValue
        self.widthPoints = Double(size.width)
        self.heightPoints = Double(size.height)
        self.drawingFileName = drawingFileName
        self.elementsFileName = elementsFileName
        self.thumbnailFileName = thumbnailFileName
        self.pdfBackgroundFileName = pdfBackgroundFileName
        self.pdfBackgroundPageIndex = pdfBackgroundPageIndex
        self.notebook = notebook
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    // MARK: - Typed Accessors

    public var paperTemplate: PaperTemplate {
        get { PaperTemplate(rawValue: paperTemplateRaw) ?? .ruled }
        set { paperTemplateRaw = newValue.rawValue }
    }

    public var paperColor: PaperColor {
        get { PaperColor(rawValue: paperColorRaw) ?? .warmCream }
        set { paperColorRaw = newValue.rawValue }
    }

    public var pageSize: CGSize {
        get { CGSize(width: max(200, widthPoints), height: max(200, heightPoints)) }
        set {
            widthPoints = Double(max(200, newValue.width))
            heightPoints = Double(max(200, newValue.height))
        }
    }

    public var isTrashed: Bool {
        deletedAt != nil
    }

    public var tags: [String] {
        get {
            tagsCSV
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        set {
            var seen = Set<String>()
            let cleaned = newValue
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "") }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
            tagsCSV = cleaned.joined(separator: ",")
        }
    }

    public var hasPDFBackground: Bool {
        pdfBackgroundFileName != nil && pdfBackgroundPageIndex != nil
    }

    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "第 \(pageIndex + 1) 页" : trimmed
    }

    public var resolvedBookmarkTitle: String {
        let label = bookmarkLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? displayTitle : label
    }

    public var effectiveBookmarkColorHex: String {
        let trimmed = bookmarkColorHex.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? BookmarkColorPreset.amber.hex : trimmed
    }
}

/// Curated bookmark ribbon colors used in Canvas toolbar, Page Sidebar, Bookmarks Outline, and Library global bookmarks.
public enum BookmarkColorPreset: String, CaseIterable, Identifiable, Sendable {
    case amber = "#F59E0B"
    case crimson = "#EF4444"
    case azure = "#2563EB"
    case emerald = "#10B981"
    case violet = "#8B5CF6"
    case slate = "#475569"

    public var id: String { rawValue }
    public var hex: String { rawValue }

    public var displayName: String {
        switch self {
        case .amber: return "重点橙"
        case .crimson: return "错题红"
        case .azure: return "知识蓝"
        case .emerald: return "掌握绿"
        case .violet: return "灵感紫"
        case .slate: return "归档灰"
        }
    }
}
