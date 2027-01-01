import SwiftUI
import UIKit

/// GoodNotes-style vertical continuous multi-page scrolling view (#12 纵向连续滚动模式).
/// Renders the focused page as a live interactive `HybridCanvasRepresentable` while displaying
/// neighboring pages as crisp composited sheets that instantly activate on tap.
public struct VerticalContinuousCanvasView: View {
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

    public var body: some View {
        GeometryReader { geo in
            let viewportWidth = max(320, geo.size.width)
            let targetPageWidth = min(viewportWidth - 48, 920)

            ScrollViewReader { scrollProxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 28) {
                        ForEach(pages) { page in
                            let aspect = max(0.5, min(1.8, page.pageSize.width / max(1, page.pageSize.height)))
                            let displayHeight = max(420, targetPageWidth / aspect)
                            let isActive = (page.id == activePageID) || (activePageID == nil && page.id == pages.first?.id)

                            VStack(spacing: 6) {
                                HStack {
                                    Text("第 \(page.pageIndex + 1) 页" + (page.title.isEmpty ? "" : " · \(page.title)"))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(isActive ? Color.accentColor : .secondary)
                                    if isActive {
                                        Text("编辑中")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor, in: Capsule())
                                    }
                                    Spacer()
                                }
                                .frame(width: targetPageWidth)

                                if isActive {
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
                                    .frame(width: targetPageWidth + 24, height: displayHeight + 24)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 2)
                                    )
                                } else {
                                    ContinuousInactivePageCard(
                                        page: page,
                                        width: targetPageWidth,
                                        height: displayHeight
                                    )
                                    .onTapGesture {
                                        viewModel.flushPendingSavesImmediately()
                                        activePageID = page.id
                                        HapticFeedbackEngine.shared.toolSelected()
                                    }
                                }
                            }
                            .id(page.id)
                        }

                        // Seamless append-page card at bottom of continuous feed
                        Button(action: onAppendNewPage) {
                            HStack(spacing: 8) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.title3)
                                Text("在末尾新增一页继续书写")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(Color.accentColor)
                            .frame(width: targetPageWidth, height: 64)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.accentColor.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                                    .background(Color.accentColor.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                            )
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 120)
                    }
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity)
                }
                .background(Color(uiColor: .systemGroupedBackground))
                .onChange(of: activePageID) { _, newID in
                    if let newID {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            scrollProxy.scrollTo(newID, anchor: .top)
                        }
                    }
                }
            }
        }
    }
}

private struct ContinuousInactivePageCard: View {
    let page: NotePage
    let width: CGFloat
    let height: CGFloat

    @State private var renderedImage: UIImage?

    private var pageRenderSignature: String {
        "\(page.id.uuidString)-\(page.updatedAt.timeIntervalSinceReferenceDate)-\(page.paperTemplateRaw)-\(page.paperColorRaw)-\(page.customTemplateID ?? "")"
    }

    var body: some View {
        Group {
            if let renderedImage {
                Image(uiImage: renderedImage)
                    .resizable()
                    .interpolation(.high)
            } else {
                PaperTemplatePreviewView(
                    template: page.paperTemplate,
                    paperColor: page.paperColor,
                    aspectRatio: width / max(1, height)
                )
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .shadow(color: Color.black.opacity(0.12), radius: 10, x: 0, y: 4)
        .overlay(alignment: .bottomTrailing) {
            Text("轻点开始书写")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(12)
        }
        .task(id: pageRenderSignature) {
            let loaded = await PageThumbnailGenerator.loadOrGenerateThumbnailAsync(for: page, maxDimension: 1100)
            guard !Task.isCancelled else { return }
            renderedImage = loaded
        }
    }
}
