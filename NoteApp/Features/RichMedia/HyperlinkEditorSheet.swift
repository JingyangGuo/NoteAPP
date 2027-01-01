import SwiftUI
import SwiftData

private enum HyperlinkTargetType: String, CaseIterable, Identifiable {
    case externalWeb = "外部网页链接"
    case internalPage = "笔记内部页面"

    var id: String { rawValue }
}

/// Modal composer allowing users to bind selected rich text to either:
/// 1. An external `https://` web URL (previewed in-app via `SFSafariViewController`), OR
/// 2. An internal `noteapp://page/<notebookID>/<pageID>` deep link to any page across all notebooks.
public struct HyperlinkEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Notebook.updatedAt, order: .reverse) private var allNotebooks: [Notebook]

    public let currentNotebookID: UUID?
    public let onInsertLink: (URL, String) -> Void

    @State private var targetType: HyperlinkTargetType = .externalWeb
    @State private var displayText: String
    @State private var webURLString: String = "https://"
    @State private var selectedNotebookID: UUID?
    @State private var selectedPageID: UUID?
    @State private var validationMessage: String?

    public init(
        initialDisplayText: String,
        currentNotebookID: UUID?,
        onInsertLink: @escaping (URL, String) -> Void
    ) {
        self.currentNotebookID = currentNotebookID
        self.onInsertLink = onInsertLink
        _displayText = State(initialValue: initialDisplayText)
        _selectedNotebookID = State(initialValue: currentNotebookID)
    }

    private var orderedNotebooks: [Notebook] {
        allNotebooks
            .filter { !$0.isTrashed }
            .sorted { lhs, rhs in
                if lhs.id == currentNotebookID { return true }
                if rhs.id == currentNotebookID { return false }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    private var selectedNotebook: Notebook? {
        if let selectedNotebookID, let match = orderedNotebooks.first(where: { $0.id == selectedNotebookID }) {
            return match
        }
        return orderedNotebooks.first
    }

    private var canInsert: Bool {
        switch targetType {
        case .externalWeb:
            return normalizedExternalURL() != nil
        case .internalPage:
            return selectedNotebook != nil && selectedPageID != nil
        }
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("链接类型") {
                    Picker("类型", selection: $targetType) {
                        ForEach(HyperlinkTargetType.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("显示文本（锚点文字）") {
                    TextField("选中文字或输入自定义显示文字", text: $displayText)
                }

                if targetType == .externalWeb {
                    Section("网页地址 (HTTPS)") {
                        TextField("https://example.com", text: $webURLString)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        if let validationMessage {
                            Text(validationMessage)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        Text("复习模式下点击外部链接将在应用内安全浏览器中直接预览。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section("选择目标笔记本") {
                        if orderedNotebooks.isEmpty {
                            Text("暂无可用笔记本")
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("笔记本", selection: Binding(
                                get: { selectedNotebook?.id },
                                set: { newID in
                                    selectedNotebookID = newID
                                    selectedPageID = orderedNotebooks.first(where: { $0.id == newID })?.sortedPages.first?.id
                                }
                            )) {
                                ForEach(orderedNotebooks) { notebook in
                                    let suffix = (notebook.id == currentNotebookID) ? "（当前）" : ""
                                    Text("\(notebook.title)\(suffix)").tag(Optional(notebook.id))
                                }
                            }
                        }
                    }

                    if let notebook = selectedNotebook {
                        Section("选择跳转页面（共 \(notebook.pageCount) 页）") {
                            ForEach(notebook.sortedPages) { page in
                                let isSelected = (selectedPageID == page.id)
                                Button {
                                    selectedPageID = page.id
                                    if displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        let nbPrefix = (notebook.id == currentNotebookID) ? "" : "《\(notebook.title)》"
                                        displayText = "↗ \(nbPrefix)\(page.displayTitle)"
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        Text("\(page.pageIndex + 1)")
                                            .font(.caption.monospacedDigit().weight(.bold))
                                            .foregroundStyle(isSelected ? .white : .secondary)
                                            .frame(width: 26, height: 22)
                                            .background(
                                                Capsule()
                                                    .fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.16))
                                            )

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(page.displayTitle)
                                                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                                .foregroundStyle(.primary)
                                            Text(page.hasPDFBackground ? "PDF 页面" : page.paperTemplate.displayName)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }

                                        Spacer()

                                        if page.isBookmarked {
                                            Image(systemName: "bookmark.fill")
                                                .font(.caption)
                                                .foregroundStyle(.orange)
                                        }
                                        if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .navigationTitle("插入超链接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("插入") {
                        commitLink()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canInsert)
                }
            }
            .onAppear {
                if selectedNotebookID == nil {
                    selectedNotebookID = orderedNotebooks.first?.id
                }
                if selectedPageID == nil {
                    selectedPageID = selectedNotebook?.sortedPages.first?.id
                }
            }
        }
        .adaptiveSheetFrame(idealWidth: 480, idealHeight: 500)
    }

    private func normalizedExternalURL() -> URL? {
        let trimmed = webURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "https://", trimmed != "http://" else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme),
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    private func commitLink() {
        switch targetType {
        case .externalWeb:
            guard let url = normalizedExternalURL() else {
                validationMessage = "请输入有效的网页地址（例如 https://apple.com）。"
                return
            }
            let text = displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (url.host ?? url.absoluteString)
                : displayText
            onInsertLink(url, text)
            dismiss()

        case .internalPage:
            guard let notebook = selectedNotebook,
                  let pageID = selectedPageID,
                  let page = notebook.sortedPages.first(where: { $0.id == pageID }) else {
                return
            }
            let link = InternalPageLink(notebookID: notebook.id, pageID: page.id)
            let fallbackText = (notebook.id == currentNotebookID)
                ? "↗ \(page.displayTitle)"
                : "↗ 《\(notebook.title)》\(page.displayTitle)"
            let label = displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallbackText : displayText
            onInsertLink(link.url, label)
            dismiss()
        }
    }
}
