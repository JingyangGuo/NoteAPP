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

    // Study Tape tool settings
    public var tapeDrawMode: TapeDrawMode = .straightLine
    public var tapeWidth: Double = 32
    public var tapeColorHex: String = StudyTapeColorPreset.allPresets[0].hex
    public var tapePattern: TapePattern = .diagonalStripes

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
    /// Pending explicit `PKTool` switch triggered from SwiftUI or Radial Palette.
    public var pendingToolRequest: (token: UUID, action: RadialQuickAction)?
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

    public init(storage: NoteStorageManager = .shared) {
        self.storage = storage
    }

    // MARK: - Computed Properties

    public var canUndo: Bool {
        !editUndoOrder.isEmpty || canUndoInk || canUndoOverlay
    }

    public var canRedo: Bool {
        !editRedoOrder.isEmpty || canRedoInk || canRedoOverlay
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
    public func flushPendingSavesImmediately() {
        drawingSaveTask?.cancel()
        overlaySaveTask?.cancel()
        thumbnailTask?.cancel()

        guard let page = activePage, let notebookID else { return }

        let drawingCopy = currentDrawing
        let overlayCopy = overlayState
        let pageID = page.id
        let drawingFile = page.drawingFileName
        let elementsFile = page.elementsFileName

        try? storage.saveDrawing(drawingCopy, for: pageID, in: notebookID, fileName: drawingFile)
        try? storage.saveOverlayState(overlayCopy, for: pageID, in: notebookID, fileName: elementsFile)
        storage.cleanupUnusedMediaFiles(for: pageID, in: notebookID, keeping: overlayCopy.referencedMediaFileNames)
        PageThumbnailGenerator.generateAndSaveThumbnail(
            for: page,
            drawing: drawingCopy,
            overlayState: overlayCopy,
            storage: storage
        )
        thumbnailRefreshToken = UUID()
        lastSavedAt = Date()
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
        return newValue
    }

    public func setAllStudyTapesRevealed(_ revealed: Bool) {
        guard !overlayState.tapes.isEmpty else { return }
        commitOverlayMutation(recordUndo: false) { state in
            state.setAllTapesRevealed(revealed)
        }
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
        center: CGPoint
    ) -> AudioElement {
        let element = AudioElement(
            mediaFileName: mediaFileName,
            title: title,
            durationSeconds: durationSeconds,
            transform: ElementTransform(center: center, size: CGSize(width: 290, height: 76)),
            accentColorHex: "#2B59C3",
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

    // MARK: - Unified Undo / Redo

    public func performUndo() {
        let preferredSource = editUndoOrder.popLast()

        switch preferredSource {
        case .overlay:
            if performOverlayUndo() {
                editRedoOrder.append(.overlay)
                return
            }
            if canUndoInk {
                pendingInkUndoToken = UUID()
                editRedoOrder.append(.ink)
            }
        case .ink:
            if canUndoInk {
                pendingInkUndoToken = UUID()
                editRedoOrder.append(.ink)
                return
            }
            if performOverlayUndo() {
                editRedoOrder.append(.overlay)
            }
        case nil:
            if canUndoInk {
                pendingInkUndoToken = UUID()
                editRedoOrder.append(.ink)
            } else if performOverlayUndo() {
                editRedoOrder.append(.overlay)
            }
        }
    }

    public func performRedo() {
        let preferredSource = editRedoOrder.popLast()

        switch preferredSource {
        case .overlay:
            if performOverlayRedo() {
                editUndoOrder.append(.overlay)
                return
            }
            if canRedoInk {
                pendingInkRedoToken = UUID()
                editUndoOrder.append(.ink)
            }
        case .ink:
            if canRedoInk {
                pendingInkRedoToken = UUID()
                editUndoOrder.append(.ink)
                return
            }
            if performOverlayRedo() {
                editUndoOrder.append(.overlay)
            }
        case nil:
            if canRedoInk {
                pendingInkRedoToken = UUID()
                editUndoOrder.append(.ink)
            } else if performOverlayRedo() {
                editUndoOrder.append(.overlay)
            }
        }
    }

    @discardableResult
    private func performOverlayUndo() -> Bool {
        guard let previous = overlayUndoStack.popLast() else { return false }
        overlayRedoStack.append(overlayState)
        overlayState = previous
        syncOverlayUndoFlags()
        scheduleOverlaySave()
        return true
    }

    @discardableResult
    private func performOverlayRedo() -> Bool {
        guard let next = overlayRedoStack.popLast() else { return false }
        overlayUndoStack.append(overlayState)
        overlayState = next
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

    public func requestFitToWidth() {
        fitToWidthRequestToken = UUID()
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

            page.updatedAt = Date()
            page.notebook?.updatedAt = Date()
            self.lastSavedAt = Date()
            self.scheduleThumbnailRefresh()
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

            page.updatedAt = Date()
            page.notebook?.updatedAt = Date()
            self.lastSavedAt = Date()
            self.scheduleThumbnailRefresh()
        }
    }

    private func scheduleThumbnailRefresh() {
        guard let page = activePage else { return }
        let drawingCopy = currentDrawing
        let overlayCopy = overlayState

        thumbnailTask?.cancel()
        thumbnailTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            PageThumbnailGenerator.generateAndSaveThumbnail(
                for: page,
                drawing: drawingCopy,
                overlayState: overlayCopy,
                storage: self.storage
            )
            self.thumbnailRefreshToken = UUID()
        }
    }
}
