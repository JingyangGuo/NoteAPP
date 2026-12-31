import SwiftUI
import SwiftData

/// Sheet for creating or editing a `NoteFolder` (name, icon, color, and optional parent folder relocation).
public struct FolderEditorSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Query(sort: \NoteFolder.sortOrder) private var allFolders: [NoteFolder]

    public let editingFolder: NoteFolder?
    public let initialParentFolder: NoteFolder?
    public let onCompleted: ((NoteFolder) -> Void)?

    @State private var name: String
    @State private var colorHex: String
    @State private var customColor: Color
    @State private var iconName: String
    @State private var selectedParentID: UUID?

    private let iconOptions: [String] = [
        "folder.fill",
        "books.vertical.fill",
        "graduationcap.fill",
        "briefcase.fill",
        "lightbulb.fill",
        "star.fill",
        "atom",
        "function",
        "paintbrush.fill",
        "doc.richtext.fill",
        "music.note.list",
        "globe.asia.australia.fill"
    ]

    public init(
        editingFolder: NoteFolder? = nil,
        parentFolder: NoteFolder? = nil,
        onCompleted: ((NoteFolder) -> Void)? = nil
    ) {
        self.editingFolder = editingFolder
        self.initialParentFolder = editingFolder?.parentFolder ?? parentFolder
        self.onCompleted = onCompleted

        let initialColor = editingFolder?.colorHex ?? FolderColorPreset.allPresets[0].hex
        _name = State(initialValue: editingFolder?.name ?? "")
        _colorHex = State(initialValue: initialColor)
        _customColor = State(initialValue: Color(hex: initialColor))
        _iconName = State(initialValue: editingFolder?.iconName ?? "folder.fill")
        _selectedParentID = State(initialValue: (editingFolder?.parentFolder ?? parentFolder)?.id)
    }

    private var isEditing: Bool { editingFolder != nil }

    private var activeFolders: [NoteFolder] {
        allFolders.filter { $0.deletedAt == nil }
    }

    private var validParentCandidates: [NoteFolder] {
        activeFolders.filter { candidate in
            guard let editingFolder else { return true }
            // Prevent moving a folder into itself or any of its descendants.
            return !editingFolder.containsDescendant(folderID: candidate.id)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var resolvedName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "新建文件夹" : trimmed
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        VStack(spacing: 10) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(Color(hex: colorHex).opacity(0.16))
                                    .frame(width: 82, height: 82)
                                Image(systemName: iconName)
                                    .font(.system(size: 36, weight: .semibold))
                                    .foregroundStyle(Color(hex: colorHex))
                            }
                            Text(resolvedName)
                                .font(.headline)
                        }
                        .padding(.vertical, 8)
                        Spacer()
                    }
                }
                .listRowBackground(Color.clear)

                Section("文件夹名称") {
                    TextField("输入文件夹名称，例如：期末冲刺", text: $name)
                }

                Section("上级目录") {
                    Picker("所属文件夹", selection: $selectedParentID) {
                        Text("根目录（书架顶层）").tag(UUID?.none)
                        ForEach(validParentCandidates) { candidate in
                            let pathLabel = candidate.breadcrumbPath.map(\.name).joined(separator: " / ")
                            Text(pathLabel).tag(Optional(candidate.id))
                        }
                    }
                }

                Section("颜色标记") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 40), spacing: 10)], spacing: 10) {
                        ForEach(FolderColorPreset.allPresets) { preset in
                            let isSelected = colorHex.caseInsensitiveCompare(preset.hex) == .orderedSame
                            Button {
                                colorHex = preset.hex
                                customColor = Color(hex: preset.hex)
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(Color(hex: preset.hex))
                                        .frame(width: 32, height: 32)
                                    if isSelected {
                                        Circle()
                                            .strokeBorder(Color.accentColor, lineWidth: 2.5)
                                            .frame(width: 40, height: 40)
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)

                    ColorPicker("自定义颜色", selection: $customColor, supportsOpacity: false)
                        .onChange(of: customColor) { _, newValue in
                            colorHex = newValue.toHexString()
                        }
                }

                Section("图标样式") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: 10)], spacing: 10) {
                        ForEach(iconOptions, id: \.self) { symbol in
                            let isSelected = (iconName == symbol)
                            Button {
                                iconName = symbol
                            } label: {
                                Image(systemName: symbol)
                                    .font(.title3)
                                    .foregroundStyle(isSelected ? Color(hex: colorHex) : .secondary)
                                    .frame(width: 46, height: 42)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(isSelected ? Color(hex: colorHex).opacity(0.16) : Color(uiColor: .tertiarySystemGroupedBackground))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(isSelected ? Color(hex: colorHex) : .clear, lineWidth: 1.6)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle(isEditing ? "编辑文件夹" : "新建文件夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isEditing ? "保存" : "创建") {
                        saveFolder()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .adaptiveSheetFrame(idealWidth: 460, idealHeight: 540)
    }

    private func saveFolder() {
        let now = Date()
        let resolvedParent = activeFolders.first { $0.id == selectedParentID }

        if let folder = editingFolder {
            folder.name = resolvedName
            folder.colorHex = colorHex
            folder.iconName = iconName
            if let resolvedParent, !folder.containsDescendant(folderID: resolvedParent.id) {
                folder.parentFolder = resolvedParent
            } else if selectedParentID == nil {
                folder.parentFolder = nil
            }
            folder.updatedAt = now
            try? modelContext.save()
            onCompleted?(folder)
            dismiss()
            return
        }

        let siblingCount = resolvedParent?.sortedSubfolders.count
            ?? activeFolders.filter { $0.parentFolder == nil }.count

        let newFolder = NoteFolder(
            name: resolvedName,
            colorHex: colorHex,
            iconName: iconName,
            sortOrder: siblingCount,
            parentFolder: resolvedParent,
            createdAt: now,
            updatedAt: now
        )
        modelContext.insert(newFolder)
        try? modelContext.save()
        onCompleted?(newFolder)
        dismiss()
    }
}
