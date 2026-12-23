import Foundation
import SwiftData
import CoreGraphics

/// Factory and lifecycle utilities for the app's SwiftData `ModelContainer`.
public enum NoteDataContainer {
    public static let schema = Schema([
        NoteFolder.self,
        Notebook.self,
        NotePage.self
    ])

    /// Creates the persistent (or in-memory) SwiftData container for the application.
    public static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        let configuration = ModelConfiguration(
            "NoteAppStore",
            schema: schema,
            isStoredInMemoryOnly: inMemory,
            allowsSave: true
        )
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    /// Creates a pre-populated in-memory container for SwiftUI Canvas Previews.
    @MainActor
    public static func makePreviewContainer() -> ModelContainer {
        do {
            let container = try makeContainer(inMemory: true)
            seedInitialData(in: container.mainContext, includeSampleFolder: true)
            return container
        } catch {
            fatalError("Failed to initialize preview ModelContainer: \(error.localizedDescription)")
        }
    }

    /// Seeds a starter notebook on very first launch when the library is completely empty.
    @MainActor
    public static func seedInitialNotebookIfNeeded(in context: ModelContext) {
        let notebookCount = (try? context.fetchCount(FetchDescriptor<Notebook>())) ?? 0
        let folderCount = (try? context.fetchCount(FetchDescriptor<NoteFolder>())) ?? 0
        guard notebookCount == 0 && folderCount == 0 else { return }

        seedInitialData(in: context, includeSampleFolder: true)
    }

    @MainActor
    private static func seedInitialData(in context: ModelContext, includeSampleFolder: Bool) {
        var studyFolder: NoteFolder?
        if includeSampleFolder {
            let folder = NoteFolder(
                name: "学习与复习",
                colorHex: "#3B82F6",
                iconName: "books.vertical.fill",
                sortOrder: 0
            )
            context.insert(folder)
            studyFolder = folder
        }

        let welcomeNotebook = Notebook(
            title: "快速上手笔记本",
            coverStyle: .classic,
            coverColorHex: "#2B59C3",
            coverAccentColorHex: "#1B3B87",
            defaultPaperTemplate: .cornell,
            defaultPaperColor: .warmCream,
            defaultPageSize: .a4Portrait,
            folder: nil,
            isFavorite: true
        )
        context.insert(welcomeNotebook)

        let firstPage = NotePage(
            pageIndex: 0,
            title: "欢迎使用",
            isBookmarked: true,
            paperTemplate: .cornell,
            paperColor: .warmCream,
            size: PageSizePreset.a4Portrait.size,
            notebook: welcomeNotebook
        )
        context.insert(firstPage)

        let secondPage = NotePage(
            pageIndex: 1,
            title: "空白草稿",
            isBookmarked: false,
            paperTemplate: .grid,
            paperColor: .white,
            size: PageSizePreset.a4Portrait.size,
            notebook: welcomeNotebook
        )
        context.insert(secondPage)

        if let studyFolder {
            let reviewNotebook = Notebook(
                title: "错题与背诵本",
                coverStyle: .leather,
                coverColorHex: "#4F7965",
                coverAccentColorHex: "#315242",
                defaultPaperTemplate: .ruled,
                defaultPaperColor: .softYellow,
                defaultPageSize: .a4Portrait,
                folder: studyFolder,
                isFavorite: false
            )
            context.insert(reviewNotebook)

            let reviewPage = NotePage(
                pageIndex: 0,
                title: "胶带复习示例",
                isBookmarked: false,
                paperTemplate: .ruled,
                paperColor: .softYellow,
                size: PageSizePreset.a4Portrait.size,
                notebook: reviewNotebook
            )
            context.insert(reviewPage)
        }

        try? context.save()
    }
}
