import Foundation
import SwiftData
import Observation

// MARK: - Serializable Full-Library Backup Manifest (#19 iCloud Drive 自动/手动备份与还原)

public struct BackupFolderRecord: Codable, Sendable {
    public let id: UUID
    public let name: String
    public let colorHex: String
    public let iconName: String
    public let sortOrder: Int
    public let parentFolderID: UUID?
    public let createdAt: Date
    public let updatedAt: Date
    public let deletedAt: Date?
}

public struct BackupNotebookRecord: Codable, Sendable {
    public let id: UUID
    public let title: String
    public let createdAt: Date
    public let updatedAt: Date
    public let lastOpenedAt: Date
    public let isFavorite: Bool
    public let coverStyleRaw: String
    public let coverColorHex: String
    public let coverAccentColorHex: String
    public let customCoverImageFileName: String?
    public let coverSubtitle: String
    public let coverBadgeSymbol: String
    public let customCoverShowTitleOverlay: Bool
    public let customCoverDimOpacity: Double
    public let coverTitleOffsetX: Double?
    public let coverTitleOffsetY: Double?
    public let defaultPaperTemplateRaw: String
    public let defaultPaperColorRaw: String
    public let defaultPageSizeRaw: String
    public let lastOpenedPageIndex: Int
    public let folderID: UUID?
    public let deletedAt: Date?
    public let tagsCSV: String
}

public struct BackupPageRecord: Codable, Sendable {
    public let id: UUID
    public let notebookID: UUID
    public let pageIndex: Int
    public let title: String
    public let isBookmarked: Bool
    public let paperTemplateRaw: String
    public let paperColorRaw: String
    public let widthPoints: Double
    public let heightPoints: Double
    public let createdAt: Date
    public let updatedAt: Date
    public let drawingFileName: String
    public let elementsFileName: String
    public let thumbnailFileName: String
    public let pdfBackgroundFileName: String?
    public let pdfBackgroundPageIndex: Int?
    public let customTemplateID: String?
    public let deletedAt: Date?
    public let tagsCSV: String
    public let recognizedTextIndex: String
    public let bookmarkLabel: String?
    public let bookmarkColorHex: String?
    public let bookmarkedAt: Date?
}

public struct LibraryBackupManifest: Codable, Sendable {
    public let schemaVersion: Int
    public let createdAt: Date
    public let folders: [BackupFolderRecord]
    public let notebooks: [BackupNotebookRecord]
    public let pages: [BackupPageRecord]
    public let recallRecords: [PageRecallRecord]?
}

public struct BackupSnapshotInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let folderURL: URL
    public let displayName: String
    public let createdAt: Date
    public let notebookCount: Int
    public let pageCount: Int
    public let totalSizeBytes: Int64

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalSizeBytes, countStyle: .file)
    }
}

/// Manages automatic and on-demand full-library backups & 1-tap restores (#19).
/// Supports BOTH native iCloud Ubiquity Container (when signed with iCloud entitlement) AND
/// user-authorized iCloud Drive / Files folder bookmarks (works 100% on free-Apple-ID sideloaded IPAs!).
@MainActor
@Observable
public final class CloudBackupManager {
    public static let shared = CloudBackupManager()

    private let bookmarkDefaultsKey = "com.noteapp.cloudBackupFolderBookmark.v1"
    private let autoBackupEnabledKey = "com.noteapp.cloudBackupAutoEnabled.v1"
    private let lastBackupDateKey = "com.noteapp.cloudBackupLastDate.v1"

    public var isAutoBackupEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isAutoBackupEnabled, forKey: autoBackupEnabledKey)
        }
    }

    public private(set) var linkedFolderDisplayName: String = "未选择（将备份至本地「文件」App）"
    public private(set) var lastBackupDate: Date?
    public private(set) var isBusy: Bool = false
    public private(set) var isRefreshingSnapshots: Bool = false
    public private(set) var statusMessage: String?
    public private(set) var availableSnapshots: [BackupSnapshotInfo] = []

    private var snapshotRefreshTask: Task<Void, Never>?

    private init() {
        self.isAutoBackupEnabled = UserDefaults.standard.bool(forKey: autoBackupEnabledKey)
        if let ts = UserDefaults.standard.object(forKey: lastBackupDateKey) as? Date {
            self.lastBackupDate = ts
        }
        refreshLinkedFolderStatus()
    }

    // MARK: - iCloud Drive / Files Folder Authorization

    public func linkBackupDestinationFolder(_ folderURL: URL) throws {
        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { folderURL.stopAccessingSecurityScopedResource() }
        }

        let bookmark = try folderURL.bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        UserDefaults.standard.set(bookmark, forKey: bookmarkDefaultsKey)
        refreshLinkedFolderStatus()
        refreshSnapshotList()
    }

    public func unlinkBackupFolder() {
        UserDefaults.standard.removeObject(forKey: bookmarkDefaultsKey)
        refreshLinkedFolderStatus()
        refreshSnapshotList()
    }

    public func refreshLinkedFolderStatus() {
        if let url = resolveActiveBackupRootURL(requiresSecurityAccess: false) {
            linkedFolderDisplayName = url.lastPathComponent
        } else if let ubiquity = FileManager.default.url(forUbiquityContainerIdentifier: nil) {
            linkedFolderDisplayName = "iCloud Drive (\(ubiquity.lastPathComponent))"
        } else {
            linkedFolderDisplayName = "我的 iPad / NoteApp / Backups"
        }
    }

    private func resolveActiveBackupRootURL(requiresSecurityAccess: Bool) -> URL? {
        if let bookmarkData = UserDefaults.standard.data(forKey: bookmarkDefaultsKey) {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                if isStale && requiresSecurityAccess {
                    let ok = resolved.startAccessingSecurityScopedResource()
                    defer { if ok { resolved.stopAccessingSecurityScopedResource() } }
                    if let refreshed = try? resolved.bookmarkData(
                        options: .minimalBookmark,
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    ) {
                        UserDefaults.standard.set(refreshed, forKey: bookmarkDefaultsKey)
                    }
                }
                return resolved
            }
        }

        if let ubiquity = FileManager.default.url(forUbiquityContainerIdentifier: nil) {
            return ubiquity
                .appendingPathComponent("Documents", isDirectory: true)
                .appendingPathComponent("NoteAppBackups", isDirectory: true)
        }

        return nil
    }

    private func fallbackLocalBackupRootURL() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return docs.appendingPathComponent("NoteAppBackups", isDirectory: true)
    }

    // MARK: - Automatic Backup Check

    public func performAutoBackupIfDue(in context: ModelContext) async {
        guard isAutoBackupEnabled else { return }
        if let last = lastBackupDate, Date().timeIntervalSince(last) < 12 * 3600 {
            return
        }
        _ = try? await createFullBackup(in: context)
    }

    // MARK: - Create Full Library Snapshot

    @discardableResult
    public func createFullBackup(in context: ModelContext) async throws -> BackupSnapshotInfo {
        isBusy = true
        statusMessage = "正在打包元数据与手写笔迹…"
        defer { isBusy = false }

        let folders = (try? context.fetch(FetchDescriptor<NoteFolder>())) ?? []
        let notebooks = (try? context.fetch(FetchDescriptor<Notebook>())) ?? []
        let pages = (try? context.fetch(FetchDescriptor<NotePage>())) ?? []

        let manifest = LibraryBackupManifest(
            schemaVersion: 1,
            createdAt: Date(),
            folders: folders.map {
                BackupFolderRecord(
                    id: $0.id,
                    name: $0.name,
                    colorHex: $0.colorHex,
                    iconName: $0.iconName,
                    sortOrder: $0.sortOrder,
                    parentFolderID: $0.parentFolder?.id,
                    createdAt: $0.createdAt,
                    updatedAt: $0.updatedAt,
                    deletedAt: $0.deletedAt
                )
            },
            notebooks: notebooks.map {
                BackupNotebookRecord(
                    id: $0.id,
                    title: $0.title,
                    createdAt: $0.createdAt,
                    updatedAt: $0.updatedAt,
                    lastOpenedAt: $0.lastOpenedAt,
                    isFavorite: $0.isFavorite,
                    coverStyleRaw: $0.coverStyleRaw,
                    coverColorHex: $0.coverColorHex,
                    coverAccentColorHex: $0.coverAccentColorHex,
                    customCoverImageFileName: $0.customCoverImageFileName,
                    coverSubtitle: $0.coverSubtitle,
                    coverBadgeSymbol: $0.coverBadgeSymbol,
                    customCoverShowTitleOverlay: $0.customCoverShowTitleOverlay,
                    customCoverDimOpacity: $0.customCoverDimOpacity,
                    coverTitleOffsetX: $0.coverTitleOffsetX,
                    coverTitleOffsetY: $0.coverTitleOffsetY,
                    defaultPaperTemplateRaw: $0.defaultPaperTemplateRaw,
                    defaultPaperColorRaw: $0.defaultPaperColorRaw,
                    defaultPageSizeRaw: $0.defaultPageSizeRaw,
                    lastOpenedPageIndex: $0.lastOpenedPageIndex,
                    folderID: $0.folder?.id,
                    deletedAt: $0.deletedAt,
                    tagsCSV: $0.tagsCSV
                )
            },
            pages: pages.compactMap { page -> BackupPageRecord? in
                guard let nbID = page.notebook?.id else { return nil }
                return BackupPageRecord(
                    id: page.id,
                    notebookID: nbID,
                    pageIndex: page.pageIndex,
                    title: page.title,
                    isBookmarked: page.isBookmarked,
                    paperTemplateRaw: page.paperTemplateRaw,
                    paperColorRaw: page.paperColorRaw,
                    widthPoints: page.widthPoints,
                    heightPoints: page.heightPoints,
                    createdAt: page.createdAt,
                    updatedAt: page.updatedAt,
                    drawingFileName: page.drawingFileName,
                    elementsFileName: page.elementsFileName,
                    thumbnailFileName: page.thumbnailFileName,
                    pdfBackgroundFileName: page.pdfBackgroundFileName,
                    pdfBackgroundPageIndex: page.pdfBackgroundPageIndex,
                    customTemplateID: page.customTemplateID,
                    deletedAt: page.deletedAt,
                    tagsCSV: page.tagsCSV,
                    recognizedTextIndex: page.recognizedTextIndex,
                    bookmarkLabel: page.bookmarkLabel,
                    bookmarkColorHex: page.bookmarkColorHex,
                    bookmarkedAt: page.bookmarkedAt
                )
            },
            recallRecords: ActiveRecallStore.shared.allRecordsSnapshot()
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(manifest)

        let targetRoot = resolveActiveBackupRootURL(requiresSecurityAccess: true) ?? fallbackLocalBackupRootURL()
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let sourceDataDir = appSupport.appendingPathComponent("NoteAppData", isDirectory: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let folderName = "NoteApp-Backup-\(formatter.string(from: manifest.createdAt))"

        let (snapshotURL, snapshotSize): (URL, Int64) = try await Task.detached(priority: .userInitiated) {
            let accessed = targetRoot.startAccessingSecurityScopedResource()
            defer { if accessed { targetRoot.stopAccessingSecurityScopedResource() } }

            let fm = FileManager()
            try fm.createDirectory(at: targetRoot, withIntermediateDirectories: true)

            let destSnapshotDir = targetRoot.appendingPathComponent(folderName, isDirectory: true)
            if fm.fileExists(atPath: destSnapshotDir.path) {
                try fm.removeItem(at: destSnapshotDir)
            }
            try fm.createDirectory(at: destSnapshotDir, withIntermediateDirectories: true)

            // 1. Write SwiftData manifest
            let manifestURL = destSnapshotDir.appendingPathComponent("manifest.json", isDirectory: false)
            try manifestData.write(to: manifestURL, options: [.atomic])

            // 2. Copy all binary PKDrawing, overlay JSON, PDFs, media, custom covers, templates, stickers & study logs
            if fm.fileExists(atPath: sourceDataDir.path) {
                let destDataDir = destSnapshotDir.appendingPathComponent("NoteAppData", isDirectory: true)
                try fm.copyItem(at: sourceDataDir, to: destDataDir)
            }

            let bytes = Self.directorySizeBytes(at: destSnapshotDir)
            return (destSnapshotDir, bytes)
        }.value

        lastBackupDate = manifest.createdAt
        UserDefaults.standard.set(manifest.createdAt, forKey: lastBackupDateKey)
        statusMessage = "备份成功：\(folderName)（\(manifest.notebooks.count) 本笔记，\(manifest.pages.count) 页）"
        refreshSnapshotList()

        return BackupSnapshotInfo(
            id: folderName,
            folderURL: snapshotURL,
            displayName: folderName,
            createdAt: manifest.createdAt,
            notebookCount: manifest.notebooks.count,
            pageCount: manifest.pages.count,
            totalSizeBytes: snapshotSize
        )
    }

    // MARK: - List & Restore Backups

    public func refreshSnapshotList() {
        snapshotRefreshTask?.cancel()
        let root = resolveActiveBackupRootURL(requiresSecurityAccess: true) ?? fallbackLocalBackupRootURL()
        isRefreshingSnapshots = true
        snapshotRefreshTask = Task { [weak self] in
            let snapshots = await Task.detached(priority: .userInitiated) { () -> [BackupSnapshotInfo] in
                let accessed = root.startAccessingSecurityScopedResource()
                defer { if accessed { root.stopAccessingSecurityScopedResource() } }

                let fm = FileManager()
                guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else {
                    return []
                }

                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601

                var parsed: [BackupSnapshotInfo] = []
                for dir in items where dir.lastPathComponent.hasPrefix("NoteApp-Backup-") {
                    if Task.isCancelled { return [] }
                    let manifestURL = dir.appendingPathComponent("manifest.json")
                    guard let data = try? Data(contentsOf: manifestURL),
                          let manifest = try? decoder.decode(LibraryBackupManifest.self, from: data) else {
                        continue
                    }
                    parsed.append(
                        BackupSnapshotInfo(
                            id: dir.lastPathComponent,
                            folderURL: dir,
                            displayName: dir.lastPathComponent,
                            createdAt: manifest.createdAt,
                            notebookCount: manifest.notebooks.count,
                            pageCount: manifest.pages.count,
                            totalSizeBytes: Self.directorySizeBytes(at: dir)
                        )
                    )
                }

                return parsed.sorted { $0.createdAt > $1.createdAt }
            }.value

            guard !Task.isCancelled, let self else { return }
            self.availableSnapshots = snapshots
            self.isRefreshingSnapshots = false
        }
    }

    public func deleteSnapshot(_ snapshot: BackupSnapshotInfo) throws {
        let root = resolveActiveBackupRootURL(requiresSecurityAccess: true) ?? fallbackLocalBackupRootURL()
        let rootAccess = root.startAccessingSecurityScopedResource()
        let snapAccess = snapshot.folderURL.startAccessingSecurityScopedResource()
        defer {
            if snapAccess { snapshot.folderURL.stopAccessingSecurityScopedResource() }
            if rootAccess { root.stopAccessingSecurityScopedResource() }
        }

        if FileManager.default.fileExists(atPath: snapshot.folderURL.path) {
            try FileManager.default.removeItem(at: snapshot.folderURL)
        }
        statusMessage = "已删除历史快照：\(snapshot.displayName)"
        refreshSnapshotList()
    }

    private nonisolated static func directorySizeBytes(at url: URL) -> Int64 {
        let fm = FileManager()
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else {
                continue
            }
            total += Int64(size)
        }
        return total
    }

    public func restoreFromSnapshot(_ snapshot: BackupSnapshotInfo, in context: ModelContext) async throws {
        isBusy = true
        statusMessage = "正在从备份恢复全部笔记与媒体文件…"
        defer { isBusy = false }

        let root = resolveActiveBackupRootURL(requiresSecurityAccess: true) ?? fallbackLocalBackupRootURL()
        let snapshotDir = snapshot.folderURL
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let localDataDir = appSupport.appendingPathComponent("NoteAppData", isDirectory: true)

        // 1. Read manifest & restore NoteAppData files off main thread
        let manifest: LibraryBackupManifest = try await Task.detached(priority: .userInitiated) {
            let rootAccess = root.startAccessingSecurityScopedResource()
            let snapAccess = snapshotDir.startAccessingSecurityScopedResource()
            defer {
                if snapAccess { snapshotDir.stopAccessingSecurityScopedResource() }
                if rootAccess { root.stopAccessingSecurityScopedResource() }
            }

            let manifestURL = snapshotDir.appendingPathComponent("manifest.json")
            let data = try Data(contentsOf: manifestURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode(LibraryBackupManifest.self, from: data)

            let backupDataDir = snapshotDir.appendingPathComponent("NoteAppData", isDirectory: true)
            let fm = FileManager()
            if fm.fileExists(atPath: backupDataDir.path) {
                let parentDir = localDataDir.deletingLastPathComponent()
                try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

                // Stage into a sibling directory FIRST so a failed copy (e.g. disk full / iCloud hiccup)
                // NEVER wipes the user's existing local NoteAppData directory.
                let stagingDir = parentDir.appendingPathComponent("NoteAppData.restore-staging-\(UUID().uuidString)", isDirectory: true)
                let rollbackDir = parentDir.appendingPathComponent("NoteAppData.rollback-\(UUID().uuidString)", isDirectory: true)
                defer {
                    if fm.fileExists(atPath: stagingDir.path) {
                        try? fm.removeItem(at: stagingDir)
                    }
                }

                try fm.copyItem(at: backupDataDir, to: stagingDir)

                let hadExistingLocal = fm.fileExists(atPath: localDataDir.path)
                if hadExistingLocal {
                    try fm.moveItem(at: localDataDir, to: rollbackDir)
                }

                do {
                    try fm.moveItem(at: stagingDir, to: localDataDir)
                    if hadExistingLocal && fm.fileExists(atPath: rollbackDir.path) {
                        try? fm.removeItem(at: rollbackDir)
                    }
                } catch {
                    // Roll back atomically to preserve the user's previous library on swap failure
                    if hadExistingLocal && fm.fileExists(atPath: rollbackDir.path) && !fm.fileExists(atPath: localDataDir.path) {
                        try? fm.moveItem(at: rollbackDir, to: localDataDir)
                    }
                    throw error
                }
            }
            return decoded
        }.value

        // 2. Replace SwiftData entities atomically on MainActor
        let existingPages = (try? context.fetch(FetchDescriptor<NotePage>())) ?? []
        for p in existingPages { context.delete(p) }
        let existingNotebooks = (try? context.fetch(FetchDescriptor<Notebook>())) ?? []
        for nb in existingNotebooks { context.delete(nb) }
        let existingFolders = (try? context.fetch(FetchDescriptor<NoteFolder>())) ?? []
        for f in existingFolders { context.delete(f) }
        try context.save()

        var folderMap: [UUID: NoteFolder] = [:]
        for rec in manifest.folders {
            let folder = NoteFolder(
                id: rec.id,
                name: rec.name,
                colorHex: rec.colorHex,
                iconName: rec.iconName,
                sortOrder: rec.sortOrder,
                parentFolder: nil,
                createdAt: rec.createdAt,
                updatedAt: rec.updatedAt
            )
            folder.deletedAt = rec.deletedAt
            context.insert(folder)
            folderMap[rec.id] = folder
        }
        for rec in manifest.folders {
            if let parentID = rec.parentFolderID {
                folderMap[rec.id]?.parentFolder = folderMap[parentID]
            }
        }

        var notebookMap: [UUID: Notebook] = [:]
        for rec in manifest.notebooks {
            let nb = Notebook(
                id: rec.id,
                title: rec.title,
                coverStyle: CoverStyle(rawValue: rec.coverStyleRaw) ?? .classic,
                coverColorHex: rec.coverColorHex,
                coverAccentColorHex: rec.coverAccentColorHex,
                customCoverImageFileName: rec.customCoverImageFileName,
                coverSubtitle: rec.coverSubtitle,
                coverBadgeSymbol: rec.coverBadgeSymbol,
                customCoverShowTitleOverlay: rec.customCoverShowTitleOverlay,
                customCoverDimOpacity: rec.customCoverDimOpacity,
                coverTitleOffsetX: rec.coverTitleOffsetX ?? 0.0,
                coverTitleOffsetY: rec.coverTitleOffsetY ?? 0.0,
                defaultPaperTemplate: PaperTemplate(rawValue: rec.defaultPaperTemplateRaw) ?? .ruled,
                defaultPaperColor: PaperColor(rawValue: rec.defaultPaperColorRaw) ?? .warmCream,
                defaultPageSize: PageSizePreset(rawValue: rec.defaultPageSizeRaw) ?? .a4Portrait,
                folder: rec.folderID.flatMap { folderMap[$0] },
                isFavorite: rec.isFavorite,
                createdAt: rec.createdAt,
                updatedAt: rec.updatedAt
            )
            nb.lastOpenedAt = rec.lastOpenedAt
            nb.lastOpenedPageIndex = rec.lastOpenedPageIndex
            nb.deletedAt = rec.deletedAt
            nb.tagsCSV = rec.tagsCSV
            context.insert(nb)
            notebookMap[rec.id] = nb
        }

        for rec in manifest.pages {
            guard let nb = notebookMap[rec.notebookID] else { continue }
            let page = NotePage(
                id: rec.id,
                pageIndex: rec.pageIndex,
                title: rec.title,
                isBookmarked: rec.isBookmarked,
                paperTemplate: PaperTemplate(rawValue: rec.paperTemplateRaw) ?? .ruled,
                paperColor: PaperColor(rawValue: rec.paperColorRaw) ?? .warmCream,
                size: CGSize(width: rec.widthPoints, height: rec.heightPoints),
                drawingFileName: rec.drawingFileName,
                elementsFileName: rec.elementsFileName,
                thumbnailFileName: rec.thumbnailFileName,
                pdfBackgroundFileName: rec.pdfBackgroundFileName,
                pdfBackgroundPageIndex: rec.pdfBackgroundPageIndex,
                notebook: nb,
                createdAt: rec.createdAt,
                updatedAt: rec.updatedAt
            )
            page.customTemplateID = rec.customTemplateID
            page.deletedAt = rec.deletedAt
            page.tagsCSV = rec.tagsCSV
            page.recognizedTextIndex = rec.recognizedTextIndex
            page.bookmarkLabel = rec.bookmarkLabel ?? ""
            page.bookmarkColorHex = rec.bookmarkColorHex ?? BookmarkColorPreset.amber.hex
            page.bookmarkedAt = rec.bookmarkedAt
            context.insert(page)
        }

        try context.save()

        // Evict stale bitmaps and reload sidecar stores from the freshly restored NoteAppData directory
        NoteStorageManager.shared.clearAllMemoryCaches()
        CustomTemplateManager.shared.reloadFromDisk()
        StickerLibraryManager.shared.reloadFromDisk()
        StudyFocusStore.shared.reloadFromDisk()
        if let restoredRecall = manifest.recallRecords {
            ActiveRecallStore.shared.replaceAllRecords(restoredRecall)
        }

        statusMessage = "已成功恢复 \(manifest.notebooks.count) 本笔记本（共 \(manifest.pages.count) 页）"
    }
}
