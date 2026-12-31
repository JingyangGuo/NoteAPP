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

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.directoryURL = appSupport
            .appendingPathComponent("NoteAppData", isDirectory: true)
            .appendingPathComponent("CustomTemplates", isDirectory: true)
        self.manifestURL = directoryURL.appendingPathComponent("manifest.json", isDirectory: false)
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        imageCache.countLimit = 40
        loadManifest()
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
            let target = CGSize(width: floor(image.size.width * scale), height: floor(image.size.height * scale))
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
        imageCache.setObject(renderedImage, forKey: id as NSString)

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
        imageCache.setObject(img, forKey: template.id as NSString)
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

    /// Thread-safe static helper for drawing a custom template directly by ID from disk if needed.
    public nonisolated static func drawCustomTemplateByID(
        _ templateID: String,
        in context: CGContext,
        rect: CGRect
    ) -> Bool {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport
            .appendingPathComponent("NoteAppData", isDirectory: true)
            .appendingPathComponent("CustomTemplates", isDirectory: true)
        let pdfURL = dir.appendingPathComponent("\(templateID).pdf")
        if FileManager.default.fileExists(atPath: pdfURL.path),
           let pdfPage = PDFDocument(url: pdfURL)?.page(at: 0) {
            PaperTemplateRenderer.drawPDFPage(pdfPage, in: context, rect: rect)
            return true
        }
        let jpgURL = dir.appendingPathComponent("\(templateID).jpg")
        if FileManager.default.fileExists(atPath: jpgURL.path),
           let data = try? Data(contentsOf: jpgURL),
           let image = UIImage(data: data) {
            context.saveGState()
            context.setFillColor(UIColor.white.cgColor)
            context.fill(rect)
            context.clip(to: rect)
            UIGraphicsPushContext(context)
            image.draw(in: rect)
            UIGraphicsPopContext()
            context.restoreGState()
            return true
        }
        return false
    }

    // MARK: - Persistence

    /// Reloads template metadata from disk and purges cached template bitmaps (used after backup restore).
    public func reloadFromDisk() {
        imageCache.removeAllObjects()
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
