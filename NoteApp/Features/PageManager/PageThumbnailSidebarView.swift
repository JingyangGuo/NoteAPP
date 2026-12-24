import SwiftUI
import SwiftData
import UIKit

private enum PageSidebarFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case bookmarked = "书签"

    var id: String { rawValue }
}

private enum PageSidebarSheet: Identifiable {
    case addPage(anchorIndex: Int)
    case editTemplate(NotePage)
    case editPageTags(NotePage)

    var id: String {
        switch self {
        case .addPage(let index): return "addPage-\(index)"
        case .editTemplate(let page): return "editTemplate-\(page.id.uuidString)"
        case .editPageTags(let page): return "editPageTags-\(page.id.uuidString)"
        }
    }
}

/// GoodNotes-style dockable page thumbnail sidebar supporting instant add, duplication,
/// deletion with disk purge, bookmarking, renaming, and native Drag-and-Drop page reordering.
public struct PageThumbnailSidebarView: View {
    @Environment(\.modelContext) private var modelContext

    public let notebook: Notebook
    @Binding public var selectedPageID: UUID?
    /// Bump this token after saving ink/overlay changes so the affected page thumbnail reloads immediately.
    public var thumbnailRefreshToken: UUID
    public var onRequestImportPDF: (() -> Void)?

    @State private var filter: PageSidebarFilter = .all
    @State private var activeSheet: PageSidebarSheet?
    @State private var dropTargetedPageID: UUID?
    @State private var renamingPage: NotePage?
    @State private var renameDraftTitle: String = ""
    @State private var pagePendingDelete: NotePage?
    @State private var localRefreshToken: UUID = UUID()

    public init(
        notebook: Notebook,
        selectedPageID: Binding<UUID?>,
        thumbnailRefreshToken: UUID = UUID(),
        onRequestImportPDF: (() -> Void)? = nil
    ) {
        self.notebook = notebook
        self._selectedPageID = selectedPageID
        self.thumbnailRefreshToken = thumbnailRefreshToken
        self.onRequestImportPDF = onRequestImportPDF
    }

    private var orderedPages: [NotePage] {
        notebook.sortedPages
    }

    private var displayedPages: [NotePage] {
        switch filter {
        case .all:
            return orderedPages
        case .bookmarked:
            return orderedPages.filter(\.isBookmarked)
        }
    }

    private var currentSelectedIndex: Int {
        guard let selectedPageID,
              let idx = orderedPages.firstIndex(where: { $0.id == selectedPageID }) else {
            return max(0, orderedPages.count - 1)
        }
        return idx
    }

    public var body: some View {
        VStack(spacing: 0) {
            sidebarHeader
            Divider()

            if displayedPages.isEmpty {
                emptyFilterState
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            ForEach(displayedPages) { page in
                                PageThumbnailCardView(
                                    page: page,
                                    isSelected: page.id == selectedPageID,
                                    isDropTargeted: dropTargetedPageID == page.id,
                                    canDelete: orderedPages.count > 1,
                                    canMoveUp: page.pageIndex > 0,
                                    canMoveDown: page.pageIndex < orderedPages.count - 1,
                                    refreshKey: "\(thumbnailRefreshToken.uuidString)-\(localRefreshToken.uuidString)-\(page.updatedAt.timeIntervalSince1970)",
                                    onSelect: {
                                        selectPage(page)
                                    },
                                    onToggleBookmark: {
                                        toggleBookmark(page)
                                    },
                                    onInsertAfter: {
                                        activeSheet = .addPage(anchorIndex: page.pageIndex)
                                    },
                                    onDuplicate: {
                                        duplicatePage(page)
                                    },
                                    onEditTemplate: {
                                        activeSheet = .editTemplate(page)
                                    },
                                    onRename: {
                                        renamingPage = page
                                        renameDraftTitle = page.title
                                    },
                                    onEditTags: {
                                        activeSheet = .editPageTags(page)
                                    },
                                    onMoveUp: {
                                        movePage(page, offset: -1)
                                    },
                                    onMoveDown: {
                                        movePage(page, offset: 1)
                                    },
                                    onDelete: {
                                        pagePendingDelete = page
                                    }
                                )
                                .id(page.id)
                                .draggable(page.id.uuidString)
                                .dropDestination(for: String.self) { droppedItems, _ in
                                    guard filter == .all,
                                          let sourceIDString = droppedItems.first,
                                          let sourceID = UUID(uuidString: sourceIDString) else {
                                        return false
                                    }
                                    return reorderPage(sourceID: sourceID, ontoTargetID: page.id)
                                } isTargeted: { targeted in
                                    withAnimation(.easeInOut(duration: 0.14)) {
                                        dropTargetedPageID = targeted ? page.id : (dropTargetedPageID == page.id ? nil : dropTargetedPageID)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .padding(.bottom, 96)
                    }
                    .onChange(of: selectedPageID) { _, newID in
                        if let newID {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                scrollProxy.scrollTo(newID, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .addPage(let anchorIndex):
                AddPageTemplateSheet(
                    notebook: notebook,
                    currentPageIndex: anchorIndex,
                    onPageCreated: { createdPage in
                        selectPage(createdPage)
                        localRefreshToken = UUID()
                    },
                    onRequestImportPDF: onRequestImportPDF
                )
            case .editTemplate(let page):
                AddPageTemplateSheet(
                    notebook: notebook,
                    editingPage: page,
                    currentPageIndex: page.pageIndex,
                    onPageUpdated: { _ in
                        localRefreshToken = UUID()
                    }
                )
            case .editPageTags(let page):
                TagEditorSheet(
                    title: page.displayTitle,
                    initialTags: page.tags,
                    suggestedPool: notebook.tags
                ) { updatedTags in
                    page.tags = updatedTags
                    page.updatedAt = Date()
                    notebook.updatedAt = Date()
                    try? modelContext.save()
                }
            }
        }
        .alert(
            "重命名页面",
            isPresented: Binding(
                get: { renamingPage != nil },
                set: { if !$0 { renamingPage = nil } }
            ),
            presenting: renamingPage
        ) { page in
            TextField("页面标题（留空显示默认页码）", text: $renameDraftTitle)
            Button("取消", role: .cancel) { renamingPage = nil }
            Button("保存") {
                page.title = renameDraftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                page.updatedAt = Date()
                notebook.updatedAt = Date()
                try? modelContext.save()
                renamingPage = nil
            }
        } message: { page in
            Text("为第 \(page.pageIndex + 1) 页设置标题，便于书签检索与内部超链接跳转。")
        }
        .alert(
            "删除第 \((pagePendingDelete?.pageIndex ?? 0) + 1) 页？",
            isPresented: Binding(
                get: { pagePendingDelete != nil },
                set: { if !$0 { pagePendingDelete = nil } }
            ),
            presenting: pagePendingDelete
        ) { page in
            Button("取消", role: .cancel) { pagePendingDelete = nil }
            Button("删除页面", role: .destructive) {
                deletePage(page)
                pagePendingDelete = nil
            }
        } message: { _ in
            Text("该页将移入「最近删除」回收站保留 30 天，期间可随时恢复。")
        }
    }

    // MARK: - Subviews

    private var sidebarHeader: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Text("页面 (\(orderedPages.count))")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Button {
                    quickInsertDefaultPage()
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.bold))
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
                .help("快速添加一页")

                Button {
                    activeSheet = .addPage(anchorIndex: currentSelectedIndex)
                } label: {
                    Image(systemName: "doc.badge.plus")
                        .font(.caption.weight(.semibold))
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("选择纸张模板或导入 PDF")
            }

            Picker("过滤", selection: $filter) {
                Text("全部 (\(orderedPages.count))").tag(PageSidebarFilter.all)
                Text("书签 (\(orderedPages.filter(\.isBookmarked).count))").tag(PageSidebarFilter.bookmarked)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var emptyFilterState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "bookmark.slash")
                .font(.largeTitle)
                .foregroundStyle(.tertiary)
            Text("暂无书签页面")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            Text("点击缩略图右上角的书签图标即可标记重点页。")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Page Management Operations

    private func selectPage(_ page: NotePage) {
        selectedPageID = page.id
        notebook.lastOpenedPageIndex = page.pageIndex
        try? modelContext.save()
    }

    private func toggleBookmark(_ page: NotePage) {
        page.isBookmarked.toggle()
        page.updatedAt = Date()
        try? modelContext.save()
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func quickInsertDefaultPage() {
        let now = Date()
        var ordered = orderedPages
        let insertionIndex = ordered.isEmpty ? 0 : min(ordered.count, currentSelectedIndex + 1)

        let newPage = NotePage(
            pageIndex: insertionIndex,
            title: "",
            isBookmarked: false,
            paperTemplate: notebook.defaultPaperTemplate,
            paperColor: notebook.defaultPaperColor,
            size: notebook.defaultPageSize.size,
            notebook: notebook,
            createdAt: now,
            updatedAt: now
        )
        modelContext.insert(newPage)
        ordered.insert(newPage, at: insertionIndex)
        notebook.reindexPages(using: ordered)
        notebook.updatedAt = now
        try? modelContext.save()

        PageThumbnailGenerator.generateAndSaveThumbnail(for: newPage)
        selectPage(newPage)
        localRefreshToken = UUID()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func duplicatePage(_ source: NotePage) {
        let now = Date()
        var ordered = orderedPages
        let insertionIndex = min(ordered.count, source.pageIndex + 1)

        let clone = NotePage(
            pageIndex: insertionIndex,
            title: source.title.isEmpty ? "" : "\(source.title) 副本",
            isBookmarked: false,
            paperTemplate: source.paperTemplate,
            paperColor: source.paperColor,
            size: source.pageSize,
            drawingFileName: source.drawingFileName,
            elementsFileName: source.elementsFileName,
            thumbnailFileName: source.thumbnailFileName,
            pdfBackgroundFileName: source.pdfBackgroundFileName,
            pdfBackgroundPageIndex: source.pdfBackgroundPageIndex,
            notebook: notebook,
            createdAt: now,
            updatedAt: now
        )
        modelContext.insert(clone)

        try? NoteStorageManager.shared.duplicatePageStorage(
            from: source.id,
            to: clone.id,
            in: notebook.id
        )

        ordered.insert(clone, at: insertionIndex)
        notebook.reindexPages(using: ordered)
        notebook.updatedAt = now
        try? modelContext.save()

        PageThumbnailGenerator.generateAndSaveThumbnail(for: clone)
        selectPage(clone)
        localRefreshToken = UUID()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func reorderPage(sourceID: UUID, ontoTargetID targetID: UUID) -> Bool {
        guard sourceID != targetID else { return false }
        var ordered = orderedPages
        guard let sourceIndex = ordered.firstIndex(where: { $0.id == sourceID }),
              let targetIndex = ordered.firstIndex(where: { $0.id == targetID }) else {
            return false
        }

        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            let moved = ordered.remove(at: sourceIndex)
            ordered.insert(moved, at: targetIndex)
            notebook.reindexPages(using: ordered)
            if let currentID = selectedPageID,
               let updatedSelectedIndex = ordered.firstIndex(where: { $0.id == currentID }) {
                notebook.lastOpenedPageIndex = updatedSelectedIndex
            }
            try? modelContext.save()
        }

        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        return true
    }

    private func movePage(_ page: NotePage, offset: Int) {
        var ordered = orderedPages
        guard let currentIndex = ordered.firstIndex(where: { $0.id == page.id }) else { return }
        let targetIndex = currentIndex + offset
        guard targetIndex >= 0, targetIndex < ordered.count else { return }

        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            ordered.swapAt(currentIndex, targetIndex)
            notebook.reindexPages(using: ordered)
            try? modelContext.save()
        }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func deletePage(_ page: NotePage) {
        var ordered = orderedPages
        guard ordered.count > 1,
              let removeIndex = ordered.firstIndex(where: { $0.id == page.id }) else {
            return
        }

        let deletedID = page.id

        // Move active selection to an adjacent remaining page before soft-deleting
        if selectedPageID == deletedID {
            let fallbackIndex = (removeIndex > 0) ? (removeIndex - 1) : 1
            selectedPageID = ordered[fallbackIndex].id
        }

        TrashBinManager.movePageToTrash(page, in: modelContext)
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
    }
}

// MARK: - Individual Page Thumbnail Card

private struct PageThumbnailCardView: View {
    let page: NotePage
    let isSelected: Bool
    let isDropTargeted: Bool
    let canDelete: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let refreshKey: String

    let onSelect: () -> Void
    let onToggleBookmark: () -> Void
    let onInsertAfter: () -> Void
    let onDuplicate: () -> Void
    let onEditTemplate: () -> Void
    let onRename: () -> Void
    let onEditTags: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onDelete: () -> Void

    @State private var thumbnailImage: UIImage?

    private var aspectRatio: CGFloat {
        let size = page.pageSize
        return max(0.5, min(1.8, size.width / max(1, size.height)))
    }

    var body: some View {
        VStack(spacing: 6) {
            if isDropTargeted {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(height: 4)
                    .padding(.horizontal, 8)
                    .transition(.opacity.combined(with: .scale))
            }

            ZStack(alignment: .topTrailing) {
                Button(action: onSelect) {
                    Group {
                        if let thumbnailImage {
                            Image(uiImage: thumbnailImage)
                                .resizable()
                                .interpolation(.high)
                        } else {
                            PaperTemplatePreviewView(
                                template: page.paperTemplate,
                                paperColor: page.paperColor,
                                aspectRatio: aspectRatio
                            )
                        }
                    }
                    .aspectRatio(aspectRatio, contentMode: .fit)
                    .frame(maxWidth: 168)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isSelected ? Color.accentColor : Color.primary.opacity(0.14),
                                lineWidth: isSelected ? 3 : 1
                            )
                    )
                    .shadow(
                        color: isSelected ? Color.accentColor.opacity(0.24) : Color.black.opacity(0.10),
                        radius: isSelected ? 7 : 4,
                        x: 0,
                        y: 2
                    )
                }
                .buttonStyle(.plain)

                // Bookmark ribbon button
                Button(action: onToggleBookmark) {
                    Image(systemName: page.isBookmarked ? "bookmark.fill" : "bookmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(page.isBookmarked ? .orange : .secondary)
                        .padding(6)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .padding(6)

                // PDF badge on top-left when page uses imported PDF background
                if page.hasPDFBackground {
                    VStack {
                        HStack {
                            Text("PDF")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.red.opacity(0.85), in: Capsule())
                                .padding(6)
                            Spacer()
                        }
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }
            }

            // Footer label & menu
            HStack(spacing: 4) {
                Text("\(page.pageIndex + 1)")
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.16))
                    )

                if !page.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(page.title)
                        .font(.caption)
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 2)

                Menu {
                    pageActionMenuItems
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
            }
            .frame(maxWidth: 168)

            if !page.tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(page.tags.prefix(3), id: \.self) { tag in
                            Text("#\(tag)")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.indigo)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.indigo.opacity(0.12), in: Capsule())
                        }
                    }
                }
                .frame(maxWidth: 168, alignment: .leading)
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            pageActionMenuItems
        }
        .task(id: refreshKey) {
            thumbnailImage = PageThumbnailGenerator.loadOrGenerateThumbnail(for: page)
        }
    }

    @ViewBuilder
    private var pageActionMenuItems: some View {
        Button(action: onInsertAfter) {
            Label("在此页后新增页面", systemImage: "plus.rectangle.on.rectangle")
        }
        Button(action: onDuplicate) {
            Label("复制本页", systemImage: "doc.on.doc")
        }
        Button(action: onEditTemplate) {
            Label("更改纸张模板", systemImage: "doc.text.magnifyingglass")
        }
        Button(action: onRename) {
            Label("重命名页面标题", systemImage: "pencil")
        }
        Button(action: onEditTags) {
            Label("管理页面标签 (#Tag)", systemImage: "tag")
        }
        Button(action: onToggleBookmark) {
            Label(page.isBookmarked ? "取消书签" : "添加书签", systemImage: page.isBookmarked ? "bookmark.slash" : "bookmark")
        }

        Divider()

        if canMoveUp {
            Button(action: onMoveUp) {
                Label("上移一页", systemImage: "arrow.up")
            }
        }
        if canMoveDown {
            Button(action: onMoveDown) {
                Label("下移一页", systemImage: "arrow.down")
            }
        }

        Divider()

        Button(role: .destructive, action: onDelete) {
            Label("删除页面", systemImage: "trash")
        }
        .disabled(!canDelete)
    }
}
