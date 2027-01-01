import Foundation
import Observation

/// Self-assessment memory grading for Active Recall flashcards (#6 闪卡/遮挡记忆模式).
public enum RecallMasteryGrade: String, CaseIterable, Identifiable, Codable, Sendable {
    case forgotten
    case shaky
    case mastered

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .forgotten: return "忘记"
        case .shaky: return "模糊"
        case .mastered: return "熟记"
        }
    }

    public var symbolName: String {
        switch self {
        case .forgotten: return "xmark.circle.fill"
        case .shaky: return "questionmark.circle.fill"
        case .mastered: return "checkmark.circle.fill"
        }
    }

    public var colorHex: String {
        switch self {
        case .forgotten: return "#EF4444"
        case .shaky: return "#F59E0B"
        case .mastered: return "#10B981"
        }
    }
}

public struct PageRecallRecord: Codable, Equatable, Sendable {
    public var pageID: UUID
    public var lastGrade: RecallMasteryGrade
    public var reviewCount: Int
    public var lastReviewedAt: Date
    /// Backward-compatible spaced repetition schedule fields (optional so older JSON records decode cleanly).
    public var nextReviewAt: Date?
    public var intervalDays: Int?

    public init(
        pageID: UUID,
        lastGrade: RecallMasteryGrade,
        reviewCount: Int,
        lastReviewedAt: Date,
        nextReviewAt: Date? = nil,
        intervalDays: Int? = nil
    ) {
        self.pageID = pageID
        self.lastGrade = lastGrade
        self.reviewCount = reviewCount
        self.lastReviewedAt = lastReviewedAt
        self.nextReviewAt = nextReviewAt
        self.intervalDays = intervalDays
    }
}

/// Persists Active Recall study progress and spaced-repetition intervals per page (`UserDefaults` JSON).
@MainActor
@Observable
public final class ActiveRecallStore {
    public static let shared = ActiveRecallStore()

    private let defaultsKey = "com.noteapp.activeRecallRecords.v1"
    public private(set) var records: [UUID: PageRecallRecord] = [:]

    private init() {
        load()
    }

    public func record(for pageID: UUID) -> PageRecallRecord? {
        records[pageID]
    }

    /// Computes Leitner / SM-2 style next interval in days based on previous interval and self-assessed grade.
    public static func nextIntervalDays(for grade: RecallMasteryGrade, previousIntervalDays: Int) -> Int {
        switch grade {
        case .forgotten:
            return 0
        case .shaky:
            return 1
        case .mastered:
            switch previousIntervalDays {
            case ...0: return 3
            case 1...3: return 7
            case 4...7: return 14
            case 8...14: return 30
            default: return min(60, previousIntervalDays * 2)
            }
        }
    }

    @discardableResult
    public func submitGrade(_ grade: RecallMasteryGrade, for pageID: UUID) -> PageRecallRecord {
        let now = Date()
        let existing = records[pageID]
        let existingCount = existing?.reviewCount ?? 0
        let prevInterval = existing?.intervalDays ?? 0
        let nextInterval = Self.nextIntervalDays(for: grade, previousIntervalDays: prevInterval)
        let nextDate: Date
        if nextInterval <= 0 {
            nextDate = now
        } else {
            nextDate = Calendar.current.date(byAdding: .day, value: nextInterval, to: now) ?? now.addingTimeInterval(Double(nextInterval) * 86_400)
        }

        let updated = PageRecallRecord(
            pageID: pageID,
            lastGrade: grade,
            reviewCount: existingCount + 1,
            lastReviewedAt: now,
            nextReviewAt: nextDate,
            intervalDays: nextInterval
        )
        records[pageID] = updated
        save()
        return updated
    }

    /// Returns `true` when the page has never been reviewed, was forgotten, or has reached its scheduled review date.
    public func isDue(pageID: UUID, now: Date = Date()) -> Bool {
        guard let rec = records[pageID] else { return true }
        if rec.lastGrade == .forgotten { return true }
        if let dueAt = rec.nextReviewAt {
            return dueAt <= now
        }
        // Backward compatibility for records created before spaced-repetition intervals were persisted
        let fallbackDays = (rec.lastGrade == .mastered) ? 3 : 1
        let fallbackDue = Calendar.current.date(byAdding: .day, value: fallbackDays, to: rec.lastReviewedAt) ?? rec.lastReviewedAt
        return fallbackDue <= now
    }

    public func nextReviewSummary(for pageID: UUID, now: Date = Date()) -> String {
        guard let rec = records[pageID] else { return "未复习 · 今日到期" }
        if isDue(pageID: pageID, now: now) {
            return rec.lastGrade == .forgotten ? "需立即巩固" : "今日待复习"
        }
        let targetDate = rec.nextReviewAt ?? now
        let startToday = Calendar.current.startOfDay(for: now)
        let startTarget = Calendar.current.startOfDay(for: targetDate)
        let days = max(1, Calendar.current.dateComponents([.day], from: startToday, to: startTarget).day ?? 1)
        return "\(days) 天后复习"
    }

    public func allRecordsSnapshot() -> [PageRecallRecord] {
        Array(records.values)
    }

    public func replaceAllRecords(_ restored: [PageRecallRecord]) {
        records = Dictionary(
            restored.map { ($0.pageID, $0) },
            uniquingKeysWith: { lhs, rhs in rhs.lastReviewedAt >= lhs.lastReviewedAt ? rhs : lhs }
        )
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let list = try? JSONDecoder().decode([PageRecallRecord].self, from: data) else {
            records = [:]
            return
        }
        records = Dictionary(
            list.map { ($0.pageID, $0) },
            uniquingKeysWith: { lhs, rhs in rhs.lastReviewedAt >= lhs.lastReviewedAt ? rhs : lhs }
        )
    }

    private func save() {
        let list = Array(records.values)
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}
