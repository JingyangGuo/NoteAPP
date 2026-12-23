import SwiftUI
import SafariServices

/// In-app `SFSafariViewController` sheet for previewing external `https://` hyperlinks
/// tapped inside Rich Text containers without leaving the note workspace.
public struct SafariPreviewSheet: UIViewControllerRepresentable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func makeUIViewController(context: Context) -> SFSafariViewController {
        let config = SFSafariViewController.Configuration()
        config.entersReaderIfAvailable = false
        config.barCollapsingEnabled = true
        let safari = SFSafariViewController(url: url, configuration: config)
        safari.dismissButtonStyle = .close
        return safari
    }

    public func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {
        // Static per presented URL.
    }
}
