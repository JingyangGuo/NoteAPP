import SwiftUI
import SwiftData

public extension Notification.Name {
    static let noteAppCreateQuickNote = Notification.Name("com.noteapp.command.createQuickNote")
    static let noteAppCreateFolder = Notification.Name("com.noteapp.command.createFolder")
    static let noteAppOpenGlobalSearch = Notification.Name("com.noteapp.command.openGlobalSearch")
}

/// Ensures startup background maintenance executes once per process rather than repeating on every multi-window scene.
@MainActor
private enum AppStartupCoordinator {
    static var didRunStartupMaintenance: Bool = false
}

/// Main entry point for the iPadOS 18 native handwriting & study notes application.
/// Supports full iPadOS Multi-Window (Split View dual-notebooks, Stage Manager, External Display,
/// and dual-screen / Apple Duo form factors) with shared SwiftData persistence and isolated per-window navigation.
@main
public struct NoteStudioApp: App {
    private let sharedModelContainer: ModelContainer
    private let isUsingInMemoryFallback: Bool
    private let containerFallbackReason: String?

    public init() {
        do {
            self.sharedModelContainer = try NoteDataContainer.makeContainer(inMemory: false)
            self.isUsingInMemoryFallback = false
            self.containerFallbackReason = nil
        } catch {
            // Last-resort recovery fallback if a corrupted local store cannot open; surface visible warning to user
            do {
                self.sharedModelContainer = try NoteDataContainer.makeContainer(inMemory: true)
                self.isUsingInMemoryFallback = true
                self.containerFallbackReason = error.localizedDescription
            } catch {
                fatalError("Unable to initialize SwiftData ModelContainer: \(error.localizedDescription)")
            }
        }
    }

    public var body: some Scene {
        // Primary Bookshelf & Workspace Window
        WindowGroup {
            RootAppShellView(
                initialNotebookID: nil,
                isUsingInMemoryFallback: isUsingInMemoryFallback,
                fallbackReason: containerFallbackReason
            )
            .injectAdaptiveMetrics()
        }
        .modelContainer(sharedModelContainer)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("快速笔记") {
                    NotificationCenter.default.post(name: .noteAppCreateQuickNote, object: nil)
                }
                .keyboardShortcut("n", modifiers: [.command])

                Button("新建文件夹") {
                    NotificationCenter.default.post(name: .noteAppCreateFolder, object: nil)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            }

            // Use Shift+Cmd+F for Global Cross-Notebook Search so plain Cmd+F stays free for in-notebook search.
            CommandGroup(after: .textEditing) {
                Divider()
                Button("全局跨本全文检索") {
                    NotificationCenter.default.post(name: .noteAppOpenGlobalSearch, object: nil)
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            }
        }

        // Secondary Independent Notebook Window (iPadOS Split View / Stage Manager / Apple Duo side-by-side)
        WindowGroup("笔记窗口", id: "notebook-window", for: UUID.self) { $notebookID in
            RootAppShellView(
                initialNotebookID: notebookID,
                isUsingInMemoryFallback: isUsingInMemoryFallback,
                fallbackReason: containerFallbackReason
            )
            .injectAdaptiveMetrics()
        }
        .modelContainer(sharedModelContainer)
    }
}

/// Top-level per-scene coordinator switching cleanly between the GoodNotes-style Bookshelf (`LibraryRootView`)
/// and the active Hybrid Canvas Editor (`NotebookWorkspaceView`), plus handling `noteapp://` deep links.
private struct RootAppShellView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Notebook.updatedAt, order: .reverse) private var allNotebooks: [Notebook]

    let initialNotebookID: UUID?
    let isUsingInMemoryFallback: Bool
    let fallbackReason: String?

    @State private var router = NavigationRouter()
    @State private var didApplyInitialNotebook: Bool = false
    @State private var dismissedFallbackBanner: Bool = false
    @State private var isPresentingWorkspaceGlobalSearch: Bool = false

    private var activeNotebooks: [Notebook] {
        allNotebooks.filter { $0.deletedAt == nil }
    }

    private var activeNotebook: Notebook? {
        guard let activeID = router.activeNotebookID else { return nil }
        return activeNotebooks.first { $0.id == activeID }
    }

    var body: some View {
        VStack(spacing: 0) {
            if isUsingInMemoryFallback && !dismissedFallbackBanner {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("临时内存模式：本地数据库加载异常，当前新建内容不会持久化")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                        if let fallbackReason, !fallbackReason.isEmpty {
                            Text("建议重启 App 或前往「iCloud Drive 备份与恢复」还原快照（\(fallbackReason)）")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.9))
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            dismissedFallbackBanner = true
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.red.gradient)
            }

            Group {
                if let notebook = activeNotebook {
                    NotebookWorkspaceView(notebook: notebook, router: router)
                        .id(notebook.id)
                        .transition(.opacity.combined(with: .scale(scale: 0.99)))
                } else {
                    LibraryRootView { selectedNotebook, targetPage in
                        withAnimation(.easeInOut(duration: 0.22)) {
                            router.openNotebook(selectedNotebook, pageID: targetPage?.id)
                        }
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: router.activeNotebookID)
        }
        .onOpenURL { url in
            router.handleIncomingURL(url, in: modelContext)
        }
        .onReceive(NotificationCenter.default.publisher(for: .noteAppOpenGlobalSearch)) { _ in
            if activeNotebook != nil {
                isPresentingWorkspaceGlobalSearch = true
            }
        }
        .sheet(isPresented: $isPresentingWorkspaceGlobalSearch) {
            GlobalSearchSheet(notebooks: activeNotebooks) { matchedNotebook, matchedPage in
                withAnimation(.easeInOut(duration: 0.22)) {
                    router.openNotebook(matchedNotebook, pageID: matchedPage.id)
                }
            }
        }
        .onAppear {
            if !didApplyInitialNotebook, let initialNotebookID {
                didApplyInitialNotebook = true
                let descriptor = FetchDescriptor<Notebook>(
                    predicate: #Predicate<Notebook> { nb in nb.id == initialNotebookID }
                )
                if let matched = (try? modelContext.fetch(descriptor))?.first ?? allNotebooks.first(where: { $0.id == initialNotebookID }),
                   matched.deletedAt == nil {
                    router.openNotebook(matched)
                }
            }

            if !AppStartupCoordinator.didRunStartupMaintenance {
                AppStartupCoordinator.didRunStartupMaintenance = true
                TrashBinManager.purgeExpiredItems(in: modelContext)
                Task {
                    await AuthManager.shared.restoreSessionOnLaunch()
                    await AdManager.shared.initializeIfNeeded()
                    await CloudBackupManager.shared.performAutoBackupIfDue(in: modelContext)
                }
            }
        }
    }
}
