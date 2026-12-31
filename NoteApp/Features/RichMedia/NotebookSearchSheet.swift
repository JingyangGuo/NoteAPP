import SwiftUI
import UIKit

private enum SearchSheetTab: String, CaseIterable, Identifiable {
    case fullTextSearch = "全文搜索"
    case currentPDFText = "提取当前 PDF 文字"

    var id: String { rawValue }
}

/// In-notebook search & PDF text extraction sheet (#11 PDF 关键词搜索定位高亮 + #15 手写 OCR 搜索).
public struct NotebookSearchSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let notebook: Notebook
    public let currentPage: NotePage?
    public let onSelectResult: (NotebookSearchResult) -> Void
    public let onInsertExtractedQuote: ((String) -> Void)?

    @State private var selectedTab: SearchSheetTab = .fullTextSearch
    @State private var searchQuery: String = ""
    @State private var results: [NotebookSearchResult] = []
    @State private var extractedPDFText: String = ""
    @State private var copiedBanner: Bool = false

    public init(
        notebook: Notebook,
        currentPage: NotePage?,
        onSelectResult: @escaping (NotebookSearchResult) -> Void,
        onInsertExtractedQuote: ((String) -> Void)? = nil
    ) {
        self.notebook = notebook
        self.currentPage = currentPage
        self.onSelectResult = onSelectResult
        self.onInsertExtractedQuote = onInsertExtractedQuote
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("功能", selection: $selectedTab) {
                    ForEach(SearchSheetTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(14)

                Divider()

                if selectedTab == .fullTextSearch {
                    searchTabContent
                } else {
                    pdfTextExtractionTabContent
                }
            }
            .navigationTitle("笔记内搜索与 PDF 文本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                if let currentPage {
                    extractedPDFText = NotebookSearchService.extractPDFPlainText(for: currentPage) ?? ""
                }
            }
        }
        .adaptiveSheetFrame(idealWidth: 560, idealHeight: 500)
    }

    // MARK: - Tab 1: Full-Text Search (PDF + RichText + Handwriting OCR + Tags)

    private var searchTabContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索 PDF 文字、手写 OCR 笔记、富文本或标签…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .onSubmit {
                        runSearch()
                    }
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                        results = []
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                Button("搜索") {
                    runSearch()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            Divider()

            if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView(
                    "输入关键词检索整本笔记",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("同时检索导入的 PDF 内文（点击直接高亮定位）、离线手写识别文字、富文本框及页面标签。")
                )
            } else if results.isEmpty {
                ContentUnavailableView(
                    "未找到「\(searchQuery)」",
                    systemImage: "magnifyingglass",
                    description: Text("请尝试更换关键词；手写页面在停笔自动保存后数秒内完成离线识别索引。")
                )
            } else {
                List(results) { result in
                    Button {
                        onSelectResult(result)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text("第 \(result.pageNumber) 页")
                                    .font(.caption.monospacedDigit().weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor, in: Capsule())

                                Label(result.source.rawValue, systemImage: result.source.symbolName)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.orange)

                                if !result.highlightRectsInPageSpace.isEmpty {
                                    Text("页内高亮 \(result.highlightRectsInPageSpace.count) 处")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }

                            Text(result.snippet)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .onChange(of: searchQuery) { _, _ in
            runSearch()
        }
    }

    // MARK: - Tab 2: Selectable & Copyable Text Extracted from Current PDF Page

    private var pdfTextExtractionTabContent: some View {
        VStack(spacing: 12) {
            if extractedPDFText.isEmpty {
                ContentUnavailableView(
                    "当前页无内置 PDF 文本",
                    systemImage: "doc.plaintext",
                    description: Text("切换到任意导入的文字版 PDF 页面，即可自由选中、复制或摘录到富文本框。")
                )
            } else {
                HStack {
                    Text("可自由长按选中部分文字复制，或一键摘录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        UIPasteboard.general.string = extractedPDFText
                        copiedBanner = true
                        HapticFeedbackEngine.shared.toolSelected()
                    } label: {
                        Label(copiedBanner ? "已复制全文" : "复制全部文字", systemImage: "doc.on.doc")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if let onInsertExtractedQuote {
                        Button {
                            let excerpt = String(extractedPDFText.prefix(240))
                            onInsertExtractedQuote(excerpt)
                            dismiss()
                        } label: {
                            Label("摘录为富文本框", systemImage: "textbox")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                ScrollView {
                    Text(extractedPDFText)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                .padding([.horizontal, .bottom], 16)
            }
        }
    }

    private func runSearch() {
        results = NotebookSearchService.search(query: searchQuery, in: notebook)
    }
}
