import SwiftUI

/// Compact favorite pen quick-switch bar (#5 自定义钢笔收藏槽).
/// Tap any slot for instant pen/highlighter switching; long-press or tap `+` to customize presets.
public struct FavoritePenBarView: View {
    public let viewModel: CanvasViewModel
    @State private var store = PenFavoritesStore.shared
    @State private var editingPreset: PenFavoritePreset?
    @State private var isCreatingNew: Bool = false

    public init(viewModel: CanvasViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Label("快捷笔盒", systemImage: "pencil.and.outline")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                ForEach(store.presets) { preset in
                    let isActive = (viewModel.interactionMode == .handwriting)
                        && !viewModel.isUsingEraser
                        && !viewModel.isUsingLasso
                        && (store.activePresetID == preset.id)

                    Button {
                        viewModel.applyFavoritePenPreset(preset)
                        HapticFeedbackEngine.shared.toolSelected()
                    } label: {
                        HStack(spacing: 5) {
                            ZStack {
                                Circle()
                                    .fill(Color(hex: preset.colorHex))
                                    .frame(width: 16, height: 16)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.8)
                                    )
                                Image(systemName: preset.inkKind.symbolName)
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(isLightHex(preset.colorHex) ? .black : .white)
                            }

                            Text(preset.name)
                                .font(.caption2.weight(isActive ? .bold : .medium))
                                .lineLimit(1)

                            Text("\(Int(round(preset.width)))")
                                .font(.system(size: 9, weight: .semibold, design: .rounded))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(isActive ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.10))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(isActive ? Color.accentColor : Color.clear, lineWidth: 1.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            editingPreset = preset
                        } label: {
                            Label("编辑此笔刷预设", systemImage: "slider.horizontal.3")
                        }
                        if store.presets.count > 1 {
                            Button(role: .destructive) {
                                store.removePreset(id: preset.id)
                            } label: {
                                Label("移除预设", systemImage: "trash")
                            }
                        }
                    }
                }

                if store.presets.count < 7 {
                    Button {
                        isCreatingNew = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("添加自定义快捷笔刷")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
        .sheet(item: $editingPreset) { preset in
            FavoritePenEditorSheet(
                existingPreset: preset,
                onSave: { updated in
                    store.updatePreset(updated)
                    viewModel.applyFavoritePenPreset(updated)
                },
                onDelete: store.presets.count > 1 ? {
                    store.removePreset(id: preset.id)
                } : nil
            )
        }
        .sheet(isPresented: $isCreatingNew) {
            FavoritePenEditorSheet(
                existingPreset: nil,
                onSave: { created in
                    store.addPreset(created)
                    viewModel.applyFavoritePenPreset(created)
                },
                onDelete: nil
            )
        }
    }

    private func isLightHex(_ hex: String) -> Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        UIColor(hex: hex).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (0.299 * r + 0.587 * g + 0.114 * b) > 0.65
    }
}

private struct FavoritePenEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let existingPreset: PenFavoritePreset?
    let onSave: (PenFavoritePreset) -> Void
    let onDelete: (() -> Void)?

    @State private var name: String
    @State private var inkKind: PenPresetInkKind
    @State private var colorHex: String
    @State private var colorPickerValue: Color
    @State private var width: Double

    private let quickColors = [
        "#1C2029", "#2563EB", "#DC2626", "#059669",
        "#7C3AED", "#D97706", "#FDE047", "#6EE7B7", "#F472B6", "#38BDF8"
    ]

    init(
        existingPreset: PenFavoritePreset?,
        onSave: @escaping (PenFavoritePreset) -> Void,
        onDelete: (() -> Void)?
    ) {
        self.existingPreset = existingPreset
        self.onSave = onSave
        self.onDelete = onDelete
        let initialColor = existingPreset?.colorHex ?? "#2563EB"
        _name = State(initialValue: existingPreset?.name ?? "常用笔")
        _inkKind = State(initialValue: existingPreset?.inkKind ?? .pen)
        _colorHex = State(initialValue: initialColor)
        _colorPickerValue = State(initialValue: Color(hex: initialColor))
        _width = State(initialValue: existingPreset?.width ?? 4.0)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("预设名称与笔型") {
                    TextField("例如：0.5mm 红笔 / 重点荧光", text: $name)

                    Picker("笔刷类型", selection: $inkKind) {
                        ForEach(PenPresetInkKind.allCases) { kind in
                            Label(kind.displayName, systemImage: kind.symbolName).tag(kind)
                        }
                    }
                }

                Section("颜色与粗细") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 36), spacing: 10)], spacing: 10) {
                        ForEach(quickColors, id: \.self) { hex in
                            let selected = colorHex.caseInsensitiveCompare(hex) == .orderedSame
                            Button {
                                colorHex = hex
                                colorPickerValue = Color(hex: hex)
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(Color(hex: hex))
                                        .frame(width: 28, height: 28)
                                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.8))
                                    if selected {
                                        Circle()
                                            .strokeBorder(Color.accentColor, lineWidth: 2.5)
                                            .frame(width: 36, height: 36)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)

                    ColorPicker("自定义墨水颜色", selection: $colorPickerValue, supportsOpacity: false)
                        .onChange(of: colorPickerValue) { _, newColor in
                            colorHex = newColor.toHexString()
                        }

                    HStack {
                        Text("笔尖粗细")
                        Slider(value: $width, in: 1...36, step: 0.5)
                        Text(String(format: "%.1fpt", width))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .frame(width: 48, alignment: .trailing)
                    }
                }

                if let onDelete {
                    Section {
                        Button(role: .destructive) {
                            onDelete()
                            dismiss()
                        } label: {
                            Label("删除此笔刷预设", systemImage: "trash")
                        }
                    }
                }
            }
            .navigationTitle(existingPreset == nil ? "新建快捷笔刷" : "编辑快捷笔刷")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let result = PenFavoritePreset(
                            id: existingPreset?.id ?? UUID(),
                            name: cleanName.isEmpty ? inkKind.displayName : cleanName,
                            inkKind: inkKind,
                            colorHex: colorHex,
                            width: width
                        )
                        onSave(result)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .adaptiveSheetFrame(idealWidth: 440, idealHeight: 460)
    }
}
