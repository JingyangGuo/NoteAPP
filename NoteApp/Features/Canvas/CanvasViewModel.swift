import Foundation
import SwiftUI
import SwiftData
import PencilKit
import Observation

/// Tracks whether the latest user edit occurred on the bottom `PKCanvasView` or top `PageOverlayState`
/// so unified Undo / Redo seamlessly reverses both ink strokes and interactive objects.
public enum CanvasEditSource: Sendable {
    case ink
    case overlay
}

/// Direction used to drive smooth slide-transition animations on horizontal finger page flips.
public enum PageFlipDirection: Sendable {
    case next
    case previous
}

/// Optional auto-rehide timer for Study Tapes in Review Mode (#8 定时自动遮挡/闪烁复习).
public enum TapeAutoRehideDelay: Int, CaseIterable, Identifiable, Sendable {
    case off = 0
    case threeSeconds = 3
    case fiveSeconds = 5
    case eightSeconds = 8

    public var id: Int { rawValue }

    public var shortLabel: String {
        switch self {
        case .off: return "关闭"
        case .threeSeconds: return "3秒"
        case .fiveSeconds: return "5秒"
        case .eightSeconds: return "8秒"
        }
    }

    public var displayName: String {
        switch self {
        case .off: return "不自动盖回"
        case .threeSeconds: return "3 秒后自动遮挡"
        case .fiveSeconds: return "5 秒后自动遮挡"
        case .eightSeconds: return "8 秒后自动遮挡"
        }
    }
}

/// Imperative commands targeting native `PKCanvasView` Lasso / Shape operations (#1 & #4).
public enum CanvasInkCommand: Sendable {
    case copyLassoSelection
    case cutLassoSelection
    case pasteIntoPage
    case recolorStrokes(colorHex: String)
    case snapLastStrokeToShape
}

/// Live telemetry reported by Apple Pencil Pro hover & barrel roll hardware.
public struct PencilTelemetryState: Equatable, Sendable {
    public var isHovering: Bool = false
    public var rollAngleRadians: CGFloat = 0
    public var altitudeAngleRadians: CGFloat = .pi / 2
    public var azimuthAngleRadians: CGFloat = 0
    public var zOffset: CGFloat = 1.0

    public var rollAngleDegrees: Int {
        Int(round(rollAngleRadians * 180.0 / .pi))
    }

    public var altitudeAngleDegrees: Int {
        Int(round(altitudeAngleRadians * 180.0 / .pi))
    }
}

/// Central `@MainActor @Observable` coordinator for a single active `NotePage` in the Hybrid Canvas.
@MainActor
@Observable
public final class CanvasViewModel {

    // MARK: - Active Page Identity

    public private(set) var notebookID: UUID?
    public private(set) var pageID: UUID?
    public private(set) var activePage: NotePage?

    // MARK: - Canvas Mode & Tool Configuration

    public var interactionMode: CanvasInteractionMode = .handwriting
    public var allowsFingerDrawing: Bool = false
    public var showsPencilHoverCursor: Bool = true
    public var currentZoomScale: CGFloat = 1.0
    public var isRulerActive: Bool = false
    public var isZoomLocked: Bool = false
    public var isZoomWindowActive: Bool = false

    // Study Tape tool settings
    public var tapeDrawMode: TapeDrawMode = .straightLine
    public var tapeWidth: Double = 32
    public var tapeColorHex: String = StudyTapeColorPreset.allPresets[0].hex
    public var tapePattern: TapePattern = .diagonalStripes
    public var tapeAutoRehideDelay: TapeAutoRehideDelay = .off

    // Draw & Hold (#1), Laser Pointer (#2), OCR Pen (#15B), and PDF Search Highlights (#11)
    public var isDrawAndHoldEnabled: Bool = true
    public var laserStyle: LaserPointerStyle = .fadingTrail
    public var laserColorHex: String = LaserColorPreset.allPresets[0].hex
    public var ocrPenStatusMessage: String? = nil
    public var searchHighlightPageID: UUID? = nil
    public var activeSearchHighlightRects: [CGRect] = []

    // Active PKTool mirror for Radial Palette & Hover Cursor preview
    public var activeInkColorHex: String = "#1D2433"
    public var activeInkWidth: CGFloat = 4.0
    public var activeHighlighterColorHex: String = "#FDE047"
    public var activeHighlighterWidth: CGFloat = 24.0
    public var isUsingEraser: Bool = false
    public var isUsingLasso: Bool = false
    public var isUsingHighlighter: Bool = false

    // MARK: - Top Layer Overlay State & Selection

    public var overlayState: PageOverlayState = .empty
    public var selectedElementID: UUID?
    public var editingRichTextID: UUID?
    public var telemetry = PencilTelemetryState()

    // MARK: - Undo / Redo & Save Status

    public private(set) var canUndoOverlay: Bool = false
    public private(set) var canRedoOverlay: Bool = false
    public private(set) var canUndoInk: Bool = false
    public private(set) var canRedoInk: Bool = false
    public private(set) var lastSavedAt: Date?
    public var thumbnailRefreshToken: UUID = UUID()

    /// Incremented to tell the UIKit container to fit the page cleanly to the viewport width.
    public var fitToWidthRequestToken: UUID = UUID()
    /// Pending relative zoom step (e.g. Magic Keyboard ⌘+ / ⌘-).
    public var pendingZoomStepRequest: (token: UUID, factor: CGFloat)?
    /// Pending explicit `PKTool` switch triggered from SwiftUI or Radial Palette.
    public var pendingToolRequest: (token: UUID, action: RadialQuickAction)?
    /// Pending favorite pen slot preset switch (#5 快捷笔盒).
    public var pendingFavoritePreset: (token: UUID, preset: PenFavoritePreset)?
    /// Pending native Lasso / Draw & Hold command executed by `HybridCanvasContainerView`.
    public var pendingInkCommand: (token: UUID, command: CanvasInkCommand)?
    /// Requested animated slide direction for the next page switch (G2 翻页动画).
    public var pendingPageFlipDirection: PageFlipDirection?
    /// Reading layout mode (#12 纵向滚动 / #13 双页并排).
    public var readingLayout: CanvasReadingLayout = .singlePageHorizontal
    /// Incremented to trigger undo/redo in the UIKit canvas bridge when the top source is `.ink`.
    public var pendingInkUndoToken: UUID?
    public var pendingInkRedoToken: UUID?

    // MARK: - External Callbacks (Wired by Stage 4 Workspace)

    public var onOpenExternalURL: ((URL) -> Void)?
    public var onNavigateInternalLink: ((InternalPageLink) -> Void)?
    public var onRequestInsertPhoto: (() -> Void)?
    public var onRequestImportPDF: (() -> Void)?
    public var onRequestImportAudio: (() -> Void)?
    public var onRequestEditImage: ((ImageElement) -> Void)?
    public var onRequestEditRichText: ((RichTextElement) -> Void)?
    public var onToastMessage: ((String) -> Void)?

    // MARK: - Private Storage & Undo Stacks

    private let storage: NoteStorageManager
    private var currentDrawing: PKDrawing = PKDrawing()
    private var overlayUndoStack: [PageOverlayState] = []
    private var overlayRedoStack: [PageOverlayState] = []
    private var editUndoOrder: [CanvasEditSource] = []
    private var editRedoOrder: [CanvasEditSource] = []
    private let maxOverlayUndoSteps = 50

    private var drawingSaveTask: Task<Void, Never>?
    private var overlaySaveTask: Task<Void, Never>?
    private var thumbnailTask: Task<Void, Never>?
    private var ocrIndexTask: Task<Void, Never>?
    private var tapeAutoRehideTasks: [UUID: Task<Void, Never>] = [:]
    private var hasUnsavedDrawingChanges: Bool = false
    private var hasUnsavedOverlayChanges: Bool = false
    private var hasPendingThumbnailRefresh: Bool = false

    public init(storage: NoteStorageManager = .shared) {
        self.storage = storage
    }

    // MARK: - Computed Properties

    public var canUndo: Bool {
        canUndoInk || canUndoOverlay
    }

    public var canRedo: Bool {
        canRedoInk || canRedoOverlay
    }

    public var hasAnyStudyTapes: Bool {
        !overlayState.tapes.isEmpty
    }

    public var areAllStudyTapesRevealed: Bool {
        overlayState.areAllTapesRevealed
    }

    public var selectedRichTextElement: RichTextElement? {
        guard let id = editingRichTextID ?? selectedElementID else { return nil }
        return overlayState.textElements.first { $0.id == id }
    }

    public var selectedImageElement: ImageElement? {
        guard let id = selectedElementID else { return nil }
        return overlayState.imageElements.first { $0.id == id }
    }

    // MARK: - Page Loading & Lifecycle

    /// Loads a `NotePage`'s `PKDrawing` and `PageOverlayState` from disk, flushing any pending saves from the previous page first.
    public func loadPage(_ page: NotePage) -> PKDrawing {
        if activePage?.id == page.id, let currentPageID = pageID, currentPageID == page.id {
            return currentDrawing
        }

        flushPendingSavesImmediately()
        cancelAllTapeRehideTasks()
        ocrIndexTask?.cancel()
        ocrIndexTask = nil
        preGestureOverlaySnapshot = nil
        hasUnsavedDrawingChanges = false
        hasUnsavedOverlayChanges = false
        hasPendingThumbnailRefresh = false

        activePage = page
        pageID = page.id
        notebookID = page.notebook?.id

        selectedElementID = nil
        editingRichTextID = nil
        overlayUndoStack.removeAll()
        overlayRedoStack.removeAll()
        editUndoOrder.removeAll()
        editRedoOrder.removeAll()
        canUndoOverlay = false
        canRedoOverlay = false
        canUndoInk = false
        canRedoInk = false

        guard let notebookID = page.notebook?.id else {
            currentDrawing = PKDrawing()
            overlayState = .empty
            return currentDrawing
        }

        currentDrawing = storage.loadDrawing(
            for: page.id,
            in: notebookID,
            fileName: page.drawingFileName
        )
        overlayState = storage.loadOverlayState(
            for: page.id,
            in: notebookID,
            fileName: page.elementsFileName
        )
        return currentDrawing
    }

    /// Immediately persists pending debounced changes (call before page switch or app backgrounding).
    /// Skips redundant disk I/O and thumbnail rasterization when the current page has no unsaved edits.
    public func flushPendingSavesImmediately() {
        drawingSaveTask?.cancel()
        drawingSaveTask = nil
        overlaySaveTask?.cancel()
        overlaySaveTask = nil
        thumbnailTask?.cancel()
        thumbnailTask = nil

        guard hasUnsavedDrawingChanges || hasUnsavedOverlayChanges || hasPendingThumbnailRefresh else { return }
        guard let page = activePage, let notebookID else { return }

        let drawingCopy = currentDrawing
        let overlayCopy = overlayState
        let pageID = page.id
        let drawingFile = page.drawingFileName
        let elementsFile = page.elementsFileName

        if hasUnsavedDrawingChanges {
            try? storage.saveDrawing(drawingCopy, for: pageID, in: notebookID, fileName: drawingFile)
            hasUnsavedDrawingChanges = false
        }
        if hasUnsavedOverlayChanges {
            try? storage.saveOverlayState(overlayCopy, for: pageID, in: notebookID, fileName: elementsFile)
            storage.cleanupUnusedMediaFiles(for: pageID, in: notebookID, keeping: overlayCopy.referencedMediaFileNames)
            hasUnsavedOverlayChanges = false
        }
        let now = Date()
        page.updatedAt = now
        page.notebook?.updatedAt = now
        storage.invalidateThumbnailCache(
            for: pageID,
            in: notebookID,
            fileName: page.thumbnailFileName,
            removeDiskFile: false
        )
        PageThumbnailGenerator.generateAndSaveThumbnail(
            for: page,
            drawing: drawingCopy,
            overlayState: overlayCopy,
            storage: storage
        )
        hasPendingThumbnailRefresh = false
        thumbnailRefreshToken = UUID()
        lastSavedAt = now
    }

    /// Cancels all background debounce/OCR/auto-rehide tasks cleanly on workspace teardown.
    public func cancelAllPendingTasks() {
        drawingSaveTask?.cancel()
        drawingSaveTask = nil
        overlaySaveTask?.cancel()
        overlaySaveTask = nil
        thumbnailTask?.cancel()
        thumbnailTask = nil
        ocrIndexTask?.cancel()
        ocrIndexTask = nil
        cancelAllTapeRehideTasks()
    }

    // MARK: - Ink Synchronization

    public func handleInkDrawingChanged(
        _ newDrawing: PKDrawing,
        canUndo: Bool,
        canRedo: Bool,
        recordUndoEntry: Bool = true
    ) {
        currentDrawing = newDrawing
        canUndoInk = canUndo
        canRedoInk = canRedo
        hasUnsavedDrawingChanges = true
        hasPendingThumbnailRefresh = true
        if recordUndoEntry {
            editUndoOrder.append(.ink)
            editRedoOrder.removeAll()
        }
        scheduleDrawingSave()
    }

    public func updateInkUndoState(canUndo: Bool, canRedo: Bool) {
        canUndoInk = canUndo
        canRedoInk = canRedo
    }

    // MARK: - Overlay Mutations (with Snapshot Undo/Redo)

    public func commitOverlayMutation(
        recordUndo: Bool = true,
        _ mutate: (inout PageOverlayState) -> Void
    ) {
        let previousState = overlayState
        var updated = overlayState
        mutate(&updated)
        guard updated != previousState else { return }

        if recordUndo {
            overlayUndoStack.append(previousState)
            if overlayUndoStack.count > maxOverlayUndoSteps {
                overlayUndoStack.removeFirst()
            }
            overlayRedoStack.removeAll()
            editUndoOrder.append(.overlay)
            editRedoOrder.removeAll()
            syncOverlayUndoFlags()
        }

        overlayState = updated
        hasUnsavedOverlayChanges = true
        hasPendingThumbnailRefresh = true
        scheduleOverlaySave()
    }

    /// Replaces the overlay state without pushing a new undo frame (used during live drag/pinch frames).
    /// Call `beginContinuousOverlayEdit()` before a gesture starts to snapshot the pre-gesture state once.
    private var preGestureOverlaySnapshot: PageOverlayState?

    public func beginContinuousOverlayEdit() {
        preGestureOverlaySnapshot = overlayState
    }

    public func applyLiveOverlayUpdate(_ mutate: (inout PageOverlayState) -> Void) {
        var updated = overlayState
        mutate(&updated)
        overlayState = updated
    }

    public func endContinuousOverlayEdit() {
        defer { preGestureOverlaySnapshot = nil }
        guard let initial = preGestureOverlaySnapshot, initial != overlayState else { return }
        overlayUndoStack.append(initial)
        if overlayUndoStack.count > maxOverlayUndoSteps {
            overlayUndoStack.removeFirst()
        }
        overlayRedoStack.removeAll()
        editUndoOrder.append(.overlay)
        editRedoOrder.removeAll()
        syncOverlayUndoFlags()
        hasUnsavedOverlayChanges = true
        hasPendingThumbnailRefresh = true
        scheduleOverlaySave()
    }

    // MARK: - Study Tape High-Level Operations

    @discardableResult
    public func addStudyTape(points: [TapeControlPoint]) -> StudyTapeItem {
        let item = StudyTapeItem(
            mode: tapeDrawMode,
            points: points,
            width: tapeWidth,
            colorHex: tapeColorHex,
            pattern: tapePattern,
            isRevealed: false,
            zIndex: overlayState.nextZIndex()
        )
        commitOverlayMutation { state in
            state.tapes.append(item)
        }
        return item
    }

    @discardableResult
    public func toggleStudyTape(id: UUID) -> Bool? {
        var newValue: Bool?
        commitOverlayMutation(recordUndo: false) { state in
            newValue = state.toggleTape(id: id)
        }
        if newValue == true {
            scheduleAutoRehideIfNeeded(for: id)
        } else {
            tapeAutoRehideTasks[id]?.cancel()
            tapeAutoRehideTasks.removeValue(forKey: id)
        }
        return newValue
    }

    public func setAllStudyTapesRevealed(_ revealed: Bool) {
        guard !overlayState.tapes.isEmpty else { return }
        cancelAllTapeRehideTasks()
        commitOverlayMutation(recordUndo: false) { state in
            state.setAllTapesRevealed(revealed)
        }
        if revealed && tapeAutoRehideDelay != .off {
            for tape in overlayState.tapes {
                scheduleAutoRehideIfNeeded(for: tape.id)
            }
        }
    }

    private func scheduleAutoRehideIfNeeded(for tapeID: UUID) {
        tapeAutoRehideTasks[tapeID]?.cancel()
        let delaySeconds = tapeAutoRehideDelay.rawValue
        guard delaySeconds > 0 else { return }

        tapeAutoRehideTasks[tapeID] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, let self else { return }
            self.commitOverlayMutation(recordUndo: false) { state in
                if let idx = state.tapes.firstIndex(where: { $0.id == tapeID }), state.tapes[idx].isRevealed {
                    state.tapes[idx].isRevealed = false
                }
            }
            self.tapeAutoRehideTasks.removeValue(forKey: tapeID)
            HapticFeedbackEngine.shared.studyTapeToggled(isRevealed: false, at: .zero)
        }
    }

    private func cancelAllTapeRehideTasks() {
        for task in tapeAutoRehideTasks.values { task.cancel() }
        tapeAutoRehideTasks.removeAll()
    }

    /// Converts all PencilKit `.marker` highlighter strokes on the current page into fitted Study Tapes (#7A).
    @discardableResult
    public func convertHighlighterStrokesToStudyTapes() -> Int {
        let markerStrokes = currentDrawing.strokes.filter { $0.ink.inkType == .marker }
        guard !markerStrokes.isEmpty else {
            onToastMessage?("当前页未检测到荧光笔高亮笔迹")
            return 0
        }

        var generatedTapes: [StudyTapeItem] = []
        var nextZ = overlayState.nextZIndex()

        for stroke in markerStrokes {
            let path = stroke.path
            guard path.count >= 2 else { continue }
            let transform = stroke.transform
            let strideStep = max(1, path.count / 24)

            var controlPoints: [TapeControlPoint] = []
            var totalWidth: Double = 0
            var idx = 0
            while idx < path.count {
                let pt = path[idx]
                controlPoints.append(TapeControlPoint(pt.location.applying(transform)))
                totalWidth += Double(max(pt.size.width, pt.size.height))
                idx += strideStep
            }
            if path.count > 0 {
                let last = path[path.count - 1]
                let lastLoc = last.location.applying(transform)
                if controlPoints.last?.cgPoint != lastLoc {
                    controlPoints.append(TapeControlPoint(lastLoc))
                    totalWidth += Double(max(last.size.width, last.size.height))
                }
            }

            guard controlPoints.count >= 2 else { continue }
            let avgW = totalWidth / Double(max(1, controlPoints.count))
            let tapeItem = StudyTapeItem(
                mode: controlPoints.count <= 3 ? .straightLine : .freehand,
                points: controlPoints,
                width: max(22, min(80, avgW * 1.15)),
                colorHex: tapeColorHex,
                pattern: tapePattern,
                isRevealed: false,
                zIndex: nextZ
            )
            generatedTapes.append(tapeItem)
            nextZ += 1
        }

        guard !generatedTapes.isEmpty else { return 0 }
        commitOverlayMutation { state in
            state.tapes.append(contentsOf: generatedTapes)
        }
        HapticFeedbackEngine.shared.tapePathCompleted(at: .zero)
        onToastMessage?("已将 \(generatedTapes.count) 处荧光笔高亮自动转为学习胶带")
        return generatedTapes.count
    }

    /// Automatically covers the selected Rich Text box (or all Rich Text boxes) with opaque Study Tapes (#7B).
    @discardableResult
    public func coverRichTextWithStudyTapes() -> Int {
        let targets: [RichTextElement]
        if let selectedID = selectedElementID,
           let selectedText = overlayState.textElements.first(where: { $0.id == selectedID }) {
            targets = [selectedText]
        } else {
            targets = overlayState.textElements
        }

        guard !targets.isEmpty else {
            onToastMessage?("当前页暂无可覆盖的富文本框")
            return 0
        }

        var created: [StudyTapeItem] = []
        var nextZ = overlayState.nextZIndex()

        for text in targets {
            let rect = text.transform.unrotatedFrame
            let start = CGPoint(x: rect.minX + 6, y: rect.midY)
            let end = CGPoint(x: rect.maxX - 6, y: rect.midY)
            let tape = StudyTapeItem(
                mode: .straightLine,
                points: [TapeControlPoint(start), TapeControlPoint(end)],
                width: max(28, min(115, Double(rect.height))),
                colorHex: tapeColorHex,
                pattern: tapePattern,
                isRevealed: false,
                zIndex: nextZ
            )
            created.append(tape)
            nextZ += 1
        }

        commitOverlayMutation { state in
            state.tapes.append(contentsOf: created)
        }
        HapticFeedbackEngine.shared.tapePathCompleted(at: .zero)
        onToastMessage?("已用学习胶带自动覆盖 \(created.count) 个富文本框")
        return created.count
    }

    public func toggleAllStudyTapes() {
        setAllStudyTapesRevealed(!areAllStudyTapesRevealed)
    }

    // MARK: - Rich Media Creation Helpers (Used by Stage 3 & Stage 4)

    @discardableResult
    public func createRichTextElement(at center: CGPoint, initialText: String = "") -> RichTextElement {
        let isDarkPaper = activePage?.paperColor.isDark == true && activePage?.hasPDFBackground != true
        let defaultColor: UIColor = isDarkPaper ? .white : UIColor(hex: "#1C2029")
        let attributed = RichTextElement.defaultAttributedString(
            text: initialText,
            fontSize: 18,
            textColor: defaultColor
        )
        let element = RichTextElement(
            transform: ElementTransform(center: center, size: CGSize(width: 280, height: 110)),
            attributedTextData: RichTextElement.encodeAttributedString(attributed),
            plainTextPreview: initialText,
            backgroundColorHex: isDarkPaper ? "#262A34" : "#FFFFFF",
            borderColorHex: "#CBD5E1",
            cornerRadius: 10,
            padding: 12,
            zIndex: overlayState.nextZIndex()
        )
        commitOverlayMutation { state in
            state.textElements.append(element)
        }
        selectedElementID = element.id
        editingRichTextID = element.id
        return element
    }

    @discardableResult
    public func createRichTextWithHyperlink(
        at center: CGPoint,
        url: URL,
        title: String? = nil
    ) -> RichTextElement {
        let isDarkPaper = activePage?.paperColor.isDark == true && activePage?.hasPDFBackground != true
        let displayTitle: String = {
            let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { return trimmed }
            return url.host ?? url.absoluteString
        }()

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        let attributed = NSAttributedString(
            string: displayTitle,
            attributes: [
                .font: UIFont.systemFont(ofSize: 17, weight: .medium),
                .foregroundColor: UIColor.systemBlue,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .link: url,
                .paragraphStyle: paragraph
            ]
        )

        let measured = attributed.boundingRect(
            with: CGSize(width: 300, height: 180),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        let boxSize = CGSize(
            width: max(180, min(360, ceil(measured.width) + 36)),
            height: max(56, min(200, ceil(measured.height) + 28))
        )

        let element = RichTextElement(
            transform: ElementTransform(center: center, size: boxSize),
            attributedTextData: RichTextElement.encodeAttributedString(attributed),
            plainTextPreview: displayTitle,
            backgroundColorHex: isDarkPaper ? "#262A34" : "#FFFFFF",
            borderColorHex: "#93C5FD",
            cornerRadius: 10,
            padding: 12,
            zIndex: overlayState.nextZIndex()
        )
        commitOverlayMutation { state in
            state.textElements.append(element)
        }
        selectedElementID = element.id
        editingRichTextID = nil
        return element
    }

    @discardableResult
    public func addImageElement(
        mediaFileName: String,
        naturalSize: CGSize,
        center: CGPoint
    ) -> ImageElement {
        let maxInitialSide: CGFloat = 320
        let ratio = min(1.0, maxInitialSide / max(1, max(naturalSize.width, naturalSize.height)))
        let displaySize = CGSize(
            width: max(80, round(naturalSize.width * ratio)),
            height: max(80, round(naturalSize.height * ratio))
        )
        let element = ImageElement(
            mediaFileName: mediaFileName,
            transform: ElementTransform(center: center, size: displaySize),
            cropRectNormalized: .unit,
            cornerRadius: 10,
            showsShadow: true,
            zIndex: overlayState.nextZIndex()
        )
        commitOverlayMutation { state in
            state.imageElements.append(element)
        }
        selectedElementID = element.id
        interactionMode = .objectSelect
        return element
    }

    @discardableResult
    public func addAudioElement(
        mediaFileName: String,
        title: String,
        durationSeconds: Double,
        center: CGPoint,
        markers: [AudioTimestampMarker]? = nil
    ) -> AudioElement {
        let element = AudioElement(
            mediaFileName: mediaFileName,
            title: title,
            durationSeconds: durationSeconds,
            transform: ElementTransform(center: center, size: CGSize(width: 290, height: 76)),
            accentColorHex: "#2B59C3",
            markers: markers,
            zIndex: overlayState.nextZIndex()
        )
        commitOverlayMutation { state in
            state.audioElements.append(element)
        }
        selectedElementID = element.id
        interactionMode = .objectSelect
        return element
    }

    // MARK: - Layer Ordering & Element Deletion

    public func bringElementToFront(_ id: UUID) {
        commitOverlayMutation { $0.bringToFront(id: id) }
    }

    public func sendElementToBack(_ id: UUID) {
        commitOverlayMutation { $0.sendToBack(id: id) }
    }

    public func bringElementForward(_ id: UUID) {
        commitOverlayMutation { $0.bringForward(id: id) }
    }

    public func sendElementBackward(_ id: UUID) {
        commitOverlayMutation { $0.sendBackward(id: id) }
    }

    public func deleteElement(_ id: UUID) {
        commitOverlayMutation { state in
            state.removeElement(id: id)
        }
        if selectedElementID == id { selectedElementID = nil }
        if editingRichTextID == id { editingRichTextID = nil }
    }

    // MARK: - Cross-Page Copy / Paste & Ink Commands (#1 & #4)

    public func triggerInkCommand(_ command: CanvasInkCommand) {
        pendingInkCommand = (UUID(), command)
    }

    public func copyOverlayElementToClipboard(id: UUID) {
        if let tape = overlayState.tapes.first(where: { $0.id == id }) {
            CanvasClipboardManager.shared.copyStudyTape(tape)
            onToastMessage?("已复制学习胶带（可切换页面后粘贴）")
        } else if let text = overlayState.textElements.first(where: { $0.id == id }) {
            CanvasClipboardManager.shared.copyRichText(text)
            onToastMessage?("已复制富文本框（可切换页面后粘贴）")
        } else if let img = overlayState.imageElements.first(where: { $0.id == id }),
                  let notebookID, let pageID {
            CanvasClipboardManager.shared.copyImage(img, fromNotebookID: notebookID, pageID: pageID)
            onToastMessage?("已复制图片（可切换页面后粘贴）")
        }
    }

    /// Unified keyboard/command copy: copies selected overlay object if any, else active Lasso/page ink.
    public func copySelectionOrInk() {
        if let selectedID = selectedElementID {
            copyOverlayElementToClipboard(id: selectedID)
            HapticFeedbackEngine.shared.toolSelected()
        } else {
            triggerInkCommand(.copyLassoSelection)
        }
    }

    /// Unified keyboard/command cut: cuts selected overlay object if any, else active Lasso ink.
    public func cutSelectionOrInk() {
        if let selectedID = selectedElementID {
            copyOverlayElementToClipboard(id: selectedID)
            deleteElement(selectedID)
            HapticFeedbackEngine.shared.toolSelected()
        } else {
            triggerInkCommand(.cutLassoSelection)
        }
    }

    public func deleteSelectedElementIfAny() {
        guard let selectedID = selectedElementID else { return }
        deleteElement(selectedID)
        HapticFeedbackEngine.shared.toolSelected()
        onToastMessage?("已删除选中对象")
    }

    @discardableResult
    public func pasteOverlayClipboardIfAvailable(at center: CGPoint) -> Bool {
        guard let payload = CanvasClipboardManager.shared.payload else { return false }
        switch payload {
        case .pkDrawingData:
            return false

        case .studyTape(var tape):
            let bounds = tape.boundingRect
            tape.id = UUID()
            tape.translate(dx: Double(center.x - bounds.midX), dy: Double(center.y - bounds.midY))
            tape.zIndex = overlayState.nextZIndex()
            commitOverlayMutation { $0.tapes.append(tape) }
            selectedElementID = tape.id
            onToastMessage?("已粘贴学习胶带")
            return true

        case .richText(var text):
            text.id = UUID()
            text.transform.center = CodablePoint(center)
            text.zIndex = overlayState.nextZIndex()
            commitOverlayMutation { $0.textElements.append(text) }
            selectedElementID = text.id
            onToastMessage?("已粘贴富文本框")
            return true

        case .image(var img, let srcNotebookID, let srcPageID):
            guard let targetNotebookID = notebookID, let targetPageID = pageID else { return false }
            if let sourceUIImage = storage.loadImage(fileName: img.mediaFileName, for: srcPageID, in: srcNotebookID),
               let newFileName = try? storage.saveImage(sourceUIImage, preserveAlpha: img.mediaFileName.hasSuffix(".png"), for: targetPageID, in: targetNotebookID) {
                img.id = UUID()
                img.mediaFileName = newFileName
                img.transform.center = CodablePoint(center)
                img.zIndex = overlayState.nextZIndex()
                commitOverlayMutation { $0.imageElements.append(img) }
                selectedElementID = img.id
                onToastMessage?("已粘贴图片")
                return true
            }
            return false
        }
    }

    // MARK: - Unified Undo / Redo

    public func performUndo() {
        while let preferredSource = editUndoOrder.popLast() {
            switch preferredSource {
            case .overlay:
                if performOverlayUndo() {
                    editRedoOrder.append(.overlay)
                    return
                }
            case .ink:
                if canUndoInk {
                    pendingInkUndoToken = UUID()
                    editRedoOrder.append(.ink)
                    return
                }
            }
        }

        if canUndoInk {
            pendingInkUndoToken = UUID()
            editRedoOrder.append(.ink)
        } else if performOverlayUndo() {
            editRedoOrder.append(.overlay)
        }
    }

    public func performRedo() {
        while let preferredSource = editRedoOrder.popLast() {
            switch preferredSource {
            case .overlay:
                if performOverlayRedo() {
                    editUndoOrder.append(.overlay)
                    return
                }
            case .ink:
                if canRedoInk {
                    pendingInkRedoToken = UUID()
                    editUndoOrder.append(.ink)
                    return
                }
            }
        }

        if canRedoInk {
            pendingInkRedoToken = UUID()
            editUndoOrder.append(.ink)
        } else if performOverlayRedo() {
            editUndoOrder.append(.overlay)
        }
    }

    @discardableResult
    private func performOverlayUndo() -> Bool {
        guard let previous = overlayUndoStack.popLast() else { return false }
        overlayRedoStack.append(overlayState)
        overlayState = previous
        hasUnsavedOverlayChanges = true
        hasPendingThumbnailRefresh = true
        syncOverlayUndoFlags()
        scheduleOverlaySave()
        return true
    }

    @discardableResult
    private func performOverlayRedo() -> Bool {
        guard let next = overlayRedoStack.popLast() else { return false }
        overlayUndoStack.append(overlayState)
        overlayState = next
        hasUnsavedOverlayChanges = true
        hasPendingThumbnailRefresh = true
        syncOverlayUndoFlags()
        scheduleOverlaySave()
        return true
    }

    private func syncOverlayUndoFlags() {
        canUndoOverlay = !overlayUndoStack.isEmpty
        canRedoOverlay = !overlayRedoStack.isEmpty
    }

    // MARK: - Radial Quick Actions (Apple Pencil Pro Squeeze)

    public func applyRadialAction(_ action: RadialQuickAction) {
        switch action {
        case .pen:
            interactionMode = .handwriting
            isUsingEraser = false
            isUsingLasso = false
            isUsingHighlighter = false
            pendingToolRequest = (UUID(), .pen)

        case .highlighter:
            interactionMode = .handwriting
            isUsingEraser = false
            isUsingLasso = false
            isUsingHighlighter = true
            pendingToolRequest = (UUID(), .highlighter)

        case .studyTape:
            interactionMode = .studyTape
            selectedElementID = nil
            editingRichTextID = nil

        case .eraser:
            interactionMode = .handwriting
            isUsingEraser = true
            isUsingLasso = false
            isUsingHighlighter = false
            pendingToolRequest = (UUID(), .eraser)

        case .lasso:
            interactionMode = .handwriting
            isUsingEraser = false
            isUsingLasso = true
            isUsingHighlighter = false
            pendingToolRequest = (UUID(), .lasso)

        case .richText:
            interactionMode = .richText
            selectedElementID = nil

        case .objectSelect:
            interactionMode = .objectSelect
            editingRichTextID = nil

        case .undo:
            performUndo()
        }
    }

    public func applyFavoritePenPreset(_ preset: PenFavoritePreset) {
        interactionMode = .handwriting
        isUsingEraser = false
        isUsingLasso = false
        isUsingHighlighter = (preset.inkKind == .marker)
        if preset.inkKind == .marker {
            activeHighlighterColorHex = preset.colorHex
            activeHighlighterWidth = CGFloat(preset.width)
        } else {
            activeInkColorHex = preset.colorHex
            activeInkWidth = CGFloat(preset.width)
        }
        PenFavoritesStore.shared.activePresetID = preset.id
        pendingFavoritePreset = (UUID(), preset)
    }

    public func clearSearchHighlights() {
        searchHighlightPageID = nil
        activeSearchHighlightRects = []
    }

    public func requestFitToWidth() {
        fitToWidthRequestToken = UUID()
    }

    public func requestZoomStep(factor: CGFloat) {
        pendingZoomStepRequest = (UUID(), factor)
    }

    public func toggleRuler() {
        if !isRulerActive && interactionMode != .handwriting {
            interactionMode = .handwriting
            selectedElementID = nil
            editingRichTextID = nil
        }
        isRulerActive.toggle()
        HapticFeedbackEngine.shared.toolSelected()
        onToastMessage?(isRulerActive ? "已开启 PencilKit 标尺（双指可旋转角度）" : "已关闭标尺")
    }

    public func toggleZoomLock() {
        isZoomLocked.toggle()
        HapticFeedbackEngine.shared.toolSelected()
        onToastMessage?(isZoomLocked ? "已锁定缩放与防误触翻页" : "已解锁画布缩放")
    }

    public func toggleZoomWindow() {
        if !isZoomWindowActive {
            interactionMode = .handwriting
            selectedElementID = nil
            editingRichTextID = nil
        }
        isZoomWindowActive.toggle()
        HapticFeedbackEngine.shared.toolSelected()
        onToastMessage?(isZoomWindowActive ? "已开启放大书写框（支持自动前进与换行）" : "已关闭放大书写框")
    }

    // MARK: - Debounced Disk Persistence & Thumbnail Regeneration

    private func scheduleDrawingSave() {
        guard let page = activePage, let notebookID else { return }
        let pageID = page.id
        let drawingFile = page.drawingFileName
        let drawingData = currentDrawing.dataRepresentation()
        let storageRef = storage

        drawingSaveTask?.cancel()
        drawingSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self else { return }

            await Task.detached(priority: .utility) {
                try? storageRef.saveDrawingData(drawingData, for: pageID, in: notebookID, fileName: drawingFile)
            }.value

            guard !Task.isCancelled else { return }
            self.hasUnsavedDrawingChanges = false
            page.updatedAt = Date()
            page.notebook?.updatedAt = Date()
            self.lastSavedAt = Date()
            self.scheduleThumbnailRefresh()
            self.scheduleBackgroundOCRIndex(for: page)
        }
    }

    private func scheduleBackgroundOCRIndex(for page: NotePage) {
        let drawingSnapshot = currentDrawing
        ocrIndexTask?.cancel()
        if drawingSnapshot.strokes.isEmpty {
            if !page.recognizedTextIndex.isEmpty {
                page.recognizedTextIndex = ""
            }
            return
        }
        ocrIndexTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, self != nil else { return }
            let recognized = await HandwritingOCRService.recognizeText(from: drawingSnapshot)
            guard !Task.isCancelled, self != nil else { return }
            if page.recognizedTextIndex != recognized {
                page.recognizedTextIndex = recognized
            }
        }
    }

    private func scheduleOverlaySave() {
        guard let page = activePage, let notebookID else { return }
        let pageID = page.id
        let elementsFile = page.elementsFileName
        let overlayCopy = overlayState
        let storageRef = storage

        overlaySaveTask?.cancel()
        overlaySaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }

            await Task.detached(priority: .utility) {
                try? storageRef.saveOverlayState(overlayCopy, for: pageID, in: notebookID, fileName: elementsFile)
                storageRef.cleanupUnusedMediaFiles(
                    for: pageID,
                    in: notebookID,
                    keeping: overlayCopy.referencedMediaFileNames
                )
            }.value

            guard !Task.isCancelled else { return }
            self.hasUnsavedOverlayChanges = false
            page.updatedAt = Date()
            page.notebook?.updatedAt = Date()
            self.lastSavedAt = Date()
            self.scheduleThumbnailRefresh()
        }
    }

    private func scheduleThumbnailRefresh() {
        guard let page = activePage,
              let snapshot = PageThumbnailSnapshot(page: page) else { return }
        let drawingCopy = currentDrawing
        let overlayCopy = overlayState
        let storageRef = storage

        hasPendingThumbnailRefresh = true
        thumbnailTask?.cancel()
        thumbnailTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }

            await Task.detached(priority: .utility) {
                let image = PageThumbnailGenerator.compositeThumbnail(
                    snapshot: snapshot,
                    drawing: drawingCopy,
                    overlayState: overlayCopy,
                    storage: storageRef
                )
                // Invalidate high-res RAM buckets right before saving so concurrent readers never hit stale disk thumb mid-composite.
                storageRef.invalidateThumbnailCache(
                    for: snapshot.pageID,
                    in: snapshot.notebookID,
                    fileName: snapshot.thumbnailFileName,
                    removeDiskFile: false
                )
                try? storageRef.saveThumbnail(
                    image,
                    for: snapshot.pageID,
                    in: snapshot.notebookID,
                    fileName: snapshot.thumbnailFileName
                )
            }.value

            guard !Task.isCancelled else { return }
            self.hasPendingThumbnailRefresh = false
            self.thumbnailRefreshToken = UUID()
        }
    }
}
