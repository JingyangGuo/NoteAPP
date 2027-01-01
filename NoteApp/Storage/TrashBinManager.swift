import Foundation
import SwiftData

/// Manages soft-deletion, 1-tap restoration, and automatic 30-day permanent cleanup (#20 Trash Bin).
@MainActor
public enum TrashBinManager {
    public static let retentionDays: Int = 30

    // MARK: - Move to Trash (Soft Delete)

    public static func moveFolderToTrash(_ folder: NoteFolder, in context: ModelContext) {
        let now = Date()
        var visited: Set<UUID> = []
        markFolderSubtreeDeleted(folder, date: now, visited: &visited)
        try? context.save()
    }

    private static func markFolderSubtreeDeleted(_ folder: NoteFolder, date: Date, visited: inout Set<UUID>) {
        guard visited.insert(folder.id).inserted else { return }
        folder.deletedAt = date
        for nb in folder.notebooks where nb.deletedAt == nil {
            nb.deletedAt = date
        }
        for child in folder.subfolders where child.deletedAt == nil {
            markFolderSubtreeDeleted(child, date: date, visited: &visited)
        }
    }

    public static func moveNotebookToTrash(_ notebook: Notebook, in context: ModelContext) {
        notebook.deletedAt = Date()
        try? context.save()
    }

    public static func movePageToTrash(_ page: NotePage, in context: ModelContext) {
        guard let notebook = page.notebook else { return }
        page.deletedAt = Date()
        notebook.reindexPages()
        let maxValidIdx = max(0, notebook.sortedPages.count - 1)
        if notebook.lastOpenedPageIndex > maxValidIdx {
            notebook.lastOpenedPageIndex = maxValidIdx
        }
        notebook.updatedAt = Date()
        try? context.save()
    }

    // MARK: - Restore from Trash

    public static func restoreFolder(_ folder: NoteFolder, in context: ModelContext) {
        if let parent = folder.parentFolder, parent.deletedAt != nil {
            // If parent folder is still trashed, restore this folder cleanly to library root
            folder.parentFolder = nil
        }
        var visited: Set<UUID> = []
        restoreFolderSubtree(folder, visited: &visited)
        folder.updatedAt = Date()
        try? context.save()
    }

    private static func restoreFolderSubtree(_ folder: NoteFolder, visited: inout Set<UUID>) {
        guard visited.insert(folder.id).inserted else { return }
        folder.deletedAt = nil
        for nb in folder.notebooks {
            nb.deletedAt = nil
        }
        for child in folder.subfolders {
            restoreFolderSubtree(child, visited: &visited)
        }
    }

    public static func restoreNotebook(_ notebook: Notebook, in context: ModelContext) {
        if let parent = notebook.folder, parent.deletedAt != nil {
            notebook.folder = nil
        }
        notebook.deletedAt = nil
        notebook.updatedAt = Date()
        try? context.save()
    }

    public static func restorePage(_ page: NotePage, in context: ModelContext) {
        guard let notebook = page.notebook else { return }
        if notebook.deletedAt != nil {
            restoreNotebook(notebook, in: context)
        }
        page.pageIndex = notebook.sortedPages.count
        page.deletedAt = nil
        notebook.reindexPages()
        notebook.updatedAt = Date()
        try? context.save()
    }

    // MARK: - Permanent Deletion & Disk Purge

    public static func permanentlyDeleteFolder(_ folder: NoteFolder, in context: ModelContext) {
        deleteFolderRecord(folder, in: context)
        try? context.save()
    }

    public static func permanentlyDeleteNotebook(_ notebook: Notebook, in context: ModelContext) {
        deleteNotebookRecord(notebook, in: context)
        try? context.save()
    }

    public static func permanentlyDeletePage(_ page: NotePage, in context: ModelContext) {
        deletePageRecord(page, in: context)
        try? context.save()
    }

    private static func deleteFolderRecord(_ folder: NoteFolder, in context: ModelContext) {
        let notebookIDs = folder.collectAllDescendantNotebookIDs()
        NoteStorageManager.shared.deleteFolderStorage(notebookIDs: notebookIDs)
        context.delete(folder)
    }

    private static func deleteNotebookRecord(_ notebook: Notebook, in context: ModelContext) {
        NoteStorageManager.shared.deleteNotebookStorage(notebookID: notebook.id)
        context.delete(notebook)
    }

    private static func deletePageRecord(_ page: NotePage, in context: ModelContext) {
        if let notebookID = page.notebook?.id {
            NoteStorageManager.shared.deletePageStorage(pageID: page.id, in: notebookID)
        }
        context.delete(page)
    }

    public static func emptyAllTrash(in context: ModelContext) {
        let trashedPages = ((try? context.fetch(FetchDescriptor<NotePage>())) ?? []).filter { $0.deletedAt != nil }
        for page in trashedPages where page.notebook?.deletedAt == nil {
            deletePageRecord(page, in: context)
        }

        let trashedNotebooks = ((try? context.fetch(FetchDescriptor<Notebook>())) ?? []).filter { $0.deletedAt != nil }
        for notebook in trashedNotebooks where notebook.folder?.deletedAt == nil {
            deleteNotebookRecord(notebook, in: context)
        }

        let trashedFolders = ((try? context.fetch(FetchDescriptor<NoteFolder>())) ?? []).filter {
            $0.deletedAt != nil && ($0.parentFolder == nil || $0.parentFolder?.deletedAt == nil)
        }
        for folder in trashedFolders {
            deleteFolderRecord(folder, in: context)
        }
        try? context.save()
    }

    /// Automatically permanently purges trashed items older than 30 days (invoked on app startup).
    public static func purgeExpiredItems(in context: ModelContext) {
        let cutoff = Calendar.current.date(byAdding: .day, value: -retentionDays, to: Date()) ?? Date()
        var didMutate = false

        let expiredPages = ((try? context.fetch(FetchDescriptor<NotePage>())) ?? []).filter {
            if let d = $0.deletedAt { return d < cutoff }
            return false
        }
        for page in expiredPages where page.notebook?.deletedAt == nil {
            deletePageRecord(page, in: context)
            didMutate = true
        }

        let expiredNotebooks = ((try? context.fetch(FetchDescriptor<Notebook>())) ?? []).filter {
            if let d = $0.deletedAt { return d < cutoff }
            return false
        }
        for nb in expiredNotebooks where nb.folder?.deletedAt == nil {
            deleteNotebookRecord(nb, in: context)
            didMutate = true
        }

        let expiredFolders = ((try? context.fetch(FetchDescriptor<NoteFolder>())) ?? []).filter {
            if let d = $0.deletedAt {
                return d < cutoff && ($0.parentFolder == nil || $0.parentFolder?.deletedAt == nil)
            }
            return false
        }
        for folder in expiredFolders {
            deleteFolderRecord(folder, in: context)
            didMutate = true
        }

        if didMutate {
            try? context.save()
        }
    }

    public static func remainingDays(since deletedAt: Date?) -> Int {
        guard let deletedAt else { return retentionDays }
        let elapsed = Calendar.current.dateComponents([.day], from: deletedAt, to: Date()).day ?? 0
        return max(0, retentionDays - elapsed)
    }
}
