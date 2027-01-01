import UIKit

/// Scribble-to-Text smart handwriting recognition pen overlay (#15B 便签式手写识别笔).
/// Captures temporary blue-ink handwriting strokes; after a 0.95s pause, runs on-device Apple Vision OCR
/// (Simplified Chinese + English) and delivers the recognized text & exact writing bounding box so
/// it seamlessly turns into a neat editable `RichTextElement` right where the user wrote!
public final class ScribbleToTextOverlayView: UIView {

    public var allowsFingerDrawing: Bool = false
    /// Called automatically after the user pauses writing (~0.95s) with recognized text & bounding box.
    public var onRecognizedText: ((String, CGRect) -> Void)?
    /// Called whenever live recognition status changes (e.g., `"正在识别手写…"`).
    public var onStatusChanged: ((String?) -> Void)?

    private var completedStrokes: [[CGPoint]] = []
    private var activeStroke: [CGPoint] = []
    private var isDrawing: Bool = false
    private var recognitionTask: Task<Void, Never>?
    private var recognitionGeneration: Int = 0

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isMultipleTouchEnabled = true
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            clearPendingStrokes()
        }
    }

    public func clearPendingStrokes() {
        recognitionGeneration += 1
        recognitionTask?.cancel()
        recognitionTask = nil
        completedStrokes.removeAll()
        activeStroke.removeAll()
        isDrawing = false
        onStatusChanged?(nil)
        setNeedsDisplay()
    }

    // MARK: - Touch Handling

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if (event?.allTouches?.count ?? touches.count) >= 2 {
            activeStroke.removeAll()
            isDrawing = false
            setNeedsDisplay()
            if !completedStrokes.isEmpty {
                scheduleRecognitionAfterPause()
            } else {
                onStatusChanged?(nil)
            }
            return
        }
        guard let touch = touches.first else { return }
        if !allowsFingerDrawing && touch.type != .pencil {
            return
        }

        recognitionGeneration += 1
        recognitionTask?.cancel()
        recognitionTask = nil
        isDrawing = true
        activeStroke = [touch.preciseLocation(in: self)]
        setNeedsDisplay()
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if (event?.allTouches?.count ?? touches.count) >= 2 {
            activeStroke.removeAll()
            isDrawing = false
            setNeedsDisplay()
            if !completedStrokes.isEmpty {
                scheduleRecognitionAfterPause()
            } else {
                onStatusChanged?(nil)
            }
            return
        }
        guard isDrawing, let touch = touches.first else { return }
        if let coalesced = event?.coalescedTouches(for: touch), !coalesced.isEmpty {
            for sample in coalesced {
                activeStroke.append(sample.preciseLocation(in: self))
            }
        } else {
            activeStroke.append(touch.preciseLocation(in: self))
        }
        setNeedsDisplay()
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isDrawing else { return }
        isDrawing = false
        if !activeStroke.isEmpty {
            completedStrokes.append(activeStroke)
            activeStroke.removeAll()
        }
        setNeedsDisplay()
        scheduleRecognitionAfterPause()
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        isDrawing = false
        activeStroke.removeAll()
        setNeedsDisplay()
        if !completedStrokes.isEmpty {
            scheduleRecognitionAfterPause()
        } else {
            onStatusChanged?(nil)
        }
    }

    // MARK: - Debounced Offline Vision OCR

    private func scheduleRecognitionAfterPause() {
        let snapshotStrokes = completedStrokes
        guard !snapshotStrokes.isEmpty else {
            onStatusChanged?(nil)
            return
        }

        recognitionGeneration += 1
        let expectedGen = recognitionGeneration
        recognitionTask?.cancel()
        onStatusChanged?("停笔自动识别中…")

        recognitionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(950))
            guard !Task.isCancelled, let self else { return }

            let result = await HandwritingOCRService.recognizeScribbleStrokes(snapshotStrokes)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard !Task.isCancelled,
                      self.recognitionGeneration == expectedGen,
                      !self.isDrawing else { return }

                self.completedStrokes.removeAll()
                self.activeStroke.removeAll()
                self.setNeedsDisplay()
                self.onStatusChanged?(nil)

                if !result.text.isEmpty {
                    HapticFeedbackEngine.shared.tapePathCompleted(at: CGPoint(x: result.boundingRect.midX, y: result.boundingRect.midY))
                    self.onRecognizedText?(result.text, result.boundingRect)
                }
            }
        }
    }

    // MARK: - Live Temporary Blue-Ink Render

    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let allStrokes = completedStrokes + (activeStroke.isEmpty ? [] : [activeStroke])
        guard !allStrokes.isEmpty else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }

        ctx.setStrokeColor(UIColor.systemTeal.cgColor)
        ctx.setLineWidth(3.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        for stroke in allStrokes where !stroke.isEmpty {
            if stroke.count == 1 {
                let p = stroke[0]
                ctx.setFillColor(UIColor.systemTeal.cgColor)
                ctx.fillEllipse(in: CGRect(x: p.x - 1.8, y: p.y - 1.8, width: 3.6, height: 3.6))
            } else {
                ctx.move(to: stroke[0])
                for pt in stroke.dropFirst() {
                    ctx.addLine(to: pt)
                }
                ctx.strokePath()
            }
        }
    }
}
