import Foundation
import CoreGraphics
import Observation

public enum StudySessionKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case pomodoro = "专注计时"
    case activeRecall = "闪卡复习"

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .pomodoro: return "timer"
        case .activeRecall: return "brain.head.profile"
        }
    }
}

public enum FocusTimerPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case sprint15
    case classic25
    case deep45
    case shortBreak5

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sprint15: return "15 分钟速记"
        case .classic25: return "25 分钟番茄"
        case .deep45: return "45 分钟深度"
        case .shortBreak5: return "5 分钟小憩"
        }
    }

    public var durationMinutes: Int {
        switch self {
        case .sprint15: return 15
        case .classic25: return 25
        case .deep45: return 45
        case .shortBreak5: return 5
        }
    }

    public var isBreak: Bool {
        self == .shortBreak5
    }
}

public struct StudyFocusSession: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let startedAt: Date
    public let completedAt: Date
    public let durationMinutes: Int
    public let notebookID: UUID?
    public let notebookTitle: String?
    public let kind: StudySessionKind

    public init(
        id: UUID = UUID(),
        startedAt: Date,
        completedAt: Date = Date(),
        durationMinutes: Int,
        notebookID: UUID? = nil,
        notebookTitle: String? = nil,
        kind: StudySessionKind
    ) {
        self.id = id
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.durationMinutes = max(1, durationMinutes)
        self.notebookID = notebookID
        self.notebookTitle = notebookTitle
        self.kind = kind
    }
}

public struct DailyFocusPoint: Identifiable, Equatable, Sendable {
    public let id: String
    public let date: Date
    public let weekdayLabel: String
    public let minutes: Int
}

/// Manages persistent study focus logs, daily study streak, goal tracking, and a live Pomodoro timer.
/// Data is stored under `<Application Support>/NoteAppData/StudyFocus/sessions.json` so full-library backups include it automatically.
@MainActor
@Observable
public final class StudyFocusStore {
    public static let shared = StudyFocusStore()

    private static let dailyGoalKey = "com.noteapp.studyFocus.dailyGoalMinutes.v1"

    public private(set) var sessions: [StudyFocusSession] = []
    public var dailyGoalMinutes: Int {
        didSet {
            let clamped = max(10, min(480, dailyGoalMinutes))
            if dailyGoalMinutes != clamped {
                dailyGoalMinutes = clamped
                return
            }
            UserDefaults.standard.set(dailyGoalMinutes, forKey: Self.dailyGoalKey)
        }
    }

    // MARK: - Live Pomodoro Timer State

    public var selectedPreset: FocusTimerPreset = .classic25
    public var linkedNotebookID: UUID? = nil
    public var linkedNotebookTitle: String? = nil
    public private(set) var isTimerRunning: Bool = false
    public private(set) var isTimerPaused: Bool = false
    public private(set) var totalSeconds: Int = FocusTimerPreset.classic25.durationMinutes * 60
    public private(set) var remainingSeconds: Int = FocusTimerPreset.classic25.durationMinutes * 60
    public private(set) var lastCompletionBanner: String? = nil

    private var timerStartedAt: Date?
    private var tickTask: Task<Void, Never>?

    private let directoryURL: URL
    private let sessionsFileURL: URL

    private let jsonEncoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }()

    private let jsonDecoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }()

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.directoryURL = appSupport
            .appendingPathComponent("NoteAppData", isDirectory: true)
            .appendingPathComponent("StudyFocus", isDirectory: true)
        self.sessionsFileURL = directoryURL.appendingPathComponent("sessions.json", isDirectory: false)

        let savedGoal = UserDefaults.standard.integer(forKey: Self.dailyGoalKey)
        self.dailyGoalMinutes = savedGoal > 0 ? max(10, min(480, savedGoal)) : 60
        loadFromDisk()
    }

    // MARK: - Timer Lifecycle

    public var timerProgress: Double {
        guard totalSeconds > 0 else { return 0 }
        let elapsed = max(0, totalSeconds - remainingSeconds)
        return min(1.0, Double(elapsed) / Double(totalSeconds))
    }

    public var formattedRemainingTime: String {
        let mins = max(0, remainingSeconds) / 60
        let secs = max(0, remainingSeconds) % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    public func selectPreset(_ preset: FocusTimerPreset) {
        guard !isTimerRunning && !isTimerPaused else { return }
        selectedPreset = preset
        totalSeconds = preset.durationMinutes * 60
        remainingSeconds = totalSeconds
        lastCompletionBanner = nil
    }

    public func startTimer(notebookID: UUID? = nil, notebookTitle: String? = nil) {
        if let notebookID {
            linkedNotebookID = notebookID
            linkedNotebookTitle = notebookTitle
        }
        if !isTimerPaused {
            totalSeconds = selectedPreset.durationMinutes * 60
            remainingSeconds = totalSeconds
            timerStartedAt = Date()
        }
        isTimerRunning = true
        isTimerPaused = false
        lastCompletionBanner = nil
        startTickLoop()
    }

    public func pauseTimer() {
        guard isTimerRunning else { return }
        tickTask?.cancel()
        tickTask = nil
        isTimerRunning = false
        isTimerPaused = true
    }

    public func resumeTimer() {
        guard isTimerPaused else { return }
        isTimerRunning = true
        isTimerPaused = false
        startTickLoop()
    }

    public func resetTimer() {
        tickTask?.cancel()
        tickTask = nil
        isTimerRunning = false
        isTimerPaused = false
        timerStartedAt = nil
        totalSeconds = selectedPreset.durationMinutes * 60
        remainingSeconds = totalSeconds
    }

    /// Ends the current focus session early and logs elapsed minutes if >= 1 minute has elapsed.
    public func finishEarlyAndLog() {
        let elapsedSeconds = max(0, totalSeconds - remainingSeconds)
        let elapsedMinutes = elapsedSeconds / 60
        let started = timerStartedAt ?? Date().addingTimeInterval(-TimeInterval(elapsedSeconds))
        let isBreak = selectedPreset.isBreak

        resetTimer()

        guard !isBreak, elapsedMinutes >= 1 else {
            lastCompletionBanner = isBreak ? "短休已结束" : "专注不足 1 分钟，未计入学习时长"
            return
        }
        recordSession(
            startedAt: started,
            durationMinutes: elapsedMinutes,
            notebookID: linkedNotebookID,
            notebookTitle: linkedNotebookTitle,
            kind: .pomodoro
        )
        lastCompletionBanner = "已记录 \(elapsedMinutes) 分钟专注学习"
    }

    public func logActiveRecallSession(durationMinutes: Int, notebookID: UUID?, notebookTitle: String?) {
        let mins = max(1, durationMinutes)
        let now = Date()
        recordSession(
            startedAt: now.addingTimeInterval(-TimeInterval(mins * 60)),
            durationMinutes: mins,
            notebookID: notebookID,
            notebookTitle: notebookTitle,
            kind: .activeRecall
        )
    }

    public func recordSession(
        startedAt: Date,
        durationMinutes: Int,
        notebookID: UUID?,
        notebookTitle: String?,
        kind: StudySessionKind
    ) {
        let session = StudyFocusSession(
            startedAt: startedAt,
            completedAt: Date(),
            durationMinutes: durationMinutes,
            notebookID: notebookID,
            notebookTitle: notebookTitle,
            kind: kind
        )
        sessions.insert(session, at: 0)
        if sessions.count > 500 {
            sessions = Array(sessions.prefix(500))
        }
        saveToDisk()
    }

    private func startTickLoop() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isTimerRunning else { return }
                if self.remainingSeconds > 1 {
                    self.remainingSeconds -= 1
                } else {
                    self.remainingSeconds = 0
                    self.handleTimerCompleted()
                    return
                }
            }
        }
    }

    private func handleTimerCompleted() {
        let completedPreset = selectedPreset
        let started = timerStartedAt ?? Date().addingTimeInterval(-TimeInterval(totalSeconds))
        let nbID = linkedNotebookID
        let nbTitle = linkedNotebookTitle

        tickTask?.cancel()
        tickTask = nil
        isTimerRunning = false
        isTimerPaused = false
        timerStartedAt = nil
        remainingSeconds = totalSeconds

        HapticFeedbackEngine.shared.tapePathCompleted(at: .zero)

        if completedPreset.isBreak {
            lastCompletionBanner = "休息完成！准备开启下一轮专注"
        } else {
            recordSession(
                startedAt: started,
                durationMinutes: completedPreset.durationMinutes,
                notebookID: nbID,
                notebookTitle: nbTitle,
                kind: .pomodoro
            )
            lastCompletionBanner = "专注完成！已计入 \(completedPreset.durationMinutes) 分钟学习记录"
        }
    }

    // MARK: - Analytics & Aggregates

    public func todayFocusMinutes(now: Date = Date()) -> Int {
        let cal = Calendar.current
        return sessions
            .filter { cal.isDate($0.completedAt, inSameDayAs: now) }
            .reduce(0) { $0 + $1.durationMinutes }
    }

    public var totalFocusMinutes: Int {
        sessions.reduce(0) { $0 + $1.durationMinutes }
    }

    public func currentStreakDays(now: Date = Date()) -> Int {
        let cal = Calendar.current
        let activeDays = Set(sessions.map { cal.startOfDay(for: $0.completedAt) })
        guard !activeDays.isEmpty else { return 0 }

        var cursor = cal.startOfDay(for: now)
        // If user hasn't studied yet today, still honor an ongoing streak through yesterday
        if !activeDays.contains(cursor) {
            guard let yesterday = cal.date(byAdding: .day, value: -1, to: cursor),
                  activeDays.contains(yesterday) else {
                return 0
            }
            cursor = yesterday
        }

        var streak = 0
        while activeDays.contains(cursor) {
            streak += 1
            guard let prev = cal.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return streak
    }

    public func last7DaysPoints(now: Date = Date()) -> [DailyFocusPoint] {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: now)
        let weekdaySymbols = ["日", "一", "二", "三", "四", "五", "六"]

        var minutesByDay: [Date: Int] = [:]
        for session in sessions {
            let day = cal.startOfDay(for: session.completedAt)
            minutesByDay[day, default: 0] += session.durationMinutes
        }

        var points: [DailyFocusPoint] = []
        for offset in stride(from: -6, through: 0, by: 1) {
            guard let day = cal.date(byAdding: .day, value: offset, to: todayStart) else { continue }
            let weekdayIdx = cal.component(.weekday, from: day) - 1
            let label = (offset == 0) ? "今天" : "周\(weekdaySymbols[max(0, min(6, weekdayIdx))])"
            points.append(
                DailyFocusPoint(
                    id: "\(offset)",
                    date: day,
                    weekdayLabel: label,
                    minutes: minutesByDay[day, default: 0]
                )
            )
        }
        return points
    }

    // MARK: - Disk Persistence

    public func reloadFromDisk() {
        loadFromDisk()
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: sessionsFileURL),
              let decoded = try? jsonDecoder.decode([StudyFocusSession].self, from: data) else {
            sessions = []
            return
        }
        sessions = decoded.sorted { $0.completedAt > $1.completedAt }
    }

    private func saveToDisk() {
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        if let data = try? jsonEncoder.encode(sessions) {
            try? data.write(to: sessionsFileURL, options: [.atomic])
        }
    }
}
