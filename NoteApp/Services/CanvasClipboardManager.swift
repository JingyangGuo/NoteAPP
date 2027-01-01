import Foundation
import PencilKit
import UIKit
import Observation

/// Payload stored inside the shared cross-page / cross-notebook clipboard (#4 套索与对象跨页复制粘贴).
public enum CanvasClipboardPayload: Sendable {
    case pkDrawingData(Data)
    case studyTape(StudyTapeItem)
    case richText(RichTextElement)
    case image(element: ImageElement, sourceNotebookID: UUID, sourcePageID: UUID)
}

/// Coordinates cross-page & cross-notebook cut/copy/paste for BOTH native `PKToolPicker` Lasso strokes
/// (`UIPasteboard.general`) and top-layer interactive objects (Study Tapes, Rich Text, Images).
@MainActor
@Observable
public final class CanvasClipboardManager {
    public static let shared = CanvasClipboardManager()

    public private(set) var payload: CanvasClipboardPayload?
    public private(set) var summaryLabel: String = ""

    private init() {}

    public var hasContent: Bool {
        payload != nil || hasSystemPKDrawingOnPasteboard
    }

    public var hasSystemPKDrawingOnPasteboard: Bool {
        UIPasteboard.general.contains(pasteboardTypes: ["com.apple.drawing", "com.apple.pkdrawing"])
            || UIPasteboard.general.hasImages
    }

    public func copyDrawing(_ drawing: PKDrawing) {
        let data = drawing.dataRepresentation()
        guard !drawing.strokes.isEmpty else { return }
        payload = .pkDrawingData(data)
        summaryLabel = "已复制 \(drawing.strokes.count) 条笔迹"
        UIPasteboard.general.setData(data, forPasteboardType: "com.apple.drawing")
    }

    public func copyStudyTape(_ tape: StudyTapeItem) {
        payload = .studyTape(tape)
        summaryLabel = "已复制学习胶带"
    }

    public func copyRichText(_ text: RichTextElement) {
        payload = .richText(text)
        summaryLabel = "已复制富文本框"
    }

    public func copyImage(_ image: ImageElement, fromNotebookID: UUID, pageID: UUID) {
        payload = .image(element: image, sourceNotebookID: fromNotebookID, sourcePageID: pageID)
        summaryLabel = "已复制图片"
    }

    public func clear() {
        payload = nil
        summaryLabel = ""
    }

    /// Reads copied `PKDrawing` strokes strictly from the system pasteboard (bypassing cached in-app `payload`).
    /// Used right after `pkCanvasView.copy(nil)` / `cut(nil)` so newly selected Lasso strokes never return stale cached data.
    public func extractDrawingFromSystemPasteboard() -> PKDrawing? {
        for type in ["com.apple.drawing", "com.apple.pkdrawing"] {
            if let data = UIPasteboard.general.data(forPasteboardType: type),
               let drawing = try? PKDrawing(data: data),
               !drawing.strokes.isEmpty {
                return drawing
            }
        }
        return nil
    }

    /// Reads copied `PKDrawing` strokes from either `CanvasClipboardManager` or native `PKCanvasView` Lasso Copy.
    public func extractCopiedDrawing() -> PKDrawing? {
        if case .pkDrawingData(let data) = payload, let drawing = try? PKDrawing(data: data) {
            return drawing
        }
        return extractDrawingFromSystemPasteboard()
    }

    /// Reads a pasted `UIImage` from the system pasteboard when no in-app object or PencilKit strokes are stored.
    public func extractImageFromSystemPasteboard() -> UIImage? {
        guard UIPasteboard.general.hasImages else { return nil }
        return UIPasteboard.general.image
    }
}
