import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Specifies which media category the native `UIDocumentPickerViewController` should accept.
public enum DocumentImportKind: Identifiable, Sendable {
    case pdfBackground
    case audioAttachment

    public var id: String {
        switch self {
        case .pdfBackground: return "pdfBackground"
        case .audioAttachment: return "audioAttachment"
        }
    }

    public var contentTypes: [UTType] {
        switch self {
        case .pdfBackground:
            return [.pdf]
        case .audioAttachment:
            return [.audio, .mpeg4Audio, .mp3, .wav, .aiff]
        }
    }
}

/// SwiftUI `UIViewControllerRepresentable` wrapper for `UIDocumentPickerViewController`
/// used to import PDF files (as page backgrounds) and Audio files (as embedded mini-player attachments).
public struct DocumentPickerRepresentable: UIViewControllerRepresentable {
    public let importKind: DocumentImportKind
    public let onPickURL: (URL) -> Void
    public let onCancel: (() -> Void)?

    public init(
        importKind: DocumentImportKind,
        onPickURL: @escaping (URL) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        self.importKind = importKind
        self.onPickURL = onPickURL
        self.onCancel = onCancel
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onPickURL: onPickURL, onCancel: onCancel)
    }

    public func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: importKind.contentTypes, asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    public func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {
        // Static picker configuration per presentation.
    }

    public final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPickURL: (URL) -> Void
        let onCancel: (() -> Void)?

        init(onPickURL: @escaping (URL) -> Void, onCancel: (() -> Void)?) {
            self.onPickURL = onPickURL
            self.onCancel = onCancel
        }

        public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else {
                onCancel?()
                return
            }
            onPickURL(url)
        }

        public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel?()
        }
    }
}
