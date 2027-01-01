import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Settings & restore console for iCloud Drive / Files full-library backups (#19).
/// Works both with native iCloud entitlements AND free Apple ID sideloaded IPAs via security-scoped iCloud Drive folder bookmarks.
public struct BackupSettingsSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var manager = CloudBackupManager.shared
    @State private var isPickingFolder: Bool = false
    @State private var snapshotPendingRestore: BackupSnapshotInfo?
    @State private var snapshotPendingDelete: BackupSnapshotInfo?
    @State private var errorMessage: String?

    public init() {}

    public var body: some View {
        NavigationStack {
            Form {
                Section("iCloud Drive 备份目录") {
                    HStack(spacing: 12) {
                        Image(systemName: "icloud.and.arrow.up.fill")
                            .font(.title2)
                            .foregroundStyle(.blue)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("当前同步目录")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(manager.linkedFolderDisplayName)
                                .font(.subheadline.weight(.semibold))
                        }
                        Spacer()
                        Button("选择 iCloud 目录") {
                            isPickingFolder = true
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)

                    Text("推荐在弹出的「文件」窗口中进入「iCloud 云盘」并新建/选择一个文件夹（如 NoteAppBackups）。之后重签或重装 App 时，只需重新选定此目录即可一键完整恢复全部手写笔迹、PDF、录音、自定义封面与模板。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle("启动时自动增量备份（每 12 小时）", isOn: $manager.isAutoBackupEnabled)
                }

                Section("立即执行整库备份") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("上次备份时间")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(manager.lastBackupDate?.formatted(date: .abbreviated, time: .shortened) ?? "尚未备份")
                                .font(.subheadline.weight(.medium))
                        }
                        Spacer()
                        Button {
                            Task {
                                do {
                                    _ = try await manager.createFullBackup(in: modelContext)
                                    HapticFeedbackEngine.shared.tapePathCompleted(at: .zero)
                                } catch {
                                    errorMessage = "备份失败：\(error.localizedDescription)"
                                }
                            }
                        } label: {
                            if manager.isBusy {
                                ProgressView()
                            } else {
                                Label("立即备份全部笔记", systemImage: "arrow.triangle.2.circlepath.icloud")
                                    .fontWeight(.semibold)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(manager.isBusy)
                    }

                    if let status = manager.statusMessage {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }

                Section {
                    if manager.isRefreshingSnapshots && manager.availableSnapshots.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在扫描备份目录中的历史快照…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    } else if manager.availableSnapshots.isEmpty {
                        Text("所选目录下暂无备份快照。点击上方「立即备份全部笔记」生成第一份完整备份。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(manager.availableSnapshots) { snapshot in
                            HStack(spacing: 12) {
                                Image(systemName: "externaldrive.badge.icloud")
                                    .foregroundStyle(.blue)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(snapshot.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.subheadline.weight(.semibold))
                                    Text("\(snapshot.notebookCount) 本笔记本 · \(snapshot.pageCount) 页 · \(snapshot.formattedSize)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("恢复") {
                                    snapshotPendingRestore = snapshot
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(manager.isBusy)

                                Button(role: .destructive) {
                                    snapshotPendingDelete = snapshot
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(manager.isBusy)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    snapshotPendingDelete = snapshot
                                } label: {
                                    Label("删除快照", systemImage: "trash")
                                }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("历史备份快照（共 \(manager.availableSnapshots.count) 份）")
                        if manager.isRefreshingSnapshots {
                            Spacer()
                            ProgressView()
                                .controlSize(.mini)
                        }
                    }
                }
            }
            .navigationTitle("iCloud Drive 备份与恢复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                manager.refreshLinkedFolderStatus()
                manager.refreshSnapshotList()
            }
            .fileImporter(
                isPresented: $isPickingFolder,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        do {
                            try manager.linkBackupDestinationFolder(url)
                        } catch {
                            errorMessage = "目录授权失败：\(error.localizedDescription)"
                        }
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
            .alert(
                "从备份快照恢复？",
                isPresented: Binding(
                    get: { snapshotPendingRestore != nil },
                    set: { if !$0 { snapshotPendingRestore = nil } }
                ),
                presenting: snapshotPendingRestore
            ) { snapshot in
                Button("取消", role: .cancel) { snapshotPendingRestore = nil }
                Button("覆盖并恢复", role: .destructive) {
                    Task {
                        do {
                            try await manager.restoreFromSnapshot(snapshot, in: modelContext)
                            HapticFeedbackEngine.shared.tapePathCompleted(at: .zero)
                        } catch {
                            errorMessage = "恢复失败：\(error.localizedDescription)"
                        }
                        snapshotPendingRestore = nil
                    }
                }
            } message: { snapshot in
                Text("将使用 \(snapshot.createdAt.formatted(date: .abbreviated, time: .shortened)) 的备份（\(snapshot.notebookCount) 本笔记、\(snapshot.pageCount) 页）恢复当前设备数据。")
            }
            .alert(
                "删除历史备份快照？",
                isPresented: Binding(
                    get: { snapshotPendingDelete != nil },
                    set: { if !$0 { snapshotPendingDelete = nil } }
                ),
                presenting: snapshotPendingDelete
            ) { snapshot in
                Button("取消", role: .cancel) { snapshotPendingDelete = nil }
                Button("永久删除", role: .destructive) {
                    do {
                        try manager.deleteSnapshot(snapshot)
                        HapticFeedbackEngine.shared.toolSelected()
                    } catch {
                        errorMessage = "删除快照失败：\(error.localizedDescription)"
                    }
                    snapshotPendingDelete = nil
                }
            } message: { snapshot in
                Text("将删除 \(snapshot.displayName)（占用 \(snapshot.formattedSize)），释放存储空间，不影响当前本地笔记。")
            }
            .alert(
                "操作提示",
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )
            ) {
                Button("确定", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .adaptiveSheetFrame(idealWidth: 580, idealHeight: 520)
    }
}
