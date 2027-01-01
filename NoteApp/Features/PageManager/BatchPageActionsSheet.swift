import SwiftUI
import SwiftData
import UIKit

public enum BatchPageTransferMode: String, CaseIterable, Identifiable, Sendable {
    case copy = "复制到目标笔记本"
    case move = "移动到目标笔记本"

    public var id: String { rawValue }
}

/// Modal sheet enabling multi-selected pages from `PageThumbnailSidebarView` to be copied or moved
/// cleanly into another existing notebook (or a brand-new notebook created on the spot), preserving
/// PKDrawing ink, overlays, media, tags, OCR index, bookmarks, custom templates, and PDF backgrounds.
public struct BatchMoveOrCopyPagesSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Query(sort: \Notebook.updatedAt, order: .reverse) private var allNotebooks: [Notebook]

    public let sourceNotebook: Notebook
    public let selectedPages: [NotePage]
    public let canMoveOut: Bool
    public let onCompleted: (_ transferredCount: Int, _ targetTitle: String, _ didMove: Bool) -> Void

    @State private var transferMode: BatchPageTransferMode = .copy
    @State private var selectedTargetNotebookID: UUID?
    @State private var newNotebookTitle: String = ""
    @State private var isCreatingNewTarget: Bool = false
    @State private var errorMessage: String?

    public init(
        sourceNotebook: Notebook,
        selectedPages: [NotePage],
        canMoveOut: Bool,
        onCompleted: @escaping (_ transferredCount: Int, _ targetTitle: String, _ didMove: Bool) -> Void
    ) {
        self.sourceNotebook = sourceNotebook
        self.selectedPages = selectedPages
        self.canMoveOut = canMoveOut
        self.onCompleted = onCompleted
    }

    private var candidateTargetNotebooks: [Notebook] {
        allNotebooks.filter { $0.deletedAt == nil && $0.id != sourceNotebook.id }
    }

    private var isConfirmDisabled: Bool {
        if selectedPages.isEmpty { return true }
        if isCreatingNewTarget {
            return newNotebookTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return selectedTargetNotebookID == nil
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("操作方式（已选 \(selectedPages.count) 页）") {
                    Picker("方式", selection: $transferMode) {
                        Text(BatchPageTransferMode.copy.rawValue).tag(BatchPageTransferMode.copy)
                        if canMoveOut {
                            Text(BatchPageTransferMode.move.rawValue).tag(BatchPageTransferMode.move)
                        }
                    }
                    .pickerStyle(.segmented)

                    if !canMoveOut {
                        Label("为保证当前笔记本至少保留 1 页，全选状态下仅支持「复制」到其他笔记本。", systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if transferMode == .move {
                        Label("移动后原笔记本中的选中页面将移入回收站（30 天内可恢复），目标笔记本立即获得完整副本。", systemImage: "arrow.right.doc.on.clipboard")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("目标笔记本") {
                    Toggle("新建一本目标笔记本接收这些页面", isOn: $isCreatingNewTarget)

                    if isCreatingNewTarget {
                        TextField("输入新笔记本标题，例如：错题精选集", text: $newNotebookTitle)
                    } else if candidateTargetNotebooks.isEmpty {
                        Text("书架中暂无其他笔记本，请打开上方开关新建目标笔记本。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(candidateTargetNotebooks) { target in
                            Button {
                                selectedTargetNotebookID = target.id
                            } label: {
                                HStack(spacing: 12) {
                                    Circle()
                                        .fill(Color(hex: target.coverColorHex))
                                        .frame(width: 14, height: 14)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(target.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text("\(target.pageCount) 页\(target.folder.map { " · \($0.name)" } ?? "")")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    if selectedTargetNotebookID == target.id {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(transferMode == .move ? "批量移动页面" : "批量复制页面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(transferMode == .move ? "确定移动" : "确定复制") {
                        performTransfer()
                    }
                    .fontWeight(.semibold)
                    .disabled(isConfirmDisabled)
                }
            }
            .onAppear {
                if candidateTargetNotebooks.isEmpty {
                    isCreatingNewTarget = true
                    newNotebookTitle = "\(sourceNotebook.title) 精选"
                } else {
                    selectedTargetNotebookID = candidateTargetNotebooks.first?.id
                }
            }
        }
        .adaptiveSheetFrame(idealWidth: 480, idealHeight: 500)
    }

    private func performTransfer() {
        let now = Date()
        let orderedSelection = selectedPages
            .filter { $0.deletedAt == nil }
            .sorted { $0.pageIndex < $1.pageIndex }
        guard !orderedSelection.isEmpty else { return }

        let targetNotebook: Notebook
        if isCreatingNewTarget {
            let trimmed = newNotebookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let created = Notebook(
                title: trimmed.isEmpty ? "新建笔记本" : trimmed,
                coverStyle: sourceNotebook.coverStyle,
                coverColorHex: sourceNotebook.coverColorHex,
                coverAccentColorHex: sourceNotebook.coverAccentColorHex,
                defaultPaperTemplate: sourceNotebook.defaultPaperTemplate,
                defaultPaperColor: sourceNotebook.defaultPaperColor,
                defaultPageSize: sourceNotebook.defaultPageSize,
                folder: sourceNotebook.folder,
                isFavorite: false,
                createdAt: now,
                updatedAt: now
            )
            modelContext.insert(created)
            targetNotebook = created
        } else {
            guard let targetID = selectedTargetNotebookID,
                  let matched = candidateTargetNotebooks.first(where: { $0.id == targetID }) else {
                errorMessage = "请选择一个有效的目标笔记本。"
                return
            }
            targetNotebook = matched
        }

        var targetOrder = targetNotebook.sortedPages
        var createdPages: [NotePage] = []

        do {
            for sourcePage in orderedSelection {
                let newPage = NotePage(
                    pageIndex: targetOrder.count,
                    title: sourcePage.title,
                    isBookmarked: sourcePage.isBookmarked,
                    paperTemplate: sourcePage.paperTemplate,
                    paperColor: sourcePage.paperColor,
                    size: sourcePage.pageSize,
                    drawingFileName: sourcePage.drawingFileName,
                    elementsFileName: sourcePage.elementsFileName,
                    thumbnailFileName: sourcePage.thumbnailFileName,
                    pdfBackgroundFileName: nil,
                    pdfBackgroundPageIndex: nil,
                    notebook: targetNotebook,
                    createdAt: now,
                    updatedAt: now
                )

                let copiedPDFName = try NoteStorageManager.shared.copyPageStorage(
                    from: sourcePage.id,
                    in: sourceNotebook.id,
                    to: newPage.id,
                    in: targetNotebook.id,
                    pdfBackgroundFileName: sourcePage.pdfBackgroundFileName
                )
                if let copiedPDFName {
                    newPage.pdfBackgroundFileName = copiedPDFName
                    newPage.pdfBackgroundPageIndex = sourcePage.pdfBackgroundPageIndex
                }
                newPage.customTemplateID = sourcePage.customTemplateID
                newPage.tagsCSV = sourcePage.tagsCSV
                newPage.recognizedTextIndex = sourcePage.recognizedTextIndex
                newPage.bookmarkLabel = sourcePage.bookmarkLabel
                newPage.bookmarkColorHex = sourcePage.bookmarkColorHex
                newPage.bookmarkedAt = sourcePage.bookmarkedAt

                modelContext.insert(newPage)
                targetOrder.append(newPage)
                createdPages.append(newPage)
            }

            targetNotebook.reindexPages(using: targetOrder)
            targetNotebook.updatedAt = now

            let shouldMove = (transferMode == .move && canMoveOut)
            if shouldMove {
                for sourcePage in orderedSelection {
                    TrashBinManager.movePageToTrash(sourcePage, in: modelContext)
                }
            }

            try modelContext.save()

            for page in createdPages {
                PageThumbnailGenerator.generateAndSaveThumbnailInBackground(for: page)
            }

            HapticFeedbackEngine.shared.tapePathCompleted(at: .zero)
            onCompleted(createdPages.count, targetNotebook.title, shouldMove)
            dismiss()
        } catch {
            errorMessage = "传输页面失败：\(error.localizedDescription)"
        }
    }
}
