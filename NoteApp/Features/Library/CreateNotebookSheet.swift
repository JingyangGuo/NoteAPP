import SwiftUI
import SwiftData

/// Modal studio sheet for creating a new `Notebook` or editing an existing notebook's cover & paper defaults.
public struct CreateNotebookSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    public let editingNotebook: Notebook?
    public let destinationFolder: NoteFolder?
    public let onCompleted: ((Notebook) -> Void)?

    @State private var title: String
    @State private var coverStyle: CoverStyle
    @State private var coverColorHex: String
    @State private var coverAccentColorHex: String
    @State private var customPrimaryColor: Color
    @State private var customAccentColor: Color
    @State private var paperTemplate: PaperTemplate
    @State private var paperColor: PaperColor
    @State private var pageSize: PageSizePreset
    @State private var applyPaperToExistingPages: Bool = false

    private let suggestedTitles = ["高等数学笔记", "英语词汇与阅读", "产品架构草图", "会议纪要", "错题复盘本"]

    public init(
        editingNotebook: Notebook? = nil,
        destinationFolder: NoteFolder? = nil,
        onCompleted: ((Notebook) -> Void)? = nil
    ) {
        self.editingNotebook = editingNotebook
        self.destinationFolder = destinationFolder
        self.onCompleted = onCompleted

        let initialTitle = editingNotebook?.title ?? ""
        let initialStyle = editingNotebook?.coverStyle ?? .classic
        let initialPrimary = editingNotebook?.coverColorHex ?? CoverColorPreset.allPresets[0].primaryHex
        let initialAccent = editingNotebook?.coverAccentColorHex ?? CoverColorPreset.allPresets[0].accentHex
        let initialTemplate = editingNotebook?.defaultPaperTemplate ?? .ruled
        let initialPaperColor = editingNotebook?.defaultPaperColor ?? .warmCream
        let initialSize = editingNotebook?.defaultPageSize ?? .a4Portrait

        _title = State(initialValue: initialTitle)
        _coverStyle = State(initialValue: initialStyle)
        _coverColorHex = State(initialValue: initialPrimary)
        _coverAccentColorHex = State(initialValue: initialAccent)
        _customPrimaryColor = State(initialValue: Color(hex: initialPrimary))
        _customAccentColor = State(initialValue: Color(hex: initialAccent))
        _paperTemplate = State(initialValue: initialTemplate)
        _paperColor = State(initialValue: initialPaperColor)
        _pageSize = State(initialValue: initialSize)
    }

    private var isEditing: Bool { editingNotebook != nil }

    private var resolvedTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "新建笔记本" : trimmed
    }

    public var body: some View {
        NavigationStack {
            HStack(spacing: 0) {
                // Left Live Preview Stage (Cover + Inside Paper)
                previewStage
                    .frame(width: 280)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))

                Divider()

                // Right Configuration Form
                Form {
                    titleSection
                    coverStyleSection
                    coverColorSection
                    paperTemplateSection
                    paperColorAndSizeSection
                }
                .formStyle(.grouped)
            }
            .navigationTitle(isEditing ? "自定义笔记本" : "新建笔记本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isEditing ? "保存修改" : "创建") {
                        saveNotebook()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .frame(minWidth: 720, minHeight: 580)
    }

    // MARK: - Left Preview Stage

    private var previewStage: some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    Text("封面预览")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)

                    NotebookCoverView(
                        title: resolvedTitle,
                        coverStyle: coverStyle,
                        primaryColorHex: coverColorHex,
                        accentColorHex: coverAccentColorHex,
                        paperTemplate: paperTemplate,
                        pageCount: editingNotebook?.pageCount ?? 1,
                        isFavorite: editingNotebook?.isFavorite ?? false,
                        showsBadges: true
                    )
                    .frame(width: 170)
                    .animation(.spring(response: 0.32, dampingFraction: 0.8), value: coverStyle)
                    .animation(.easeInOut(duration: 0.2), value: coverColorHex)
                }

                Divider()
                    .padding(.horizontal, 24)

                VStack(spacing: 10) {
                    Text("内页纸张预览")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)

                    PaperTemplatePreviewView(
                        template: paperTemplate,
                        paperColor: paperColor,
                        aspectRatio: pageSize.aspectRatio
                    )
                    .frame(maxWidth: 165, maxHeight: 200)
                    .animation(.easeInOut(duration: 0.2), value: paperTemplate)
                    .animation(.easeInOut(duration: 0.2), value: paperColor)

                    VStack(spacing: 2) {
                        Text("\(paperTemplate.displayName) · \(paperColor.displayName)")
                            .font(.footnote.weight(.medium))
                        Text(pageSize.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let folder = editingNotebook?.folder ?? destinationFolder {
                    Label("位置：\(folder.name)", systemImage: folder.iconName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color(hex: folder.colorHex))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(hex: folder.colorHex).opacity(0.12), in: Capsule())
                }
            }
            .padding(.vertical, 24)
            .padding(.horizontal, 18)
        }
    }

    // MARK: - Form Sections

    private var titleSection: some View {
        Section("笔记本名称") {
            TextField("输入笔记本标题，例如：线性代数笔记", text: $title)
                .font(.body)

            if !isEditing {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(suggestedTitles, id: \.self) { suggestion in
                            Button(suggestion) {
                                title = suggestion
                            }
                            .font(.caption)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var coverStyleSection: some View {
        Section("封面样式") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
                ForEach(CoverStyle.allCases) { style in
                    let isSelected = (coverStyle == style)
                    Button {
                        coverStyle = style
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: style.symbolName)
                                .font(.title3)
                                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                            Text(style.displayName)
                                .font(.caption.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.12) : Color(uiColor: .tertiarySystemGroupedBackground))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.8)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var coverColorSection: some View {
        Section("封面配色") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 42), spacing: 10)], spacing: 10) {
                ForEach(CoverColorPreset.allPresets) { preset in
                    let isSelected = coverColorHex.caseInsensitiveCompare(preset.primaryHex) == .orderedSame
                    Button {
                        coverColorHex = preset.primaryHex
                        coverAccentColorHex = preset.accentHex
                        customPrimaryColor = Color(hex: preset.primaryHex)
                        customAccentColor = Color(hex: preset.accentHex)
                    } label: {
                        ZStack {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: [Color(hex: preset.primaryHex), Color(hex: preset.accentHex)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 34, height: 34)
                            if isSelected {
                                Circle()
                                    .strokeBorder(Color.accentColor, lineWidth: 2.5)
                                    .frame(width: 42, height: 42)
                                Image(systemName: "checkmark")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(preset.name)
                }
            }
            .padding(.vertical, 4)

            HStack {
                ColorPicker("自定义主色", selection: $customPrimaryColor, supportsOpacity: false)
                    .onChange(of: customPrimaryColor) { _, newValue in
                        coverColorHex = newValue.toHexString()
                    }
                Spacer(minLength: 20)
                ColorPicker("书脊 / 装饰色", selection: $customAccentColor, supportsOpacity: false)
                    .onChange(of: customAccentColor) { _, newValue in
                        coverAccentColorHex = newValue.toHexString()
                    }
            }
        }
    }

    private var paperTemplateSection: some View {
        Section("默认纸张模板") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 12)], spacing: 12) {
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
                            .frame(height: 86)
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
    }

    private var paperColorAndSizeSection: some View {
        Section("纸张底色与尺寸") {
            HStack(spacing: 12) {
                ForEach(PaperColor.allCases) { tone in
                    let isSelected = (paperColor == tone)
                    Button {
                        paperColor = tone
                    } label: {
                        VStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(hex: tone.backgroundHex))
                                .frame(height: 36)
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

            Picker("页面尺寸", selection: $pageSize) {
                ForEach(PageSizePreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }

            if isEditing {
                Toggle("同时更新已有非 PDF 页面的纸张模板", isOn: $applyPaperToExistingPages)
            }
        }
    }

    // MARK: - Persistence Action

    private func saveNotebook() {
        let now = Date()

        if let notebook = editingNotebook {
            notebook.title = resolvedTitle
            notebook.coverStyle = coverStyle
            notebook.coverColorHex = coverColorHex
            notebook.coverAccentColorHex = coverAccentColorHex
            notebook.defaultPaperTemplate = paperTemplate
            notebook.defaultPaperColor = paperColor
            notebook.defaultPageSize = pageSize
            notebook.updatedAt = now

            if applyPaperToExistingPages {
                for page in notebook.pages where !page.hasPDFBackground {
                    page.paperTemplate = paperTemplate
                    page.paperColor = paperColor
                    page.updatedAt = now
                    NoteStorageManager.shared.invalidateThumbnailCache(
                        for: page.id,
                        in: notebook.id,
                        fileName: page.thumbnailFileName
                    )
                }
            }

            try? modelContext.save()
            onCompleted?(notebook)
            dismiss()
            return
        }

        let newNotebook = Notebook(
            title: resolvedTitle,
            coverStyle: coverStyle,
            coverColorHex: coverColorHex,
            coverAccentColorHex: coverAccentColorHex,
            defaultPaperTemplate: paperTemplate,
            defaultPaperColor: paperColor,
            defaultPageSize: pageSize,
            folder: destinationFolder,
            isFavorite: false,
            createdAt: now,
            updatedAt: now
        )
        modelContext.insert(newNotebook)

        let firstPage = NotePage(
            pageIndex: 0,
            title: "",
            isBookmarked: false,
            paperTemplate: paperTemplate,
            paperColor: paperColor,
            size: pageSize.size,
            notebook: newNotebook,
            createdAt: now,
            updatedAt: now
        )
        modelContext.insert(firstPage)

        try? modelContext.save()
        PageThumbnailGenerator.generateAndSaveThumbnail(for: firstPage)

        onCompleted?(newNotebook)
        dismiss()
    }
}
