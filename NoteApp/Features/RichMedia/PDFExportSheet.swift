import SwiftUI

/// Modal sheet for exporting a notebook or selected page range as a multi-layer composited PDF (#10).
public struct PDFExportSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let notebook: Notebook
    public let currentPage: NotePage?

    @State private var pageRange: PDFExportPageRange = .allPages
    @State private var tapeMode: PDFExportTapeMode = .asCurrentlyDisplayed
    @State private var exportedURL: URL?
    @State private var isExporting: Bool = false
    @State private var errorMessage: String?

    public init(notebook: Notebook, currentPage: NotePage?) {
        self.notebook = notebook
        self.currentPage = currentPage
    }

    private var selectedPages: [NotePage] {
        switch pageRange {
        case .allPages:
            return notebook.sortedPages
        case .currentPageOnly:
            if let currentPage { return [currentPage] }
            return Array(notebook.sortedPages.prefix(1))
        case .bookmarkedOnly:
            return notebook.sortedPages.filter(\.isBookmarked)
        }
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("导出范围") {
                    Picker("页面范围", selection: $pageRange) {
                        ForEach(PDFExportPageRange.allCases) { range in
                            Text(range.displayName).tag(range)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: pageRange) { _, _ in exportedURL = nil }

                    HStack {
                        Text("预计导出页数")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(selectedPages.count) 页")
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                    }
                }

                Section("学习胶带导出策略") {
                    Picker("胶带处理", selection: $tapeMode) {
                        ForEach(PDFExportTapeMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .onChange(of: tapeMode) { _, _ in exportedURL = nil }

                    Text("提示：选「全部胶带遮挡」可打印空白默写卷；选「隐藏全部胶带」可分享完整答案讲义。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    if let exportedURL {
                        VStack(spacing: 12) {
                            Label("高清多层 PDF 已生成", systemImage: "checkmark.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.green)

                            ShareLink(item: exportedURL) {
                                Label("分享 / 存储到「文件」或 AirDrop", systemImage: "square.and.arrow.up")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(.vertical, 6)
                    } else {
                        Button {
                            generatePDF()
                        } label: {
                            HStack {
                                Spacer()
                                if isExporting {
                                    ProgressView()
                                        .padding(.trailing, 6)
                                    Text("正在合成矢量与高清笔迹…")
                                } else {
                                    Label("生成标准高清 PDF", systemImage: "doc.richtext")
                                        .fontWeight(.semibold)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isExporting || selectedPages.isEmpty)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("导出 PDF · \(notebook.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .frame(minWidth: 500, minHeight: 440)
    }

    private func generatePDF() {
        isExporting = true
        errorMessage = nil
        do {
            let url = try PDFExportService.exportNotebookToPDF(
                notebook: notebook,
                pages: selectedPages,
                tapeMode: tapeMode
            )
            exportedURL = url
            HapticFeedbackEngine.shared.tapePathCompleted(at: .zero)
        } catch {
            errorMessage = "PDF 导出失败：\(error.localizedDescription)"
        }
        isExporting = false
    }
}
