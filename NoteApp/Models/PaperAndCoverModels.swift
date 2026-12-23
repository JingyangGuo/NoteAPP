import Foundation
import CoreGraphics

// MARK: - Paper Template

/// Supported page paper templates rendered by `PaperTemplateRenderer`.
public enum PaperTemplate: String, CaseIterable, Identifiable, Codable, Sendable {
    case blank
    case ruled
    case grid
    case dotted
    case cornell

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .blank: return "空白纸"
        case .ruled: return "横线纸"
        case .grid: return "方格纸"
        case .dotted: return "点阵纸"
        case .cornell: return "康奈尔笔记"
        }
    }

    public var subtitle: String {
        switch self {
        case .blank: return "自由绘图与思维导图"
        case .ruled: return "8mm 标准行距书写"
        case .grid: return "5mm 精细网格图表"
        case .dotted: return "手账与轻量结构排版"
        case .cornell: return "线索栏 + 笔记区 + 总结区"
        }
    }

    public var symbolName: String {
        switch self {
        case .blank: return "doc"
        case .ruled: return "doc.text"
        case .grid: return "grid"
        case .dotted: return "circle.grid.3x3"
        case .cornell: return "rectangle.split.2x2"
        }
    }
}

// MARK: - Paper Color

/// Background tone & ruling palette for paper templates.
public enum PaperColor: String, CaseIterable, Identifiable, Codable, Sendable {
    case white
    case warmCream
    case softYellow
    case darkSlate

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .white: return "纯白"
        case .warmCream: return "米白护眼"
        case .softYellow: return "复古淡黄"
        case .darkSlate: return "暗夜深灰"
        }
    }

    public var backgroundHex: String {
        switch self {
        case .white: return "#FFFFFF"
        case .warmCream: return "#FBF8F1"
        case .softYellow: return "#FDF6DC"
        case .darkSlate: return "#1E2026"
        }
    }

    public var primaryLineHex: String {
        switch self {
        case .white: return "#D6DCE6"
        case .warmCream: return "#DDD4C4"
        case .softYellow: return "#DFD1A7"
        case .darkSlate: return "#343844"
        }
    }

    public var secondaryLineHex: String {
        switch self {
        case .white: return "#E8ECF3"
        case .warmCream: return "#ECE5D9"
        case .softYellow: return "#EFE5C7"
        case .darkSlate: return "#292C36"
        }
    }

    public var accentLineHex: String {
        switch self {
        case .white: return "#E07A7A"
        case .warmCream: return "#D47A6A"
        case .softYellow: return "#D0846C"
        case .darkSlate: return "#6E85B7"
        }
    }

    public var isDark: Bool {
        self == .darkSlate
    }
}

// MARK: - Page Size Preset

/// Standard notebook canvas coordinate sizes (scaled for crisp iPad Air rendering & 16pt typography).
public enum PageSizePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case a4Portrait
    case a4Landscape
    case letterPortrait
    case b5Portrait
    case ipadAirPortrait
    case ipadAirLandscape

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .a4Portrait: return "A4 竖向"
        case .a4Landscape: return "A4 横向"
        case .letterPortrait: return "Letter 竖向"
        case .b5Portrait: return "B5 竖向"
        case .ipadAirPortrait: return "iPad 满屏竖向"
        case .ipadAirLandscape: return "iPad 满屏横向"
        }
    }

    public var widthPoints: Double {
        switch self {
        case .a4Portrait: return 820
        case .a4Landscape: return 1160
        case .letterPortrait: return 820
        case .b5Portrait: return 760
        case .ipadAirPortrait: return 820
        case .ipadAirLandscape: return 1180
        }
    }

    public var heightPoints: Double {
        switch self {
        case .a4Portrait: return 1160
        case .a4Landscape: return 820
        case .letterPortrait: return 1061
        case .b5Portrait: return 1075
        case .ipadAirPortrait: return 1180
        case .ipadAirLandscape: return 820
        }
    }

    public var size: CGSize {
        CGSize(width: widthPoints, height: heightPoints)
    }

    public var aspectRatio: CGFloat {
        CGFloat(widthPoints / heightPoints)
    }
}

// MARK: - Notebook Cover Styles & Color Palettes

/// Visual cover layout styles inspired by physical stationery & GoodNotes.
public enum CoverStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case classic
    case minimal
    case leather
    case gradient
    case gridPattern
    case botanical
    case geometric

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .classic: return "经典书脊"
        case .minimal: return "极简纯色"
        case .leather: return "精装皮革"
        case .gradient: return "柔光渐变"
        case .gridPattern: return "几何网格"
        case .botanical: return "自然条纹"
        case .geometric: return "现代色块"
        }
    }

    public var symbolName: String {
        switch self {
        case .classic: return "book.closed.fill"
        case .minimal: return "rectangle.fill"
        case .leather: return "text.book.closed.fill"
        case .gradient: return "sun.haze.fill"
        case .gridPattern: return "squareshape.split.3x3"
        case .botanical: return "leaf.fill"
        case .geometric: return "square.on.circle"
        }
    }
}

public struct CoverColorPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let primaryHex: String
    public let accentHex: String

    public init(id: String, name: String, primaryHex: String, accentHex: String) {
        self.id = id
        self.name = name
        self.primaryHex = primaryHex
        self.accentHex = accentHex
    }

    public static let allPresets: [CoverColorPreset] = [
        CoverColorPreset(id: "cobalt", name: "钴蓝学院", primaryHex: "#2B59C3", accentHex: "#1B3B87"),
        CoverColorPreset(id: "sage", name: "鼠尾草绿", primaryHex: "#4F7965", accentHex: "#315242"),
        CoverColorPreset(id: "terracotta", name: "赤陶砖红", primaryHex: "#C85A3F", accentHex: "#8F3722"),
        CoverColorPreset(id: "obsidian", name: "曜石炭黑", primaryHex: "#252932", accentHex: "#15181F"),
        CoverColorPreset(id: "plum", name: "暮色梅紫", primaryHex: "#6B4E71", accentHex: "#47304C"),
        CoverColorPreset(id: "amber", name: "暖琥珀金", primaryHex: "#D49A3A", accentHex: "#9C6B1C"),
        CoverColorPreset(id: "ocean", name: "深海青岚", primaryHex: "#2A7F8E", accentHex: "#1A5661"),
        CoverColorPreset(id: "blush", name: "柔雾樱粉", primaryHex: "#D67D8C", accentHex: "#A85463"),
        CoverColorPreset(id: "cream", name: "奶油燕麦", primaryHex: "#DFD3C3", accentHex: "#B8A692"),
        CoverColorPreset(id: "indigo", name: "深夜靛青", primaryHex: "#394867", accentHex: "#212A3E")
    ]
}

public struct FolderColorPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let hex: String

    public static let allPresets: [FolderColorPreset] = [
        FolderColorPreset(id: "blue", name: "天蓝", hex: "#3B82F6"),
        FolderColorPreset(id: "indigo", name: "靛紫", hex: "#6366F1"),
        FolderColorPreset(id: "emerald", name: "翡翠", hex: "#10B981"),
        FolderColorPreset(id: "amber", name: "琥珀", hex: "#F59E0B"),
        FolderColorPreset(id: "rose", name: "玫瑰", hex: "#F43F5E"),
        FolderColorPreset(id: "teal", name: "青碧", hex: "#14B8A6"),
        FolderColorPreset(id: "slate", name: "岩灰", hex: "#64748B"),
        FolderColorPreset(id: "orange", name: "橘橙", hex: "#F97316")
    ]
}
