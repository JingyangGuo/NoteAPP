import Foundation
import SwiftData

/// Multi-level hierarchical folder persisted via SwiftData.
@Model
public final class NoteFolder {
    public var id: UUID
    public var name: String
    public var colorHex: String
    public var iconName: String
    public var sortOrder: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date? = nil

    /// Optional parent folder (`nil` represents a top-level folder in the library root).
    public var parentFolder: NoteFolder?

    /// Nested child folders deleted in cascade when this folder is removed.
    @Relationship(deleteRule: .cascade, inverse: \NoteFolder.parentFolder)
    public var subfolders: [NoteFolder] = []

    /// Notebooks contained directly inside this folder.
    @Relationship(deleteRule: .cascade, inverse: \Notebook.folder)
    public var notebooks: [Notebook] = []

    public init(
        id: UUID = UUID(),
        name: String,
        colorHex: String = "#3B82F6",
        iconName: String = "folder.fill",
        sortOrder: Int = 0,
        parentFolder: NoteFolder? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.iconName = iconName
        self.sortOrder = sortOrder
        self.parentFolder = parentFolder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    // MARK: - Computed Helpers

    public var isTrashed: Bool {
        deletedAt != nil
    }

    public var sortedSubfolders: [NoteFolder] {
        subfolders
            .filter { $0.deletedAt == nil }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder {
                    return lhs.sortOrder < rhs.sortOrder
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    public var sortedNotebooks: [Notebook] {
        notebooks
            .filter { $0.deletedAt == nil }
            .sorted { lhs, rhs in
                lhs.updatedAt > rhs.updatedAt
            }
    }

    /// Breadcrumb chain from root-most ancestor down to this folder.
    public var breadcrumbPath: [NoteFolder] {
        var path: [NoteFolder] = []
        var visited: Set<UUID> = []
        var cursor: NoteFolder? = self

        while let current = cursor, !visited.contains(current.id) {
            visited.insert(current.id)
            path.append(current)
            cursor = current.parentFolder
        }

        return path.reversed()
    }

    /// Total count of active (non-trashed) notebooks in this folder and all descendant subfolders.
    public var totalNotebookCount: Int {
        collectActiveDescendantNotebookIDs().count
    }

    public func collectActiveDescendantNotebookIDs() -> [UUID] {
        var visitedFolders: Set<UUID> = []
        var notebookIDs: [UUID] = []
        collectNotebooksRecursively(includeTrashed: false, visited: &visitedFolders, into: &notebookIDs)
        return notebookIDs
    }

    /// Collects all notebook UUIDs inside this folder subtree (used to purge local files before permanent delete).
    public func collectAllDescendantNotebookIDs() -> [UUID] {
        var visitedFolders: Set<UUID> = []
        var notebookIDs: [UUID] = []
        collectNotebooksRecursively(includeTrashed: true, visited: &visitedFolders, into: &notebookIDs)
        return notebookIDs
    }

    private func collectNotebooksRecursively(
        includeTrashed: Bool,
        visited: inout Set<UUID>,
        into result: inout [UUID]
    ) {
        guard !visited.contains(id) else { return }
        visited.insert(id)

        for notebook in notebooks where includeTrashed || notebook.deletedAt == nil {
            result.append(notebook.id)
        }
        for child in subfolders where includeTrashed || child.deletedAt == nil {
            child.collectNotebooksRecursively(includeTrashed: includeTrashed, visited: &visited, into: &result)
        }
    }

    /// Prevents invalid cycles when moving folders inside the folder tree.
    public func containsDescendant(folderID: UUID) -> Bool {
        if id == folderID { return true }
        var visited: Set<UUID> = [id]
        return searchDescendant(targetID: folderID, visited: &visited)
    }

    private func searchDescendant(targetID: UUID, visited: inout Set<UUID>) -> Bool {
        for child in subfolders {
            if child.id == targetID { return true }
            if !visited.contains(child.id) {
                visited.insert(child.id)
                if child.searchDescendant(targetID: targetID, visited: &visited) {
                    return true
                }
            }
        }
        return false
    }
}
