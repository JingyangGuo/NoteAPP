import SwiftUI
import PDFKit
import UniformTypeIdentifiers

/// Modal sheet for exporting an entire notebook or custom page selection as a multi-layer PDF (#10),
/// with paper/tape/quality/footer options, embedded PDF Outline bookmarks, inline preview,
/// direct "Save to Files" (`fileExporter`), and iPadOS `ShareLink` AirDrop / Share Sheet support.
public struct PDFExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.adaptiveMetrics) private var metrics

    public let notebook: Notebook
    public let currentPage: NotePage?
    public let explicitPages: [NotePage]?

    @State private var pageRange: PDFExportPageRange
    @State private var customStartPage: Int = 1
    @State private var customEndPage: Int = 1
    @State private var tapeMode: PDFExportTapeMode = .asCurrentlyDisplayed
    @State private var includePaperTemplate: Bool = true
    @State private var includePageNumbersFooter: Bool = false
    @State private var embedBookmarkOutline: Bool = true
    @State private var quality: PDFExportQuality = .highPrint

    @State private var exportResult: PDFExportResult?
    @State private var exportFileDocument: ExportedPDFFileDocument?
    @State private var isPresentingFileExporter: Bool = false
    @State private var isPresentingInlinePreview: Bool = false
    @State private var isExporting: Bool = false
    @State private var exportTask: Task<Void, Never>?
    @State private var statusBanner: String?
    @State private var errorMessage: String?

    public init(
        notebook: Notebook,
        currentPage: NotePage? = nil,
        initialPageRange: PDFExportPageRange = .allPages,
        explicitPages: [NotePage]? = nil
    ) {
        self.notebook = notebook
        self.currentPage = currentPage
        self.explicitPages = explicitPages
        let resolvedInitial: PDFExportPageRange = (initialPageRange == .currentPageOnly && currentPage == nil)
            ? .allPages
            : initialPageRange
        _pageRange = State(initialValue: resolvedInitial)
        let total = max(1, notebook.sortedPages.count)
        _customStartPage = State(initialValue: 1)
        _customEndPage = State(initialValue: total)
    }

    private var hasExplicitSelection: Bool {
        if let explicitPages { return !explicitPages.isEmpty }
        return false
    }

    private var availableRanges: [PDFExportPageRange] {
        if currentPage == nil {
            return [.allPages, .bookmarkedOnly, .customRange]
        }
        return PDFExportPageRange.allCases
    }

    private var totalPagesCount: Int {
        max(1, notebook.sortedPages.count)
    }

    private var clampedCustomStart: Int {
        max(1, min(customStartPage, totalPagesCount))
    }

    private var clampedCustomEnd: Int {
        max(clampedCustomStart, min(customEndPage, totalPagesCount))
    }

    private var selectedPages: [NotePage] {
        if let explicitPages, !explicitPages.isEmpty {
            return explicitPages.filter { $0.deletedAt == nil }
        }
        let all = notebook.sortedPages
        switch pageRange {
        case .allPages:
            return all
        case .currentPageOnly:
            if let currentPage { return [currentPage] }
            return Array(all.prefix(1))
        case .bookmarkedOnly:
            return all.filter(\.isBookmarked)
        case .customRange:
            guard !all.isEmpty else { return [] }
            let lower = max(1, min(customStartPage, all.count))
            let upper = max(lower, min(customEndPage, all.count))
            return Array(all[(lower - 1)..<upper])
        }
    }

    private var bookmarkedCountInSelection: Int {
        selectedPages.filter(\.isBookmarked).count
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("导出页面范围") {
                    if hasExplicitSelection {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.accentColor)
                            Text("已按侧边栏多选模式锁定 \(selectedPages.count) 页")
                                .font(.subheadline.weight(.medium))
                        }
                    } else {
                        Picker("页面范围", selection: $pageRange) {
                            ForEach(availableRanges) { range in
                                Text(range.displayName).tag(range)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: pageRange) { _, _ in invalidatePreviousExport() }

                        if pageRange == .customRange {
                            let safeLower = clampedCustomStart
                            let safeUpper = totalPagesCount
                            Stepper(
                                "起始页：第 \(safeLower) 页",
                                value: Binding(
                                    get: { safeLower },
                                    set: { newValue in
                                        let clamped = max(1, min(newValue, safeUpper))
                                        customStartPage = clamped
                                        if customEndPage < clamped { customEndPage = clamped }
                                        invalidatePreviousExport()
                                    }
                                ),
                                in: 1...safeUpper
                            )
                            Stepper(
                                "结束页：第 \(clampedCustomEnd) 页",
                                value: Binding(
                                    get: { clampedCustomEnd },
                                    set: { newValue in
                                        customEndPage = max(safeLower, min(newValue, safeUpper))
                                        invalidatePreviousExport()
                                    }
                                ),
                                in: safeLower...safeUpper
                            )
                        }
                    }

                    HStack {
                        Text("预计导出")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(selectedPages.count) 页（含 \(bookmarkedCountInSelection) 个书签）")
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                    }
                }
                .onChange(of: totalPagesCount) { _, newTotal in
                    if customStartPage > newTotal { customStartPage = newTotal }
                    if customEndPage > newTotal { customEndPage = newTotal }
                    if customEndPage < customStartPage { customEndPage = customStartPage }
                }

                Section("排版与内容选项") {
                    Picker("学习胶带策略", selection: $tapeMode) {
                        ForEach(PDFExportTapeMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .onChange(of: tapeMode) { _, _ in invalidatePreviousExport() }

                    Picker("清晰度与体积", selection: $quality) {
                        ForEach(PDFExportQuality.allCases) { q in
                            Text(q.displayName).tag(q)
                        }
                    }
                    .onChange(of: quality) { _, _ in invalidatePreviousExport() }

                    Toggle("保留纸张模板 / 导入 PDF 底图", isOn: $includePaperTemplate)
                        .onChange(of: includePaperTemplate) { _, _ in invalidatePreviousExport() }

                    Toggle("页脚自动添加页码（如 1 / 12）", isOn: $includePageNumbersFooter)
                        .onChange(of: includePageNumbersFooter) { _, _ in invalidatePreviousExport() }

                    Toggle("将书签页写入 PDF 大纲目录", isOn: $embedBookmarkOutline)
                        .onChange(of: embedBookmarkOutline) { _, _ in invalidatePreviousExport() }

                    Text("提示：选「全部胶带遮挡」可打印空白默写卷；写入 PDF 大纲后，在 Apple 图书、预览与 GoodNotes 中可直接按书签目录跳转。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("生成与导出") {
                    if let result = exportResult {
                        VStack(spacing: 12) {
                            HStack(spacing: 10) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(.green)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("标准高清 PDF 已生成")
                                        .font(.subheadline.weight(.semibold))
                                    Text("\(result.pageCount) 页 · \(result.formattedFileSize)\(result.bookmarkOutlineCount > 0 ? " · 含 \(result.bookmarkOutlineCount) 个 PDF 书签" : "")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    isPresentingInlinePreview = true
                                } label: {
                                    Label("预览", systemImage: "eye")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }

                            ShareLink(item: result.fileURL) {
                                Label("分享 / AirDrop / 发送到其他应用", systemImage: "square.and.arrow.up")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.borderedProminent)

                            Button {
                                if let data = try? Data(contentsOf: result.fileURL) {
                                    exportFileDocument = ExportedPDFFileDocument(pdfData: data)
                                    isPresentingFileExporter = true
                                }
                            } label: {
                                Label("直接存储到「文件」App（iCloud / 本机）", systemImage: "folder.badge.plus")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                            }
                            .buttonStyle(.bordered)

                            Button("重新生成 PDF") {
                                generatePDF()
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    } else {
                        Button {
                            generatePDF()
                        } label: {
                            HStack {
                                Spacer()
                                if isExporting {
                                    ProgressView()
                                        .padding(.trailing, 6)
                                    Text("正在合成矢量底图与高清笔迹…")
                                } else {
                                    Label("生成笔记本 PDF", systemImage: "doc.richtext")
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

                if let statusBanner {
                    Section {
                        Label(statusBanner, systemImage: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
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
            .fileExporter(
                isPresented: $isPresentingFileExporter,
                document: exportFileDocument,
                contentType: .pdf,
                defaultFilename: sanitizedDefaultFilename
            ) { result in
                switch result {
                case .success(let savedURL):
                    statusBanner = "已保存到：\(savedURL.lastPathComponent)"
                    HapticFeedbackEngine.shared.toolSelected()
                case .failure(let error):
                    errorMessage = "保存文件失败：\(error.localizedDescription)"
                }
            }
            .sheet(isPresented: $isPresentingInlinePreview) {
                if let url = exportResult?.fileURL {
                    ExportedPDFPreviewSheet(fileURL: url, title: notebook.title)
                }
            }
            .onDisappear {
                exportTask?.cancel()
            }
        }
        .frame(
            minWidth: metrics.safeSheetMinWidth(ideal: 520),
            minHeight: metrics.safeSheetMinHeight(ideal: 540)
        )
    }

    private var sanitizedDefaultFilename: String {
        let cleaned = notebook.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "NoteApp-Export" : cleaned
    }

    private func invalidatePreviousExport() {
        exportResult = nil
        statusBanner = nil
        errorMessage = nil
    }

    private func generatePDF() {
        let pagesToExport = selectedPages
        guard !pagesToExport.isEmpty else { return }

        exportTask?.cancel()
        isExporting = true
        errorMessage = nil
        statusBanner = nil

        let options = PDFExportOptions(
            tapeMode: tapeMode,
            includePaperTemplate: includePaperTemplate,
            includePageNumbersFooter: includePageNumbersFooter,
            embedBookmarkOutline: embedBookmarkOutline,
            quality: quality
        )

        exportTask = Task { @MainActor in
            do {
                let result = try await PDFExportService.exportNotebookAsync(
                    notebook: notebook,
                    pages: pagesToExport,
                    options: options
                )
                guard !Task.isCancelled else { return }
                exportResult = result
                HapticFeedbackEngine.shared.tapePathCompleted(at: .zero)

                // Reserved post-export interstitial Ad SDK hook (auto-skipped for VIP or disabled config)
                _ = await AdManager.shared.presentInterstitialIfEligible(for: .pdfExportInterstitial)
            } catch {
                if !Task.isCancelled {
                    errorMessage = "PDF 导出失败：\(error.localizedDescription)"
                }
            }
            isExporting = false
        }
    }
}

// MARK: - FileDocument Wrapper for "Save to Files"

private struct ExportedPDFFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }

    var pdfData: Data

    init(pdfData: Data) {
        self.pdfData = pdfData
    }

    init(configuration: ReadConfiguration) throws {
        self.pdfData = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: pdfData)
    }
}

// MARK: - Inline PDFKit Preview Sheet

private struct ExportedPDFPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let fileURL: URL
    let title: String

    var body: some View {
        NavigationStack {
            PDFKitViewRepresentable(url: fileURL)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("PDF 预览 · \(title)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("完成") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: fileURL) {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                    }
                }
        }
    }
}

private struct PDFKitViewRepresentable: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.backgroundColor = UIColor.systemGroupedBackground
        pdfView.document = PDFDocument(url: url)
        return pdfView
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document?.documentURL != url {
            uiView.document = PDFDocument(url: url)
        }
    }
}
