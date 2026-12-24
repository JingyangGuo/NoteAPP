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
}

/// Persists Active Recall study progress per page (`UserDefaults` JSON).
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

    public func submitGrade(_ grade: RecallMasteryGrade, for pageID: UUID) {
        let existingCount = records[pageID]?.reviewCount ?? 0
        records[pageID] = PageRecallRecord(
            pageID: pageID,
            lastGrade: grade,
            reviewCount: existingCount + 1,
            lastReviewedAt: Date()
        )
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let list = try? JSONDecoder().decode([PageRecallRecord].self, from: data) else {
            records = [:]
            return
        }
        records = Dictionary(uniqueKeysWithValues: list.map { ($0.pageID, $0) })
    }

    private func save() {
        let list = Array(records.values)
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}
