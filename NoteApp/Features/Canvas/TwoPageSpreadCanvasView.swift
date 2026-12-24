import SwiftUI
import UIKit

/// Side-by-side 2-page spread view (#13 双页并排阅读/分屏对比).
/// Lets users view & compare two pages simultaneously — including pinning a PDF lecture slide
/// on the left pane while writing across multiple notes pages on the right pane!
public struct TwoPageSpreadCanvasView: View {
    public let pages: [NotePage]
    @Binding public var activePageID: UUID?
    public let viewModel: CanvasViewModel
    public let activeAudioID: UUID?
    public let isAudioPlaying: Bool
    public let audioProgress: Double
    public let onToggleAudioPlayback: (AudioElement, NotePage) -> Void
    public let onAppendNewPage: () -> Void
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
        self.onContainerReady = onContainerReady
    }

    private var activeIndex: Int {
        guard let activePageID,
              let idx = pages.firstIndex(where: { $0.id == activePageID }) else {
            return 0
        }
        return idx
    }

    private var leftPage: NotePage? {
        if let pinnedLeftPageID, let pinned = pages.first(where: { $0.id == pinnedLeftPageID }) {
            return pinned
        }
        if activeSide == .left {
            return pages[safe: activeIndex]
        }
        return activeIndex > 0 ? pages[safe: activeIndex - 1] : pages.first
    }

    private var rightPage: NotePage? {
        if activeSide == .right {
            if let left = leftPage, left.id == pages[safe: activeIndex]?.id {
                return pages[safe: activeIndex + 1]
            }
            return pages[safe: activeIndex]
        }
        return pages[safe: activeIndex + 1]
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Compact spread control header
            HStack(spacing: 12) {
                if let left = leftPage {
                    HStack(spacing: 6) {
                        Text("左侧：第 \(left.pageIndex + 1) 页")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(activeSide == .left ? Color.accentColor : .secondary)

                        Button {
                            if pinnedLeftPageID == left.id {
                                pinnedLeftPageID = nil
                            } else {
                                pinnedLeftPageID = left.id
                            }
                            HapticFeedbackEngine.shared.toolSelected()
                        } label: {
                            Label(
                                pinnedLeftPageID == left.id ? "已固定参考页" : "固定左侧参考",
                                systemImage: pinnedLeftPageID == left.id ? "pin.fill" : "pin"
                            )
                            .font(.caption2.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .tint(pinnedLeftPageID == left.id ? .orange : .secondary)
                        .controlSize(.mini)
                    }
                }

                Spacer()

                HStack(spacing: 8) {
                    Button {
                        shiftSpread(by: -1)
                    } label: {
                        Label("上一页", systemImage: "chevron.left")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(activeIndex <= 0)

                    Button {
                        shiftSpread(by: 1)
                    } label: {
                        Label("下一页", systemImage: "chevron.right")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Spacer()

                if let right = rightPage {
                    Text("右侧：第 \(right.pageIndex + 1) 页")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(activeSide == .right ? Color.accentColor : .secondary)
                } else {
                    Button(action: onAppendNewPage) {
                        Label("右侧新建一页", systemImage: "plus")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            Divider()

            // Two equal side-by-side panes
            HStack(spacing: 0) {
                spreadPane(page: leftPage, side: .left)
                Divider()
                spreadPane(page: rightPage, side: .right)
            }
        }
    }

    @ViewBuilder
    private func spreadPane(page: NotePage?, side: SpreadSide) -> some View {
        let isEditingThisSide = (side == activeSide) || (rightPage == nil && side == .left)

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
                    page: page,
                    refreshToken: viewModel.thumbnailRefreshToken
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
    let refreshToken: UUID
    let onTapActivate: () -> Void

    @State private var image: UIImage?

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
        .task(id: "\(page.id.uuidString)-\(refreshToken.uuidString)") {
            image = PageThumbnailGenerator.loadOrGenerateThumbnail(for: page, maxDimension: 1200)
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
