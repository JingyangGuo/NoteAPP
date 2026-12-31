import SwiftUI
import SwiftData

/// Cross-notebook full-text search modal accessible from the Library toolbar or `⌘⇧F`.
/// Searches across all active notebooks asynchronously (PDF text, offline handwriting OCR,
/// rich text boxes, bookmarks, page titles, and tags) with 1-tap deep jump to `(Notebook, NotePage)`.
public struct GlobalSearchSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let notebooks: [Notebook]
    public let onSelectResult: (Notebook, NotePage) -> Void

    private static let recentQueriesDefaultsKey = "com.noteapp.globalSearch.recentQueries.v1"

    @State private var queryText: String = ""
    @State private var selectedSource: NotebookSearchMatchSource? = nil
    @State private var allResults: [GlobalSearchResult] = []
    @State private var isSearching: Bool = false
    @State private var recentQueries: [String] = []
    @State private var searchTask: Task<Void, Never>?
    @FocusState private var isSearchFieldFocused: Bool

    public init(
        notebooks: [Notebook],
        onSelectResult: @escaping (Notebook, NotePage) -> Void
    ) {
        self.notebooks = notebooks
        self.onSelectResult = onSelectResult
    }

    private var filteredResults: [GlobalSearchResult] {
        guard let selectedSource else { return allResults }
        return allResults.filter { $0.source == selectedSource }
    }

    private var trimmedQuery: String {
        queryText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchInputHeader
                Divider()

                if !trimmedQuery.isEmpty {
                    sourceFilterBar
                    Divider()
                }

                resultsBody
            }
            .navigationTitle("全局跨本全文检索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                recentQueries = UserDefaults.standard.stringArray(forKey: Self.recentQueriesDefaultsKey) ?? []
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    isSearchFieldFocused = true
                }
            }
            .onDisappear {
                searchTask?.cancel()
            }
            .onChange(of: queryText) { _, newValue in
                scheduleSearch(for: newValue)
            }
        }
        .adaptiveSheetFrame(idealWidth: 660, idealHeight: 580)
    }

    // MARK: - Search Header

    private var searchInputHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)

            TextField("搜索全部笔记本的 PDF、手写 OCR、富文本、书签或标签…", text: $queryText)
                .textFieldStyle(.plain)
                .focused($isSearchFieldFocused)
                .submitLabel(.search)
                .onSubmit {
                    recordRecentQuery(trimmedQuery)
                    runSearchImmediately(for: trimmedQuery)
                }

            if isSearching {
                ProgressView()
                    .controlSize(.small)
            } else if !queryText.isEmpty {
                Button {
                    queryText = ""
                    allResults = []
                    selectedSource = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Button("搜索") {
                recordRecentQuery(trimmedQuery)
                runSearchImmediately(for: trimmedQuery)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(trimmedQuery.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    // MARK: - Source Filter Chips

    private var sourceFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(
                    title: "全部 (\(allResults.count))",
                    symbol: "sparkles",
                    isSelected: selectedSource == nil
                ) {
                    selectedSource = nil
                }

                ForEach(NotebookSearchMatchSource.allCases) { source in
                    let count = allResults.filter { $0.source == source }.count
                    filterChip(
                        title: "\(source.rawValue) (\(count))",
                        symbol: source.symbolName,
                        isSelected: selectedSource == source
                    ) {
                        selectedSource = (selectedSource == source) ? nil : source
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func filterChip(
        title: String,
        symbol: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.caption2)
                Text(title)
                    .font(.caption.weight(isSelected ? .semibold : .regular))
            }
            .foregroundStyle(isSelected ? .white : .primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.14))
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Results Body

    @ViewBuilder
    private var resultsBody: some View {
        if trimmedQuery.isEmpty {
            idleSearchView
        } else if isSearching && allResults.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在检索 \(notebooks.count) 本笔记本的 PDF、手写与文本内容…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
        } else if filteredResults.isEmpty {
            ContentUnavailableView(
                "未找到「\(trimmedQuery)」",
                systemImage: "doc.text.magnifyingglass",
                description: Text(
                    selectedSource == nil
                        ? "尝试更换关键词；手写页面在停笔自动保存后即加入离线 OCR 搜索索引。"
                        : "当前分类下暂无匹配结果，可切换至「全部」查看其他来源。"
                )
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
        } else {
            List {
                Section("共找到 \(filteredResults.count) 条精准匹配") {
                    ForEach(filteredResults) { hit in
                        Button {
                            openResult(hit)
                        } label: {
                            resultRow(hit)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    private var idleSearchView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !recentQueries.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("最近搜索")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("清空历史") {
                                recentQueries = []
                                UserDefaults.standard.removeObject(forKey: Self.recentQueriesDefaultsKey)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                            ForEach(recentQueries, id: \.self) { recent in
                                Button {
                                    queryText = recent
                                    runSearchImmediately(for: recent)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "clock.arrow.circlepath")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        Text(recent)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 9))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("全局检索范围")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 12) {
                        capabilityCard(icon: "doc.text.magnifyingglass", tint: .blue, title: "导入 PDF 全文", subtitle: "逐页定位原版文字")
                        capabilityCard(icon: "pencil.and.scribble", tint: .orange, title: "手写 OCR 索引", subtitle: "离线识别笔迹内容")
                    }
                    HStack(spacing: 12) {
                        capabilityCard(icon: "textbox", tint: .purple, title: "富文本框", subtitle: "检索所有排版文字")
                        capabilityCard(icon: "bookmark.fill", tint: .pink, title: "书签与标签", subtitle: "跨本直达重点页面")
                    }
                }
            }
            .padding(20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func capabilityCard(icon: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func resultRow(_ hit: GlobalSearchResult) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(hex: hit.notebookCoverColorHex))
                    .frame(width: 10, height: 10)

                Text(hit.notebookTitle)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("第 \(hit.pageNumber) 页")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.accentColor, in: Capsule())

                Label(hit.source.rawValue, systemImage: hit.source.symbolName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
                    .lineLimit(1)

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Text(highlightedSnippet(hit.snippet, matching: trimmedQuery))
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(2)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func highlightedSnippet(_ snippet: String, matching query: String) -> AttributedString {
        var attributed = AttributedString(snippet)
        guard !query.isEmpty else { return attributed }

        var searchRange = attributed.startIndex..<attributed.endIndex
        while let foundRange = attributed[searchRange].range(of: query, options: [.caseInsensitive]) {
            attributed[foundRange].foregroundColor = Color.accentColor
            attributed[foundRange].font = .subheadline.weight(.bold)
            attributed[foundRange].backgroundColor = Color.accentColor.opacity(0.14)
            searchRange = foundRange.upperBound..<attributed.endIndex
        }
        return attributed
    }

    // MARK: - Search Execution

    private func scheduleSearch(for raw: String) {
        searchTask?.cancel()
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            isSearching = false
            allResults = []
            return
        }

        isSearching = true
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            let hits = await NotebookSearchService.searchLibrary(query: cleaned, notebooks: notebooks)
            guard !Task.isCancelled else { return }
            allResults = hits
            isSearching = false
        }
    }

    private func runSearchImmediately(for cleaned: String) {
        searchTask?.cancel()
        guard !cleaned.isEmpty else {
            isSearching = false
            allResults = []
            return
        }
        isSearching = true
        searchTask = Task {
            let hits = await NotebookSearchService.searchLibrary(query: cleaned, notebooks: notebooks)
            guard !Task.isCancelled else { return }
            allResults = hits
            isSearching = false
        }
    }

    private func recordRecentQuery(_ query: String) {
        guard !query.isEmpty else { return }
        var updated = recentQueries.filter { $0.caseInsensitiveCompare(query) != .orderedSame }
        updated.insert(query, at: 0)
        if updated.count > 8 {
            updated = Array(updated.prefix(8))
        }
        recentQueries = updated
        UserDefaults.standard.set(updated, forKey: Self.recentQueriesDefaultsKey)
    }

    private func openResult(_ hit: GlobalSearchResult) {
        recordRecentQuery(trimmedQuery)
        guard let targetNotebook = notebooks.first(where: { $0.id == hit.notebookID && $0.deletedAt == nil }),
              let targetPage = targetNotebook.sortedPages.first(where: { $0.id == hit.pageID }) else {
            return
        }
        HapticFeedbackEngine.shared.toolSelected()
        onSelectResult(targetNotebook, targetPage)
        dismiss()
    }
}
