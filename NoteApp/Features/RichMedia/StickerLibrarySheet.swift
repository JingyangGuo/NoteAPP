import SwiftUI
import PhotosUI
import UIKit

/// Visual sticker & reusable elements picker sheet (#18 贴纸库与常用图元).
public struct StickerLibrarySheet: View {
    @Environment(\.dismiss) private var dismiss

    public let onInsertStickerImage: (UIImage, String) -> Void

    @State private var manager = StickerLibraryManager.shared
    @State private var selectedCategory: StickerCategory = .mathAndGeometry
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var builtInPreviewCache: [BuiltInStickerKind: UIImage] = [:]
    @State private var customImageCache: [String: UIImage] = [:]
    @State private var loadedCustomIDs: Set<String> = []

    public init(onInsertStickerImage: @escaping (UIImage, String) -> Void) {
        self.onInsertStickerImage = onInsertStickerImage
    }

    private var builtInItems: [BuiltInStickerKind] {
        BuiltInStickerKind.allCases.filter { $0.category == selectedCategory }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("图元分类", selection: $selectedCategory) {
                    ForEach(StickerCategory.allCases) { cat in
                        Text(cat.rawValue).tag(cat)
                    }
                }
                .pickerStyle(.segmented)
                .padding(14)

                Divider()

                if selectedCategory == .custom {
                    customStickersGrid
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 150), spacing: 14)], spacing: 16) {
                            ForEach(builtInItems) { item in
                                Button {
                                    let image = builtInPreviewCache[item] ?? manager.renderBuiltInSticker(item)
                                    onInsertStickerImage(image, item.title)
                                    dismiss()
                                } label: {
                                    VStack(spacing: 8) {
                                        if let rendered = builtInPreviewCache[item] {
                                            Image(uiImage: rendered)
                                                .resizable()
                                                .scaledToFit()
                                                .frame(height: 86)
                                        } else {
                                            RoundedRectangle(cornerRadius: 8)
                                                .fill(Color.secondary.opacity(0.10))
                                                .frame(height: 86)
                                        }
                                        Text(item.title)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(10)
                                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12)
                                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(16)
                    }
                    .task(id: selectedCategory) {
                        for item in builtInItems where builtInPreviewCache[item] == nil {
                            builtInPreviewCache[item] = manager.renderBuiltInSticker(item)
                        }
                    }
                }
            }
            .navigationTitle("贴纸与常用图元库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let img = UIImage(data: data) {
                        _ = try? manager.addCustomSticker(img, name: "贴纸 \(manager.customStickers.count + 1)")
                    }
                    selectedPhotoItem = nil
                }
            }
        }
        .adaptiveSheetFrame(idealWidth: 580, idealHeight: 480)
    }

    private var customStickersGrid: some View {
        VStack(spacing: 0) {
            PhotosPicker(
                selection: $selectedPhotoItem,
                matching: .images,
                photoLibrary: .shared()
            ) {
                Label("从相册收藏新贴纸 / 透明 PNG 图元", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .padding(14)

            if manager.customStickers.isEmpty {
                ContentUnavailableView(
                    "暂无自定义图元",
                    systemImage: "sparkles.rectangle.stack",
                    description: Text("你可以从相册导入常用公式图、装饰贴纸或图标，随时一键插入任意笔记页。")
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 150), spacing: 14)], spacing: 16) {
                        ForEach(manager.customStickers) { sticker in
                            let cachedImg = customImageCache[sticker.id]
                            let isMissing = loadedCustomIDs.contains(sticker.id) && cachedImg == nil
                            Button {
                                if let img = cachedImg ?? manager.loadCustomStickerImage(sticker) {
                                    onInsertStickerImage(img, sticker.name)
                                    dismiss()
                                }
                            } label: {
                                VStack(spacing: 6) {
                                    if let img = cachedImg {
                                        Image(uiImage: img)
                                            .resizable()
                                            .scaledToFit()
                                            .frame(height: 84)
                                            .clipShape(RoundedRectangle(cornerRadius: 6))
                                    } else {
                                        VStack(spacing: 4) {
                                            Image(systemName: isMissing ? "photo.badge.exclamationmark" : "photo")
                                                .font(.title3)
                                                .foregroundStyle(.secondary)
                                            if isMissing {
                                                Text("文件缺失")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .frame(height: 84)
                                    }
                                    Text(sticker.name)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(10)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                            .disabled(isMissing)
                            .contextMenu {
                                Button(role: .destructive) {
                                    customImageCache.removeValue(forKey: sticker.id)
                                    loadedCustomIDs.remove(sticker.id)
                                    manager.deleteCustomSticker(id: sticker.id)
                                } label: {
                                    Label("删除图元", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .padding(16)
                }
                .task(id: manager.customStickers.map(\.id)) {
                    let validIDs = Set(manager.customStickers.map(\.id))
                    customImageCache = customImageCache.filter { validIDs.contains($0.key) }
                    loadedCustomIDs = loadedCustomIDs.intersection(validIDs)
                    for sticker in manager.customStickers where !loadedCustomIDs.contains(sticker.id) {
                        if let loaded = manager.loadCustomStickerImage(sticker) {
                            customImageCache[sticker.id] = loaded
                        }
                        loadedCustomIDs.insert(sticker.id)
                    }
                }
            }
        }
    }
}
