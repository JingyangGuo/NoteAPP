import SwiftUI

/// SwiftUI `UIViewRepresentable` bridge exposing `HybridCanvasContainerView`
/// with reactive synchronization for `NotePage`, `CanvasViewModel`, and embedded audio playback status.
public struct HybridCanvasRepresentable: UIViewRepresentable {
    public let page: NotePage
    public let viewModel: CanvasViewModel
    public var activeAudioID: UUID?
    public var isAudioPlaying: Bool
    public var audioProgress: Double
    public var onToggleAudioPlayback: ((AudioElement) -> Void)?
    public var onSwipeNextPage: (() -> Void)?
    public var onSwipePreviousPage: (() -> Void)?
    public var onDropPDFURL: ((URL) -> Void)?
    public var onContainerReady: ((HybridCanvasContainerView) -> Void)?

    public init(
        page: NotePage,
        viewModel: CanvasViewModel,
        activeAudioID: UUID? = nil,
        isAudioPlaying: Bool = false,
        audioProgress: Double = 0,
        onToggleAudioPlayback: ((AudioElement) -> Void)? = nil,
        onSwipeNextPage: (() -> Void)? = nil,
        onSwipePreviousPage: (() -> Void)? = nil,
        onDropPDFURL: ((URL) -> Void)? = nil,
        onContainerReady: ((HybridCanvasContainerView) -> Void)? = nil
    ) {
        self.page = page
        self.viewModel = viewModel
        self.activeAudioID = activeAudioID
        self.isAudioPlaying = isAudioPlaying
        self.audioProgress = audioProgress
        self.onToggleAudioPlayback = onToggleAudioPlayback
        self.onSwipeNextPage = onSwipeNextPage
        self.onSwipePreviousPage = onSwipePreviousPage
        self.onDropPDFURL = onDropPDFURL
        self.onContainerReady = onContainerReady
    }

    public func makeUIView(context: Context) -> HybridCanvasContainerView {
        let container = HybridCanvasContainerView()
        container.onToggleAudioHandler = onToggleAudioPlayback
        container.onSwipeNextPage = onSwipeNextPage
        container.onSwipePreviousPage = onSwipePreviousPage
        container.onDropPDFURL = onDropPDFURL
        container.synchronize(
            with: viewModel,
            page: page,
            activeAudioID: activeAudioID,
            isAudioPlaying: isAudioPlaying,
            audioProgress: audioProgress
        )
        DispatchQueue.main.async {
            onContainerReady?(container)
        }
        return container
    }

    public func updateUIView(_ uiView: HybridCanvasContainerView, context: Context) {
        uiView.onToggleAudioHandler = onToggleAudioPlayback
        uiView.onSwipeNextPage = onSwipeNextPage
        uiView.onSwipePreviousPage = onSwipePreviousPage
        uiView.onDropPDFURL = onDropPDFURL
        uiView.synchronize(
            with: viewModel,
            page: page,
            activeAudioID: activeAudioID,
            isAudioPlaying: isAudioPlaying,
            audioProgress: audioProgress
        )
    }

    public static func dismantleUIView(_ uiView: HybridCanvasContainerView, coordinator: ()) {
        uiView.viewModel?.flushPendingSavesImmediately()
        uiView.prepareForTeardown()
    }
}
