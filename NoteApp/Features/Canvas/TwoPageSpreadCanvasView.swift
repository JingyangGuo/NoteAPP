import SwiftUI
import UIKit

/// Side-by-side 2-page spread view (#13 双页并排阅读/分屏对比),
/// enhanced for all iPad sizes, External Displays, and foldable / dual-screen ("Apple Duo") form factors:
/// - Automatically includes a center hinge/spine safe gutter so creases or dual-screen seams never slice content.
/// - Gracefully switches to a vertical top/bottom split on compact Slide Over or narrow portrait widths.
public struct TwoPageSpreadCanvasView: View {
    @Environment(\.adaptiveMetrics) private var metrics

    public let pages: [NotePage]
    @Binding public var activePageID: UUID?
    public let viewModel: CanvasViewModel
    public let activeAudioID: UUID?
    public let isAudioPlaying: Bool
    public let audioProgress: Double
    public let onToggleAudioPlayback: (AudioElement, NotePage) -> Void
    public let onAppendNewPage: () -> Void
    public var onDropPDFURL: ((URL) -> Void)?
    public let onContainerReady: (HybridCanvasContainerView) -> Void

    @State private var pinnedLeftPageID: UUID?
    @State private var activeSide: SpreadSide = .right

    private enum SpreadSide {
        case left
        case right
    }

    public init(
        pages: [NotePage],
        activePageID: Binding<UUID?>,
        viewModel: CanvasViewModel,
        activeAudioID: UUID?,
        isAudioPlaying: Bool,
        audioProgress: Double,
        onToggleAudioPlayback: @escaping (AudioElement, NotePage) -> Void,
        onAppendNewPage: @escaping () -> Void,
        onDropPDFURL: ((URL) -> Void)? = nil,
        onContainerReady: @escaping (HybridCanvasContainerView) -> Void
    ) {
        self.pages = pages
        self._activePageID = activePageID
        self.viewModel = viewModel
        self.activeAudioID = activeAudioID
        self.isAudioPlaying = isAudioPlaying
        self.audioProgress = audioProgress
        self.onToggleAudioPlayback = onToggleAudioPlayback
        self.onAppendNewPage = onAppendNewPage
        self.onDropPDFURL = onDropPDFURL
        self.onContainerReady = onContainerReady
    }

    private var activeIndex: Int {
        guard let activePageID,
              let idx = pages.firstIndex(where: { $0.id == activePageID }) else {
            return 0
        }
        return idx
    }

    private var activePage: NotePage? {
        pages[safe: activeIndex]
    }

    private var resolvedPinnedLeftPage: NotePage? {
        guard let pinnedLeftPageID else { return nil }
        return pages.first(where: { $0.id == pinnedLeftPageID })
    }

    /// Ensures the active editing `HybridCanvasRepresentable` ALWAYS matches `activePageID`
    /// and never duplicates the same page across left & right panes (e.g. on Page 1 or pinned page).
    private var effectiveEditingSide: SpreadSide {
        if let pinned = resolvedPinnedLeftPage {
            return (pinned.id == activePage?.id) ? .left : .right
        }
        if activeIndex == 0 {
            return .left
        }
        return activeSide
    }

    private var leftPage: NotePage? {
        if let pinned = resolvedPinnedLeftPage {
            return pinned
        }
        if effectiveEditingSide == .left {
            return activePage
        }
        return pages[safe: activeIndex - 1]
    }

    private var rightPage: NotePage? {
        if effectiveEditingSide == .right {
            return activePage
        }
        return pages[safe: activeIndex + 1]
    }

    public var body: some View {
        VStack(spacing: 0) {
            spreadHeaderBar
            Divider()

            if metrics.shouldStackSpreadVertically {
                // Compact Slide Over / narrow portrait fallback: top reference pane + bottom active writing canvas
                VStack(spacing: 0) {
                    spreadPane(page: leftPage, side: .left)
                        .frame(maxHeight: .infinity)
                    Divider()
                    spreadPane(page: rightPage, side: .right)
                        .frame(maxHeight: .infinity)
                }
            } else {
                // Landscape / 11"-13" iPad / Apple Duo dual-screen spread with hinge-safe spine gutter
                HStack(spacing: 0) {
                    spreadPane(page: leftPage, side: .left)
                    bookSpineHingeGutter(width: metrics.dualScreenHingeGutter)
                    spreadPane(page: rightPage, side: .right)
                }
            }
        }
    }

    private var spreadHeaderBar: some View {
        HStack(spacing: metrics.tier == .compact ? 6 : 12) {
            if let left = leftPage {
                HStack(spacing: 6) {
                    Text(metrics.shouldStackSpreadVertically ? "上：P\(left.pageIndex + 1)" : "左：第 \(left.pageIndex + 1) 页")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(effectiveEditingSide == .left ? Color.accentColor : .secondary)
                        .lineLimit(1)

                    Button {
                        if pinnedLeftPageID == left.id {
                            pinnedLeftPageID = nil
                        } else {
                            pinnedLeftPageID = left.id
                            // If pinning the currently active page on the left, shift focus cleanly to the next page on the right
                            if left.id == activePage?.id, let next = pages[safe: activeIndex + 1] {
                                viewModel.flushPendingSavesImmediately()
                                activeSide = .right
                                activePageID = next.id
                            }
                        }
                        HapticFeedbackEngine.shared.toolSelected()
                    } label: {
                        Label(
                            metrics.usesCompactToolbarLabels
                                ? (pinnedLeftPageID == left.id ? "已固定" : "固定")
                                : (pinnedLeftPageID == left.id ? "已固定参考页" : "固定参考页"),
                            systemImage: pinnedLeftPageID == left.id ? "pin.fill" : "pin"
                        )
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .tint(pinnedLeftPageID == left.id ? .orange : .secondary)
                    .controlSize(.mini)
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Button {
                    shiftSpread(by: -1)
                } label: {
                    if metrics.usesCompactToolbarLabels {
                        Image(systemName: "chevron.left")
                    } else {
                        Label("上一页", systemImage: "chevron.left")
                            .font(.caption.weight(.medium))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(activeIndex <= 0)

                Button {
                    shiftSpread(by: 1)
                } label: {
                    if metrics.usesCompactToolbarLabels {
                        Image(systemName: "chevron.right")
                    } else {
                        Label("下一页", systemImage: "chevron.right")
                            .font(.caption.weight(.medium))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            Spacer(minLength: 4)

            if let right = rightPage {
                Text(metrics.shouldStackSpreadVertically ? "下：P\(right.pageIndex + 1)" : "右：第 \(right.pageIndex + 1) 页")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(effectiveEditingSide == .right ? Color.accentColor : .secondary)
                    .lineLimit(1)
            } else {
                Button(action: onAppendNewPage) {
                    Label(metrics.usesCompactToolbarLabels ? "新页" : "右侧新建一页", systemImage: "plus")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, metrics.toolbarHorizontalPadding)
        .padding(.vertical, 6)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    /// Subtle tactile book-spine divider providing a safe seam margin for dual-screen / foldable Duo displays.
    private func bookSpineHingeGutter(width: CGFloat) -> some View {
        let resolved = max(4, width)
        return ZStack {
            LinearGradient(
                colors: [
                    Color.black.opacity(0.08),
                    Color(uiColor: .systemGroupedBackground),
                    Color.black.opacity(0.12),
                    Color(uiColor: .systemGroupedBackground),
                    Color.black.opacity(0.08)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(width: 1)
        }
        .frame(width: resolved)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func spreadPane(page: NotePage?, side: SpreadSide) -> some View {
        let isEditingThisSide = (side == effectiveEditingSide)

        if let page {
            if isEditingThisSide {
                HybridCanvasRepresentable(
                    page: page,
                    viewModel: viewModel,
                    activeAudioID: activeAudioID,
                    isAudioPlaying: isAudioPlaying,
                    audioProgress: audioProgress,
                    onToggleAudioPlayback: { audioElement in
                        onToggleAudioPlayback(audioElement, page)
                    },
                    onDropPDFURL: onDropPDFURL,
                    onContainerReady: onContainerReady
                )
                .overlay(alignment: .topLeading) {
                    Text("当前编辑 · 第 \(page.pageIndex + 1) 页")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.9), in: Capsule())
                        .padding(10)
                        .allowsHitTesting(false)
                }
            } else {
                SpreadReferencePaneView(
                    page: page
                ) {
                    viewModel.flushPendingSavesImmediately()
                    activeSide = side
                    activePageID = page.id
                    HapticFeedbackEngine.shared.toolSelected()
                }
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "doc.badge.plus")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("右侧暂无页面")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Button("新建右侧笔记页", action: onAppendNewPage)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
        }
    }

    private func shiftSpread(by delta: Int) {
        let target = activeIndex + delta
        if target >= 0 && target < pages.count {
            viewModel.flushPendingSavesImmediately()
            activePageID = pages[target].id
            HapticFeedbackEngine.shared.toolSelected()
        } else if target >= pages.count {
            onAppendNewPage()
        }
    }
}

private struct SpreadReferencePaneView: View {
    let page: NotePage
    let onTapActivate: () -> Void

    @State private var image: UIImage?

    private var pageRenderSignature: String {
        "\(page.id.uuidString)-\(page.updatedAt.timeIntervalSinceReferenceDate)-\(page.paperTemplateRaw)-\(page.paperColorRaw)-\(page.customTemplateID ?? "")"
    }

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            VStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 4)
                } else {
                    PaperTemplatePreviewView(
                        template: page.paperTemplate,
                        paperColor: page.paperColor,
                        aspectRatio: page.pageSize.width / max(1, page.pageSize.height)
                    )
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .overlay(alignment: .bottomTrailing) {
            Button(action: onTapActivate) {
                Label("切换至本页书写", systemImage: "pencil.tip")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.ultraThickMaterial, in: Capsule())
                    .shadow(color: Color.black.opacity(0.14), radius: 6, y: 2)
            }
            .buttonStyle(.plain)
            .padding(14)
        }
        .task(id: pageRenderSignature) {
            let loaded = await PageThumbnailGenerator.loadOrGenerateThumbnailAsync(for: page, maxDimension: 1200)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
