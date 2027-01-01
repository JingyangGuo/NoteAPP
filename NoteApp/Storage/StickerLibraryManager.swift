import Foundation
import UIKit
import Observation

public enum StickerCategory: String, CaseIterable, Identifiable, Sendable {
    case mathAndGeometry = "数学几何"
    case flowchart = "流程图框"
    case stamps = "批注印章"
    case custom = "我的图元"

    public var id: String { rawValue }
}

public enum BuiltInStickerKind: String, CaseIterable, Identifiable, Sendable {
    // Math & Geometry
    case cartesianAxes
    case numberLine
    case normalBellCurve
    case vennTwoCircles
    case rightTriangle
    case circleDiameter
    // Flowchart & Tables
    case roundedProcessBox
    case diamondDecision
    case doubleArrow
    case curlyBrace
    case timeline3Step
    case comparisonTable
    // Study Stamps
    case stampImportant
    case stampMistake
    case stampMastered
    case stampCheckmark
    case stampCross
    case stampQuestionBubble

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cartesianAxes: return "直角坐标系"
        case .numberLine: return "数轴"
        case .normalBellCurve: return "正态分布"
        case .vennTwoCircles: return "韦恩图"
        case .rightTriangle: return "直角三角形"
        case .circleDiameter: return "圆与圆心"
        case .roundedProcessBox: return "圆角流程框"
        case .diamondDecision: return "菱形判断框"
        case .doubleArrow: return "双向箭头"
        case .curlyBrace: return "归纳大括号"
        case .timeline3Step: return "三步时间轴"
        case .comparisonTable: return "2×3 对比表"
        case .stampImportant: return "重点印章"
        case .stampMistake: return "错题印章"
        case .stampMastered: return "已掌握章"
        case .stampCheckmark: return "批改对勾"
        case .stampCross: return "批改叉号"
        case .stampQuestionBubble: return "疑问气泡"
        }
    }

    public var category: StickerCategory {
        switch self {
        case .cartesianAxes, .numberLine, .normalBellCurve, .vennTwoCircles, .rightTriangle, .circleDiameter:
            return .mathAndGeometry
        case .roundedProcessBox, .diamondDecision, .doubleArrow, .curlyBrace, .timeline3Step, .comparisonTable:
            return .flowchart
        case .stampImportant, .stampMistake, .stampMastered, .stampCheckmark, .stampCross, .stampQuestionBubble:
            return .stamps
        }
    }

    public var renderSize: CGSize {
        switch self {
        case .numberLine, .doubleArrow, .timeline3Step:
            return CGSize(width: 420, height: 140)
        case .curlyBrace:
            return CGSize(width: 120, height: 340)
        case .comparisonTable:
            return CGSize(width: 420, height: 260)
        default:
            return CGSize(width: 320, height: 320)
        }
    }
}

public struct CustomStickerItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var fileName: String
    public var createdAt: Date
}

/// Manages built-in vector study elements & user-saved custom stickers (#18 贴纸库与常用图元).
@MainActor
@Observable
public final class StickerLibraryManager {
    public static let shared = StickerLibraryManager()

    public private(set) var customStickers: [CustomStickerItem] = []

    private let directoryURL: URL
    private let manifestURL: URL
    private let cache = NSCache<NSString, UIImage>()
    private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.directoryURL = appSupport
            .appendingPathComponent("NoteAppData", isDirectory: true)
            .appendingPathComponent("CustomStickers", isDirectory: true)
        self.manifestURL = directoryURL.appendingPathComponent("manifest.json", isDirectory: false)
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        cache.countLimit = 60
        cache.totalCostLimit = 25 * 1024 * 1024 // ~25 MB
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.cache.removeAllObjects()
            }
        }
        loadManifest()
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func estimatedImageCost(_ image: UIImage) -> Int {
        max(1, Int(image.size.width * image.scale * image.size.height * image.scale) * 4)
    }

    // MARK: - Custom Stickers CRUD

    @discardableResult
    public func addCustomSticker(_ image: UIImage, name: String) throws -> CustomStickerItem {
        let normalized = normalizedStickerImage(image, maxDimension: 1200)
        let id = UUID().uuidString
        let fileName = "\(id).png"
        let dest = directoryURL.appendingPathComponent(fileName, isDirectory: false)
        guard let pngData = normalized.pngData() ?? normalized.jpegData(compressionQuality: 0.9) else {
            throw NoteStorageError.imageEncodingFailed
        }
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try pngData.write(to: dest, options: [.atomic])
        cache.setObject(normalized, forKey: id as NSString, cost: estimatedImageCost(normalized))

        let item = CustomStickerItem(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "自定义图元" : name,
            fileName: fileName,
            createdAt: Date()
        )
        customStickers.insert(item, at: 0)
        saveManifest()
        return item
    }

    private func normalizedStickerImage(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let maxSide = max(image.size.width, image.size.height)
        guard maxSide > 0 else { return image }
        guard maxSide > maxDimension || image.imageOrientation != .up else { return image }
        let scale = min(1.0, maxDimension / max(1, maxSide))
        let targetSize = CGSize(
            width: max(1, floor(image.size.width * scale)),
            height: max(1, floor(image.size.height * scale))
        )
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = false
        return UIGraphicsImageRenderer(size: targetSize, format: fmt).image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    public func loadCustomStickerImage(_ item: CustomStickerItem) -> UIImage? {
        if let cached = cache.object(forKey: item.id as NSString) {
            return cached
        }
        let url = directoryURL.appendingPathComponent(item.fileName, isDirectory: false)
        guard let data = try? Data(contentsOf: url), let img = UIImage(data: data) else { return nil }
        cache.setObject(img, forKey: item.id as NSString, cost: estimatedImageCost(img))
        return img
    }

    public func deleteCustomSticker(id: String) {
        guard let idx = customStickers.firstIndex(where: { $0.id == id }) else { return }
        let removed = customStickers.remove(at: idx)
        cache.removeObject(forKey: removed.id as NSString)
        try? FileManager.default.removeItem(at: directoryURL.appendingPathComponent(removed.fileName))
        saveManifest()
    }

    // MARK: - High-DPI Built-in Vector Sticker Renderer

    public func renderBuiltInSticker(_ kind: BuiltInStickerKind) -> UIImage {
        let key = "builtin-\(kind.rawValue)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let size = kind.renderSize
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 2.0
        fmt.opaque = false

        let image = UIGraphicsImageRenderer(size: size, format: fmt).image { rendererCtx in
            let ctx = rendererCtx.cgContext
            let rect = CGRect(origin: .zero, size: size)
            drawBuiltIn(kind, in: ctx, rect: rect)
        }
        cache.setObject(image, forKey: key, cost: estimatedImageCost(image))
        return image
    }

    private func drawBuiltIn(_ kind: BuiltInStickerKind, in ctx: CGContext, rect: CGRect) {
        let ink = UIColor(hex: "#1E293B")
        let blue = UIColor(hex: "#2563EB")
        let red = UIColor(hex: "#DC2626")
        let green = UIColor(hex: "#059669")
        let amber = UIColor(hex: "#D97706")

        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch kind {
        case .cartesianAxes:
            let cx = rect.midX, cy = rect.midY, m: CGFloat = 28
            // Light grid ticks
            ctx.setStrokeColor(ink.withAlphaComponent(0.18).cgColor)
            ctx.setLineWidth(1.5)
            for offset in stride(from: -100 as CGFloat, through: 100, by: 25) where offset != 0 {
                ctx.move(to: CGPoint(x: cx + offset, y: cy - 6))
                ctx.addLine(to: CGPoint(x: cx + offset, y: cy + 6))
                ctx.move(to: CGPoint(x: cx - 6, y: cy + offset))
                ctx.addLine(to: CGPoint(x: cx + 6, y: cy + offset))
            }
            ctx.strokePath()
            drawArrowLine(from: CGPoint(x: m, y: cy), to: CGPoint(x: rect.maxX - m, y: cy), color: ink, width: 3.5, in: ctx)
            drawArrowLine(from: CGPoint(x: cx, y: rect.maxY - m), to: CGPoint(x: cx, y: m), color: ink, width: 3.5, in: ctx)
            drawText("x", at: CGPoint(x: rect.maxX - 24, y: cy + 8), color: ink, size: 22, bold: true)
            drawText("y", at: CGPoint(x: cx + 10, y: 14), color: ink, size: 22, bold: true)
            drawText("O", at: CGPoint(x: cx - 22, y: cy + 6), color: ink, size: 18, bold: false)

        case .numberLine:
            let y = rect.midY
            drawArrowLine(from: CGPoint(x: 24, y: y), to: CGPoint(x: rect.maxX - 24, y: y), color: ink, width: 3.5, in: ctx)
            ctx.setStrokeColor(ink.cgColor)
            ctx.setLineWidth(2.5)
            let count = 7
            let span = rect.width - 96
            for i in 0..<count {
                let x = 44 + CGFloat(i) * (span / CGFloat(count - 1))
                ctx.move(to: CGPoint(x: x, y: y - 9))
                ctx.addLine(to: CGPoint(x: x, y: y + 9))
                ctx.strokePath()
                let label = "\(i - 3)"
                drawText(label, at: CGPoint(x: x - 7, y: y + 14), color: ink, size: 16, bold: true)
            }

        case .normalBellCurve:
            let baseY = rect.maxY - 46
            drawArrowLine(from: CGPoint(x: 24, y: baseY), to: CGPoint(x: rect.maxX - 24, y: baseY), color: ink, width: 3, in: ctx)
            ctx.setStrokeColor(blue.cgColor)
            ctx.setLineWidth(4)
            let steps = 80
            for i in 0...steps {
                let t = -3.2 + (6.4 * CGFloat(i) / CGFloat(steps))
                let x = rect.midX + t * (rect.width * 0.13)
                let y = baseY - exp(-0.5 * t * t) * (rect.height * 0.62)
                if i == 0 { ctx.move(to: CGPoint(x: x, y: y)) } else { ctx.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.strokePath()
            // Center mean dashed axis
            ctx.setStrokeColor(red.withAlphaComponent(0.65).cgColor)
            ctx.setLineWidth(2)
            ctx.setLineDash(phase: 0, lengths: [6, 5])
            ctx.move(to: CGPoint(x: rect.midX, y: baseY))
            ctx.addLine(to: CGPoint(x: rect.midX, y: baseY - rect.height * 0.64))
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            drawText("μ", at: CGPoint(x: rect.midX - 6, y: baseY + 8), color: red, size: 20, bold: true)

        case .vennTwoCircles:
            let r: CGFloat = 86
            let leftC = CGRect(x: rect.midX - r - 38, y: rect.midY - r, width: r * 2, height: r * 2)
            let rightC = CGRect(x: rect.midX - r + 38, y: rect.midY - r, width: r * 2, height: r * 2)
            ctx.setFillColor(blue.withAlphaComponent(0.14).cgColor)
            ctx.fillEllipse(in: leftC)
            ctx.setFillColor(amber.withAlphaComponent(0.16).cgColor)
            ctx.fillEllipse(in: rightC)
            ctx.setStrokeColor(blue.cgColor)
            ctx.setLineWidth(3.5)
            ctx.strokeEllipse(in: leftC)
            ctx.setStrokeColor(amber.cgColor)
            ctx.strokeEllipse(in: rightC)

        case .rightTriangle:
            let p1 = CGPoint(x: 56, y: rect.maxY - 56)
            let p2 = CGPoint(x: rect.maxX - 48, y: rect.maxY - 56)
            let p3 = CGPoint(x: 56, y: 52)
            ctx.setFillColor(blue.withAlphaComponent(0.08).cgColor)
            ctx.move(to: p1); ctx.addLine(to: p2); ctx.addLine(to: p3); ctx.closePath(); ctx.fillPath()
            ctx.setStrokeColor(ink.cgColor)
            ctx.setLineWidth(4)
            ctx.move(to: p1); ctx.addLine(to: p2); ctx.addLine(to: p3); ctx.closePath(); ctx.strokePath()
            // Right-angle square marker
            ctx.setLineWidth(2.5)
            ctx.stroke(CGRect(x: p1.x, y: p1.y - 24, width: 24, height: 24))

        case .circleDiameter:
            let circleRect = rect.insetBy(dx: 42, dy: 42)
            ctx.setStrokeColor(ink.cgColor)
            ctx.setLineWidth(4)
            ctx.strokeEllipse(in: circleRect)
            ctx.setStrokeColor(blue.cgColor)
            ctx.setLineWidth(2.5)
            ctx.setLineDash(phase: 0, lengths: [7, 5])
            ctx.move(to: CGPoint(x: circleRect.minX, y: circleRect.midY))
            ctx.addLine(to: CGPoint(x: circleRect.maxX, y: circleRect.midY))
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.setFillColor(red.cgColor)
            ctx.fillEllipse(in: CGRect(x: rect.midX - 5, y: rect.midY - 5, width: 10, height: 10))
            drawText("r", at: CGPoint(x: rect.midX + 42, y: rect.midY - 28), color: blue, size: 22, bold: true)

        case .roundedProcessBox:
            let box = rect.insetBy(dx: 28, dy: 72)
            let path = UIBezierPath(roundedRect: box, cornerRadius: 22).cgPath
            ctx.setFillColor(blue.withAlphaComponent(0.10).cgColor)
            ctx.addPath(path); ctx.fillPath()
            ctx.setStrokeColor(blue.cgColor); ctx.setLineWidth(4)
            ctx.addPath(path); ctx.strokePath()

        case .diamondDecision:
            let m: CGFloat = 34
            ctx.setFillColor(amber.withAlphaComponent(0.12).cgColor)
            ctx.move(to: CGPoint(x: rect.midX, y: m))
            ctx.addLine(to: CGPoint(x: rect.maxX - m, y: rect.midY))
            ctx.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - m))
            ctx.addLine(to: CGPoint(x: m, y: rect.midY))
            ctx.closePath()
            ctx.fillPath()
            ctx.setStrokeColor(amber.cgColor); ctx.setLineWidth(4)
            ctx.move(to: CGPoint(x: rect.midX, y: m))
            ctx.addLine(to: CGPoint(x: rect.maxX - m, y: rect.midY))
            ctx.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - m))
            ctx.addLine(to: CGPoint(x: m, y: rect.midY))
            ctx.closePath()
            ctx.strokePath()

        case .doubleArrow:
            let y = rect.midY
            drawArrowLine(from: CGPoint(x: 34, y: y), to: CGPoint(x: rect.maxX - 34, y: y), color: blue, width: 5, in: ctx)
            drawArrowLine(from: CGPoint(x: rect.maxX - 34, y: y), to: CGPoint(x: 34, y: y), color: blue, width: 5, in: ctx)

        case .curlyBrace:
            ctx.setStrokeColor(ink.cgColor)
            ctx.setLineWidth(5)
            let xMid = rect.midX
            let path = UIBezierPath()
            path.move(to: CGPoint(x: xMid + 26, y: 20))
            path.addQuadCurve(to: CGPoint(x: xMid + 4, y: 56), controlPoint: CGPoint(x: xMid + 4, y: 20))
            path.addLine(to: CGPoint(x: xMid + 4, y: rect.midY - 26))
            path.addQuadCurve(to: CGPoint(x: xMid - 22, y: rect.midY), controlPoint: CGPoint(x: xMid + 4, y: rect.midY))
            path.addQuadCurve(to: CGPoint(x: xMid + 4, y: rect.midY + 26), controlPoint: CGPoint(x: xMid + 4, y: rect.midY))
            path.addLine(to: CGPoint(x: xMid + 4, y: rect.maxY - 56))
            path.addQuadCurve(to: CGPoint(x: xMid + 26, y: rect.maxY - 20), controlPoint: CGPoint(x: xMid + 4, y: rect.maxY - 20))
            ctx.addPath(path.cgPath)
            ctx.strokePath()

        case .timeline3Step:
            let y = rect.midY
            drawArrowLine(from: CGPoint(x: 24, y: y), to: CGPoint(x: rect.maxX - 24, y: y), color: ink, width: 4, in: ctx)
            for (i, frac) in [0.22 as CGFloat, 0.50, 0.78].enumerated() {
                let cx = rect.width * frac
                ctx.setFillColor(blue.cgColor)
                ctx.fillEllipse(in: CGRect(x: cx - 14, y: y - 14, width: 28, height: 28))
                drawText("\(i + 1)", at: CGPoint(x: cx - 5, y: y - 11), color: .white, size: 17, bold: true)
            }

        case .comparisonTable:
            let box = rect.insetBy(dx: 20, dy: 20)
            let path = UIBezierPath(roundedRect: box, cornerRadius: 12).cgPath
            ctx.setFillColor(blue.withAlphaComponent(0.10).cgColor)
            ctx.fill(CGRect(x: box.minX, y: box.minY, width: box.width, height: box.height / 3))
            ctx.setStrokeColor(ink.cgColor)
            ctx.setLineWidth(3)
            ctx.addPath(path); ctx.strokePath()
            // Horizontal dividers (3 rows)
            for r in 1...2 {
                let y = box.minY + box.height * CGFloat(r) / 3.0
                ctx.move(to: CGPoint(x: box.minX, y: y)); ctx.addLine(to: CGPoint(x: box.maxX, y: y))
            }
            // Center vertical divider (2 columns)
            ctx.move(to: CGPoint(x: box.midX, y: box.minY)); ctx.addLine(to: CGPoint(x: box.midX, y: box.maxY))
            ctx.strokePath()

        case .stampImportant:
            drawSealStamp(text: "重点", color: red, in: ctx, rect: rect)

        case .stampMistake:
            drawSealStamp(text: "错题", color: amber, in: ctx, rect: rect)

        case .stampMastered:
            drawSealStamp(text: "已掌握", color: green, in: ctx, rect: rect)

        case .stampCheckmark:
            ctx.setStrokeColor(green.cgColor)
            ctx.setLineWidth(18)
            ctx.move(to: CGPoint(x: 68, y: rect.midY + 6))
            ctx.addLine(to: CGPoint(x: rect.midX - 16, y: rect.maxY - 82))
            ctx.addLine(to: CGPoint(x: rect.maxX - 56, y: 78))
            ctx.strokePath()

        case .stampCross:
            ctx.setStrokeColor(red.cgColor)
            ctx.setLineWidth(18)
            let m: CGFloat = 76
            ctx.move(to: CGPoint(x: m, y: m)); ctx.addLine(to: CGPoint(x: rect.maxX - m, y: rect.maxY - m))
            ctx.move(to: CGPoint(x: rect.maxX - m, y: m)); ctx.addLine(to: CGPoint(x: m, y: rect.maxY - m))
            ctx.strokePath()

        case .stampQuestionBubble:
            let bubble = rect.insetBy(dx: 42, dy: 52)
            let path = UIBezierPath(roundedRect: bubble, cornerRadius: 36).cgPath
            ctx.setFillColor(amber.withAlphaComponent(0.16).cgColor)
            ctx.addPath(path); ctx.fillPath()
            ctx.setStrokeColor(amber.cgColor); ctx.setLineWidth(6)
            ctx.addPath(path); ctx.strokePath()
            drawCenteredText("?", in: bubble, color: amber, size: 112)
        }
    }

    private func drawArrowLine(from a: CGPoint, to b: CGPoint, color: UIColor, width: CGFloat, in ctx: CGContext) {
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.move(to: a)
        ctx.addLine(to: b)
        ctx.strokePath()

        let angle = atan2(b.y - a.y, b.x - a.x)
        let headLen: CGFloat = max(12, width * 3.5)
        let wing: CGFloat = 0.48
        ctx.move(to: CGPoint(x: b.x - cos(angle - wing) * headLen, y: b.y - sin(angle - wing) * headLen))
        ctx.addLine(to: b)
        ctx.addLine(to: CGPoint(x: b.x - cos(angle + wing) * headLen, y: b.y - sin(angle + wing) * headLen))
        ctx.strokePath()
    }

    private func drawSealStamp(text: String, color: UIColor, in ctx: CGContext, rect: CGRect) {
        let outer = rect.insetBy(dx: 32, dy: 32)
        let inner = rect.insetBy(dx: 46, dy: 46)
        ctx.saveGState()
        ctx.translateBy(x: rect.midX, y: rect.midY)
        ctx.rotate(by: -0.18)
        ctx.translateBy(x: -rect.midX, y: -rect.midY)

        ctx.setFillColor(color.withAlphaComponent(0.10).cgColor)
        ctx.fillEllipse(in: outer)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(7)
        ctx.strokeEllipse(in: outer)
        ctx.setLineWidth(2.5)
        ctx.strokeEllipse(in: inner)
        drawCenteredText(text, in: inner, color: color, size: text.count >= 3 ? 52 : 66)
        ctx.restoreGState()
    }

    private func drawText(_ text: String, at point: CGPoint, color: UIColor, size: CGFloat, bold: Bool) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: size, weight: bold ? .bold : .medium),
            .foregroundColor: color
        ]
        (text as NSString).draw(at: point, withAttributes: attrs)
    }

    private func drawCenteredText(_ text: String, in rect: CGRect, color: UIColor, size: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: size, weight: .heavy),
            .foregroundColor: color
        ]
        let ns = text as NSString
        let measured = ns.size(withAttributes: attrs)
        let origin = CGPoint(x: rect.midX - measured.width / 2, y: rect.midY - measured.height / 2)
        ns.draw(at: origin, withAttributes: attrs)
    }

    // MARK: - Manifest Persistence

    /// Reloads custom sticker metadata from disk and clears cached sticker bitmaps (used after backup restore).
    public func reloadFromDisk() {
        cache.removeAllObjects()
        loadManifest()
    }

    private func loadManifest() {
        guard let data = try? Data(contentsOf: manifestURL),
              let decoded = try? JSONDecoder().decode([CustomStickerItem].self, from: data) else {
            customStickers = []
            return
        }
        customStickers = decoded
    }

    private func saveManifest() {
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(customStickers) {
            try? data.write(to: manifestURL, options: [.atomic])
        }
    }
}
