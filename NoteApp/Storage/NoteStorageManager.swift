import Foundation
import UIKit
import PencilKit
import PDFKit
import AVFoundation
import CoreMedia

// MARK: - Storage Errors & Result Types

public enum NoteStorageError: LocalizedError {
    case directoryCreationFailed(URL, Error)
    case fileWriteFailed(URL, Error)
    case fileReadFailed(URL, Error)
    case imageEncodingFailed
    case invalidPDFDocument(URL)
    case securityScopeAccessDenied(URL)
    case invalidSourceFile(URL)

    public var errorDescription: String? {
        switch self {
        case .directoryCreationFailed(let url, let underlying):
            return "无法创建存储目录 (\(url.lastPathComponent))：\(underlying.localizedDescription)"
        case .fileWriteFailed(let url, let underlying):
            return "保存文件失败 (\(url.lastPathComponent))：\(underlying.localizedDescription)"
        case .fileReadFailed(let url, let underlying):
            return "读取文件失败 (\(url.lastPathComponent))：\(underlying.localizedDescription)"
        case .imageEncodingFailed:
            return "图片编码失败，请重试。"
        case .invalidPDFDocument(let url):
            return "无法解析 PDF 文件：\(url.lastPathComponent)"
        case .securityScopeAccessDenied(let url):
            return "没有访问外部文件的权限：\(url.lastPathComponent)"
        case .invalidSourceFile(let url):
            return "无效的源文件：\(url.lastPathComponent)"
        }
    }
}

public struct ImportedPDFInfo: Sendable {
    public let fileName: String
    public let originalTitle: String
    public let pageCount: Int
    /// Canvas-normalized page dimensions matching each PDF page's exact aspect ratio.
    public let normalizedPageSizes: [CGSize]
}

public struct ImportedAudioInfo: Sendable {
    public let fileName: String
    public let originalTitle: String
    public let durationSeconds: Double
}

// MARK: - Local File Storage Manager

/// Manages all binary and sidecar assets on disk using `FileManager` with atomic writes and LRU memory caching.
///
/// Storage layout under `<Application Support>/NoteAppData`:
/// ```
/// Notebooks/
///   <notebookID>/
///     PDFs/
///       <uuid>.pdf
///     Pages/
///       <pageID>/
///         drawing.pkdrawing
///         elements.json
///         thumb.png
///         Media/
///           <uuid>.jpg / .png / .m4a / .mp3 ...
/// ```
public final class NoteStorageManager: @unchecked Sendable {
    public static let shared = NoteStorageManager()

    private let rootDirectory: URL
    private let ioQueue = DispatchQueue(label: "com.noteapp.storage.io", qos: .userInitiated)
    private let thumbnailCache = NSCache<NSString, UIImage>()
    private let mediaImageCache = NSCache<NSString, UIImage>()
    private let coverImageCache = NSCache<NSString, UIImage>()
    private let pdfDocumentCache = NSCache<NSString, PDFDocument>()
    private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?

    private static func makeJSONEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func makeJSONDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public init(rootDirectory: URL? = nil) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootDirectory = appSupport.appendingPathComponent("NoteAppData", isDirectory: true)
        }

        thumbnailCache.countLimit = 150
        thumbnailCache.totalCostLimit = 50 * 1024 * 1024 // ~50 MB

        mediaImageCache.countLimit = 80
        mediaImageCache.totalCostLimit = 120 * 1024 * 1024 // ~120 MB

        coverImageCache.countLimit = 60
        coverImageCache.totalCostLimit = 80 * 1024 * 1024 // ~80 MB

        pdfDocumentCache.countLimit = 12

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.clearAllMemoryCaches()
        }

        try? ensureDirectoryExists(self.rootDirectory)
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Directory Builders

    public func notebooksRootDirectory() -> URL {
        rootDirectory.appendingPathComponent("Notebooks", isDirectory: true)
    }

    public func notebookDirectory(notebookID: UUID) -> URL {
        notebooksRootDirectory().appendingPathComponent(notebookID.uuidString, isDirectory: true)
    }

    public func notebookPDFDirectory(notebookID: UUID) -> URL {
        notebookDirectory(notebookID: notebookID).appendingPathComponent("PDFs", isDirectory: true)
    }

    public func pageDirectory(pageID: UUID, in notebookID: UUID) -> URL {
        notebookDirectory(notebookID: notebookID)
            .appendingPathComponent("Pages", isDirectory: true)
            .appendingPathComponent(pageID.uuidString, isDirectory: true)
    }

    public func pageMediaDirectory(pageID: UUID, in notebookID: UUID) -> URL {
        pageDirectory(pageID: pageID, in: notebookID).appendingPathComponent("Media", isDirectory: true)
    }

    private func ensureDirectoryExists(_ url: URL) throws {
        let fm = FileManager()
        if !fm.fileExists(atPath: url.path) {
            do {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
            } catch {
                throw NoteStorageError.directoryCreationFailed(url, error)
            }
        }
    }

    // MARK: - PKDrawing Binary Persistence

    public func drawingURL(
        for pageID: UUID,
        in notebookID: UUID,
        fileName: String = "drawing.pkdrawing"
    ) -> URL {
        pageDirectory(pageID: pageID, in: notebookID).appendingPathComponent(fileName, isDirectory: false)
    }

    public func saveDrawing(
        _ drawing: PKDrawing,
        for pageID: UUID,
        in notebookID: UUID,
        fileName: String = "drawing.pkdrawing"
    ) throws {
        let data = drawing.dataRepresentation()
        try saveDrawingData(data, for: pageID, in: notebookID, fileName: fileName)
    }

    public func saveDrawingData(
        _ data: Data,
        for pageID: UUID,
        in notebookID: UUID,
        fileName: String = "drawing.pkdrawing"
    ) throws {
        try ioQueue.sync {
            let dir = pageDirectory(pageID: pageID, in: notebookID)
            try ensureDirectoryExists(dir)
            let fileURL = dir.appendingPathComponent(fileName, isDirectory: false)
            do {
                try data.write(to: fileURL, options: [.atomic])
            } catch {
                throw NoteStorageError.fileWriteFailed(fileURL, error)
            }
        }
    }

    public func loadDrawingData(
        for pageID: UUID,
        in notebookID: UUID,
        fileName: String = "drawing.pkdrawing"
    ) -> Data? {
        ioQueue.sync {
            let fileURL = drawingURL(for: pageID, in: notebookID, fileName: fileName)
            guard FileManager().fileExists(atPath: fileURL.path) else { return nil }
            return try? Data(contentsOf: fileURL)
        }
    }

    public func loadDrawing(
        for pageID: UUID,
        in notebookID: UUID,
        fileName: String = "drawing.pkdrawing"
    ) -> PKDrawing {
        guard let data = loadDrawingData(for: pageID, in: notebookID, fileName: fileName),
              !data.isEmpty,
              let drawing = try? PKDrawing(data: data) else {
            return PKDrawing()
        }
        return drawing
    }

    // MARK: - Page Overlay State (Study Tape, Rich Text, Images, Audio)

    public func overlayStateURL(
        for pageID: UUID,
        in notebookID: UUID,
        fileName: String = "elements.json"
    ) -> URL {
        pageDirectory(pageID: pageID, in: notebookID).appendingPathComponent(fileName, isDirectory: false)
    }

    public func saveOverlayState(
        _ state: PageOverlayState,
        for pageID: UUID,
        in notebookID: UUID,
        fileName: String = "elements.json"
    ) throws {
        let encoded = try Self.makeJSONEncoder().encode(state)
        try ioQueue.sync {
            let dir = pageDirectory(pageID: pageID, in: notebookID)
            try ensureDirectoryExists(dir)
            let fileURL = dir.appendingPathComponent(fileName, isDirectory: false)
            do {
                try encoded.write(to: fileURL, options: [.atomic])
            } catch {
                throw NoteStorageError.fileWriteFailed(fileURL, error)
            }
        }
    }

    public func loadOverlayState(
        for pageID: UUID,
        in notebookID: UUID,
        fileName: String = "elements.json"
    ) -> PageOverlayState {
        ioQueue.sync {
            let fileURL = overlayStateURL(for: pageID, in: notebookID, fileName: fileName)
            guard FileManager().fileExists(atPath: fileURL.path),
                  let data = try? Data(contentsOf: fileURL),
                  let state = try? Self.makeJSONDecoder().decode(PageOverlayState.self, from: data) else {
                return .empty
            }
            return state
        }
    }

    // MARK: - Thumbnail Persistence & Caching

    public func thumbnailURL(
        for pageID: UUID,
        in notebookID: UUID,
        fileName: String = "thumb.png"
    ) -> URL {
        pageDirectory(pageID: pageID, in: notebookID).appendingPathComponent(fileName, isDirectory: false)
    }

    private func cacheKey(for url: URL) -> NSString {
        url.path as NSString
    }

    private func estimatedImageCost(_ image: UIImage) -> Int {
        let pixels = Int(image.size.width * image.scale * image.size.height * image.scale)
        return max(1, pixels * 4)
    }

    public func saveThumbnail(
        _ image: UIImage,
        for pageID: UUID,
        in notebookID: UUID,
        fileName: String = "thumb.png"
    ) throws {
        guard let data = image.pngData() ?? image.jpegData(compressionQuality: 0.85) else {
            throw NoteStorageError.imageEncodingFailed
        }

        let fileURL = thumbnailURL(for: pageID, in: notebookID, fileName: fileName)
        thumbnailCache.setObject(image, forKey: cacheKey(for: fileURL), cost: estimatedImageCost(image))

        try ioQueue.sync {
            let dir = pageDirectory(pageID: pageID, in: notebookID)
            try ensureDirectoryExists(dir)
            do {
                try data.write(to: fileURL, options: [.atomic])
            } catch {
                throw NoteStorageError.fileWriteFailed(fileURL, error)
            }
        }
    }

    public func loadThumbnail(
        for pageID: UUID,
        in notebookID: UUID,
        fileName: String = "thumb.png"
    ) -> UIImage? {
        let fileURL = thumbnailURL(for: pageID, in: notebookID, fileName: fileName)
        let key = cacheKey(for: fileURL)
        if let cached = thumbnailCache.object(forKey: key) {
            return cached
        }

        let loaded: UIImage? = ioQueue.sync {
            guard FileManager().fileExists(atPath: fileURL.path),
                  let data = try? Data(contentsOf: fileURL) else {
                return nil
            }
            return UIImage(data: data)
        }

        if let loaded {
            thumbnailCache.setObject(loaded, forKey: key, cost: estimatedImageCost(loaded))
        }
        return loaded
    }

    /// Synchronously stores an already-rendered thumbnail in RAM cache before background disk serialization
    /// so immediate subsequent reads never race against a stale `thumb.png` on disk.
    public func cacheThumbnailInMemory(
        _ image: UIImage,
        for pageID: UUID,
        in notebookID: UUID,
        fileName: String = "thumb.png",
        resolutionBucket: Int? = nil
    ) {
        let fileURL = thumbnailURL(for: pageID, in: notebookID, fileName: fileName)
        let baseKey = fileURL.path
        let key = (resolutionBucket.map { "\(baseKey)@\($0)" } ?? baseKey) as NSString
        thumbnailCache.setObject(image, forKey: key, cost: estimatedImageCost(image))
    }

    /// Fast zero-disk-I/O memory cache lookup for UI views before falling back to async thumbnail loading.
    public func cachedThumbnailInMemory(
        for pageID: UUID,
        in notebookID: UUID,
        fileName: String = "thumb.png",
        resolutionBucket: Int? = nil
    ) -> UIImage? {
        let fileURL = thumbnailURL(for: pageID, in: notebookID, fileName: fileName)
        let baseKey = fileURL.path
        let key = (resolutionBucket.map { "\(baseKey)@\($0)" } ?? baseKey) as NSString
        return thumbnailCache.object(forKey: key)
    }

    public func invalidateThumbnailCache(
        for pageID: UUID,
        in notebookID: UUID,
        fileName: String = "thumb.png",
        removeDiskFile: Bool = true
    ) {
        let fileURL = thumbnailURL(for: pageID, in: notebookID, fileName: fileName)
        let baseKey = fileURL.path
        thumbnailCache.removeObject(forKey: baseKey as NSString)
        // Also clear high-res resolution-bucketed RAM entries used by Vertical/Spread views
        for bucket in [220, 360, 1100, 1200] {
            thumbnailCache.removeObject(forKey: "\(baseKey)@\(bucket)" as NSString)
        }
        if removeDiskFile {
            ioQueue.sync {
                let fm = FileManager()
                if fm.fileExists(atPath: fileURL.path) {
                    try? fm.removeItem(at: fileURL)
                }
            }
        }
    }

    /// Removes BOTH the in-memory cached thumbnail and the persisted `thumb.png` file on disk
    /// so the next thumbnail request regenerates fresh pixels (e.g., after batch paper template change).
    public func deleteThumbnail(
        for pageID: UUID,
        in notebookID: UUID,
        fileName: String = "thumb.png"
    ) {
        invalidateThumbnailCache(for: pageID, in: notebookID, fileName: fileName, removeDiskFile: true)
    }

    // MARK: - Image Media Persistence

    public func mediaFileURL(fileName: String, for pageID: UUID, in notebookID: UUID) -> URL {
        pageMediaDirectory(pageID: pageID, in: notebookID).appendingPathComponent(fileName, isDirectory: false)
    }

    public func saveImage(
        _ image: UIImage,
        compressionQuality: CGFloat = 0.88,
        preserveAlpha: Bool = false,
        for pageID: UUID,
        in notebookID: UUID
    ) throws -> String {
        let normalized = normalizedImageForStorage(image, maxDimension: 2800)
        let data: Data
        let ext: String

        if preserveAlpha, let png = normalized.pngData() {
            data = png
            ext = "png"
        } else if let jpg = normalized.jpegData(compressionQuality: compressionQuality) {
            data = jpg
            ext = "jpg"
        } else if let png = normalized.pngData() {
            data = png
            ext = "png"
        } else {
            throw NoteStorageError.imageEncodingFailed
        }

        let fileName = "\(UUID().uuidString).\(ext)"
        let fileURL = mediaFileURL(fileName: fileName, for: pageID, in: notebookID)

        try ioQueue.sync {
            let mediaDir = pageMediaDirectory(pageID: pageID, in: notebookID)
            try ensureDirectoryExists(mediaDir)
            do {
                try data.write(to: fileURL, options: [.atomic])
            } catch {
                throw NoteStorageError.fileWriteFailed(fileURL, error)
            }
        }

        mediaImageCache.setObject(normalized, forKey: cacheKey(for: fileURL), cost: estimatedImageCost(normalized))
        return fileName
    }

    public func saveImageData(
        _ data: Data,
        preferredExtension: String = "jpg",
        for pageID: UUID,
        in notebookID: UUID
    ) throws -> String {
        let cleanExt = preferredExtension
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            .lowercased()
        let ext = cleanExt.isEmpty ? "jpg" : cleanExt
        let fileName = "\(UUID().uuidString).\(ext)"
        let fileURL = mediaFileURL(fileName: fileName, for: pageID, in: notebookID)

        try ioQueue.sync {
            let mediaDir = pageMediaDirectory(pageID: pageID, in: notebookID)
            try ensureDirectoryExists(mediaDir)
            do {
                try data.write(to: fileURL, options: [.atomic])
            } catch {
                throw NoteStorageError.fileWriteFailed(fileURL, error)
            }
        }

        if let decoded = UIImage(data: data) {
            let cacheReady = normalizedImageForStorage(decoded, maxDimension: 2800)
            mediaImageCache.setObject(cacheReady, forKey: cacheKey(for: fileURL), cost: estimatedImageCost(cacheReady))
        }
        return fileName
    }

    public func loadImage(fileName: String, for pageID: UUID, in notebookID: UUID) -> UIImage? {
        let fileURL = mediaFileURL(fileName: fileName, for: pageID, in: notebookID)
        let key = cacheKey(for: fileURL)
        if let cached = mediaImageCache.object(forKey: key) {
            return cached
        }

        let loaded: UIImage? = ioQueue.sync {
            guard FileManager().fileExists(atPath: fileURL.path),
                  let data = try? Data(contentsOf: fileURL) else {
                return nil
            }
            return UIImage(data: data)
        }

        if let loaded {
            mediaImageCache.setObject(loaded, forKey: key, cost: estimatedImageCost(loaded))
        }
        return loaded
    }

    private func normalizedImageForStorage(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let maxSide = max(image.size.width, image.size.height)
        guard maxSide > 0 else { return image }
        guard maxSide > maxDimension || image.imageOrientation != .up else {
            return image
        }
        let scaleFactor = min(1.0, maxDimension / max(1, maxSide))
        let targetSize = CGSize(
            width: max(1, floor(image.size.width * scaleFactor)),
            height: max(1, floor(image.size.height * scaleFactor))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    // MARK: - Notebook Custom Cover Persistence

    public func notebookCoverURL(fileName: String, in notebookID: UUID) -> URL {
        notebookDirectory(notebookID: notebookID).appendingPathComponent(fileName, isDirectory: false)
    }

    public func saveCustomCoverImage(
        _ image: UIImage,
        for notebookID: UUID,
        compressionQuality: CGFloat = 0.88
    ) throws -> String {
        let normalized = normalizedImageForStorage(image, maxDimension: 1600)
        guard let data = normalized.jpegData(compressionQuality: compressionQuality) ?? normalized.pngData() else {
            throw NoteStorageError.imageEncodingFailed
        }

        let fileName = "cover-\(UUID().uuidString).jpg"
        let fileURL = notebookCoverURL(fileName: fileName, in: notebookID)

        try ioQueue.sync {
            let nbDir = notebookDirectory(notebookID: notebookID)
            try ensureDirectoryExists(nbDir)
            do {
                try data.write(to: fileURL, options: [.atomic])
            } catch {
                throw NoteStorageError.fileWriteFailed(fileURL, error)
            }
        }

        coverImageCache.setObject(normalized, forKey: cacheKey(for: fileURL), cost: estimatedImageCost(normalized))
        return fileName
    }

    /// Instant memory-cache lookup for custom cover images (zero disk I/O during SwiftUI view init).
    public func cachedCustomCoverImageInMemory(fileName: String, in notebookID: UUID) -> UIImage? {
        let fileURL = notebookCoverURL(fileName: fileName, in: notebookID)
        return coverImageCache.object(forKey: cacheKey(for: fileURL))
    }

    public func loadCustomCoverImage(fileName: String, in notebookID: UUID) -> UIImage? {
        let fileURL = notebookCoverURL(fileName: fileName, in: notebookID)
        let key = cacheKey(for: fileURL)
        if let cached = coverImageCache.object(forKey: key) {
            return cached
        }

        let loaded: UIImage? = ioQueue.sync {
            guard FileManager().fileExists(atPath: fileURL.path),
                  let data = try? Data(contentsOf: fileURL) else {
                return nil
            }
            return UIImage(data: data)
        }

        if let loaded {
            coverImageCache.setObject(loaded, forKey: key, cost: estimatedImageCost(loaded))
        }
        return loaded
    }

    public func deleteCustomCoverImage(fileName: String, in notebookID: UUID) {
        let fileURL = notebookCoverURL(fileName: fileName, in: notebookID)
        coverImageCache.removeObject(forKey: cacheKey(for: fileURL))
        ioQueue.sync {
            try? FileManager().removeItem(at: fileURL)
        }
    }

    // MARK: - Audio Media Import & Access

    public func audioURL(fileName: String, for pageID: UUID, in notebookID: UUID) -> URL {
        mediaFileURL(fileName: fileName, for: pageID, in: notebookID)
    }

    public func importAudioFile(
        from sourceURL: URL,
        for pageID: UUID,
        in notebookID: UUID
    ) async throws -> ImportedAudioInfo {
        let hasScope = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if hasScope {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let originalTitle = sourceURL.deletingPathExtension().lastPathComponent
        let rawExt = sourceURL.pathExtension.lowercased()
        let ext = rawExt.isEmpty ? "m4a" : rawExt
        let fileName = "\(UUID().uuidString).\(ext)"
        let destinationURL = audioURL(fileName: fileName, for: pageID, in: notebookID)

        try ioQueue.sync {
            let mediaDir = pageMediaDirectory(pageID: pageID, in: notebookID)
            try ensureDirectoryExists(mediaDir)
            let fm = FileManager()
            guard fm.fileExists(atPath: sourceURL.path) else {
                throw NoteStorageError.invalidSourceFile(sourceURL)
            }
            do {
                if fm.fileExists(atPath: destinationURL.path) {
                    try fm.removeItem(at: destinationURL)
                }
                try fm.copyItem(at: sourceURL, to: destinationURL)
            } catch {
                throw NoteStorageError.fileWriteFailed(destinationURL, error)
            }
        }

        let duration = await loadAudioDuration(at: destinationURL)
        return ImportedAudioInfo(
            fileName: fileName,
            originalTitle: originalTitle.isEmpty ? "音频附件" : originalTitle,
            durationSeconds: duration
        )
    }

    public func loadAudioDuration(at url: URL) async -> Double {
        let asset = AVURLAsset(url: url)
        do {
            let cmDuration = try await asset.load(.duration)
            let seconds = CMTimeGetSeconds(cmDuration)
            return (seconds.isFinite && seconds > 0) ? seconds : 0
        } catch {
            return 0
        }
    }

    // MARK: - PDF Document Import & Access

    public func pdfURL(fileName: String, in notebookID: UUID) -> URL {
        notebookPDFDirectory(notebookID: notebookID).appendingPathComponent(fileName, isDirectory: false)
    }

    public func importPDFDocument(
        from sourceURL: URL,
        into notebookID: UUID,
        referenceCanvasWidth: CGFloat = 820
    ) throws -> ImportedPDFInfo {
        let hasScope = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if hasScope {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let fileName = "\(UUID().uuidString).pdf"
        let destinationURL = pdfURL(fileName: fileName, in: notebookID)
        let originalTitle = sourceURL.deletingPathExtension().lastPathComponent

        try ioQueue.sync {
            let pdfDir = notebookPDFDirectory(notebookID: notebookID)
            try ensureDirectoryExists(pdfDir)
            let fm = FileManager()
            guard fm.fileExists(atPath: sourceURL.path) else {
                throw NoteStorageError.invalidSourceFile(sourceURL)
            }
            do {
                if fm.fileExists(atPath: destinationURL.path) {
                    try fm.removeItem(at: destinationURL)
                }
                try fm.copyItem(at: sourceURL, to: destinationURL)
            } catch {
                throw NoteStorageError.fileWriteFailed(destinationURL, error)
            }
        }

        guard let pdfDoc = PDFDocument(url: destinationURL), pdfDoc.pageCount > 0 else {
            ioQueue.sync {
                try? FileManager().removeItem(at: destinationURL)
            }
            throw NoteStorageError.invalidPDFDocument(sourceURL)
        }

        var normalizedSizes: [CGSize] = []
        normalizedSizes.reserveCapacity(pdfDoc.pageCount)

        for idx in 0..<pdfDoc.pageCount {
            if let pdfPage = pdfDoc.page(at: idx) {
                let rawBounds = pdfPage.bounds(for: .cropBox)
                let rotation = ((pdfPage.rotation % 360) + 360) % 360
                let effectiveSize: CGSize = (rotation == 90 || rotation == 270)
                    ? CGSize(width: rawBounds.height, height: rawBounds.width)
                    : rawBounds.size

                if effectiveSize.width > 1 && effectiveSize.height > 1 {
                    let scale = referenceCanvasWidth / effectiveSize.width
                    normalizedSizes.append(
                        CGSize(
                            width: round(effectiveSize.width * scale),
                            height: round(effectiveSize.height * scale)
                        )
                    )
                } else {
                    normalizedSizes.append(PageSizePreset.a4Portrait.size)
                }
            } else {
                normalizedSizes.append(PageSizePreset.a4Portrait.size)
            }
        }

        return ImportedPDFInfo(
            fileName: fileName,
            originalTitle: originalTitle.isEmpty ? "导入的 PDF" : originalTitle,
            pageCount: pdfDoc.pageCount,
            normalizedPageSizes: normalizedSizes
        )
    }

    /// Loads a `PDFDocument` backed by a bounded `NSCache` for fast repeated UI/main-thread rendering.
    public func loadPDFDocument(fileName: String, in notebookID: UUID) -> PDFDocument? {
        let url = pdfURL(fileName: fileName, in: notebookID)
        let key = cacheKey(for: url)
        if let cached = pdfDocumentCache.object(forKey: key) {
            return cached
        }
        guard FileManager().fileExists(atPath: url.path),
              let doc = PDFDocument(url: url) else {
            return nil
        }
        pdfDocumentCache.setObject(doc, forKey: key)
        return doc
    }

    /// Loads a fresh uncached `PDFDocument` instance for off-main-thread rendering/export/search tasks
    /// so PDFKit never shares a single `PDFDocument` instance concurrently across threads.
    public func loadUncachedPDFDocument(fileName: String, in notebookID: UUID) -> PDFDocument? {
        let url = pdfURL(fileName: fileName, in: notebookID)
        guard FileManager().fileExists(atPath: url.path) else { return nil }
        return PDFDocument(url: url)
    }

    // MARK: - Duplication, Deletion & Garbage Collection

    public func deleteMediaFile(fileName: String, for pageID: UUID, in notebookID: UUID) {
        let fileURL = mediaFileURL(fileName: fileName, for: pageID, in: notebookID)
        mediaImageCache.removeObject(forKey: cacheKey(for: fileURL))
        ioQueue.sync {
            try? FileManager().removeItem(at: fileURL)
        }
    }

    public func duplicatePageStorage(from sourcePageID: UUID, to targetPageID: UUID, in notebookID: UUID) throws {
        _ = try copyPageStorage(
            from: sourcePageID,
            in: notebookID,
            to: targetPageID,
            in: notebookID,
            pdfBackgroundFileName: nil
        )
    }

    /// Copies a page's entire storage directory (`PKDrawing`, overlay JSON, thumbnail, Media/)
    /// within the same notebook or across notebooks, also replicating its shared PDF background if needed.
    /// Returns the PDF background file name valid in `targetNotebookID` (or `nil` if the page has no PDF).
    @discardableResult
    public func copyPageStorage(
        from sourcePageID: UUID,
        in sourceNotebookID: UUID,
        to targetPageID: UUID,
        in targetNotebookID: UUID,
        pdfBackgroundFileName: String? = nil
    ) throws -> String? {
        try ioQueue.sync {
            let sourceDir = pageDirectory(pageID: sourcePageID, in: sourceNotebookID)
            let targetDir = pageDirectory(pageID: targetPageID, in: targetNotebookID)
            let fm = FileManager()

            if fm.fileExists(atPath: sourceDir.path) {
                try ensureDirectoryExists(targetDir.deletingLastPathComponent())
                if fm.fileExists(atPath: targetDir.path) {
                    try fm.removeItem(at: targetDir)
                }
                try fm.copyItem(at: sourceDir, to: targetDir)
            } else {
                try ensureDirectoryExists(targetDir)
            }

            guard let pdfName = pdfBackgroundFileName, !pdfName.isEmpty else {
                return nil
            }
            if sourceNotebookID == targetNotebookID {
                return pdfName
            }

            let sourcePDFURL = pdfURL(fileName: pdfName, in: sourceNotebookID)
            guard fm.fileExists(atPath: sourcePDFURL.path) else {
                return nil
            }

            let targetPDFDir = notebookPDFDirectory(notebookID: targetNotebookID)
            try ensureDirectoryExists(targetPDFDir)
            let targetPDFURL = targetPDFDir.appendingPathComponent(pdfName, isDirectory: false)
            if !fm.fileExists(atPath: targetPDFURL.path) {
                try fm.copyItem(at: sourcePDFURL, to: targetPDFURL)
            }
            return pdfName
        }
    }

    /// Thread-safe notebook asset duplication executed inside `ioQueue` so it never races with background writes.
    public func duplicateNotebookStorage(
        from sourceNotebookID: UUID,
        to targetNotebookID: UUID,
        pageIDMapping: [(sourcePageID: UUID, targetPageID: UUID)],
        customCoverFileName: String?
    ) {
        ioQueue.sync {
            let fm = FileManager()

            if let coverFile = customCoverFileName, !coverFile.isEmpty {
                let srcCover = notebookCoverURL(fileName: coverFile, in: sourceNotebookID)
                let dstCover = notebookCoverURL(fileName: coverFile, in: targetNotebookID)
                if fm.fileExists(atPath: srcCover.path) {
                    try? ensureDirectoryExists(dstCover.deletingLastPathComponent())
                    if fm.fileExists(atPath: dstCover.path) {
                        try? fm.removeItem(at: dstCover)
                    }
                    try? fm.copyItem(at: srcCover, to: dstCover)
                }
            }

            let sourcePDFDir = notebookPDFDirectory(notebookID: sourceNotebookID)
            let targetPDFDir = notebookPDFDirectory(notebookID: targetNotebookID)
            if fm.fileExists(atPath: sourcePDFDir.path) {
                try? ensureDirectoryExists(targetPDFDir.deletingLastPathComponent())
                if fm.fileExists(atPath: targetPDFDir.path) {
                    try? fm.removeItem(at: targetPDFDir)
                }
                try? fm.copyItem(at: sourcePDFDir, to: targetPDFDir)
            }

            for pair in pageIDMapping {
                let srcPageDir = pageDirectory(pageID: pair.sourcePageID, in: sourceNotebookID)
                let dstPageDir = pageDirectory(pageID: pair.targetPageID, in: targetNotebookID)
                if fm.fileExists(atPath: srcPageDir.path) {
                    try? ensureDirectoryExists(dstPageDir.deletingLastPathComponent())
                    if fm.fileExists(atPath: dstPageDir.path) {
                        try? fm.removeItem(at: dstPageDir)
                    }
                    try? fm.copyItem(at: srcPageDir, to: dstPageDir)
                }
            }
        }
    }

    /// Evicts all in-memory decoded images and PDF documents (thumbnails, media images, custom covers, PDFs).
    /// Invoked on low-memory warnings and after restoring a full-library backup snapshot from disk.
    public func clearAllMemoryCaches() {
        thumbnailCache.removeAllObjects()
        mediaImageCache.removeAllObjects()
        coverImageCache.removeAllObjects()
        pdfDocumentCache.removeAllObjects()
    }

    public func deletePageStorage(pageID: UUID, in notebookID: UUID) {
        let dir = pageDirectory(pageID: pageID, in: notebookID)
        invalidateThumbnailCache(for: pageID, in: notebookID)
        ioQueue.sync {
            let fm = FileManager()
            if fm.fileExists(atPath: dir.path) {
                try? fm.removeItem(at: dir)
            }
        }
    }

    public func deleteNotebookStorage(notebookID: UUID) {
        let dir = notebookDirectory(notebookID: notebookID)
        clearAllMemoryCaches()
        ioQueue.sync {
            let fm = FileManager()
            if fm.fileExists(atPath: dir.path) {
                try? fm.removeItem(at: dir)
            }
        }
    }

    public func deleteFolderStorage(notebookIDs: [UUID]) {
        for notebookID in notebookIDs {
            deleteNotebookStorage(notebookID: notebookID)
        }
    }

    /// Removes orphaned image/audio files in `Media/` that are no longer referenced by `PageOverlayState`.
    public func cleanupUnusedMediaFiles(
        for pageID: UUID,
        in notebookID: UUID,
        keeping referencedFileNames: Set<String>
    ) {
        ioQueue.async {
            let mediaDir = self.pageMediaDirectory(pageID: pageID, in: notebookID)
            let fm = FileManager()
            guard let items = try? fm.contentsOfDirectory(at: mediaDir, includingPropertiesForKeys: nil) else {
                return
            }
            for itemURL in items {
                let name = itemURL.lastPathComponent
                if !referencedFileNames.contains(name) {
                    try? fm.removeItem(at: itemURL)
                }
            }
        }
    }

    /// Calculates total disk footprint of `NoteAppData` in bytes.
    public func totalStorageSizeBytes() -> Int64 {
        ioQueue.sync {
            let fm = FileManager()
            guard let enumerator = fm.enumerator(
                at: rootDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else {
                return 0
            }

            var total: Int64 = 0
            for case let fileURL as URL in enumerator {
                guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true,
                      let fileSize = values.fileSize else {
                    continue
                }
                total += Int64(fileSize)
            }
            return total
        }
    }

    public func formattedStorageSize() -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: totalStorageSizeBytes())
    }
}
