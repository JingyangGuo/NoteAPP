import Foundation
import PencilKit
import UIKit
import Observation

// MARK: - Reading Layout Modes (#12 Vertical Continuous & #13 Two-Page Spread)

public enum CanvasReadingLayout: String, CaseIterable, Identifiable, Codable, Sendable {
    case singlePageHorizontal
    case verticalContinuous
    case twoPageSpread

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .singlePageHorizontal: return "单页翻页"
        case .verticalContinuous: return "纵向滚动"
        case .twoPageSpread: return "双页并排"
        }
    }

    public var symbolName: String {
        switch self {
        case .singlePageHorizontal: return "rectangle.portrait"
        case .verticalContinuous: return "rectangle.grid.1x2"
        case .twoPageSpread: return "book.pages"
        }
    }
}

// MARK: - Custom Favorite Pen Presets (#5 快捷笔盒)

public enum PenPresetInkKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case pen
    case fountainPen
    case monoline
    case pencil
    case marker

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pen: return "钢笔"
        case .fountainPen: return "自来水笔"
        case .monoline: return "等宽针管"
        case .pencil: return "铅笔"
        case .marker: return "荧光笔"
        }
    }

    public var symbolName: String {
        switch self {
        case .pen: return "pencil.tip"
        case .fountainPen: return "paintbrush.pointed.fill"
        case .monoline: return "scribble"
        case .pencil: return "pencil"
        case .marker: return "highlighter"
        }
    }

    public var pkInkType: PKInkingTool.InkType {
        switch self {
        case .pen: return .pen
        case .fountainPen: return .fountainPen
        case .monoline: return .monoline
        case .pencil: return .pencil
        case .marker: return .marker
        }
    }
}

public struct PenFavoritePreset: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var inkKind: PenPresetInkKind
    public var colorHex: String
    public var width: Double

    public init(
        id: UUID = UUID(),
        name: String,
        inkKind: PenPresetInkKind,
        colorHex: String,
        width: Double
    ) {
        self.id = id
        self.name = name
        self.inkKind = inkKind
        self.colorHex = colorHex
        self.width = max(1.0, min(42.0, width))
    }

    public func makePKTool() -> PKInkingTool {
        let baseColor = UIColor(hex: colorHex)
        let color = (inkKind == .marker) ? baseColor.withAlphaComponent(0.72) : baseColor
        return PKInkingTool(inkKind.pkInkType, color: color, width: CGFloat(width))
    }

    public static let defaultPresets: [PenFavoritePreset] = [
        PenFavoritePreset(name: "炭黑钢笔", inkKind: .pen, colorHex: "#1C2029", width: 3.5),
        PenFavoritePreset(name: "批注朱红", inkKind: .pen, colorHex: "#DC2626", width: 4.0),
        PenFavoritePreset(name: "重点钴蓝", inkKind: .fountainPen, colorHex: "#2563EB", width: 4.5),
        PenFavoritePreset(name: "暖黄荧光", inkKind: .marker, colorHex: "#FDE047", width: 22.0),
        PenFavoritePreset(name: "薄荷荧光", inkKind: .marker, colorHex: "#6EE7B7", width: 20.0)
    ]
}

/// Persistent manager for user's quick-switch favorite pen slots (`UserDefaults` JSON).
@MainActor
@Observable
public final class PenFavoritesStore {
    public static let shared = PenFavoritesStore()

    private let defaultsKey = "com.noteapp.favoritePenPresets.v1"
    public private(set) var presets: [PenFavoritePreset] = []
    public var activePresetID: UUID?

    private init() {
        load()
    }

    public func addPreset(_ preset: PenFavoritePreset) {
        guard presets.count < 7 else { return }
        presets.append(preset)
        save()
    }

    public func updatePreset(_ preset: PenFavoritePreset) {
        if let idx = presets.firstIndex(where: { $0.id == preset.id }) {
            presets[idx] = preset
            save()
        }
    }

    public func removePreset(id: UUID) {
        guard presets.count > 1 else { return }
        presets.removeAll { $0.id == id }
        if activePresetID == id { activePresetID = nil }
        save()
    }

    public func resetDefaults() {
        presets = PenFavoritePreset.defaultPresets
        activePresetID = presets.first?.id
        save()
    }

    private func load() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode([PenFavoritePreset].self, from: data),
           !decoded.isEmpty {
            presets = decoded
        } else {
            presets = PenFavoritePreset.defaultPresets
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(presets) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}
