import SwiftUI
import SwiftData

/// Dedicated "Recently Deleted" view (#20 回收站与误删恢复) showing soft-deleted folders,
/// notebooks, and individual pages with 30-day countdown, 1-tap restore, and permanent deletion.
public struct TrashBinView: View {
    @Environment(\.modelContext) private var modelContext

    @Query private var allFolders: [NoteFolder]
    @Query private var allNotebooks: [Notebook]
    @Query private var allPages: [NotePage]

    public let onStorageChanged: () -> Void

    @State private var isConfirmingEmptyTrash: Bool = false

    public init(onStorageChanged: @escaping () -> Void = {}) {
        self.onStorageChanged = onStorageChanged
    }

    private var trashedFolders: [NoteFolder] {
        allFolders
            .filter { $0.deletedAt != nil && ($0.parentFolder == nil || $0.parentFolder?.deletedAt == nil) }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }

    private var trashedNotebooks: [Notebook] {
        allNotebooks
            .filter { $0.deletedAt != nil && ($0.folder == nil || $0.folder?.deletedAt == nil) }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }

    private var trashedPages: [NotePage] {
        allPages
            .filter { $0.deletedAt != nil && ($0.notebook == nil || $0.notebook?.deletedAt == nil) }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }

    private var isEmpty: Bool {
        trashedFolders.isEmpty && trashedNotebooks.isEmpty && trashedPages.isEmpty
    }

    public var body: some View {
        Group {
            if isEmpty {
                ContentUnavailableView(
                    "回收站为空",
                    systemImage: "trash",
                    description: Text("删除的文件夹、笔记本与页面会在此保留 30 天，可随时一键恢复。")
                )
            } else {
                List {
                    Section {
                        HStack(spacing: 10) {
                            Image(systemName: "clock.arrow.circlepath")
                                .foregroundStyle(.orange)
                            Text("回收站中的项目将在删除 30 天后自动永久清理。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("清空回收站", role: .destructive) {
                                isConfirmingEmptyTrash = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    if !trashedFolders.isEmpty {
                        Section("已删除的文件夹 (\(trashedFolders.count))") {
                            ForEach(trashedFolders) { folder in
                                HStack(spacing: 12) {
                                    Image(systemName: folder.iconName)
                                        .font(.title3)
                                        .foregroundStyle(Color(hex: folder.colorHex))
                                        .frame(width: 34, height: 34)
                                        .background(Color(hex: folder.colorHex).opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(folder.name)
                                            .font(.body.weight(.semibold))
                                        Text("剩余 \(TrashBinManager.remainingDays(since: folder.deletedAt)) 天 · 含 \(folder.collectAllDescendantNotebookIDs().count) 本笔记")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("恢复") {
                                        TrashBinManager.restoreFolder(folder, in: modelContext)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)

                                    Button("彻底删除", role: .destructive) {
                                        TrashBinManager.permanentlyDeleteFolder(folder, in: modelContext)
                                        onStorageChanged()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }

                    if !trashedNotebooks.isEmpty {
                        Section("已删除的笔记本 (\(trashedNotebooks.count))") {
                            ForEach(trashedNotebooks) { notebook in
                                HStack(spacing: 12) {
                                    NotebookCoverView(notebook: notebook, showsBadges: false)
                                        .frame(width: 42)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(notebook.title)
                                            .font(.body.weight(.semibold))
                                        Text("剩余 \(TrashBinManager.remainingDays(since: notebook.deletedAt)) 天 · 共 \(notebook.pages.count) 页")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("恢复") {
                                        TrashBinManager.restoreNotebook(notebook, in: modelContext)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)

                                    Button("彻底删除", role: .destructive) {
                                        TrashBinManager.permanentlyDeleteNotebook(notebook, in: modelContext)
                                        onStorageChanged()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }

                    if !trashedPages.isEmpty {
                        Section("已删除的单页 (\(trashedPages.count))") {
                            ForEach(trashedPages) { page in
                                HStack(spacing: 12) {
                                    Image(systemName: page.hasPDFBackground ? "doc.richtext" : page.paperTemplate.symbolName)
                                        .font(.title3)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 34, height: 34)
                                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(page.displayTitle)
                                            .font(.body.weight(.semibold))
                                        Text("所属《\(page.notebook?.title ?? "未知笔记本")》· 剩余 \(TrashBinManager.remainingDays(since: page.deletedAt)) 天")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if page.notebook != nil {
                                        Button("恢复") {
                                            TrashBinManager.restorePage(page, in: modelContext)
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                    } else {
                                        Text("原笔记已删")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }

                                    Button("彻底删除", role: .destructive) {
                                        TrashBinManager.permanentlyDeletePage(page, in: modelContext)
                                        onStorageChanged()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }
            }
        }
        .alert("永久清空回收站？", isPresented: $isConfirmingEmptyTrash) {
            Button("取消", role: .cancel) {}
            Button("全部永久删除", role: .destructive) {
                TrashBinManager.emptyAllTrash(in: modelContext)
                onStorageChanged()
            }
        } message: {
            Text("回收站内的所有文件夹、笔记本和单页以及对应的手写笔迹和媒体文件将被彻底清除，无法找回。")
        }
    }
}
