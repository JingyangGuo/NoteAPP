import SwiftUI
import SwiftData
import UIKit

/// Dedicated Bookmark & Outline management sheet for the active notebook.
/// Supports toggling/naming/coloring the current page bookmark, filtering by ribbon color,
/// searching bookmarked titles, jumping directly to any bookmarked page, and exporting bookmarked pages as PDF.
public struct BookmarksOutlineSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.adaptiveMetrics) private var metrics

    public let notebook: Notebook
    public let currentPage: NotePage?
    public let onSelectPage: (NotePage) -> Void
    public var onExportBookmarkedPDF: (() -> Void)?

    @State private var searchText: String = ""
    @State private var selectedColorHexFilter: String? = nil
    @State private var editingPage: NotePage?
    @State private var draftBookmarkLabel: String = ""
    @State private var draftBookmarkColorHex: String = BookmarkColorPreset.amber.hex

    public init(
        notebook: Notebook,
        currentPage: NotePage?,
        onSelectPage: @escaping (NotePage) -> Void,
        onExportBookmarkedPDF: (() -> Void)? = nil
    ) {
        self.notebook = notebook
        self.currentPage = currentPage
        self.onSelectPage = onSelectPage
        self.onExportBookmarkedPDF = onExportBookmarkedPDF
    }

    private var allBookmarkedPages: [NotePage] {
        notebook.sortedPages.filter(\.isBookmarked)
    }

    private var filteredBookmarks: [NotePage] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return allBookmarkedPages.filter { page in
            let matchesColor: Bool
            if let colorHex = selectedColorHexFilter {
                matchesColor = page.effectiveBookmarkColorHex.caseInsensitiveCompare(colorHex) == .orderedSame
            } else {
                matchesColor = true
            }
            let matchesQuery = query.isEmpty
                || page.resolvedBookmarkTitle.localizedCaseInsensitiveContains(query)
                || page.displayTitle.localizedCaseInsensitiveContains(query)
                || "第 \(page.pageIndex + 1) 页".localizedCaseInsensitiveContains(query)
            return matchesColor && matchesQuery
        }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let page = currentPage {
                    currentPageBookmarkCard(for: page)
                    Divider()
                }

                colorFilterBar
                Divider()

                if filteredBookmarks.isEmpty {
                    emptyBookmarksPlaceholder
                } else {
                    List {
                        ForEach(filteredBookmarks) { page in
                            bookmarkRow(page)
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("书签目录 (\(allBookmarkedPages.count))")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索书签标题或页码")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if let onExportBookmarkedPDF, !allBookmarkedPages.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            onExportBookmarkedPDF()
                            dismiss()
                        } label: {
                            Label("导出书签 PDF", systemImage: "doc.richtext")
                        }
                    }
                }
            }
            .sheet(item: $editingPage) { page in
                bookmarkEditorSheet(for: page)
            }
        }
        .frame(
            minWidth: metrics.safeSheetMinWidth(ideal: 500),
            minHeight: metrics.safeSheetMinHeight(ideal: 520)
        )
    }

    // MARK: - Current Page Quick Action Bar

    private func currentPageBookmarkCard(for page: NotePage) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        (page.isBookmarked ? Color(hex: page.effectiveBookmarkColorHex) : Color.secondary)
                            .opacity(0.16)
                    )
                    .frame(width: 40, height: 40)
                Image(systemName: page.isBookmarked ? "bookmark.fill" : "bookmark")
                    .font(.title3)
                    .foregroundStyle(page.isBookmarked ? Color(hex: page.effectiveBookmarkColorHex) : .secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("当前页：第 \(page.pageIndex + 1) 页")
                    .font(.subheadline.weight(.semibold))
                Text(page.isBookmarked ? "已加入书签 · \(page.resolvedBookmarkTitle)" : "尚未添加书签，可一键标记并命名")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if page.isBookmarked {
                Button {
                    beginEditingBookmark(page)
                } label: {
                    Label("编辑", systemImage: "pencil")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(role: .destructive) {
                    toggleBookmark(page)
                } label: {
                    Image(systemName: "bookmark.slash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Button {
                    addBookmarkAndEdit(page)
                } label: {
                    Label("标记当前页", systemImage: "bookmark.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private var colorFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    selectedColorHexFilter = nil
                } label: {
                    Text("全部 (\(allBookmarkedPages.count))")
                        .font(.caption.weight(selectedColorHexFilter == nil ? .semibold : .regular))
                        .foregroundStyle(selectedColorHexFilter == nil ? .white : .primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(selectedColorHexFilter == nil ? Color.accentColor : Color.secondary.opacity(0.14))
                        )
                }
                .buttonStyle(.plain)

                ForEach(BookmarkColorPreset.allCases) { preset in
                    let isSelected = selectedColorHexFilter?.caseInsensitiveCompare(preset.hex) == .orderedSame
                    let count = allBookmarkedPages.filter {
                        $0.effectiveBookmarkColorHex.caseInsensitiveCompare(preset.hex) == .orderedSame
                    }.count
                    Button {
                        selectedColorHexFilter = isSelected ? nil : preset.hex
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Color(hex: preset.hex))
                                .frame(width: 9, height: 9)
                            Text(count > 0 ? "\(preset.displayName) (\(count))" : preset.displayName)
                                .font(.caption.weight(isSelected ? .semibold : .regular))
                        }
                        .foregroundStyle(isSelected ? .white : .primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(isSelected ? Color(hex: preset.hex) : Color.secondary.opacity(0.12))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func bookmarkRow(_ page: NotePage) -> some View {
        HStack(spacing: 12) {
            Button {
                onSelectPage(page)
                dismiss()
            } label: {
                HStack(spacing: 12) {
                    BookmarkMiniThumbnailView(page: page)
                        .frame(width: 44, height: 58)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: "bookmark.fill")
                                .font(.caption)
                                .foregroundStyle(Color(hex: page.effectiveBookmarkColorHex))
                            Text(page.resolvedBookmarkTitle)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }

                        HStack(spacing: 8) {
                            Text("第 \(page.pageIndex + 1) 页")
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(.secondary)
                            if let bookmarkedAt = page.bookmarkedAt {
                                Text("· \(bookmarkedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }

                    Spacer()

                    if page.id == currentPage?.id {
                        Text("当前页")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                beginEditingBookmark(page)
            } label: {
                Image(systemName: "pencil.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .padding(4)
            }
            .buttonStyle(.borderless)
            .help("编辑书签名称与颜色")
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                toggleBookmark(page)
            } label: {
                Label("移除书签", systemImage: "bookmark.slash")
            }
        }
    }

    private var emptyBookmarksPlaceholder: some View {
        ContentUnavailableView {
            Label(
                allBookmarkedPages.isEmpty ? "暂无书签页面" : "没有匹配的书签",
                systemImage: "bookmark"
            )
        } description: {
            Text(
                allBookmarkedPages.isEmpty
                    ? "点击画布顶部工具栏或缩略图上的书签图标，即可将重点笔记页加入书签目录，并支持一键导出书签 PDF。"
                    : "尝试切换颜色筛选或清除搜索关键词。"
            )
        } actions: {
            if let page = currentPage, !page.isBookmarked, allBookmarkedPages.isEmpty {
                Button {
                    addBookmarkAndEdit(page)
                } label: {
                    Label("立即收藏当前页", systemImage: "bookmark.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Inline Bookmark Name & Color Editor

    private func bookmarkEditorSheet(for page: NotePage) -> some View {
        NavigationStack {
            Form {
                Section("书签名称（导出 PDF 时将同步作为目录书签）") {
                    TextField("例如：高数重点 / 错题精讲 / 第三章总结", text: $draftBookmarkLabel)
                }

                Section("书签分类颜色") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 10)], spacing: 10) {
                        ForEach(BookmarkColorPreset.allCases) { preset in
                            let selected = draftBookmarkColorHex.caseInsensitiveCompare(preset.hex) == .orderedSame
                            Button {
                                draftBookmarkColorHex = preset.hex
                                HapticFeedbackEngine.shared.toolSelected()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "bookmark.fill")
                                        .foregroundStyle(Color(hex: preset.hex))
                                    Text(preset.displayName)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(selected ? Color(hex: preset.hex).opacity(0.18) : Color.secondary.opacity(0.08))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(selected ? Color(hex: preset.hex) : Color.clear, lineWidth: 1.5)
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("编辑第 \(page.pageIndex + 1) 页书签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { editingPage = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        page.isBookmarked = true
                        page.bookmarkLabel = draftBookmarkLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                        page.bookmarkColorHex = draftBookmarkColorHex
                        if page.bookmarkedAt == nil {
                            page.bookmarkedAt = Date()
                        }
                        page.updatedAt = Date()
                        notebook.updatedAt = Date()
                        try? modelContext.save()
                        HapticFeedbackEngine.shared.toolSelected()
                        editingPage = nil
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .frame(
            minWidth: metrics.safeSheetMinWidth(ideal: 400),
            minHeight: metrics.safeSheetMinHeight(ideal: 340)
        )
    }

    // MARK: - Actions

    private func toggleBookmark(_ page: NotePage) {
        page.isBookmarked.toggle()
        page.bookmarkedAt = page.isBookmarked ? Date() : nil
        page.updatedAt = Date()
        notebook.updatedAt = Date()
        try? modelContext.save()
        HapticFeedbackEngine.shared.toolSelected()
    }

    private func addBookmarkAndEdit(_ page: NotePage) {
        page.isBookmarked = true
        page.bookmarkedAt = Date()
        page.updatedAt = Date()
        notebook.updatedAt = Date()
        try? modelContext.save()
        beginEditingBookmark(page)
    }

    private func beginEditingBookmark(_ page: NotePage) {
        draftBookmarkLabel = page.bookmarkLabel.isEmpty ? page.title : page.bookmarkLabel
        draftBookmarkColorHex = page.effectiveBookmarkColorHex
        editingPage = page
    }
}

private struct BookmarkMiniThumbnailView: View {
    let page: NotePage
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                PaperTemplatePreviewView(
                    template: page.paperTemplate,
                    paperColor: page.paperColor,
                    aspectRatio: page.pageSize.width / max(1, page.pageSize.height)
                )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
        )
        .task(id: page.id) {
            image = await PageThumbnailGenerator.loadOrGenerateThumbnailAsync(for: page, maxDimension: 220)
        }
    }
}
