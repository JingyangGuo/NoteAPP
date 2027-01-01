import Foundation
import UIKit
import PDFKit
import Observation

/// A reusable user-imported paper template (PNG/JPG image or single-page PDF)
/// persisted permanently under `<Application Support>/NoteAppData/CustomTemplates/`.
public struct CustomPaperTemplate: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var fileName: String
    public var isPDF: Bool
    public var widthPoints: Double
    public var heightPoints: Double
    public var createdAt: Date

    public var pageSize: CGSize {
        CGSize(width: max(300, widthPoints), height: max(300, heightPoints))
    }

    public var aspectRatio: CGFloat {
        CGFloat(widthPoints / max(1, heightPoints))
    }
}

/// Manages permanent reusable custom paper templates imported from Photos or Files (#14).
@MainActor
@Observable
public final class CustomTemplateManager {
    public static let shared = CustomTemplateManager()

    public private(set) var templates: [CustomPaperTemplate] = []

    private let directoryURL: URL
    private let manifestURL: URL
    private let imageCache = NSCache<NSString, UIImage>()
    private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?

    /// Thread-safe static image cache used by `drawCustomTemplateByID` so `PaperBackgroundView.draw`
    /// never re-reads and re-decodes full JPG template images from disk on every redraw.
    private nonisolated(unsafe) static let staticImageCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 24
        cache.totalCostLimit = 24 * 1024 * 1024 // ~24 MB
        return cache
    }()

    private nonisolated(unsafe) static let staticPDFCache: NSCache<NSString, PDFDocument> = {
        let cache = NSCache<NSString, PDFDocument>()
        cache.countLimit = 10
        return cache
    }()

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.directoryURL = appSupport
            .appendingPathComponent("NoteAppData", isDirectory: true)
            .appendingPathComponent("CustomTemplates", isDirectory: true)
        self.manifestURL = directoryURL.appendingPathComponent("manifest.json", isDirectory: false)
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        imageCache.countLimit = 30
        imageCache.totalCostLimit = 30 * 1024 * 1024 // ~30 MB
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Self.clearStaticRenderCaches()
            Task { @MainActor in
                self?.imageCache.removeAllObjects()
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

    public func template(forID id: String?) -> CustomPaperTemplate? {
        guard let id, !id.isEmpty else { return nil }
        return templates.first { $0.id == id }
    }

    public func fileURL(for template: CustomPaperTemplate) -> URL {
        directoryURL.appendingPathComponent(template.fileName, isDirectory: false)
    }

    // MARK: - Import Image / PDF as Permanent Template

    @discardableResult
    public func importImageTemplate(_ image: UIImage, name: String) throws -> CustomPaperTemplate {
        let id = UUID().uuidString
        let fileName = "\(id).jpg"
        let destURL = directoryURL.appendingPathComponent(fileName, isDirectory: false)

        let maxSide: CGFloat = 2400
        let longest = max(image.size.width, image.size.height)
        let renderedImage: UIImage
        if longest > maxSide || image.imageOrientation != .up {
            let scale = min(1.0, maxSide / max(1, longest))
            let target = CGSize(
                width: max(1, floor(image.size.width * scale)),
                height: max(1, floor(image.size.height * scale))
            )
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1.0
            renderedImage = UIGraphicsImageRenderer(size: target, format: fmt).image { _ in
                image.draw(in: CGRect(origin: .zero, size: target))
            }
        } else {
            renderedImage = image
        }

        guard let data = renderedImage.jpegData(compressionQuality: 0.90) ?? renderedImage.pngData() else {
            throw NoteStorageError.imageEncodingFailed
        }
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try data.write(to: destURL, options: [.atomic])
        imageCache.setObject(renderedImage, forKey: id as NSString, cost: estimatedImageCost(renderedImage))

        let canvasWidth: Double = 820
        let aspect = Double(renderedImage.size.height / max(1, renderedImage.size.width))
        let canvasHeight = max(480, min(1600, round(canvasWidth * aspect)))

        let entry = CustomPaperTemplate(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "自定义图片模板" : name,
            fileName: fileName,
            isPDF: false,
            widthPoints: canvasWidth,
            heightPoints: canvasHeight,
            createdAt: Date()
        )
        templates.insert(entry, at: 0)
        saveManifest()
        return entry
    }

    @discardableResult
    public func importFileTemplate(from sourceURL: URL) throws -> CustomPaperTemplate {
        let hasScope = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if hasScope { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let ext = sourceURL.pathExtension.lowercased()
        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let cleanName = baseName.isEmpty ? "导入模板" : baseName

        if ext == "pdf" {
            let id = UUID().uuidString
            let fileName = "\(id).pdf"
            let destURL = directoryURL.appendingPathComponent(fileName, isDirectory: false)
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: sourceURL, to: destURL)

            guard let doc = PDFDocument(url: destURL), let firstPage = doc.page(at: 0) else {
                try? FileManager.default.removeItem(at: destURL)
                throw NoteStorageError.invalidPDFDocument(sourceURL)
            }

            let rawBounds = firstPage.bounds(for: .cropBox)
            let rot = ((firstPage.rotation % 360) + 360) % 360
            let eff = (rot == 90 || rot == 270)
                ? CGSize(width: rawBounds.height, height: rawBounds.width)
                : rawBounds.size
            let canvasWidth: Double = 820
            let canvasHeight = eff.width > 1 ? round(canvasWidth * Double(eff.height / eff.width)) : 1160

            let entry = CustomPaperTemplate(
                id: id,
                name: cleanName,
                fileName: fileName,
                isPDF: true,
                widthPoints: canvasWidth,
                heightPoints: max(480, min(1600, canvasHeight)),
                createdAt: Date()
            )
            templates.insert(entry, at: 0)
            saveManifest()
            return entry
        } else {
            let data = try Data(contentsOf: sourceURL)
            guard let img = UIImage(data: data) else {
                throw NoteStorageError.invalidSourceFile(sourceURL)
            }
            return try importImageTemplate(img, name: cleanName)
        }
    }

    public func renameTemplate(id: String, newName: String) {
        guard let idx = templates.firstIndex(where: { $0.id == id }) else { return }
        let cleaned = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        templates[idx].name = cleaned
        saveManifest()
    }

    public func deleteTemplate(id: String) {
        guard let idx = templates.firstIndex(where: { $0.id == id }) else { return }
        let removed = templates.remove(at: idx)
        imageCache.removeObject(forKey: removed.id as NSString)
        Self.staticImageCache.removeObject(forKey: removed.id as NSString)
        Self.staticPDFCache.removeObject(forKey: removed.id as NSString)
        try? FileManager.default.removeItem(at: fileURL(for: removed))
        saveManifest()
    }

    // MARK: - Rendering Support (Used by PaperTemplateRenderer & Previews)

    public func loadImage(for template: CustomPaperTemplate) -> UIImage? {
        guard !template.isPDF else { return nil }
        if let cached = imageCache.object(forKey: template.id as NSString) {
            return cached
        }
        let url = fileURL(for: template)
        guard let data = try? Data(contentsOf: url), let img = UIImage(data: data) else {
            return nil
        }
        imageCache.setObject(img, forKey: template.id as NSString, cost: estimatedImageCost(img))
        return img
    }

    public func loadPDFPage(for template: CustomPaperTemplate) -> PDFPage? {
        guard template.isPDF else { return nil }
        let url = fileURL(for: template)
        return PDFDocument(url: url)?.page(at: 0)
    }

    public func renderPreviewThumbnail(for template: CustomPaperTemplate, size: CGSize = CGSize(width: 140, height: 196)) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let rect = CGRect(origin: .zero, size: size)
            drawCustomTemplate(template, in: ctx.cgContext, rect: rect)
        }
    }

    /// Thread-safe preview thumbnail renderer for background SwiftUI `.task` loading without stalling `@MainActor`.
    public nonisolated static func renderPreviewThumbnailOffMain(
        for template: CustomPaperTemplate,
        size: CGSize = CGSize(width: 140, height: 196)
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let rect = CGRect(origin: .zero, size: size)
            if !drawCustomTemplateByID(template.id, in: ctx.cgContext, rect: rect) {
                ctx.cgContext.setFillColor(UIColor.white.cgColor)
                ctx.cgContext.fill(rect)
            }
        }
    }

    public func drawCustomTemplate(_ template: CustomPaperTemplate, in context: CGContext, rect: CGRect) {
        context.saveGState()
        defer { context.restoreGState() }

        context.setFillColor(UIColor.white.cgColor)
        context.fill(rect)
        context.clip(to: rect)

        if template.isPDF, let pdfPage = loadPDFPage(for: template) {
            PaperTemplateRenderer.drawPDFPage(pdfPage, in: context, rect: rect)
        } else if let image = loadImage(for: template) {
            UIGraphicsPushContext(context)
            image.draw(in: rect)
            UIGraphicsPopContext()
        }
    }

    /// Thread-safe static helper for drawing a custom template directly by ID from disk with bounded bitmap caching.
    public nonisolated static func drawCustomTemplateByID(
        _ templateID: String,
        in context: CGContext,
        rect: CGRect
    ) -> Bool {
        let key = templateID as NSString
        if let cachedImage = staticImageCache.object(forKey: key) {
            drawFittedImage(cachedImage, in: context, rect: rect)
            return true
        }

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport
            .appendingPathComponent("NoteAppData", isDirectory: true)
            .appendingPathComponent("CustomTemplates", isDirectory: true)

        let pdfURL = dir.appendingPathComponent("\(templateID).pdf")
        if FileManager.default.fileExists(atPath: pdfURL.path) {
            let pdfDoc: PDFDocument?
            if Thread.isMainThread {
                if let cachedDoc = staticPDFCache.object(forKey: key) {
                    pdfDoc = cachedDoc
                } else if let loaded = PDFDocument(url: pdfURL) {
                    staticPDFCache.setObject(loaded, forKey: key)
                    pdfDoc = loaded
                } else {
                    pdfDoc = nil
                }
            } else {
                // Off-main-thread callers load a fresh task-local PDFDocument to keep PDFKit thread-safe
                pdfDoc = PDFDocument(url: pdfURL)
            }
            if let pdfPage = pdfDoc?.page(at: 0) {
                PaperTemplateRenderer.drawPDFPage(pdfPage, in: context, rect: rect)
                return true
            }
        }

        let jpgURL = dir.appendingPathComponent("\(templateID).jpg")
        if FileManager.default.fileExists(atPath: jpgURL.path),
           let data = try? Data(contentsOf: jpgURL),
           let image = UIImage(data: data) {
            let cost = max(1, Int(image.size.width * image.scale * image.size.height * image.scale) * 4)
            staticImageCache.setObject(image, forKey: key, cost: cost)
            drawFittedImage(image, in: context, rect: rect)
            return true
        }
        return false
    }

    private nonisolated static func drawFittedImage(_ image: UIImage, in context: CGContext, rect: CGRect) {
        context.saveGState()
        context.setFillColor(UIColor.white.cgColor)
        context.fill(rect)
        context.clip(to: rect)
        UIGraphicsPushContext(context)
        image.draw(in: rect)
        UIGraphicsPopContext()
        context.restoreGState()
    }

    private nonisolated static func clearStaticRenderCaches() {
        staticImageCache.removeAllObjects()
        staticPDFCache.removeAllObjects()
    }

    // MARK: - Persistence

    /// Reloads template metadata from disk and purges cached template bitmaps (used after backup restore).
    public func reloadFromDisk() {
        imageCache.removeAllObjects()
        Self.clearStaticRenderCaches()
        loadManifest()
    }

    private func loadManifest() {
        guard let data = try? Data(contentsOf: manifestURL),
              let decoded = try? JSONDecoder().decode([CustomPaperTemplate].self, from: data) else {
            templates = []
            return
        }
        templates = decoded
    }

    private func saveManifest() {
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(templates) {
            try? data.write(to: manifestURL, options: [.atomic])
        }
    }
}
