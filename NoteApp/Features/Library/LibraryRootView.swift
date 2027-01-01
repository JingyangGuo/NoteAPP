import SwiftUI
import SwiftData
import UIKit

// MARK: - Library Navigation & Display State

public enum LibrarySection: Hashable, Sendable {
    case allDocuments
    case favorites
    case bookmarks
    case studyCenter
    case recents
    case trash
    case tag(String)
    case folder(UUID)
}

public enum LibrarySortOption: String, CaseIterable, Identifiable, Sendable {
    case updatedDescending = "最近修改"
    case openedDescending = "最近打开"
    case titleAscending = "名称 A-Z"
    case createdDescending = "创建时间"

    public var id: String { rawValue }
}

public enum LibraryLayoutMode: String, CaseIterable, Identifiable, Sendable {
    case grid
    case list

    public var id: String { rawValue }
}

private enum LibrarySheet: Identifiable {
    case createNotebook(folder: NoteFolder?)
    case editNotebook(Notebook)
    case moveNotebook(Notebook)
    case editTags(Notebook)
    case exportPDF(Notebook, PDFExportPageRange)
    case globalSearch
    case accountAuth
    case customTemplates
    case cloudBackup
    case createFolder(parent: NoteFolder?)
    case editFolder(NoteFolder)

    var id: String {
        switch self {
        case .createNotebook(let folder): return "createNotebook-\(folder?.id.uuidString ?? "root")"
        case .editNotebook(let nb): return "editNotebook-\(nb.id.uuidString)"
        case .moveNotebook(let nb): return "moveNotebook-\(nb.id.uuidString)"
        case .editTags(let nb): return "editTags-\(nb.id.uuidString)"
        case .exportPDF(let nb, let range): return "exportPDF-\(nb.id.uuidString)-\(range.rawValue)"
        case .globalSearch: return "globalSearch"
        case .accountAuth: return "accountAuth"
        case .customTemplates: return "customTemplates"
        case .cloudBackup: return "cloudBackup"
        case .createFolder(let parent): return "createFolder-\(parent?.id.uuidString ?? "root")"
        case .editFolder(let folder): return "editFolder-\(folder.id.uuidString)"
        }
    }
}

private struct GlobalBookmarkItem: Identifiable {
    let notebook: Notebook
    let page: NotePage
    var id: UUID { page.id }
}

// MARK: - Library Root View

/// GoodNotes-inspired multi-level iPadOS bookshelf with recursive folder sidebar,
/// breadcrumb bar, live search, sorting, grid/list layout, and full disk-synchronized CRUD.
public struct LibraryRootView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.adaptiveMetrics) private var metrics
    @Environment(\.openWindow) private var openWindow

    @Query(sort: \NoteFolder.sortOrder) private var allFolders: [NoteFolder]
    @Query(sort: \Notebook.updatedAt, order: .reverse) private var allNotebooks: [Notebook]

    public let onOpenNotebook: (Notebook, NotePage?) -> Void

    @State private var auth = AuthManager.shared
    @State private var selectedSection: LibrarySection = .allDocuments
    @State private var searchText: String = ""
    @State private var sortOption: LibrarySortOption = .updatedDescending
    @State private var layoutMode: LibraryLayoutMode = .grid
    @State private var activeSheet: LibrarySheet?
    @State private var notebookPendingDelete: Notebook?
    @State private var folderPendingDelete: NoteFolder?
    @State private var storageSummaryText: String = ""
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic

    public init(onOpenNotebook: @escaping (Notebook, NotePage?) -> Void) {
        self.onOpenNotebook = onOpenNotebook
    }

    public init(onOpenNotebook: @escaping (Notebook) -> Void) {
        self.onOpenNotebook = { notebook, _ in
            onOpenNotebook(notebook)
        }
    }

    // MARK: - Derived Collections

    private var activeFolders: [NoteFolder] {
        allFolders.filter { $0.deletedAt == nil }
    }

    private var activeNotebooks: [Notebook] {
        allNotebooks.filter { $0.deletedAt == nil }
    }

    private var allBookmarkedItems: [GlobalBookmarkItem] {
        var result: [GlobalBookmarkItem] = []
        for nb in activeNotebooks {
            for page in nb.pages where page.deletedAt == nil && page.isBookmarked {
                result.append(GlobalBookmarkItem(notebook: nb, page: page))
            }
        }
        return result.sorted { lhs, rhs in
            let ld = lhs.page.bookmarkedAt ?? lhs.page.updatedAt
            let rd = rhs.page.bookmarkedAt ?? rhs.page.updatedAt
            return ld > rd
        }
    }

    private var filteredGlobalBookmarks: [GlobalBookmarkItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return allBookmarkedItems }
        return allBookmarkedItems.filter { item in
            item.notebook.title.localizedCaseInsensitiveContains(query)
                || item.page.resolvedBookmarkTitle.localizedCaseInsensitiveContains(query)
                || item.page.displayTitle.localizedCaseInsensitiveContains(query)
        }
    }

    private var trashBadgeCount: Int {
        let fCount = allFolders.filter { $0.deletedAt != nil && ($0.parentFolder == nil || $0.parentFolder?.deletedAt == nil) }.count
        let nCount = allNotebooks.filter { $0.deletedAt != nil && ($0.folder == nil || $0.folder?.deletedAt == nil) }.count
        let pCount = activeNotebooks.reduce(0) { sum, nb in
            sum + nb.pages.reduce(0) { $0 + ($1.deletedAt != nil ? 1 : 0) }
        }
        return fCount + nCount + pCount
    }

    /// Computes unique tags AND the exact number of matching active notebooks in a single O(N * P) pass
    /// (avoiding O(T * N * P log P) `sortedPages` sorting inside the sidebar `ForEach`).
    private var tagNotebookSummaries: [(tag: String, notebookCount: Int)] {
        var notebookCountsByTag: [String: Int] = [:]
        for nb in activeNotebooks {
            var notebookTagSet = Set(nb.tags)
            for page in nb.pages where page.deletedAt == nil && !page.tagsCSV.isEmpty {
                notebookTagSet.formUnion(page.tags)
            }
            for tag in notebookTagSet {
                notebookCountsByTag[tag, default: 0] += 1
            }
        }
        return notebookCountsByTag
            .map { (tag: $0.key, notebookCount: $0.value) }
            .sorted { lhs, rhs in
                if lhs.notebookCount != rhs.notebookCount {
                    return lhs.notebookCount > rhs.notebookCount
                }
                return lhs.tag.localizedStandardCompare(rhs.tag) == .orderedAscending
            }
    }

    private var allUniqueTags: [String] {
        tagNotebookSummaries.map(\.tag)
    }

    private var rootFolders: [NoteFolder] {
        activeFolders
            .filter { $0.parentFolder == nil }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    private var currentFolder: NoteFolder? {
        guard case .folder(let folderID) = selectedSection else { return nil }
        return activeFolders.first { $0.id == folderID }
    }

    private var visibleFolders: [NoteFolder] {
        let base: [NoteFolder]
        switch selectedSection {
        case .allDocuments:
            base = searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? rootFolders
                : activeFolders
        case .folder(let id):
            if let folder = activeFolders.first(where: { $0.id == id }) {
                base = folder.sortedSubfolders
            } else {
                base = []
            }
        case .favorites, .bookmarks, .studyCenter, .recents, .trash, .tag:
            base = []
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return base }
        return base.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var visibleNotebooks: [Notebook] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: [Notebook]

        switch selectedSection {
        case .allDocuments:
            base = query.isEmpty
                ? activeNotebooks.filter { $0.folder == nil }
                : activeNotebooks
        case .favorites:
            base = activeNotebooks.filter(\.isFavorite)
        case .bookmarks, .studyCenter:
            base = []
        case .recents:
            base = activeNotebooks.sorted { $0.lastOpenedAt > $1.lastOpenedAt }
        case .trash:
            base = []
        case .tag(let selectedTag):
            base = activeNotebooks.filter { nb in
                nb.tags.contains(selectedTag)
                    || nb.pages.contains(where: { $0.deletedAt == nil && $0.tags.contains(selectedTag) })
            }
        case .folder(let id):
            if let folder = activeFolders.first(where: { $0.id == id }) {
                base = folder.sortedNotebooks
            } else {
                base = []
            }
        }

        let filtered = query.isEmpty
            ? base
            : base.filter { nb in
                nb.title.localizedCaseInsensitiveContains(query)
                    || nb.tags.contains(where: { $0.localizedCaseInsensitiveContains(query) })
                    || nb.pages.contains(where: {
                        $0.deletedAt == nil && (
                            $0.title.localizedCaseInsensitiveContains(query)
                                || ($0.isBookmarked && $0.bookmarkLabel.localizedCaseInsensitiveContains(query))
                                || $0.tags.contains(where: { $0.localizedCaseInsensitiveContains(query) })
                                || $0.recognizedTextIndex.localizedCaseInsensitiveContains(query)
                        )
                    })
            }

        if selectedSection == .recents {
            return filtered.sorted { $0.lastOpenedAt > $1.lastOpenedAt }
        }

        switch sortOption {
        case .updatedDescending:
            return filtered.sorted { $0.updatedAt > $1.updatedAt }
        case .openedDescending:
            return filtered.sorted { $0.lastOpenedAt > $1.lastOpenedAt }
        case .titleAscending:
            return filtered.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .createdDescending:
            return filtered.sorted { $0.createdAt > $1.createdAt }
        }
    }

    private var navigationTitleText: String {
        switch selectedSection {
        case .allDocuments: return "全部文档"
        case .favorites: return "星标收藏"
        case .bookmarks: return "全部书签"
        case .studyCenter: return "学习与专注"
        case .recents: return "最近打开"
        case .trash: return "最近删除"
        case .tag(let tagName): return "#\(tagName)"
        case .folder: return currentFolder?.name ?? "文件夹"
        }
    }

    // MARK: - Body

    public var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebarContent
                .navigationTitle("书架目录")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            activeSheet = .createFolder(parent: currentFolder)
                        } label: {
                            Label("新建文件夹", systemImage: "folder.badge.plus")
                        }
                    }
                }
        } detail: {
            detailShelfContent
                .navigationTitle(navigationTitleText)
                .navigationBarTitleDisplayMode(.large)
                .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索笔记本、文件夹或页面标题")
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        globalSearchButton
                        quickNoteButton
                        accountButton
                        layoutToggleButton
                        sortMenu
                        createActionMenu
                    }
                }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .createNotebook(let folder):
                CreateNotebookSheet(destinationFolder: folder) { created in
                    refreshStorageSize()
                    openNotebook(created)
                }
            case .editNotebook(let notebook):
                CreateNotebookSheet(editingNotebook: notebook) { _ in
                    refreshStorageSize()
                }
            case .moveNotebook(let notebook):
                MoveNotebookFolderSheet(notebook: notebook, allFolders: activeFolders)
            case .editTags(let notebook):
                TagEditorSheet(
                    title: notebook.title,
                    initialTags: notebook.tags,
                    suggestedPool: allUniqueTags
                ) { updatedTags in
                    notebook.tags = updatedTags
                    notebook.updatedAt = Date()
                    try? modelContext.save()
                }
            case .exportPDF(let notebook, let initialRange):
                PDFExportSheet(notebook: notebook, currentPage: nil, initialPageRange: initialRange)
            case .globalSearch:
                GlobalSearchSheet(notebooks: activeNotebooks) { matchedNotebook, matchedPage in
                    openNotebook(matchedNotebook, page: matchedPage)
                }
            case .accountAuth:
                AccountAuthSheet()
            case .customTemplates:
                CustomTemplatesSheet()
            case .cloudBackup:
                BackupSettingsSheet()
            case .createFolder(let parent):
                FolderEditorSheet(parentFolder: parent)
            case .editFolder(let folder):
                FolderEditorSheet(editingFolder: folder)
            }
        }
        .alert(
            "移入回收站？",
            isPresented: Binding(
                get: { notebookPendingDelete != nil },
                set: { if !$0 { notebookPendingDelete = nil } }
            ),
            presenting: notebookPendingDelete
        ) { notebook in
            Button("取消", role: .cancel) { notebookPendingDelete = nil }
            Button("移入回收站", role: .destructive) {
                deleteNotebook(notebook)
                notebookPendingDelete = nil
            }
        } message: { notebook in
            Text("《\(notebook.title)》将移至「最近删除」保留 30 天，期间可随时一键恢复。")
        }
        .alert(
            "移入回收站？",
            isPresented: Binding(
                get: { folderPendingDelete != nil },
                set: { if !$0 { folderPendingDelete = nil } }
            ),
            presenting: folderPendingDelete
        ) { folder in
            Button("取消", role: .cancel) { folderPendingDelete = nil }
            Button("移入回收站", role: .destructive) {
                deleteFolder(folder)
                folderPendingDelete = nil
            }
        } message: { folder in
            Text("文件夹「\(folder.name)」及其中 \(folder.totalNotebookCount) 本笔记本将移至「最近删除」保留 30 天。")
        }
        .onAppear {
            NoteDataContainer.seedInitialNotebookIfNeeded(in: modelContext)
            refreshStorageSize()
        }
        .onReceive(NotificationCenter.default.publisher(for: .noteAppCreateQuickNote)) { _ in
            createAndOpenQuickNote()
        }
        .onReceive(NotificationCenter.default.publisher(for: .noteAppCreateFolder)) { _ in
            activeSheet = .createFolder(parent: currentFolder)
        }
        .onReceive(NotificationCenter.default.publisher(for: .noteAppOpenGlobalSearch)) { _ in
            activeSheet = .globalSearch
        }
    }

    // MARK: - Sidebar

    private var sidebarContent: some View {
        List {
            Section("快捷视图") {
                sidebarSmartRow(
                    title: "全部文档",
                    symbol: "books.vertical.fill",
                    tint: .accentColor,
                    badge: activeNotebooks.count,
                    section: .allDocuments
                )
                sidebarSmartRow(
                    title: "星标收藏",
                    symbol: "star.fill",
                    tint: .orange,
                    badge: activeNotebooks.filter(\.isFavorite).count,
                    section: .favorites
                )
                sidebarSmartRow(
                    title: "全部书签",
                    symbol: "bookmark.fill",
                    tint: .pink,
                    badge: allBookmarkedItems.count,
                    section: .bookmarks
                )
                StudyCenterSidebarRow(
                    isSelected: selectedSection == .studyCenter,
                    onSelect: { selectedSection = .studyCenter }
                )
                sidebarSmartRow(
                    title: "最近打开",
                    symbol: "clock.fill",
                    tint: .teal,
                    badge: min(activeNotebooks.count, 12),
                    section: .recents
                )
                sidebarSmartRow(
                    title: "最近删除",
                    symbol: "trash.fill",
                    tint: .red,
                    badge: trashBadgeCount,
                    section: .trash
                )
            }

            let tagSummaries = tagNotebookSummaries
            if !tagSummaries.isEmpty {
                Section("标签筛选") {
                    ForEach(tagSummaries, id: \.tag) { item in
                        sidebarSmartRow(
                            title: "#\(item.tag)",
                            symbol: "tag.fill",
                            tint: .indigo,
                            badge: item.notebookCount,
                            section: .tag(item.tag)
                        )
                    }
                }
            }

            Section {
                if rootFolders.isEmpty {
                    Button {
                        activeSheet = .createFolder(parent: nil)
                    } label: {
                        Label("创建第一个文件夹", systemImage: "folder.badge.plus")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(rootFolders) { folder in
                        SidebarFolderTreeRow(
                            folder: folder,
                            depth: 0,
                            selectedSection: $selectedSection,
                            onCreateSubfolder: { target in
                                activeSheet = .createFolder(parent: target)
                            },
                            onCreateNotebook: { target in
                                activeSheet = .createNotebook(folder: target)
                            },
                            onEditFolder: { target in
                                activeSheet = .editFolder(target)
                            },
                            onDeleteFolder: { target in
                                folderPendingDelete = target
                            }
                        )
                    }
                }
            } header: {
                HStack {
                    Text("文件夹")
                    Spacer()
                    Text("\(activeFolders.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Section("账号、模板与备份") {
                Button {
                    activeSheet = .accountAuth
                } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(
                                    auth.isSignedIn
                                        ? Color(hex: auth.currentUser?.membershipTier.badgeColorHex ?? "#2563EB")
                                        : Color.accentColor.opacity(0.16)
                                )
                                .frame(width: 28, height: 28)
                            if let user = auth.currentUser, auth.isSignedIn {
                                Text(user.initials)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                            } else {
                                Image(systemName: "person.fill")
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }

                        VStack(alignment: .leading, spacing: 1) {
                            Text(auth.currentUser?.nickname ?? "登录 / 注册账号")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(auth.currentUser?.membershipTier.displayName ?? "云同步与会员免广告预留接口")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, 2)
                }

                Button {
                    activeSheet = .customTemplates
                } label: {
                    Label("自定义纸张模板库", systemImage: "doc.text.image")
                }

                Button {
                    activeSheet = .cloudBackup
                } label: {
                    Label("iCloud Drive 备份与恢复", systemImage: "icloud.and.arrow.up")
                }

                HStack(spacing: 10) {
                    Image(systemName: "internaldrive.fill")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本机离线库")
                            .font(.subheadline.weight(.medium))
                        Text(storageSummaryText.isEmpty ? "正在计算…" : "已占用 \(storageSummaryText)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        refreshStorageSize()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.vertical, 2)
            }
        }
        .listStyle(.sidebar)
    }

    private func sidebarSmartRow(
        title: String,
        symbol: String,
        tint: Color,
        badge: Int,
        section: LibrarySection
    ) -> some View {
        let isSelected = (selectedSection == section)
        return Button {
            selectedSection = section
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.body)
                    .foregroundStyle(isSelected ? .white : tint)
                    .frame(width: 22)
                Text(title)
                    .font(.body.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .white : .primary)
                Spacer()
                if badge > 0 {
                    Text("\(badge)")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(isSelected ? .white.opacity(0.9) : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.white.opacity(0.22) : Color.secondary.opacity(0.14))
                        )
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor : Color.clear)
                .padding(.horizontal, 4)
        )
    }

    // MARK: - Detail Shelf

    private var detailShelfContent: some View {
        VStack(spacing: 0) {
            if selectedSection == .trash {
                TrashBinView {
                    refreshStorageSize()
                }
            } else if selectedSection == .bookmarks {
                globalBookmarksShelfView
            } else if selectedSection == .studyCenter {
                StudyDashboardView(notebooks: activeNotebooks) { selectedNb, targetPage in
                    openNotebook(selectedNb, page: targetPage)
                }
            } else {
                if let folder = currentFolder {
                    breadcrumbBar(for: folder)
                    Divider()
                }

                if visibleFolders.isEmpty && visibleNotebooks.isEmpty {
                    emptyShelfPlaceholder
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: metrics.tier == .compact ? 18 : 26) {
                            if !visibleFolders.isEmpty {
                                foldersSectionView
                            }
                            notebooksSectionView
                        }
                        .padding(metrics.libraryGridPadding)
                    }
                    .background(Color(uiColor: .systemGroupedBackground))
                }
            }

            // Reserved adaptive bottom Ad SDK banner slot (0pt height unless enabled or previewed)
            AdBannerSlotView(placement: .libraryBottomBanner) {
                activeSheet = .accountAuth
            }
        }
    }

    private var globalBookmarksShelfView: some View {
        Group {
            if filteredGlobalBookmarks.isEmpty {
                ContentUnavailableView {
                    Label(
                        allBookmarkedItems.isEmpty ? "还没有添加页面书签" : "未找到匹配的书签",
                        systemImage: "bookmark"
                    )
                } description: {
                    Text("在任意笔记本中点击顶部书签图标，即可把重点页汇总到这里，点击直达对应页面，并支持一键导出书签 PDF。")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .systemGroupedBackground))
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: max(250, metrics.folderCardMinimumWidth + 80), maximum: 420), spacing: 14)],
                        spacing: 14
                    ) {
                        ForEach(filteredGlobalBookmarks) { item in
                            globalBookmarkCard(item)
                        }
                    }
                    .padding(metrics.libraryGridPadding)
                }
                .background(Color(uiColor: .systemGroupedBackground))
            }
        }
    }

    private func globalBookmarkCard(_ item: GlobalBookmarkItem) -> some View {
        HStack(spacing: 12) {
            Button {
                openNotebook(item.notebook, page: item.page)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(hex: item.page.effectiveBookmarkColorHex).opacity(0.16))
                            .frame(width: 44, height: 52)
                        Image(systemName: "bookmark.fill")
                            .font(.title3)
                            .foregroundStyle(Color(hex: item.page.effectiveBookmarkColorHex))
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.page.resolvedBookmarkTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            Text("《\(item.notebook.title)》")
                                .lineLimit(1)
                            Text("· 第 \(item.page.pageIndex + 1) 页")
                                .monospacedDigit()
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        if let ts = item.page.bookmarkedAt {
                            Text(ts.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    openNotebook(item.notebook, page: item.page)
                } label: {
                    Label("直达该书签页", systemImage: "arrow.right.circle")
                }
                Button {
                    activeSheet = .exportPDF(item.notebook, .bookmarkedOnly)
                } label: {
                    Label("导出该笔记本全部书签为 PDF", systemImage: "doc.richtext")
                }
                Divider()
                Button(role: .destructive) {
                    item.page.isBookmarked = false
                    item.page.bookmarkedAt = nil
                    item.page.updatedAt = Date()
                    try? modelContext.save()
                } label: {
                    Label("取消此书签", systemImage: "bookmark.slash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .padding(6)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
                .shadow(color: Color.black.opacity(0.05), radius: 5, x: 0, y: 2)
        )
    }

    private func breadcrumbBar(for folder: NoteFolder) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button {
                    selectedSection = .allDocuments
                } label: {
                    Label("全部文档", systemImage: "house.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                ForEach(folder.breadcrumbPath) { node in
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)

                    Button {
                        selectedSection = .folder(node.id)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: node.iconName)
                                .font(.caption)
                                .foregroundStyle(Color(hex: node.colorHex))
                            Text(node.name)
                                .font(.subheadline.weight(node.id == folder.id ? .semibold : .regular))
                                .foregroundStyle(node.id == folder.id ? .primary : .secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(node.id == folder.id ? Color(hex: node.colorHex).opacity(0.14) : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    @ViewBuilder
    private var foldersSectionView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("文件夹")
                .font(.headline)
                .foregroundStyle(.secondary)

            if layoutMode == .grid {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: metrics.folderCardMinimumWidth, maximum: metrics.folderCardMinimumWidth + 46), spacing: 16)],
                    spacing: 16
                ) {
                    ForEach(visibleFolders) { folder in
                        folderGridCard(folder)
                    }
                }
            } else {
                VStack(spacing: 8) {
                    ForEach(visibleFolders) { folder in
                        folderListRow(folder)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var notebooksSectionView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(selectedSection == .allDocuments && searchText.isEmpty ? "笔记本" : "文档 (\(visibleNotebooks.count))")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Spacer()
            }

            if layoutMode == .grid {
                LazyVGrid(
                    columns: [
                        GridItem(
                            .adaptive(
                                minimum: metrics.notebookCardMinimumWidth,
                                maximum: metrics.notebookCardMaximumWidth
                            ),
                            spacing: metrics.tier == .compact ? 14 : 20
                        )
                    ],
                    spacing: metrics.tier == .compact ? 18 : 24
                ) {
                    if searchText.isEmpty && (selectedSection == .allDocuments || currentFolder != nil) {
                        newNotebookTileCard
                    }
                    ForEach(visibleNotebooks) { notebook in
                        notebookGridCard(notebook)
                    }
                }
            } else {
                VStack(spacing: 10) {
                    ForEach(visibleNotebooks) { notebook in
                        notebookListRow(notebook)
                    }
                }
            }
        }
    }

    private var newNotebookTileCard: some View {
        Button {
            activeSheet = .createNotebook(folder: currentFolder)
        } label: {
            VStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        Color.accentColor.opacity(0.45),
                        style: StrokeStyle(lineWidth: 1.8, dash: [7, 5])
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.accentColor.opacity(0.05))
                    )
                    .aspectRatio(0.74, contentMode: .fit)
                    .overlay {
                        VStack(spacing: 10) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 36))
                                .foregroundStyle(Color.accentColor)
                            Text("新建笔记本")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }

                VStack(spacing: 2) {
                    Text("自定义封面与模板")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("支持康奈尔 / 方格 / 点阵")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func folderGridCard(_ folder: NoteFolder) -> some View {
        Button {
            selectedSection = .folder(folder.id)
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(hex: folder.colorHex).opacity(0.16))
                        .frame(width: 50, height: 50)
                    Image(systemName: folder.iconName)
                        .font(.title2)
                        .foregroundStyle(Color(hex: folder.colorHex))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(folder.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(folder.totalNotebookCount) 本笔记 · \(folder.sortedSubfolders.count) 子目录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                    .shadow(color: Color.black.opacity(0.05), radius: 5, x: 0, y: 2)
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            folderContextMenu(folder)
        }
    }

    private func folderListRow(_ folder: NoteFolder) -> some View {
        Button {
            selectedSection = .folder(folder.id)
        } label: {
            HStack(spacing: 14) {
                Image(systemName: folder.iconName)
                    .font(.title3)
                    .foregroundStyle(Color(hex: folder.colorHex))
                    .frame(width: 34, height: 34)
                    .background(Color(hex: folder.colorHex).opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                Text(folder.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(folder.totalNotebookCount) 本笔记")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .contextMenu {
            folderContextMenu(folder)
        }
    }

    private func notebookGridCard(_ notebook: Notebook) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                openNotebook(notebook)
            } label: {
                NotebookCoverView(notebook: notebook)
            }
            .buttonStyle(.plain)

            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(notebook.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(notebook.updatedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                Menu {
                    notebookContextMenu(notebook)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .padding(4)
                }
            }
            .padding(.horizontal, 2)
        }
        .contextMenu {
            notebookContextMenu(notebook)
        }
    }

    private func notebookListRow(_ notebook: Notebook) -> some View {
        HStack(spacing: 14) {
            Button {
                openNotebook(notebook)
            } label: {
                HStack(spacing: 14) {
                    NotebookCoverView(notebook: notebook, showsBadges: false)
                        .frame(width: 48)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(notebook.title)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                            if notebook.isFavorite {
                                Image(systemName: "star.fill")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }

                        HStack(spacing: 10) {
                            Label("\(notebook.pageCount) 页", systemImage: "doc.on.doc")
                            Label(notebook.defaultPaperTemplate.displayName, systemImage: notebook.defaultPaperTemplate.symbolName)
                            if let folder = notebook.folder {
                                Label(folder.name, systemImage: folder.iconName)
                                    .foregroundStyle(Color(hex: folder.colorHex))
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Text(notebook.updatedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                notebookContextMenu(notebook)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .padding(6)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .contextMenu {
            notebookContextMenu(notebook)
        }
    }

    private var emptyShelfPlaceholder: some View {
        ContentUnavailableView {
            Label(
                searchText.isEmpty ? "这里还没有笔记本" : "未找到匹配文档",
                systemImage: searchText.isEmpty ? "book.closed" : "magnifyingglass"
            )
        } description: {
            Text(
                searchText.isEmpty
                    ? "点击下方按钮创建一个专属笔记本，或建立多级文件夹归类学习资料。"
                    : "尝试更换关键词，或切换至「全部文档」重新搜索。"
            )
        } actions: {
            if searchText.isEmpty {
                HStack(spacing: 12) {
                    Button {
                        activeSheet = .createNotebook(folder: currentFolder)
                    } label: {
                        Label("新建笔记本", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)

                    if selectedSection == .allDocuments || currentFolder != nil {
                        Button {
                            activeSheet = .createFolder(parent: currentFolder)
                        } label: {
                            Label("新建文件夹", systemImage: "folder.badge.plus")
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    // MARK: - Toolbar Controls

    private var globalSearchButton: some View {
        Button {
            activeSheet = .globalSearch
        } label: {
            Label("全局全文搜索", systemImage: "doc.text.magnifyingglass")
        }
        .help("跨本搜索 PDF、手写 OCR、富文本与书签 (⇧⌘F)")
    }

    private var quickNoteButton: some View {
        Button {
            createAndOpenQuickNote()
        } label: {
            Label("快速笔记", systemImage: "square.and.pencil")
        }
        .help("一键创建并打开空白速记本 (⌘N)")
    }

    private var accountButton: some View {
        Button {
            activeSheet = .accountAuth
        } label: {
            if let user = auth.currentUser, auth.isSignedIn {
                HStack(spacing: 5) {
                    Image(systemName: "person.crop.circle.fill")
                        .foregroundStyle(Color(hex: user.membershipTier.badgeColorHex))
                    if metrics.tier != .compact {
                        Text(user.nickname)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                }
            } else {
                Label("账号", systemImage: "person.crop.circle")
            }
        }
        .help("登录 / 注册账号与会员中心")
    }

    private var layoutToggleButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                layoutMode = (layoutMode == .grid) ? .list : .grid
            }
        } label: {
            Image(systemName: layoutMode == .grid ? "list.bullet" : "square.grid.2x2")
        }
        .help(layoutMode == .grid ? "切换为列表视图" : "切换为书架网格视图")
    }

    private var sortMenu: some View {
        Menu {
            Picker("排序方式", selection: $sortOption) {
                ForEach(LibrarySortOption.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
        } label: {
            Label("排序", systemImage: "arrow.up.arrow.down")
        }
    }

    private var createActionMenu: some View {
        Menu {
            Button {
                createAndOpenQuickNote()
            } label: {
                Label("一键快速笔记 (⌘N)", systemImage: "square.and.pencil")
            }
            Button {
                activeSheet = .createNotebook(folder: currentFolder)
            } label: {
                Label("新建笔记本（自定义封面）", systemImage: "book.closed.fill")
            }
            Button {
                activeSheet = .createFolder(parent: currentFolder)
            } label: {
                Label("新建文件夹 (⇧⌘N)", systemImage: "folder.badge.plus")
            }
        } label: {
            Label("新建", systemImage: "plus.circle.fill")
        }
    }

    // MARK: - Context Menus

    @ViewBuilder
    private func notebookContextMenu(_ notebook: Notebook) -> some View {
        Button {
            openNotebook(notebook)
        } label: {
            Label("打开笔记", systemImage: "pencil.and.scribble")
        }

        Button {
            notebook.lastOpenedAt = Date()
            try? modelContext.save()
            openWindow(id: "notebook-window", value: notebook.id)
        } label: {
            Label("在新窗口中打开（双开 / Duo 分屏）", systemImage: "macwindow.badge.plus")
        }

        Button {
            activeSheet = .exportPDF(notebook, .allPages)
        } label: {
            Label("导出笔记本为 PDF", systemImage: "square.and.arrow.up")
        }

        Button {
            notebook.isFavorite.toggle()
            notebook.updatedAt = Date()
            try? modelContext.save()
        } label: {
            Label(notebook.isFavorite ? "取消收藏" : "加入星标收藏", systemImage: notebook.isFavorite ? "star.slash" : "star")
        }

        Button {
            activeSheet = .editNotebook(notebook)
        } label: {
            Label("自定义封面与模板", systemImage: "paintbrush")
        }

        Button {
            activeSheet = .editTags(notebook)
        } label: {
            Label("管理标签 (#Tag)", systemImage: "tag")
        }

        Button {
            activeSheet = .moveNotebook(notebook)
        } label: {
            Label("移动到文件夹…", systemImage: "folder")
        }

        Button {
            duplicateNotebook(notebook)
        } label: {
            Label("创建副本", systemImage: "plus.square.on.square")
        }

        Divider()

        Button(role: .destructive) {
            notebookPendingDelete = notebook
        } label: {
            Label("删除笔记本", systemImage: "trash")
        }
    }

    @ViewBuilder
    private func folderContextMenu(_ folder: NoteFolder) -> some View {
        Button {
            activeSheet = .createNotebook(folder: folder)
        } label: {
            Label("在此文件夹新建笔记本", systemImage: "book.closed.fill")
        }

        Button {
            activeSheet = .createFolder(parent: folder)
        } label: {
            Label("新建子文件夹", systemImage: "folder.badge.plus")
        }

        Button {
            activeSheet = .editFolder(folder)
        } label: {
            Label("编辑 / 移动文件夹", systemImage: "pencil")
        }

        Divider()

        Button(role: .destructive) {
            folderPendingDelete = folder
        } label: {
            Label("删除文件夹", systemImage: "trash")
        }
    }

    // MARK: - Actions & Disk Synchronization

    private func openNotebook(_ notebook: Notebook, page: NotePage? = nil) {
        notebook.lastOpenedAt = Date()
        if let page {
            notebook.lastOpenedPageIndex = page.pageIndex
        }
        try? modelContext.save()
        onOpenNotebook(notebook, page)
    }

    /// Creates a ready-to-write dated Quick Note immediately with zero modal friction (1-tap or `⌘N`).
    private func createAndOpenQuickNote() {
        let now = Date()
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        let title = "快速笔记 \(formatter.string(from: now))"

        let quickNotebook = Notebook(
            title: title,
            coverStyle: .minimal,
            coverColorHex: "#394867",
            coverAccentColorHex: "#212A3E",
            coverSubtitle: "闪念速记",
            coverBadgeSymbol: "bolt.fill",
            defaultPaperTemplate: .ruled,
            defaultPaperColor: .warmCream,
            defaultPageSize: .a4Portrait,
            folder: currentFolder,
            isFavorite: false,
            createdAt: now,
            updatedAt: now
        )
        modelContext.insert(quickNotebook)

        let firstPage = NotePage(
            pageIndex: 0,
            title: "",
            isBookmarked: false,
            paperTemplate: .ruled,
            paperColor: .warmCream,
            size: PageSizePreset.a4Portrait.size,
            notebook: quickNotebook,
            createdAt: now,
            updatedAt: now
        )
        modelContext.insert(firstPage)
        try? modelContext.save()

        PageThumbnailGenerator.generateAndSaveThumbnailInBackground(for: firstPage)
        HapticFeedbackEngine.shared.toolSelected()
        refreshStorageSize()
        openNotebook(quickNotebook, page: firstPage)
    }

    private func duplicateNotebook(_ source: Notebook) {
        let now = Date()
        let clone = Notebook(
            title: "\(source.title) 副本",
            coverStyle: source.coverStyle,
            coverColorHex: source.coverColorHex,
            coverAccentColorHex: source.coverAccentColorHex,
            customCoverImageFileName: source.customCoverImageFileName,
            coverSubtitle: source.coverSubtitle,
            coverBadgeSymbol: source.coverBadgeSymbol,
            customCoverShowTitleOverlay: source.customCoverShowTitleOverlay,
            customCoverDimOpacity: source.customCoverDimOpacity,
            coverTitleOffsetX: source.coverTitleOffsetX,
            coverTitleOffsetY: source.coverTitleOffsetY,
            defaultPaperTemplate: source.defaultPaperTemplate,
            defaultPaperColor: source.defaultPaperColor,
            defaultPageSize: source.defaultPageSize,
            folder: source.folder,
            isFavorite: false,
            createdAt: now,
            updatedAt: now
        )
        clone.tagsCSV = source.tagsCSV
        modelContext.insert(clone)

        var pageIDMapping: [(sourcePageID: UUID, targetPageID: UUID)] = []
        for page in source.sortedPages {
            let newPage = NotePage(
                pageIndex: page.pageIndex,
                title: page.title,
                isBookmarked: page.isBookmarked,
                paperTemplate: page.paperTemplate,
                paperColor: page.paperColor,
                size: page.pageSize,
                drawingFileName: page.drawingFileName,
                elementsFileName: page.elementsFileName,
                thumbnailFileName: page.thumbnailFileName,
                pdfBackgroundFileName: page.pdfBackgroundFileName,
                pdfBackgroundPageIndex: page.pdfBackgroundPageIndex,
                notebook: clone,
                createdAt: now,
                updatedAt: now
            )
            newPage.customTemplateID = page.customTemplateID
            newPage.tagsCSV = page.tagsCSV
            newPage.recognizedTextIndex = page.recognizedTextIndex
            newPage.bookmarkLabel = page.bookmarkLabel
            newPage.bookmarkColorHex = page.bookmarkColorHex
            newPage.bookmarkedAt = page.bookmarkedAt
            modelContext.insert(newPage)
            pageIDMapping.append((sourcePageID: page.id, targetPageID: newPage.id))
        }

        NoteStorageManager.shared.duplicateNotebookStorage(
            from: source.id,
            to: clone.id,
            pageIDMapping: pageIDMapping,
            customCoverFileName: source.customCoverImageFileName
        )

        try? modelContext.save()
        refreshStorageSize()
    }

    private func deleteNotebook(_ notebook: Notebook) {
        TrashBinManager.moveNotebookToTrash(notebook, in: modelContext)
        refreshStorageSize()
    }

    private func deleteFolder(_ folder: NoteFolder) {
        if case .folder(let currentID) = selectedSection,
           folder.containsDescendant(folderID: currentID) {
            selectedSection = folder.parentFolder.map { .folder($0.id) } ?? .allDocuments
        }

        TrashBinManager.moveFolderToTrash(folder, in: modelContext)
        refreshStorageSize()
    }

    private func refreshStorageSize() {
        Task.detached(priority: .utility) {
            let formatted = NoteStorageManager.shared.formattedStorageSize()
            await MainActor.run {
                storageSummaryText = formatted
            }
        }
    }
}

// MARK: - Isolated Study Center Sidebar Row (Prevents 1Hz Pomodoro Ticks from Re-Rendering Bookshelf)

private struct StudyCenterSidebarRow: View {
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var focusStore = StudyFocusStore.shared

    var body: some View {
        let todayMinutes = focusStore.todayFocusMinutes()
        Button(action: onSelect) {
            HStack(spacing: 10) {
                Image(systemName: "timer")
                    .font(.body)
                    .foregroundStyle(isSelected ? .white : .purple)
                    .frame(width: 22)
                Text(focusStore.isTimerRunning ? "学习与专注 · \(focusStore.formattedRemainingTime)" : "学习与专注")
                    .font(.body.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)
                Spacer()
                if todayMinutes > 0 {
                    Text("\(todayMinutes)")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(isSelected ? .white.opacity(0.9) : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.white.opacity(0.22) : Color.secondary.opacity(0.14))
                        )
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor : Color.clear)
                .padding(.horizontal, 4)
        )
    }
}

// MARK: - Recursive Multi-Level Folder Sidebar Row

private struct SidebarFolderTreeRow: View {
    let folder: NoteFolder
    let depth: Int
    @Binding var selectedSection: LibrarySection
    let onCreateSubfolder: (NoteFolder) -> Void
    let onCreateNotebook: (NoteFolder) -> Void
    let onEditFolder: (NoteFolder) -> Void
    let onDeleteFolder: (NoteFolder) -> Void

    @State private var isExpanded: Bool = true

    private var isSelected: Bool {
        selectedSection == .folder(folder.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if !folder.sortedSubfolders.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            isExpanded.toggle()
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                            .frame(width: 18, height: 22)
                    }
                    .buttonStyle(.plain)
                } else {
                    Spacer().frame(width: 18)
                }

                Button {
                    selectedSection = .folder(folder.id)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: folder.iconName)
                            .font(.subheadline)
                            .foregroundStyle(isSelected ? .white : Color(hex: folder.colorHex))
                        Text(folder.name)
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? .white : .primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if folder.totalNotebookCount > 0 {
                            Text("\(folder.totalNotebookCount)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, CGFloat(depth) * 14)
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .contextMenu {
                Button {
                    onCreateNotebook(folder)
                } label: {
                    Label("在此新建笔记本", systemImage: "book.closed.fill")
                }
                Button {
                    onCreateSubfolder(folder)
                } label: {
                    Label("新建子文件夹", systemImage: "folder.badge.plus")
                }
                Button {
                    onEditFolder(folder)
                } label: {
                    Label("编辑文件夹", systemImage: "pencil")
                }
                Divider()
                Button(role: .destructive) {
                    onDeleteFolder(folder)
                } label: {
                    Label("删除文件夹", systemImage: "trash")
                }
            }

            if isExpanded {
                ForEach(folder.sortedSubfolders) { child in
                    SidebarFolderTreeRow(
                        folder: child,
                        depth: depth + 1,
                        selectedSection: $selectedSection,
                        onCreateSubfolder: onCreateSubfolder,
                        onCreateNotebook: onCreateNotebook,
                        onEditFolder: onEditFolder,
                        onDeleteFolder: onDeleteFolder
                    )
                }
            }
        }
        .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
        .listRowSeparator(.hidden)
    }
}

// MARK: - Move Notebook Folder Picker Sheet

private struct MoveNotebookFolderSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.adaptiveMetrics) private var metrics

    let notebook: Notebook
    let allFolders: [NoteFolder]

    @State private var selectedFolderID: UUID?

    init(notebook: Notebook, allFolders: [NoteFolder]) {
        self.notebook = notebook
        self.allFolders = allFolders
        _selectedFolderID = State(initialValue: notebook.folder?.id)
    }

    var body: some View {
        NavigationStack {
            List {
                Button {
                    selectedFolderID = nil
                } label: {
                    HStack {
                        Label("根目录（全部文档）", systemImage: "books.vertical.fill")
                            .foregroundStyle(.primary)
                        Spacer()
                        if selectedFolderID == nil {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.accentColor)
                                .fontWeight(.semibold)
                        }
                    }
                }

                Section("选择目标文件夹") {
                    ForEach(allFolders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { folder in
                        Button {
                            selectedFolderID = folder.id
                        } label: {
                            HStack {
                                Image(systemName: folder.iconName)
                                    .foregroundStyle(Color(hex: folder.colorHex))
                                Text(folder.breadcrumbPath.map(\.name).joined(separator: " / "))
                                    .foregroundStyle(.primary)
                                Spacer()
                                if selectedFolderID == folder.id {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                        .fontWeight(.semibold)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("移动《\(notebook.title)》")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定移动") {
                        notebook.folder = allFolders.first { $0.id == selectedFolderID }
                        notebook.updatedAt = Date()
                        try? modelContext.save()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .frame(
            minWidth: metrics.safeSheetMinWidth(ideal: 420),
            minHeight: metrics.safeSheetMinHeight(ideal: 420)
        )
    }
}
