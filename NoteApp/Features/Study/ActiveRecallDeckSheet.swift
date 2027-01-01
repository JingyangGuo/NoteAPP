import SwiftUI
import UIKit

/// Active Recall Flashcard Study Deck (#6 闪卡/遮挡记忆模式).
/// Automatically collects all pages containing Study Tapes or Bookmarks in the notebook,
/// hides all tapes for self-testing, lets users tap individual tapes to reveal answers,
/// and tracks Forgotten / Shaky / Mastered spaced-repetition grades.
public struct ActiveRecallDeckSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let notebook: Notebook
    public let onJumpToPage: (NotePage) -> Void
    public let onlyDueCards: Bool

    @State private var recallStore = ActiveRecallStore.shared
    @State private var deckQueue: [NotePage] = []
    @State private var currentIndex: Int = 0
    @State private var overlayForCurrentCard: PageOverlayState = .empty
    @State private var baseImageWithoutTapes: UIImage?
    @State private var sessionCounts: [RecallMasteryGrade: Int] = [:]
    @State private var isSessionFinished: Bool = false
    @State private var sessionStartedAt: Date = Date()
    @State private var lastScheduledHint: String? = nil
    @State private var isLoadingDeckOrCard: Bool = false
    @State private var deckLoadTask: Task<Void, Never>?
    @State private var cardRenderTask: Task<Void, Never>?

    public init(
        notebook: Notebook,
        onJumpToPage: @escaping (NotePage) -> Void,
        onlyDueCards: Bool = false
    ) {
        self.notebook = notebook
        self.onJumpToPage = onJumpToPage
        self.onlyDueCards = onlyDueCards
    }

    private var currentCardPage: NotePage? {
        guard currentIndex >= 0 && currentIndex < deckQueue.count else { return nil }
        return deckQueue[currentIndex]
    }

    public var body: some View {
        NavigationStack {
            Group {
                if isLoadingDeckOrCard && deckQueue.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在加载闪卡遮挡复习队列…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .systemGroupedBackground))
                } else if deckQueue.isEmpty {
                    ContentUnavailableView(
                        "暂无可复习页面",
                        systemImage: "brain.head.profile",
                        description: Text("请先在笔记页面上添加学习胶带或书签，即可一键生成遮挡记忆卡组。")
                    )
                } else if isSessionFinished {
                    sessionSummaryView
                } else if let page = currentCardPage {
                    activeCardStudyView(for: page)
                }
            }
            .navigationTitle("闪卡遮挡记忆 · \(notebook.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("退出复习") { dismiss() }
                }
                if let page = currentCardPage, !isSessionFinished {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            onJumpToPage(page)
                            dismiss()
                        } label: {
                            Label("去编辑此页", systemImage: "pencil.and.scribble")
                        }
                    }
                }
            }
            .onAppear {
                buildInitialDeck()
            }
            .onDisappear {
                deckLoadTask?.cancel()
                cardRenderTask?.cancel()
            }
        }
        .adaptiveSheetFrame(idealWidth: 740, idealHeight: 620)
    }

    // MARK: - Active Flashcard Study Stage

    private func activeCardStudyView(for page: NotePage) -> some View {
        VStack(spacing: 0) {
            // Top progress & mastery bar
            HStack(spacing: 14) {
                ProgressView(value: Double(currentIndex + 1), total: Double(max(1, deckQueue.count)))
                    .tint(.accentColor)

                Text("卡片 \(currentIndex + 1) / \(deckQueue.count)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)

                Text(page.displayTitle)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.14), in: Capsule())

                if let existingRecord = recallStore.record(for: page.id) {
                    Label(
                        "上次：\(existingRecord.lastGrade.displayName) · \(recallStore.nextReviewSummary(for: page.id))",
                        systemImage: existingRecord.lastGrade.symbolName
                    )
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color(hex: existingRecord.lastGrade.colorHex))
                } else {
                    Text("首次复习")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            if let hint = lastScheduledHint {
                HStack(spacing: 6) {
                    Image(systemName: "calendar.badge.clock")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                    Text(hint)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 5)
                .background(Color.accentColor.opacity(0.08))
            }

            Divider()

            // Interactive Page Card with tappable Study Tapes
            GeometryReader { geo in
                let aspect = max(0.5, min(1.8, page.pageSize.width / max(1, page.pageSize.height)))
                let maxW = max(240, geo.size.width - 44)
                let maxH = max(240, geo.size.height - 32)
                let fittedW = min(maxW, maxH * aspect)
                let fittedH = fittedW / aspect

                ZStack {
                    if let baseImageWithoutTapes {
                        Image(uiImage: baseImageWithoutTapes)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: fittedW, height: fittedH)
                    } else {
                        PaperTemplatePreviewView(
                            template: page.paperTemplate,
                            paperColor: page.paperColor,
                            aspectRatio: aspect
                        )
                        .frame(width: fittedW, height: fittedH)
                    }

                    // Interactive tappable Study Tapes layered over the page
                    if !overlayForCurrentCard.tapes.isEmpty {
                        let scaleX = fittedW / max(1, page.pageSize.width)
                        let scaleY = fittedH / max(1, page.pageSize.height)

                        ZStack(alignment: .topLeading) {
                            ForEach(overlayForCurrentCard.tapes) { tape in
                                let bbox = tape.boundingRect
                                RecallInteractiveTapeStrip(tape: tape)
                                    .frame(width: max(20, bbox.width * scaleX), height: max(20, bbox.height * scaleY))
                                    .position(x: bbox.midX * scaleX, y: bbox.midY * scaleY)
                                    .onTapGesture {
                                        var updatedRevealed = !tape.isRevealed
                                        withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                                            updatedRevealed = overlayForCurrentCard.toggleTape(id: tape.id) ?? !tape.isRevealed
                                        }
                                        HapticFeedbackEngine.shared.studyTapeToggled(isRevealed: updatedRevealed, at: .zero)
                                    }
                            }
                        }
                        .frame(width: fittedW, height: fittedH)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: Color.black.opacity(0.16), radius: 14, x: 0, y: 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))

            Divider()

            // Bottom Self-Test Controls & 3-Grade Spaced Repetition Actions
            VStack(spacing: 12) {
                if !overlayForCurrentCard.tapes.isEmpty {
                    HStack(spacing: 12) {
                        Text("轻点任意学习胶带逐条核对答案（共 \(overlayForCurrentCard.tapes.count) 条）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                overlayForCurrentCard.setAllTapesRevealed(!overlayForCurrentCard.areAllTapesRevealed)
                            }
                            HapticFeedbackEngine.shared.toolSelected()
                        } label: {
                            Label(
                                overlayForCurrentCard.areAllTapesRevealed ? "全部重新遮挡" : "显示本页全部答案",
                                systemImage: overlayForCurrentCard.areAllTapesRevealed ? "eye.slash" : "eye"
                            )
                            .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .tint(.orange)
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 14) {
                    ForEach(RecallMasteryGrade.allCases) { grade in
                        Button {
                            submitGrade(grade, for: page)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: grade.symbolName)
                                Text(grade.displayName)
                                    .fontWeight(.semibold)
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color(hex: grade.colorHex), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
        }
    }

    // MARK: - Summary View

    private var sessionSummaryView: some View {
        VStack(spacing: 22) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 56))
                .foregroundStyle(.green)

            Text("本轮主动回忆复习完成！")
                .font(.title2.weight(.bold))

            HStack(spacing: 18) {
                ForEach(RecallMasteryGrade.allCases) { grade in
                    VStack(spacing: 6) {
                        Text("\(sessionCounts[grade, default: 0])")
                            .font(.title.monospacedDigit().weight(.bold))
                            .foregroundStyle(Color(hex: grade.colorHex))
                        Label(grade.displayName, systemImage: grade.symbolName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 110)
                    .padding(.vertical, 14)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                }
            }

            HStack(spacing: 12) {
                Button("再来一轮复习") {
                    buildInitialDeck()
                }
                .buttonStyle(.borderedProminent)

                Button("返回笔记") {
                    dismiss()
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    // MARK: - Deck Loading & Grading Logic

    private func buildInitialDeck() {
        deckLoadTask?.cancel()
        cardRenderTask?.cancel()

        let allPages = notebook.sortedPages
        let notebookID = notebook.id
        let descriptors: [(id: UUID, elementsFileName: String, isBookmarked: Bool)] = allPages.map {
            ($0.id, $0.elementsFileName, $0.isBookmarked)
        }
        isLoadingDeckOrCard = true

        deckLoadTask = Task {
            let prioritizedIDs = await Task.detached(priority: .userInitiated) { () -> Set<UUID> in
                let storage = NoteStorageManager.shared
                var matched = Set<UUID>()
                for item in descriptors {
                    if Task.isCancelled { return [] }
                    if item.isBookmarked {
                        matched.insert(item.id)
                        continue
                    }
                    let overlay = storage.loadOverlayState(for: item.id, in: notebookID, fileName: item.elementsFileName)
                    if !overlay.tapes.isEmpty {
                        matched.insert(item.id)
                    }
                }
                return matched
            }.value

            guard !Task.isCancelled else { return }

            let prioritized = allPages.filter { prioritizedIDs.contains($0.id) }
            let baseDeck = prioritized.isEmpty ? allPages : prioritized
            if onlyDueCards {
                let dueOnly = baseDeck.filter { recallStore.isDue(pageID: $0.id) }
                deckQueue = dueOnly.isEmpty ? baseDeck : dueOnly
            } else {
                // Sort due cards ahead of already-scheduled future cards
                deckQueue = baseDeck.sorted { lhs, rhs in
                    let lDue = recallStore.isDue(pageID: lhs.id)
                    let rDue = recallStore.isDue(pageID: rhs.id)
                    if lDue != rDue { return lDue }
                    return lhs.pageIndex < rhs.pageIndex
                }
            }
            currentIndex = 0
            sessionCounts = [:]
            isSessionFinished = false
            sessionStartedAt = Date()
            lastScheduledHint = nil
            isLoadingDeckOrCard = false
            loadCurrentCardData()
        }
    }

    private func loadCurrentCardData() {
        cardRenderTask?.cancel()
        guard let page = currentCardPage, let snapshot = PageThumbnailSnapshot(page: page) else {
            baseImageWithoutTapes = nil
            overlayForCurrentCard = .empty
            return
        }

        let targetPageID = page.id
        cardRenderTask = Task {
            let result = await Task.detached(priority: .userInitiated) { () -> (PageOverlayState, UIImage) in
                let storage = NoteStorageManager.shared
                let drawing = storage.loadDrawing(
                    for: snapshot.pageID,
                    in: snapshot.notebookID,
                    fileName: snapshot.drawingFileName
                )
                var overlay = storage.loadOverlayState(
                    for: snapshot.pageID,
                    in: snapshot.notebookID,
                    fileName: snapshot.elementsFileName
                )
                // Always start every flashcard with all Study Tapes masked (opaque) for active recall!
                overlay.setAllTapesRevealed(false)

                // Render base page image WITHOUT tapes (tapes are overlaid interactively above)
                var overlayWithoutTapes = overlay
                overlayWithoutTapes.tapes = []
                let composited = PageThumbnailGenerator.compositeThumbnail(
                    snapshot: snapshot,
                    drawing: drawing,
                    overlayState: overlayWithoutTapes,
                    maxDimension: 1200,
                    storage: storage
                )
                return (overlay, composited)
            }.value

            guard !Task.isCancelled, currentCardPage?.id == targetPageID else { return }
            overlayForCurrentCard = result.0
            baseImageWithoutTapes = result.1
        }
    }

    private func submitGrade(_ grade: RecallMasteryGrade, for page: NotePage) {
        let updated = recallStore.submitGrade(grade, for: page.id)
        sessionCounts[grade, default: 0] += 1
        let intervalDays = updated.intervalDays ?? 0
        lastScheduledHint = intervalDays <= 0
            ? "「\(page.displayTitle)」已安排在本轮末尾再次巩固"
            : "「\(page.displayTitle)」下次间隔复习：\(intervalDays) 天后"
        HapticFeedbackEngine.shared.toolSelected()

        // Spaced repetition: forgotten cards get re-queued cleanly at the end of this session!
        if grade == .forgotten && deckQueue.count < 60 {
            deckQueue.append(page)
        }

        if currentIndex + 1 < deckQueue.count {
            currentIndex += 1
            loadCurrentCardData()
        } else {
            isSessionFinished = true
            let elapsedMinutes = max(1, Int(round(Date().timeIntervalSince(sessionStartedAt) / 60.0)))
            StudyFocusStore.shared.logActiveRecallSession(
                durationMinutes: elapsedMinutes,
                notebookID: notebook.id,
                notebookTitle: notebook.title
            )
        }
    }
}

/// Interactive individual tape visual rendered inside `ActiveRecallDeckSheet`.
/// Caches its opaque CoreGraphics bitmap per geometry/style key so toggling `isRevealed`
/// animates GPU opacity at 120Hz without re-allocating `UIGraphicsImageRenderer` on every tap.
private struct RecallInteractiveTapeStrip: View {
    let tape: StudyTapeItem

    @State private var renderedImage: UIImage?

    var body: some View {
        GeometryReader { proxy in
            let safeSize = CGSize(width: max(8, round(proxy.size.width)), height: max(8, round(proxy.size.height)))
            let renderKey = "\(tape.id.uuidString)-\(tape.colorHex)-\(tape.pattern.rawValue)-\(Int(safeSize.width))x\(Int(safeSize.height))"

            Group {
                if let renderedImage {
                    Image(uiImage: renderedImage)
                        .resizable()
                } else {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color(hex: tape.colorHex))
                }
            }
            .opacity(tape.displayOpacity)
            .task(id: renderKey) {
                let targetTape = tape
                let image = await Task.detached(priority: .userInitiated) {
                    Self.renderSingleTape(targetTape, size: safeSize)
                }.value
                if !Task.isCancelled {
                    renderedImage = image
                }
            }
        }
    }

    private nonisolated static func renderSingleTape(_ tape: StudyTapeItem, size: CGSize) -> UIImage {
        let safeSize = CGSize(width: max(8, size.width), height: max(8, size.height))
        let bbox = tape.boundingRect
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 2.0
        fmt.opaque = false

        return UIGraphicsImageRenderer(size: safeSize, format: fmt).image { rendererCtx in
            let ctx = rendererCtx.cgContext
            ctx.scaleBy(
                x: safeSize.width / max(1, bbox.width),
                y: safeSize.height / max(1, bbox.height)
            )
            var localTape = tape
            localTape.isRevealed = false
            localTape.translate(dx: -Double(bbox.origin.x), dy: -Double(bbox.origin.y))
            PageThumbnailGenerator.drawStudyTape(localTape, in: ctx)
        }
    }
}
