import UIKit
import UniformTypeIdentifiers

/// Native iPadOS Drag & Drop coordinator (`UIDropInteractionDelegate`) for the Hybrid Canvas.
/// Supports dropping images (Photos, Safari, Split View), text & web URLs (preserving clickable links),
/// and PDF documents (Files app) directly onto the canvas at the exact drop coordinates.
@MainActor
public final class CanvasDropCoordinator: NSObject, UIDropInteractionDelegate {

    public var convertViewportPointToPage: ((CGPoint) -> CGPoint)?
    public var onHoverLocationChanged: ((CGPoint?) -> Void)?
    public var onDropImage: ((UIImage, CGPoint) -> Void)?
    public var onDropText: ((String, CGPoint) -> Void)?
    public var onDropURL: ((URL, String?, CGPoint) -> Void)?
    public var onDropPDFFileURL: ((URL) -> Void)?

    private static let supportedTypeIdentifiers: [String] = [
        UTType.pdf.identifier,
        UTType.image.identifier,
        UTType.url.identifier,
        UTType.plainText.identifier
    ]

    public override init() {
        super.init()
    }

    public func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        session.hasItemsConforming(toTypeIdentifiers: Self.supportedTypeIdentifiers)
    }

    public func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        if let view = interaction.view {
            onHoverLocationChanged?(session.location(in: view))
        }
        return UIDropProposal(operation: .copy)
    }

    public func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
        onHoverLocationChanged?(nil)
    }

    public func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
        onHoverLocationChanged?(nil)
    }

    public func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        onHoverLocationChanged?(nil)
        guard let view = interaction.view else { return }

        let dropPointInViewport = session.location(in: view)
        let basePagePoint = convertViewportPointToPage?(dropPointInViewport) ?? dropPointInViewport

        for (index, item) in session.items.enumerated() {
            let stagger = CGFloat(index) * 26.0
            let targetPoint = CGPoint(x: basePagePoint.x + stagger, y: basePagePoint.y + stagger)
            handleDroppedItemProvider(item.itemProvider, at: targetPoint)
        }
    }

    private func handleDroppedItemProvider(_ provider: NSItemProvider, at targetPoint: CGPoint) {
        // 1. PDF Document (must copy synchronously out of UIKit's ephemeral file representation before closure returns!)
        if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
            let suggestedName = provider.suggestedName
            provider.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { [weak self] tempURL, _ in
                guard let tempURL else { return }
                guard let persistentTempURL = Self.copyDroppedFileToTemp(from: tempURL, suggestedName: suggestedName, fallbackExtension: "pdf") else {
                    return
                }
                Task { @MainActor [weak self] in
                    self?.onDropPDFFileURL?(persistentTempURL)
                }
            }
            return
        }

        // 2. Image (Photos, Safari, Screenshots, Freeform, Split View)
        if provider.canLoadObject(ofClass: UIImage.self) {
            _ = provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
                guard let image = object as? UIImage else { return }
                Task { @MainActor [weak self] in
                    self?.onDropImage?(image, targetPoint)
                }
            }
            return
        }

        // 3. Web or File URL (Safari address bar, Links, Files)
        if provider.canLoadObject(ofClass: NSURL.self) {
            let suggestedName = provider.suggestedName
            _ = provider.loadObject(ofClass: NSURL.self) { [weak self] object, _ in
                guard let url = (object as? NSURL) as URL? else { return }
                if url.isFileURL, url.pathExtension.lowercased() == "pdf" {
                    guard let copied = Self.copyDroppedFileToTemp(from: url, suggestedName: suggestedName, fallbackExtension: "pdf") else {
                        return
                    }
                    Task { @MainActor [weak self] in
                        self?.onDropPDFFileURL?(copied)
                    }
                    return
                }
                Task { @MainActor [weak self] in
                    self?.onDropURL?(url, suggestedName, targetPoint)
                }
            }
            return
        }

        // 4. Plain Text (Safari selection, Notes, Mail)
        if provider.canLoadObject(ofClass: NSString.self) {
            _ = provider.loadObject(ofClass: NSString.self) { [weak self] object, _ in
                guard let rawText = (object as? NSString) as String? else { return }
                let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                Task { @MainActor [weak self] in
                    if let webURL = Self.parseStandaloneWebURL(from: trimmed) {
                        self?.onDropURL?(webURL, nil, targetPoint)
                    } else {
                        self?.onDropText?(trimmed, targetPoint)
                    }
                }
            }
        }
    }

    private nonisolated static func copyDroppedFileToTemp(
        from sourceURL: URL,
        suggestedName: String?,
        fallbackExtension: String
    ) -> URL? {
        let fm = FileManager.default
        let trimmedSuggested = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawTitle = trimmedSuggested.isEmpty
            ? sourceURL.deletingPathExtension().lastPathComponent
            : trimmedSuggested
        let sanitized = rawTitle
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let baseName = sanitized.isEmpty ? "DroppedDocument" : sanitized
        let ext = sourceURL.pathExtension.isEmpty ? fallbackExtension : sourceURL.pathExtension

        let stagingDir = fm.temporaryDirectory.appendingPathComponent("NoteAppDrops-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let destination = stagingDir.appendingPathComponent("\(baseName).\(ext)", isDirectory: false)
            try fm.copyItem(at: sourceURL, to: destination)
            return destination
        } catch {
            return nil
        }
    }

    private static func parseStandaloneWebURL(from text: String) -> URL? {
        guard !text.contains(" "), !text.contains("\n"),
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }
}

// MARK: - Live Viewport Drop-Target Indicator Reticle

/// Zero-Auto-Layout drop reticle shown over the canvas while dragging images, text, URLs, or PDFs into NoteApp.
public final class CanvasDropTargetIndicatorView: UIView {

    private let ringLayer = CAShapeLayer()
    private let crosshairLayer = CAShapeLayer()
    private let badgeView = UIView()
    private let badgeLabel = UILabel()

    private let reticleSize: CGFloat = 68

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        alpha = 0
        backgroundColor = .clear

        ringLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.12).cgColor
        ringLayer.strokeColor = UIColor.systemBlue.cgColor
        ringLayer.lineWidth = 2.0
        ringLayer.lineDashPattern = [6, 4]
        layer.addSublayer(ringLayer)

        crosshairLayer.strokeColor = UIColor.systemBlue.cgColor
        crosshairLayer.lineWidth = 1.6
        layer.addSublayer(crosshairLayer)

        badgeView.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.94)
        badgeView.layer.cornerRadius = 12
        badgeView.layer.shadowColor = UIColor.black.cgColor
        badgeView.layer.shadowOpacity = 0.18
        badgeView.layer.shadowRadius = 8
        badgeView.layer.shadowOffset = CGSize(width: 0, height: 3)
        addSubview(badgeView)

        badgeLabel.text = "松手插入到此处"
        badgeLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        badgeLabel.textColor = .white
        badgeLabel.textAlignment = .center
        badgeView.addSubview(badgeLabel)
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func update(location: CGPoint?) {
        guard let location else {
            if !isHidden {
                UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState]) {
                    self.alpha = 0
                } completion: { _ in
                    if self.alpha == 0 {
                        self.isHidden = true
                    }
                }
            }
            return
        }

        let boxW: CGFloat = 136
        let boxH: CGFloat = reticleSize + 36
        bounds = CGRect(origin: .zero, size: CGSize(width: boxW, height: boxH))
        center = CGPoint(x: location.x, y: location.y + 12)

        let ringOrigin = CGPoint(x: (boxW - reticleSize) * 0.5, y: 0)
        let ringRect = CGRect(origin: ringOrigin, size: CGSize(width: reticleSize, height: reticleSize))
        ringLayer.path = UIBezierPath(roundedRect: ringRect, cornerRadius: 14).cgPath

        let cx = ringRect.midX
        let cy = ringRect.midY
        let cross = UIBezierPath()
        cross.move(to: CGPoint(x: cx - 9, y: cy))
        cross.addLine(to: CGPoint(x: cx + 9, y: cy))
        cross.move(to: CGPoint(x: cx, y: cy - 9))
        cross.addLine(to: CGPoint(x: cx, y: cy + 9))
        crosshairLayer.path = cross.cgPath

        badgeView.frame = CGRect(x: (boxW - 114) * 0.5, y: reticleSize + 8, width: 114, height: 24)
        badgeLabel.frame = badgeView.bounds

        if isHidden || alpha < 0.99 {
            isHidden = false
            UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState]) {
                self.alpha = 1
            }
        }
    }
}
