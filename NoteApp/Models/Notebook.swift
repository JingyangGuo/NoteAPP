import Foundation
import SwiftData

/// Standalone notebook containing ordered pages, cover styling, and default paper settings.
@Model
public final class Notebook {
    public var id: UUID
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date
    public var lastOpenedAt: Date
    public var isFavorite: Bool

    public var coverStyleRaw: String
    public var coverColorHex: String
    public var coverAccentColorHex: String
    public var customCoverImageFileName: String? = nil
    public var coverSubtitle: String = ""
    public var coverBadgeSymbol: String = ""
    public var customCoverShowTitleOverlay: Bool = true
    public var customCoverDimOpacity: Double = 0.18
    public var coverTitleOffsetX: Double = 0.0
    public var coverTitleOffsetY: Double = 0.0

    public var defaultPaperTemplateRaw: String
    public var defaultPaperColorRaw: String
    public var defaultPageSizeRaw: String

    public var lastOpenedPageIndex: Int
    public var deletedAt: Date? = nil
    public var tagsCSV: String = ""

    /// Optional owning folder (`nil` means the notebook resides in the library root).
    public var folder: NoteFolder?

    /// Ordered pages belonging to this notebook.
    @Relationship(deleteRule: .cascade, inverse: \NotePage.notebook)
    public var pages: [NotePage] = []

    public init(
        id: UUID = UUID(),
        title: String,
        coverStyle: CoverStyle = .classic,
        coverColorHex: String = "#2B59C3",
        coverAccentColorHex: String = "#1B3B87",
        customCoverImageFileName: String? = nil,
        coverSubtitle: String = "",
        coverBadgeSymbol: String = "",
        customCoverShowTitleOverlay: Bool = true,
        customCoverDimOpacity: Double = 0.18,
        coverTitleOffsetX: Double = 0.0,
        coverTitleOffsetY: Double = 0.0,
        defaultPaperTemplate: PaperTemplate = .ruled,
        defaultPaperColor: PaperColor = .warmCream,
        defaultPageSize: PageSizePreset = .a4Portrait,
        folder: NoteFolder? = nil,
        isFavorite: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastOpenedAt = createdAt
        self.isFavorite = isFavorite
        self.coverStyleRaw = coverStyle.rawValue
        self.coverColorHex = coverColorHex
        self.coverAccentColorHex = coverAccentColorHex
        self.customCoverImageFileName = customCoverImageFileName
        self.coverSubtitle = coverSubtitle
        self.coverBadgeSymbol = coverBadgeSymbol
        self.customCoverShowTitleOverlay = customCoverShowTitleOverlay
        self.customCoverDimOpacity = customCoverDimOpacity
        self.coverTitleOffsetX = coverTitleOffsetX
        self.coverTitleOffsetY = coverTitleOffsetY
        self.defaultPaperTemplateRaw = defaultPaperTemplate.rawValue
        self.defaultPaperColorRaw = defaultPaperColor.rawValue
        self.defaultPageSizeRaw = defaultPageSize.rawValue
        self.lastOpenedPageIndex = 0
        self.folder = folder
    }

    // MARK: - Typed Accessors

    public var coverStyle: CoverStyle {
        get { CoverStyle(rawValue: coverStyleRaw) ?? .classic }
        set { coverStyleRaw = newValue.rawValue }
    }

    public var defaultPaperTemplate: PaperTemplate {
        get { PaperTemplate(rawValue: defaultPaperTemplateRaw) ?? .ruled }
        set { defaultPaperTemplateRaw = newValue.rawValue }
    }

    public var defaultPaperColor: PaperColor {
        get { PaperColor(rawValue: defaultPaperColorRaw) ?? .warmCream }
        set { defaultPaperColorRaw = newValue.rawValue }
    }

    public var defaultPageSize: PageSizePreset {
        get { PageSizePreset(rawValue: defaultPageSizeRaw) ?? .a4Portrait }
        set { defaultPageSizeRaw = newValue.rawValue }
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

    public var sortedPages: [NotePage] {
        pages
            .filter { $0.deletedAt == nil }
            .sorted { lhs, rhs in
                if lhs.pageIndex != rhs.pageIndex {
                    return lhs.pageIndex < rhs.pageIndex
                }
                return lhs.createdAt < rhs.createdAt
            }
    }

    public var trashedPages: [NotePage] {
        pages
            .filter { $0.deletedAt != nil }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }

    public var pageCount: Int {
        pages.reduce(0) { $0 + ($1.deletedAt == nil ? 1 : 0) }
    }

    /// Re-normalizes all `pageIndex` values to contiguous `0..<count` indices.
    public func reindexPages(using orderedPages: [NotePage]? = nil) {
        let targetOrder = orderedPages ?? sortedPages
        for (index, page) in targetOrder.enumerated() {
            if page.pageIndex != index {
                page.pageIndex = index
            }
        }
        updatedAt = Date()
    }
}
