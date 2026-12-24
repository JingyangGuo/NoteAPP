import SwiftUI
import SwiftData

/// Main entry point for the iPadOS 18 native handwriting & study notes application.
@main
public struct NoteStudioApp: App {
    private let sharedModelContainer: ModelContainer

    public init() {
        do {
            self.sharedModelContainer = try NoteDataContainer.makeContainer(inMemory: false)
        } catch {
            // Last-resort recovery fallback if a corrupted local store cannot open
            do {
                self.sharedModelContainer = try NoteDataContainer.makeContainer(inMemory: true)
            } catch {
                fatalError("Unable to initialize SwiftData ModelContainer: \(error.localizedDescription)")
            }
        }
    }

    public var body: some Scene {
        WindowGroup {
            RootAppShellView()
        }
        .modelContainer(sharedModelContainer)
    }
}

/// Top-level coordinator switching cleanly between the GoodNotes-style Bookshelf (`LibraryRootView`)
/// and the active Hybrid Canvas Editor (`NotebookWorkspaceView`), plus handling `noteapp://` deep links.
private struct RootAppShellView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Notebook.updatedAt, order: .reverse) private var allNotebooks: [Notebook]

    @State private var router = NavigationRouter()

    private var activeNotebook: Notebook? {
        guard let activeID = router.activeNotebookID else { return nil }
        return allNotebooks.first { $0.id == activeID }
    }

    var body: some View {
        Group {
            if let notebook = activeNotebook {
                NotebookWorkspaceView(notebook: notebook, router: router)
                    .id(notebook.id)
                    .transition(.opacity.combined(with: .scale(scale: 0.99)))
            } else {
                LibraryRootView { selectedNotebook in
                    withAnimation(.easeInOut(duration: 0.22)) {
                        router.openNotebook(selectedNotebook)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: router.activeNotebookID)
        .onOpenURL { url in
            router.handleIncomingURL(url, in: modelContext)
        }
        .onAppear {
            TrashBinManager.purgeExpiredItems(in: modelContext)
            Task {
                await CloudBackupManager.shared.performAutoBackupIfDue(in: modelContext)
            }
        }
    }
}
