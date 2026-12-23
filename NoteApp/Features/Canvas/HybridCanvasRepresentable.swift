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
    public var onContainerReady: ((HybridCanvasContainerView) -> Void)?

    public init(
        page: NotePage,
        viewModel: CanvasViewModel,
        activeAudioID: UUID? = nil,
        isAudioPlaying: Bool = false,
        audioProgress: Double = 0,
        onToggleAudioPlayback: ((AudioElement) -> Void)? = nil,
        onContainerReady: ((HybridCanvasContainerView) -> Void)? = nil
    ) {
        self.page = page
        self.viewModel = viewModel
        self.activeAudioID = activeAudioID
        self.isAudioPlaying = isAudioPlaying
        self.audioProgress = audioProgress
        self.onToggleAudioPlayback = onToggleAudioPlayback
        self.onContainerReady = onContainerReady
    }

    public func makeUIView(context: Context) -> HybridCanvasContainerView {
        let container = HybridCanvasContainerView()
        container.onToggleAudioHandler = onToggleAudioPlayback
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
    }
}
