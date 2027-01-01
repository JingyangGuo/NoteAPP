import SwiftUI
import SwiftData

public enum PageInsertionPosition: String, CaseIterable, Identifiable, Sendable {
    case afterCurrent = "当前页之后"
    case beforeCurrent = "当前页之前"
    case atEnd = "笔记本末尾"

    public var id: String { rawValue }
}

/// Modal sheet for inserting a new page with a custom template or changing an existing page's template.
public struct AddPageTemplateSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.adaptiveMetrics) private var metrics

    public let notebook: Notebook
    public let editingPage: NotePage?
    public let currentPageIndex: Int
    public let onPageCreated: ((NotePage) -> Void)?
    public let onPageUpdated: ((NotePage) -> Void)?
    public let onRequestImportPDF: (() -> Void)?

    @State private var insertionPosition: PageInsertionPosition = .afterCurrent
    @State private var paperTemplate: PaperTemplate
    @State private var paperColor: PaperColor
    @State private var pageSize: PageSizePreset
    @State private var pageTitle: String

    public init(
        notebook: Notebook,
        editingPage: NotePage? = nil,
        currentPageIndex: Int = 0,
        onPageCreated: ((NotePage) -> Void)? = nil,
        onPageUpdated: ((NotePage) -> Void)? = nil,
        onRequestImportPDF: (() -> Void)? = nil
    ) {
        self.notebook = notebook
        self.editingPage = editingPage
        self.currentPageIndex = currentPageIndex
        self.onPageCreated = onPageCreated
        self.onPageUpdated = onPageUpdated
        self.onRequestImportPDF = onRequestImportPDF

        if let editingPage {
            _paperTemplate = State(initialValue: editingPage.paperTemplate)
            _paperColor = State(initialValue: editingPage.paperColor)
            _pageSize = State(initialValue: Self.closestPreset(for: editingPage.pageSize))
            _pageTitle = State(initialValue: editingPage.title)
        } else {
            _paperTemplate = State(initialValue: notebook.defaultPaperTemplate)
            _paperColor = State(initialValue: notebook.defaultPaperColor)
            _pageSize = State(initialValue: notebook.defaultPageSize)
            _pageTitle = State(initialValue: "")
        }
    }

    private var isEditingExistingPage: Bool { editingPage != nil }

    private static func closestPreset(for size: CGSize) -> PageSizePreset {
        PageSizePreset.allCases.min { lhs, rhs in
            let lDiff = abs(lhs.widthPoints - Double(size.width)) + abs(lhs.heightPoints - Double(size.height))
            let rDiff = abs(rhs.widthPoints - Double(size.width)) + abs(rhs.heightPoints - Double(size.height))
            return lDiff < rDiff
        } ?? .a4Portrait
    }

    private var usesStackedLayout: Bool {
        metrics.tier == .compact || metrics.tier == .narrow
    }

    public var body: some View {
        NavigationStack {
            Group {
                if usesStackedLayout {
                    VStack(spacing: 0) {
                        compactPreviewBanner
                        Divider()
                        configurationForm
                    }
                } else {
                    HStack(spacing: 0) {
                        sidePreviewPane
                            .frame(width: 240)
                            .background(Color(uiColor: .secondarySystemGroupedBackground))

                        Divider()

                        configurationForm
                    }
                }
            }
            .navigationTitle(isEditingExistingPage ? "更改页面模板" : "新增页面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isEditingExistingPage ? "应用" : "添加页面") {
                        commitAction()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .adaptiveSheetFrame(idealWidth: 680, idealHeight: 540)
    }

    private var compactPreviewBanner: some View {
        HStack(spacing: 14) {
            PaperTemplatePreviewView(
                template: paperTemplate,
                paperColor: paperColor,
                aspectRatio: pageSize.aspectRatio
            )
            .frame(width: 58, height: 78)

            VStack(alignment: .leading, spacing: 4) {
                Text(paperTemplate.displayName)
                    .font(.subheadline.weight(.semibold))
                Text("\(paperColor.displayName) · \(pageSize.displayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !isEditingExistingPage, let onRequestImportPDF {
                    Button {
                        onRequestImportPDF()
                        dismiss()
                    } label: {
                        Label("导入 PDF 页面", systemImage: "doc.badge.plus")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private var sidePreviewPane: some View {
        VStack(spacing: 16) {
            Text("实时预览")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            PaperTemplatePreviewView(
                template: paperTemplate,
                paperColor: paperColor,
                aspectRatio: pageSize.aspectRatio
            )
            .frame(maxWidth: 190, maxHeight: 260)
            .animation(.easeInOut(duration: 0.2), value: paperTemplate)
            .animation(.easeInOut(duration: 0.2), value: paperColor)

            VStack(spacing: 4) {
                Text(paperTemplate.displayName)
                    .font(.headline)
                Text(paperTemplate.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if !isEditingExistingPage, let onRequestImportPDF {
                Divider()
                    .padding(.vertical, 6)

                Button {
                    onRequestImportPDF()
                    dismiss()
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "doc.badge.plus")
                            .font(.title2)
                        Text("导入 PDF 作为页面背景")
                            .font(.subheadline.weight(.semibold))
                        Text("支持多页 PDF 自动拆分")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .padding(.horizontal, 10)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }

            Spacer()
        }
        .padding(20)
    }

    private var configurationForm: some View {
        Form {
                    if !isEditingExistingPage {
                        Section("插入位置") {
                            Picker("位置", selection: $insertionPosition) {
                                ForEach(PageInsertionPosition.allCases) { pos in
                                    Text(pos.rawValue).tag(pos)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                    }

                    Section("页面标题（可选，用于目录与内部超链接）") {
                        TextField("例如：第一章 极限与连续", text: $pageTitle)
                    }

                    Section("纸张模板") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 12)], spacing: 12) {
                            ForEach(PaperTemplate.allCases) { template in
                                let isSelected = (paperTemplate == template)
                                Button {
                                    paperTemplate = template
                                } label: {
                                    VStack(spacing: 6) {
                                        PaperTemplatePreviewView(
                                            template: template,
                                            paperColor: paperColor,
                                            aspectRatio: 0.74
                                        )
                                        .frame(height: 88)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2.5)
                                        )
                                        Text(template.displayName)
                                            .font(.caption.weight(isSelected ? .semibold : .regular))
                                            .foregroundStyle(isSelected ? Color.accentColor : .primary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    Section("纸张颜色与尺寸") {
                        HStack(spacing: 10) {
                            ForEach(PaperColor.allCases) { tone in
                                let isSelected = (paperColor == tone)
                                Button {
                                    paperColor = tone
                                } label: {
                                    VStack(spacing: 4) {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(Color(hex: tone.backgroundHex))
                                            .frame(height: 34)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .strokeBorder(
                                                        isSelected ? Color.accentColor : Color.primary.opacity(0.18),
                                                        lineWidth: isSelected ? 2.2 : 1
                                                    )
                                            )
                                        Text(tone.displayName)
                                            .font(.caption2.weight(isSelected ? .semibold : .regular))
                                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)

                        if !isEditingExistingPage {
                            Picker("页面尺寸", selection: $pageSize) {
                                ForEach(PageSizePreset.allCases) { preset in
                                    Text(preset.displayName).tag(preset)
                                }
                            }
                        }
                    }

                    if let editingPage, editingPage.hasPDFBackground {
                        Section {
                            Button(role: .destructive) {
                                editingPage.pdfBackgroundFileName = nil
                                editingPage.pdfBackgroundPageIndex = nil
                                editingPage.paperTemplate = paperTemplate
                                editingPage.paperColor = paperColor
                                editingPage.updatedAt = Date()
                                NoteStorageManager.shared.deleteThumbnail(
                                    for: editingPage.id,
                                    in: notebook.id,
                                    fileName: editingPage.thumbnailFileName
                                )
                                try? modelContext.save()
                                PageThumbnailGenerator.generateAndSaveThumbnailInBackground(for: editingPage)
                                onPageUpdated?(editingPage)
                                dismiss()
                            } label: {
                                Label("移除此页的 PDF 背景并改用纸张模板", systemImage: "doc.badge.gearshape")
                            }
                        }
                    }
        }
        .formStyle(.grouped)
    }

    private func commitAction() {
        let now = Date()
        let cleanedTitle = pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        if let editingPage {
            editingPage.paperTemplate = paperTemplate
            editingPage.paperColor = paperColor
            editingPage.customTemplateID = nil
            editingPage.title = cleanedTitle
            editingPage.updatedAt = now
            notebook.updatedAt = now
            NoteStorageManager.shared.deleteThumbnail(
                for: editingPage.id,
                in: notebook.id,
                fileName: editingPage.thumbnailFileName
            )
            try? modelContext.save()
            PageThumbnailGenerator.generateAndSaveThumbnailInBackground(for: editingPage)
            onPageUpdated?(editingPage)
            dismiss()
            return
        }

        var ordered = notebook.sortedPages
        let clampedAnchor = max(0, min(currentPageIndex, max(0, ordered.count - 1)))
        let insertionIndex: Int
        switch insertionPosition {
        case .beforeCurrent:
            insertionIndex = clampedAnchor
        case .afterCurrent:
            insertionIndex = ordered.isEmpty ? 0 : min(ordered.count, clampedAnchor + 1)
        case .atEnd:
            insertionIndex = ordered.count
        }

        let newPage = NotePage(
            pageIndex: insertionIndex,
            title: cleanedTitle,
            isBookmarked: false,
            paperTemplate: paperTemplate,
            paperColor: paperColor,
            size: pageSize.size,
            notebook: notebook,
            createdAt: now,
            updatedAt: now
        )
        modelContext.insert(newPage)
        ordered.insert(newPage, at: insertionIndex)
        notebook.reindexPages(using: ordered)
        notebook.updatedAt = now

        try? modelContext.save()
        PageThumbnailGenerator.generateAndSaveThumbnailInBackground(for: newPage)

        onPageCreated?(newPage)
        dismiss()
    }
}
