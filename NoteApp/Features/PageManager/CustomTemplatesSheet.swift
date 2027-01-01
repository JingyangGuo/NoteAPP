import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

/// Permanent custom paper template library (#14 自定义纸张模板导入).
/// Allows importing PNG/JPG from Photos or PDF/Image from Files, managing saved templates,
/// and applying any custom template directly to the current page or a newly inserted page.
public struct CustomTemplatesSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let onApplyToCurrentPage: ((CustomPaperTemplate) -> Void)?
    public let onInsertNewPageWithTemplate: ((CustomPaperTemplate) -> Void)?

    @State private var manager = CustomTemplateManager.shared
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isPresentingFileImporter: Bool = false
    @State private var renamingTemplate: CustomPaperTemplate?
    @State private var renameDraft: String = ""
    @State private var errorMessage: String?

    public init(
        onApplyToCurrentPage: ((CustomPaperTemplate) -> Void)? = nil,
        onInsertNewPageWithTemplate: ((CustomPaperTemplate) -> Void)? = nil
    ) {
        self.onApplyToCurrentPage = onApplyToCurrentPage
        self.onInsertNewPageWithTemplate = onInsertNewPageWithTemplate
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Import buttons header
                HStack(spacing: 12) {
                    PhotosPicker(
                        selection: $selectedPhotoItem,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        Label("从相册导入图片模板", systemImage: "photo.badge.plus")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)

                    Button {
                        isPresentingFileImporter = true
                    } label: {
                        Label("从「文件」导入 PDF / 图片模板", systemImage: "doc.badge.plus")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                }
                .padding(16)

                Divider()

                if manager.templates.isEmpty {
                    ContentUnavailableView(
                        "尚未导入自定义模板",
                        systemImage: "doc.text.image",
                        description: Text("支持导入 PNG/JPG 纸张底图或单页 PDF（如田字格、五线谱、错题表、艾宾浩斯打卡表），一次导入后永久可复用。")
                    )
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 18)], spacing: 20) {
                            ForEach(manager.templates) { template in
                                CustomTemplateGridCard(
                                    template: template,
                                    onApplyCurrent: onApplyToCurrentPage.map { handler in
                                        {
                                            handler(template)
                                            dismiss()
                                        }
                                    },
                                    onInsertNew: onInsertNewPageWithTemplate.map { handler in
                                        {
                                            handler(template)
                                            dismiss()
                                        }
                                    },
                                    onRename: {
                                        renamingTemplate = template
                                        renameDraft = template.name
                                    },
                                    onDelete: {
                                        manager.deleteTemplate(id: template.id)
                                    }
                                )
                            }
                        }
                        .padding(18)
                    }
                }
            }
            .navigationTitle("自定义纸张模板库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    do {
                        if let data = try await newItem.loadTransferable(type: Data.self),
                           let image = UIImage(data: data) {
                            let defaultName = "自定义模板 \(manager.templates.count + 1)"
                            _ = try manager.importImageTemplate(image, name: defaultName)
                        }
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                    selectedPhotoItem = nil
                }
            }
            .fileImporter(
                isPresented: $isPresentingFileImporter,
                allowedContentTypes: [.pdf, .png, .jpeg, .image],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        do {
                            _ = try manager.importFileTemplate(from: url)
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
            .alert(
                "重命名模板",
                isPresented: Binding(
                    get: { renamingTemplate != nil },
                    set: { if !$0 { renamingTemplate = nil } }
                ),
                presenting: renamingTemplate
            ) { item in
                TextField("模板名称", text: $renameDraft)
                Button("取消", role: .cancel) { renamingTemplate = nil }
                Button("保存") {
                    manager.renameTemplate(id: item.id, newName: renameDraft)
                    renamingTemplate = nil
                }
            }
            .alert(
                "导入失败",
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )
            ) {
                Button("确定", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .adaptiveSheetFrame(idealWidth: 640, idealHeight: 520)
    }
}

private struct CustomTemplateGridCard: View {
    let template: CustomPaperTemplate
    let onApplyCurrent: (() -> Void)?
    let onInsertNew: (() -> Void)?
    let onRename: () -> Void
    let onDelete: () -> Void

    @State private var previewImage: UIImage?

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topLeading) {
                Group {
                    if let previewImage {
                        Image(uiImage: previewImage)
                            .resizable()
                            .interpolation(.high)
                    } else {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.secondary.opacity(0.12))
                    }
                }
                .aspectRatio(max(0.55, min(1.5, template.aspectRatio)), contentMode: .fit)
                .frame(maxHeight: 190)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.08), radius: 5, y: 2)

                if template.isPDF {
                    Text("PDF")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.red.opacity(0.85), in: Capsule())
                        .padding(6)
                }
            }

            Text(template.name)
                .font(.caption.weight(.semibold))
                .lineLimit(1)

            HStack(spacing: 6) {
                if let onInsertNew {
                    Button("新建页", action: onInsertNew)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                }
                if let onApplyCurrent {
                    Button("设当前页", action: onApplyCurrent)
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
            }
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        .contextMenu {
            if let onInsertNew {
                Button("用此模板新建一页", action: onInsertNew)
            }
            if let onApplyCurrent {
                Button("应用到当前页", action: onApplyCurrent)
            }
            Button("重命名", action: onRename)
            Divider()
            Button("删除模板", role: .destructive, action: onDelete)
        }
        .task(id: template.id) {
            let targetTemplate = template
            let rendered = await Task.detached(priority: .userInitiated) {
                CustomTemplateManager.renderPreviewThumbnailOffMain(for: targetTemplate)
            }.value
            if !Task.isCancelled {
                previewImage = rendered
            }
        }
    }
}
