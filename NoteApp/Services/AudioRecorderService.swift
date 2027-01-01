import Foundation
import AVFoundation
import Observation

/// Result returned when finishing an in-app synchronized audio recording (#9 内置录音同步笔记).
public struct CompletedAudioRecording: Sendable {
    public let fileName: String
    public let title: String
    public let durationSeconds: Double
    public let originNotebookID: UUID
    public let originPageID: UUID
    public let markers: [AudioTimestampMarker]
}

/// Real-time `AVAudioRecorder` service capturing `.m4a` lecture recordings directly inside the workspace
/// while automatically logging timestamped page-change & user bookmark markers for synchronized playback.
@MainActor
@Observable
public final class AudioRecorderService: NSObject {
    public static let shared = AudioRecorderService()

    public private(set) var isRecording: Bool = false
    public private(set) var isPaused: Bool = false
    public private(set) var elapsedSeconds: TimeInterval = 0
    public private(set) var normalizedMeterLevel: Float = 0
    public private(set) var recordedMarkers: [AudioTimestampMarker] = []
    public private(set) var lastErrorMessage: String?

    private var recorder: AVAudioRecorder?
    private var meterTimer: Timer?
    private var activeFileName: String?
    private var activeNotebookID: UUID?
    private var activeOriginPageID: UUID?
    nonisolated(unsafe) private var interruptionObserver: NSObjectProtocol?

    private override init() {
        super.init()
        registerAudioSessionObservers()
    }

    private func registerAudioSessionObservers() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard let typeRaw else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let interruptionType = AVAudioSession.InterruptionType(rawValue: typeRaw)
                if interruptionType == .began, self.isRecording, !self.isPaused {
                    self.pauseRecording()
                }
            }
        }
    }

    // MARK: - Recording Lifecycle

    public func startRecording(in notebookID: UUID, pageID: UUID, pageNumber: Int) async -> Bool {
        guard !isRecording else { return true }
        lastErrorMessage = nil

        let granted = await AVAudioApplication.requestRecordPermission()
        guard granted else {
            lastErrorMessage = "请在系统设置中允许 NoteApp 访问麦克风后再开始录音。"
            return false
        }

        // Pause any ongoing playback cleanly before opening record session
        AudioPlayerManager.shared.pause()

        let fileName = "rec-\(UUID().uuidString).m4a"
        let mediaDir = NoteStorageManager.shared.pageMediaDirectory(pageID: pageID, in: notebookID)
        do {
            try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
            let fileURL = mediaDir.appendingPathComponent(fileName, isDirectory: false)

            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playAndRecord,
                mode: .default,
                options: [.defaultToSpeaker, .allowBluetoothA2DP]
            )
            try session.setActive(true)

            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44_100.0,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]

            let avRecorder = try AVAudioRecorder(url: fileURL, settings: settings)
            avRecorder.isMeteringEnabled = true
            guard avRecorder.record() else {
                try? FileManager.default.removeItem(at: fileURL)
                deactivateAudioSession()
                lastErrorMessage = "无法启动麦克风录音。"
                return false
            }

            recorder = avRecorder
            activeFileName = fileName
            activeNotebookID = notebookID
            activeOriginPageID = pageID
            elapsedSeconds = 0
            normalizedMeterLevel = 0
            recordedMarkers = [
                AudioTimestampMarker(
                    timestampSeconds: 0,
                    pageID: pageID,
                    pageNumber: pageNumber,
                    label: "开始录音 · 第 \(pageNumber) 页"
                )
            ]
            isRecording = true
            isPaused = false
            startMeterTimer()
            HapticFeedbackEngine.shared.toolSelected()
            return true
        } catch {
            lastErrorMessage = "启动录音失败：\(error.localizedDescription)"
            deactivateAudioSession()
            return false
        }
    }

    public func pauseRecording() {
        guard isRecording, !isPaused, let avRecorder = recorder else { return }
        elapsedSeconds = max(elapsedSeconds, avRecorder.currentTime)
        avRecorder.pause()
        isPaused = true
        normalizedMeterLevel = 0
        stopMeterTimer()
        HapticFeedbackEngine.shared.toolSelected()
    }

    public func resumeRecording() {
        guard isRecording, isPaused, let avRecorder = recorder else { return }
        if avRecorder.record() {
            isPaused = false
            startMeterTimer()
            HapticFeedbackEngine.shared.toolSelected()
        } else {
            lastErrorMessage = "无法恢复录音。"
        }
    }

    public func togglePauseResume() {
        if isPaused {
            resumeRecording()
        } else {
            pauseRecording()
        }
    }

    /// Logs a timestamp marker when flipping pages during active recording or manually flagging a key moment.
    public func addMarker(pageID: UUID, pageNumber: Int, label: String) {
        guard isRecording else { return }
        let liveTime = isPaused ? elapsedSeconds : max(elapsedSeconds, recorder?.currentTime ?? 0)
        let marker = AudioTimestampMarker(
            timestampSeconds: liveTime,
            pageID: pageID,
            pageNumber: pageNumber,
            label: label
        )
        recordedMarkers.append(marker)
    }

    public func stopRecording() -> CompletedAudioRecording? {
        guard isRecording,
              let avRecorder = recorder,
              let fileName = activeFileName,
              let notebookID = activeNotebookID,
              let originPageID = activeOriginPageID else {
            return nil
        }

        let finalDuration = max(0.5, max(avRecorder.currentTime, elapsedSeconds))
        avRecorder.stop()
        stopMeterTimer()
        deactivateAudioSession()

        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        let title = "课堂录音 \(formatter.string(from: Date()))"

        let result = CompletedAudioRecording(
            fileName: fileName,
            title: title,
            durationSeconds: finalDuration,
            originNotebookID: notebookID,
            originPageID: originPageID,
            markers: recordedMarkers
        )

        recorder = nil
        activeFileName = nil
        activeNotebookID = nil
        activeOriginPageID = nil
        isRecording = false
        isPaused = false
        elapsedSeconds = 0
        normalizedMeterLevel = 0
        recordedMarkers = []
        HapticFeedbackEngine.shared.tapePathCompleted(at: .zero)
        return result
    }

    public func cancelRecording() {
        guard isRecording else { return }
        recorder?.stop()
        stopMeterTimer()
        deactivateAudioSession()
        if let fileName = activeFileName,
           let notebookID = activeNotebookID,
           let originPageID = activeOriginPageID {
            NoteStorageManager.shared.deleteMediaFile(fileName: fileName, for: originPageID, in: notebookID)
        }
        recorder = nil
        activeFileName = nil
        activeNotebookID = nil
        activeOriginPageID = nil
        isRecording = false
        isPaused = false
        elapsedSeconds = 0
        normalizedMeterLevel = 0
        recordedMarkers = []
    }

    private func deactivateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Metering Timer

    private func startMeterTimer() {
        stopMeterTimer()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let avRecorder = self.recorder, avRecorder.isRecording else { return }
                avRecorder.updateMeters()
                self.elapsedSeconds = avRecorder.currentTime
                let power = avRecorder.averagePower(forChannel: 0) // -160...0 dB
                let normalized = max(0, min(1, (power + 50.0) / 50.0))
                self.normalizedMeterLevel = normalized
            }
        }
    }

    private func stopMeterTimer() {
        meterTimer?.invalidate()
        meterTimer = nil
    }
}
