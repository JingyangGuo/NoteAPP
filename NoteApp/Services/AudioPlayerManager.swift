import Foundation
import AVFoundation
import Observation

/// Manages playback of embedded audio attachments on canvas pages using `AVAudioPlayer`.
/// Supports play/pause, scrubbing, ±10s skip, variable study playback rates (0.75x - 2.0x),
/// and 15Hz progress synchronization with both canvas mini-cards and the floating player bar.
@MainActor
@Observable
public final class AudioPlayerManager: NSObject, AVAudioPlayerDelegate {
    public static let shared = AudioPlayerManager()

    public private(set) var activeAudioID: UUID?
    public private(set) var activeTitle: String = ""
    public private(set) var activeMarkers: [AudioTimestampMarker] = []
    public private(set) var isPlaying: Bool = false
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var playbackRate: Float = 1.0
    public private(set) var lastErrorMessage: String?

    public static let supportedRates: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0]

    private var player: AVAudioPlayer?
    private var progressTimer: Timer?
    private var wasPlayingBeforeInterruption: Bool = false
    private var progressObservers: [UUID: @MainActor (UUID?, Bool, Double) -> Void] = [:]
    nonisolated(unsafe) private var interruptionObserver: NSObjectProtocol?
    nonisolated(unsafe) private var routeChangeObserver: NSObjectProtocol?

    public var progress: Double {
        guard duration > 0.01 else { return 0 }
        return max(0, min(1, currentTime / duration))
    }

    /// Registers a direct UIKit progress callback so canvas audio cards update at 15Hz
    /// without invalidating the entire `NotebookWorkspaceView` SwiftUI hierarchy.
    public func addProgressObserver(
        id: UUID,
        handler: @escaping @MainActor (UUID?, Bool, Double) -> Void
    ) {
        progressObservers[id] = handler
        handler(activeAudioID, isPlaying, progress)
    }

    public func removeProgressObserver(id: UUID) {
        progressObservers.removeValue(forKey: id)
    }

    private func notifyProgressObservers() {
        guard !progressObservers.isEmpty else { return }
        let audioID = activeAudioID
        let playing = isPlaying
        let prog = progress
        for handler in progressObservers.values {
            handler(audioID, playing, prog)
        }
    }

    private override init() {
        super.init()
        registerAudioSessionObservers()
    }

    private func registerAudioSessionObservers() {
        let session = AVAudioSession.sharedInstance()

        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            guard let typeRaw else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch AVAudioSession.InterruptionType(rawValue: typeRaw) {
                case .began:
                    self.wasPlayingBeforeInterruption = self.isPlaying
                    if self.isPlaying {
                        self.pause()
                    }
                case .ended:
                    let shouldRestore = self.wasPlayingBeforeInterruption
                    self.wasPlayingBeforeInterruption = false
                    if shouldRestore,
                       let optionsRaw,
                       AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume) {
                        self.resume()
                    }
                default:
                    break
                }
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            let reasonRaw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard let reasonRaw else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if AVAudioSession.RouteChangeReason(rawValue: reasonRaw) == .oldDeviceUnavailable,
                   self.isPlaying {
                    self.pause()
                }
            }
        }
    }

    // MARK: - Playback Controls

    public func togglePlayback(for element: AudioElement, fileURL: URL) {
        if activeAudioID == element.id, let player {
            if player.isPlaying {
                pause()
            } else {
                resume()
            }
            return
        }

        startPlaying(element: element, fileURL: fileURL)
    }

    public func startPlaying(element: AudioElement, fileURL: URL) {
        stop()
        lastErrorMessage = nil

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.allowAirPlay, .allowBluetoothA2DP])
            try session.setActive(true)

            let audioPlayer = try AVAudioPlayer(contentsOf: fileURL)
            audioPlayer.delegate = self
            audioPlayer.enableRate = true
            audioPlayer.rate = playbackRate
            audioPlayer.prepareToPlay()

            player = audioPlayer
            activeAudioID = element.id
            activeTitle = element.title
            activeMarkers = element.markers ?? []
            duration = max(audioPlayer.duration, element.durationSeconds)
            currentTime = 0

            if audioPlayer.play() {
                isPlaying = true
                startProgressTimer()
                notifyProgressObservers()
            } else {
                lastErrorMessage = "无法启动音频播放。"
            }
        } catch {
            lastErrorMessage = "音频解码失败：\(error.localizedDescription)"
            stop()
        }
    }

    public func pause() {
        player?.pause()
        isPlaying = false
        stopProgressTimer()
        notifyProgressObservers()
    }

    public func resume() {
        guard let player else { return }
        player.rate = playbackRate
        if player.play() {
            isPlaying = true
            startProgressTimer()
            notifyProgressObservers()
        }
    }

    public func stop() {
        stopProgressTimer()
        player?.stop()
        player = nil
        wasPlayingBeforeInterruption = false
        activeAudioID = nil
        activeTitle = ""
        activeMarkers = []
        isPlaying = false
        currentTime = 0
        duration = 0
        notifyProgressObservers()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    public func seek(toProgress normalized: Double) {
        guard let player, duration > 0 else { return }
        let clamped = max(0, min(1, normalized))
        let targetTime = clamped * duration
        player.currentTime = targetTime
        currentTime = targetTime
        notifyProgressObservers()
    }

    public func seek(toTime seconds: TimeInterval) {
        guard let player, duration > 0 else { return }
        let maxSeek = max(0, duration - 0.05)
        let clamped = max(0, min(maxSeek, seconds))
        player.currentTime = clamped
        currentTime = clamped
        notifyProgressObservers()
    }

    public func skip(by deltaSeconds: TimeInterval) {
        guard let player, duration > 0 else { return }
        let maxSeek = max(0, duration - 0.05)
        let target = max(0, min(maxSeek, player.currentTime + deltaSeconds))
        player.currentTime = target
        currentTime = target
        notifyProgressObservers()
    }

    public func cyclePlaybackRate() {
        if let idx = Self.supportedRates.firstIndex(of: playbackRate) {
            let next = Self.supportedRates[(idx + 1) % Self.supportedRates.count]
            setPlaybackRate(next)
        } else {
            setPlaybackRate(1.0)
        }
    }

    public func setPlaybackRate(_ rate: Float) {
        playbackRate = rate
        if let player {
            player.enableRate = true
            player.rate = rate
        }
    }

    // MARK: - Timer & Delegate

    private func startProgressTimer() {
        stopProgressTimer()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let player = self.player else { return }
                self.currentTime = player.currentTime
                self.isPlaying = player.isPlaying
                self.notifyProgressObservers()
                if !player.isPlaying {
                    self.stopProgressTimer()
                }
            }
        }
    }

    private func stopProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    public nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.stopProgressTimer()
            self.isPlaying = false
            self.currentTime = 0
            self.player?.currentTime = 0
            self.notifyProgressObservers()
        }
    }

    public nonisolated static func formatTime(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds.rounded(.down)))
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%d:%02d", mins, secs)
    }
}
