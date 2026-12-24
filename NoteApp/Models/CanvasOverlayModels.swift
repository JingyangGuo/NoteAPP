import Foundation
import CoreGraphics
import UIKit

// MARK: - Codable Geometry Primitives

public struct CodablePoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public init(_ point: CGPoint) {
        self.x = Double(point.x)
        self.y = Double(point.y)
    }

    public var cgPoint: CGPoint {
        CGPoint(x: x, y: y)
    }
}

public struct CodableSize: Codable, Equatable, Hashable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    public init(_ size: CGSize) {
        self.width = Double(size.width)
        self.height = Double(size.height)
    }

    public var cgSize: CGSize {
        CGSize(width: width, height: height)
    }
}

public struct CodableRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public static let unit = CodableRect(x: 0, y: 0, width: 1, height: 1)

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(_ rect: CGRect) {
        self.x = Double(rect.origin.x)
        self.y = Double(rect.origin.y)
        self.width = Double(rect.size.width)
        self.height = Double(rect.size.height)
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

/// Spatial transform applied to top-layer interactive canvas objects.
public struct ElementTransform: Codable, Equatable, Hashable, Sendable {
    public var center: CodablePoint
    public var size: CodableSize
    public var rotationRadians: Double
    public var scale: Double
    public var opacity: Double

    public init(
        center: CGPoint,
        size: CGSize,
        rotationRadians: Double = 0,
        scale: Double = 1.0,
        opacity: Double = 1.0
    ) {
        self.center = CodablePoint(center)
        self.size = CodableSize(size)
        self.rotationRadians = rotationRadians
        self.scale = scale
        self.opacity = min(1.0, max(0.05, opacity))
    }

    public var unrotatedFrame: CGRect {
        let w = size.width * scale
        let h = size.height * scale
        return CGRect(
            x: center.x - w / 2.0,
            y: center.y - h / 2.0,
            width: w,
            height: h
        )
    }
}

// MARK: - Canvas Interaction Mode & Tool Definitions

/// Active interaction mode controlling how touches & Pencil events route between the PKCanvasView layer and the Interactive Overlay layer.
public enum CanvasInteractionMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case handwriting      // Bottom PKCanvasView active with native PKToolPicker
    case ocrPen           // Smart scribble-to-text handwriting recognition pen (#15B)
    case studyTape        // Top layer drawing opaque Study Tape strips
    case laserPointer     // Ephemeral presentation laser pointer (#2)
    case objectSelect     // Top layer selecting, dragging, scaling, rotating, layering elements
    case richText         // Tap to create or edit UITextView rich text boxes
    case review           // Read-only review mode: tap Study Tapes to toggle reveal, tap links, play audio

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .handwriting: return "手写"
        case .ocrPen: return "识字"
        case .studyTape: return "胶带"
        case .laserPointer: return "激光"
        case .objectSelect: return "对象"
        case .richText: return "文本"
        case .review: return "复习"
        }
    }

    public var symbolName: String {
        switch self {
        case .handwriting: return "pencil.tip"
        case .ocrPen: return "character.textbox"
        case .studyTape: return "rectangle.fill.on.rectangle.angled.fill"
        case .laserPointer: return "laser.burst"
        case .objectSelect: return "hand.point.up.left.fill"
        case .richText: return "textbox"
        case .review: return "eye.fill"
        }
    }
}

/// Quick tool entries displayed in the Apple Pencil Pro Squeeze Radial Palette.
public enum RadialQuickAction: String, CaseIterable, Identifiable, Sendable {
    case pen
    case highlighter
    case studyTape
    case eraser
    case lasso
    case richText
    case objectSelect
    case undo

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .pen: return "钢笔"
        case .highlighter: return "荧光笔"
        case .studyTape: return "学习胶带"
        case .eraser: return "橡皮擦"
        case .lasso: return "套索"
        case .richText: return "文本框"
        case .objectSelect: return "选对象"
        case .undo: return "撤销"
        }
    }

    public var symbolName: String {
        switch self {
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .studyTape: return "bandage.fill"
        case .eraser: return "eraser.fill"
        case .lasso: return "lasso"
        case .richText: return "textbox"
        case .objectSelect: return "cursorarrow.motionlines"
        case .undo: return "arrow.uturn.backward"
        }
    }
}

// MARK: - Study Tape Models

public enum TapeDrawMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case straightLine
    case freehand

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .straightLine: return "直线胶带"
        case .freehand: return "自由胶带"
        }
    }

    public var symbolName: String {
        switch self {
        case .straightLine: return "line.diagonal"
        case .freehand: return "scribble.variable"
        }
    }
}

public enum TapePattern: String, CaseIterable, Identifiable, Codable, Sendable {
    case solid
    case diagonalStripes
    case dots
    case washiGrid
    case crosshatch
    case stars

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .solid: return "纯色哑光"
        case .diagonalStripes: return "斜纹胶带"
        case .dots: return "波点胶带"
        case .washiGrid: return "和纸格子"
        case .crosshatch: return "交叉网格"
        case .stars: return "星光纹路"
        }
    }
}

/// Control point along a Study Tape path, including Apple Pencil Pro barrel roll angle.
public struct TapeControlPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var rollAngle: Double

    public init(x: Double, y: Double, rollAngle: Double = 0) {
        self.x = x
        self.y = y
        self.rollAngle = rollAngle
    }

    public init(_ point: CGPoint, rollAngle: Double = 0) {
        self.x = Double(point.x)
        self.y = Double(point.y)
        self.rollAngle = rollAngle
    }

    public var cgPoint: CGPoint {
        CGPoint(x: x, y: y)
    }
}

/// Interactive Study Tape strip rendered on the top layer to mask & reveal study answers.
public struct StudyTapeItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var mode: TapeDrawMode
    public var points: [TapeControlPoint]
    public var width: Double
    public var colorHex: String
    public var pattern: TapePattern
    /// `false` = opaque mask hiding underlying ink/text; `true` = translucent revealing answer.
    public var isRevealed: Bool
    public var revealedOpacity: Double
    public var zIndex: Int
    public var isLocked: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        mode: TapeDrawMode = .straightLine,
        points: [TapeControlPoint],
        width: Double = 30,
        colorHex: String = "#F6C945",
        pattern: TapePattern = .diagonalStripes,
        isRevealed: Bool = false,
        revealedOpacity: Double = 0.22,
        zIndex: Int = 0,
        isLocked: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.mode = mode
        self.points = points
        self.width = max(12, min(120, width))
        self.colorHex = colorHex
        self.pattern = pattern
        self.isRevealed = isRevealed
        self.revealedOpacity = min(0.5, max(0.08, revealedOpacity))
        self.zIndex = zIndex
        self.isLocked = isLocked
        self.createdAt = createdAt
    }

    public var displayOpacity: Double {
        isRevealed ? revealedOpacity : 0.98
    }

    /// Axis-aligned bounding rectangle expanded by half the tape width.
    public var boundingRect: CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x
        var maxX = first.x
        var minY = first.y
        var maxY = first.y

        for pt in points.dropFirst() {
            minX = min(minX, pt.x)
            maxX = max(maxX, pt.x)
            minY = min(minY, pt.y)
            maxY = max(maxY, pt.y)
        }

        let padding = width * 0.55
        return CGRect(
            x: minX - padding,
            y: minY - padding,
            width: (maxX - minX) + padding * 2,
            height: (maxY - minY) + padding * 2
        )
    }

    /// Exact distance-based hit test along all polyline segments of the tape strip.
    public func hitTest(point: CGPoint, extraTolerance: CGFloat = 8) -> Bool {
        guard !points.isEmpty else { return false }
        let threshold = CGFloat(width) * 0.5 + extraTolerance

        if points.count == 1 {
            return hypot(point.x - points[0].cgPoint.x, point.y - points[0].cgPoint.y) <= threshold
        }

        for index in 0..<(points.count - 1) {
            let a = points[index].cgPoint
            let b = points[index + 1].cgPoint
            if Self.distanceFromPoint(point, toSegmentA: a, b: b) <= threshold {
                return true
            }
        }
        return false
    }

    public mutating func translate(dx: Double, dy: Double) {
        for idx in points.indices {
            points[idx].x += dx
            points[idx].y += dy
        }
    }

    public mutating func transform(scale: Double, rotationRadians: Double, around anchor: CGPoint) {
        let cosR = cos(rotationRadians)
        let sinR = sin(rotationRadians)
        let ax = Double(anchor.x)
        let ay = Double(anchor.y)

        for idx in points.indices {
            let rx = (points[idx].x - ax) * scale
            let ry = (points[idx].y - ay) * scale
            points[idx].x = ax + (rx * cosR - ry * sinR)
            points[idx].y = ay + (rx * sinR + ry * cosR)
            points[idx].rollAngle += rotationRadians
        }
        width = max(12, min(140, width * scale))
    }

    private static func distanceFromPoint(_ p: CGPoint, toSegmentA a: CGPoint, b: CGPoint) -> CGFloat {
        let vx = b.x - a.x
        let vy = b.y - a.y
        let wx = p.x - a.x
        let wy = p.y - a.y
        let lenSq = vx * vx + vy * vy
        guard lenSq > 0.0001 else {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = max(0, min(1, (wx * vx + wy * vy) / lenSq))
        let projX = a.x + t * vx
        let projY = a.y + t * vy
        return hypot(p.x - projX, p.y - projY)
    }
}

/// Curated colors for Study Tape tool palette.
public struct StudyTapeColorPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let hex: String

    public static let allPresets: [StudyTapeColorPreset] = [
        StudyTapeColorPreset(id: "sunshine", name: "明黄", hex: "#F6C945"),
        StudyTapeColorPreset(id: "coral", name: "珊瑚粉", hex: "#F28482"),
        StudyTapeColorPreset(id: "mint", name: "薄荷绿", hex: "#76C893"),
        StudyTapeColorPreset(id: "sky", name: "晴空蓝", hex: "#64B5F6"),
        StudyTapeColorPreset(id: "lavender", name: "薰衣草", hex: "#B39DDB"),
        StudyTapeColorPreset(id: "peach", name: "蜜桃橘", hex: "#FFB775"),
        StudyTapeColorPreset(id: "charcoal", name: "深碳黑", hex: "#2E3440")
    ]
}

// MARK: - Internal Page Hyperlink Schema

/// Canonical deep link format embedded inside `NSAttributedString.Key.link` for intra-app page navigation:
/// `noteapp://page/<notebookUUID>/<pageUUID>`
public struct InternalPageLink: Equatable, Hashable, Sendable {
    public static let scheme = "noteapp"
    public static let host = "page"

    public let notebookID: UUID
    public let pageID: UUID

    public init(notebookID: UUID, pageID: UUID) {
        self.notebookID = notebookID
        self.pageID = pageID
    }

    public var url: URL {
        URL(string: "\(Self.scheme)://\(Self.host)/\(notebookID.uuidString)/\(pageID.uuidString)")!
    }

    public static func parse(from url: URL) -> InternalPageLink? {
        guard url.scheme?.lowercased() == scheme,
              url.host?.lowercased() == host else {
            return nil
        }
        let components = url.pathComponents.filter { $0 != "/" }
        guard components.count >= 2,
              let notebookID = UUID(uuidString: components[0]),
              let pageID = UUID(uuidString: components[1]) else {
            return nil
        }
        return InternalPageLink(notebookID: notebookID, pageID: pageID)
    }
}

// MARK: - Rich Text Box Element

/// Draggable, rotatable, richly formatted `UITextView` container persisted as RTFD `Data`.
public struct RichTextElement: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var transform: ElementTransform
    /// RTFD serialized `NSAttributedString` preserving fonts, styles, colors, highlights, lists, and `.link` URLs.
    public var attributedTextData: Data
    public var plainTextPreview: String
    public var backgroundColorHex: String?
    public var borderColorHex: String?
    public var cornerRadius: Double
    public var padding: Double
    public var zIndex: Int
    public var isLocked: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        transform: ElementTransform,
        attributedTextData: Data,
        plainTextPreview: String = "",
        backgroundColorHex: String? = nil,
        borderColorHex: String? = nil,
        cornerRadius: Double = 10,
        padding: Double = 10,
        zIndex: Int = 0,
        isLocked: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.transform = transform
        self.attributedTextData = attributedTextData
        self.plainTextPreview = plainTextPreview
        self.backgroundColorHex = backgroundColorHex
        self.borderColorHex = borderColorHex
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.zIndex = zIndex
        self.isLocked = isLocked
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Allowed classes for secure archiving/unarchiving of UIKit `NSAttributedString` payloads.
    private static var secureCodingAllowedClasses: [AnyClass] {
        [
            NSAttributedString.self,
            NSMutableAttributedString.self,
            UIFont.self,
            UIColor.self,
            NSParagraphStyle.self,
            NSMutableParagraphStyle.self,
            NSTextTab.self,
            NSTextList.self,
            NSURL.self,
            NSString.self,
            NSNumber.self,
            NSDictionary.self,
            NSArray.self,
            NSShadow.self
        ]
    }

    /// Serializes an `NSAttributedString` with full UIKit attribute fidelity (fonts, colors, lists, hyperlinks).
    public static func encodeAttributedString(_ attributedString: NSAttributedString) -> Data {
        if let archived = try? NSKeyedArchiver.archivedData(
            withRootObject: attributedString,
            requiringSecureCoding: true
        ) {
            return archived
        }
        let fullRange = NSRange(location: 0, length: attributedString.length)
        if let rtfData = try? attributedString.data(
            from: fullRange,
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        ) {
            return rtfData
        }
        return Data(attributedString.string.utf8)
    }

    /// Decodes archived `NSAttributedString` data (with RTF and UTF-8 plain text fallbacks).
    public static func decodeAttributedString(from data: Data, fallbackFontSize: CGFloat = 18) -> NSAttributedString {
        if !data.isEmpty {
            if let unarchived = try? NSKeyedUnarchiver.unarchivedObject(
                ofClasses: secureCodingAllowedClasses,
                from: data
            ) as? NSAttributedString {
                return unarchived
            }
            if let decodedRTF = try? NSAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.rtf],
                documentAttributes: nil
            ) {
                return decodedRTF
            }
            if let plain = String(data: data, encoding: .utf8) {
                return defaultAttributedString(text: plain, fontSize: fallbackFontSize)
            }
        }
        return defaultAttributedString(text: "", fontSize: fallbackFontSize)
    }

    public static func defaultAttributedString(
        text: String = "点击输入文字…",
        fontSize: CGFloat = 18,
        textColor: UIColor = .label
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        return NSAttributedString(
            string: text,
            attributes: [
                .font: UIFont.systemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: textColor,
                .paragraphStyle: paragraph
            ]
        )
    }

    public func decodedAttributedString() -> NSAttributedString {
        Self.decodeAttributedString(from: attributedTextData)
    }

    public mutating func updateAttributedString(_ attributedString: NSAttributedString) {
        attributedTextData = Self.encodeAttributedString(attributedString)
        plainTextPreview = attributedString.string
        updatedAt = Date()
    }
}

// MARK: - Image Element

/// Interactive image placed on the canvas supporting non-destructive normalized cropping, scale, rotation, and opacity.
public struct ImageElement: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var mediaFileName: String
    public var transform: ElementTransform
    /// Normalized crop rectangle in `[0, 1] x [0, 1]` space relative to the source image.
    public var cropRectNormalized: CodableRect
    public var cornerRadius: Double
    public var showsShadow: Bool
    public var zIndex: Int
    public var isLocked: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        mediaFileName: String,
        transform: ElementTransform,
        cropRectNormalized: CodableRect = .unit,
        cornerRadius: Double = 8,
        showsShadow: Bool = true,
        zIndex: Int = 0,
        isLocked: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.mediaFileName = mediaFileName
        self.transform = transform
        self.cropRectNormalized = cropRectNormalized
        self.cornerRadius = cornerRadius
        self.showsShadow = showsShadow
        self.zIndex = zIndex
        self.isLocked = isLocked
        self.createdAt = createdAt
    }
}

// MARK: - Audio Attachment Element

/// Timestamped page/bookmark marker recorded during live in-app lecture recording (#9 录音同步笔记).
public struct AudioTimestampMarker: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var timestampSeconds: Double
    public var pageID: UUID
    public var pageNumber: Int
    public var label: String

    public init(
        id: UUID = UUID(),
        timestampSeconds: Double,
        pageID: UUID,
        pageNumber: Int,
        label: String
    ) {
        self.id = id
        self.timestampSeconds = max(0, timestampSeconds)
        self.pageID = pageID
        self.pageNumber = pageNumber
        self.label = label
    }
}

/// Draggable embedded mini audio player card referencing a locally imported or recorded audio file.
public struct AudioElement: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var mediaFileName: String
    public var title: String
    public var durationSeconds: Double
    public var transform: ElementTransform
    public var accentColorHex: String
    public var markers: [AudioTimestampMarker]?
    public var zIndex: Int
    public var isLocked: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        mediaFileName: String,
        title: String,
        durationSeconds: Double,
        transform: ElementTransform,
        accentColorHex: String = "#2B59C3",
        markers: [AudioTimestampMarker]? = nil,
        zIndex: Int = 0,
        isLocked: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.mediaFileName = mediaFileName
        self.title = title
        self.durationSeconds = max(0, durationSeconds)
        self.transform = transform
        self.accentColorHex = accentColorHex
        self.markers = markers
        self.zIndex = zIndex
        self.isLocked = isLocked
        self.createdAt = createdAt
    }
}

// MARK: - Page Overlay State Container

public enum OverlayElementKind: String, Codable, Sendable {
    case studyTape
    case richText
    case image
    case audio
}

public struct OverlayLayerEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: OverlayElementKind
    public let zIndex: Int
}

/// Complete serializable state of all interactive top-layer objects for a single `NotePage`.
public struct PageOverlayState: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var tapes: [StudyTapeItem]
    public var textElements: [RichTextElement]
    public var imageElements: [ImageElement]
    public var audioElements: [AudioElement]

    public init(
        schemaVersion: Int = 1,
        tapes: [StudyTapeItem] = [],
        textElements: [RichTextElement] = [],
        imageElements: [ImageElement] = [],
        audioElements: [AudioElement] = []
    ) {
        self.schemaVersion = schemaVersion
        self.tapes = tapes
        self.textElements = textElements
        self.imageElements = imageElements
        self.audioElements = audioElements
    }

    public static let empty = PageOverlayState()

    public var isEmpty: Bool {
        tapes.isEmpty && textElements.isEmpty && imageElements.isEmpty && audioElements.isEmpty
    }

    /// Returns all media file names currently referenced by images and audio attachments on this page.
    public var referencedMediaFileNames: Set<String> {
        var names = Set<String>()
        for item in imageElements { names.insert(item.mediaFileName) }
        for item in audioElements { names.insert(item.mediaFileName) }
        return names
    }

    /// Ordered entries from bottom-most (`zIndex` lowest) to top-most (`zIndex` highest).
    public var orderedEntries: [OverlayLayerEntry] {
        var list: [OverlayLayerEntry] = []
        list.append(contentsOf: tapes.map { OverlayLayerEntry(id: $0.id, kind: .studyTape, zIndex: $0.zIndex) })
        list.append(contentsOf: textElements.map { OverlayLayerEntry(id: $0.id, kind: .richText, zIndex: $0.zIndex) })
        list.append(contentsOf: imageElements.map { OverlayLayerEntry(id: $0.id, kind: .image, zIndex: $0.zIndex) })
        list.append(contentsOf: audioElements.map { OverlayLayerEntry(id: $0.id, kind: .audio, zIndex: $0.zIndex) })
        return list.sorted { $0.zIndex < $1.zIndex }
    }

    public func nextZIndex() -> Int {
        (orderedEntries.map(\.zIndex).max() ?? -1) + 1
    }

    public func minZIndex() -> Int {
        (orderedEntries.map(\.zIndex).min() ?? 1) - 1
    }

    public func kind(for elementID: UUID) -> OverlayElementKind? {
        if tapes.contains(where: { $0.id == elementID }) { return .studyTape }
        if textElements.contains(where: { $0.id == elementID }) { return .richText }
        if imageElements.contains(where: { $0.id == elementID }) { return .image }
        if audioElements.contains(where: { $0.id == elementID }) { return .audio }
        return nil
    }

    public mutating func bringToFront(id: UUID) {
        let top = nextZIndex()
        setZIndex(top, for: id)
        normalizeZIndices()
    }

    public mutating func sendToBack(id: UUID) {
        let bottom = minZIndex()
        setZIndex(bottom, for: id)
        normalizeZIndices()
    }

    public mutating func bringForward(id: UUID) {
        var ordered = orderedEntries
        guard let index = ordered.firstIndex(where: { $0.id == id }),
              index + 1 < ordered.count else { return }
        ordered.swapAt(index, index + 1)
        applyZOrder(from: ordered)
    }

    public mutating func sendBackward(id: UUID) {
        var ordered = orderedEntries
        guard let index = ordered.firstIndex(where: { $0.id == id }),
              index > 0 else { return }
        ordered.swapAt(index, index - 1)
        applyZOrder(from: ordered)
    }

    public mutating func removeElement(id: UUID) {
        tapes.removeAll { $0.id == id }
        textElements.removeAll { $0.id == id }
        imageElements.removeAll { $0.id == id }
        audioElements.removeAll { $0.id == id }
    }

    /// Toggles a single Study Tape between masked (opaque) and revealed (translucent).
    /// Returns the updated `isRevealed` state if the tape exists.
    @discardableResult
    public mutating func toggleTape(id: UUID) -> Bool? {
        guard let index = tapes.firstIndex(where: { $0.id == id }) else { return nil }
        tapes[index].isRevealed.toggle()
        return tapes[index].isRevealed
    }

    /// Sets all Study Tapes on the page to revealed (`true`) or masked (`false`).
    public mutating func setAllTapesRevealed(_ revealed: Bool) {
        for idx in tapes.indices {
            tapes[idx].isRevealed = revealed
        }
    }

    /// True if there is at least one tape and every tape is currently revealed.
    public var areAllTapesRevealed: Bool {
        !tapes.isEmpty && tapes.allSatisfy(\.isRevealed)
    }

    private mutating func setZIndex(_ zIndex: Int, for id: UUID) {
        if let idx = tapes.firstIndex(where: { $0.id == id }) {
            tapes[idx].zIndex = zIndex
        } else if let idx = textElements.firstIndex(where: { $0.id == id }) {
            textElements[idx].zIndex = zIndex
        } else if let idx = imageElements.firstIndex(where: { $0.id == id }) {
            imageElements[idx].zIndex = zIndex
        } else if let idx = audioElements.firstIndex(where: { $0.id == id }) {
            audioElements[idx].zIndex = zIndex
        }
    }

    private mutating func normalizeZIndices() {
        applyZOrder(from: orderedEntries)
    }

    private mutating func applyZOrder(from entries: [OverlayLayerEntry]) {
        for (newZ, entry) in entries.enumerated() {
            setZIndex(newZ, for: entry.id)
        }
    }
}
