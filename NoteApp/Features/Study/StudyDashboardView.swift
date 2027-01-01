import SwiftUI
import SwiftData

private struct DeckScanPageDescriptor: Sendable {
    let pageID: UUID
    let elementsFileName: String
    let isBookmarked: Bool
}

private struct DeckScanNotebookDescriptor: Sendable {
    let notebookID: UUID
    let pages: [DeckScanPageDescriptor]
}

private struct NotebookReviewSummary: Identifiable {
    let notebook: Notebook
    let totalStudyCards: Int
    let dueCount: Int
    let masteredCount: Int
    let shakyCount: Int
    let forgottenCount: Int
    let totalTapesCount: Int

    var id: UUID { notebook.id }
}

/// Dedicated Study Focus & Spaced Repetition Hub mounted inside `LibraryRootView` (`.studyCenter`).
/// Unites a live Pomodoro Focus Timer, 7-day study duration analytics & daily streak,
/// cross-notebook mastery statistics, and a 1-tap "今日待复习" (Due Today) Active Recall queue.
public struct StudyDashboardView: View {
    @Environment(\.adaptiveMetrics) private var metrics

    public let notebooks: [Notebook]
    public let onOpenNotebook: (Notebook, NotePage?) -> Void

    @State private var focusStore = StudyFocusStore.shared
    @State private var recallStore = ActiveRecallStore.shared
    @State private var reviewSummaries: [NotebookReviewSummary] = []
    @State private var isScanningDecks: Bool = false
    @State private var scanDecksTask: Task<Void, Never>?
    @State private var activeRecallNotebook: Notebook?
    @State private var activeRecallDueOnly: Bool = true

    public init(
        notebooks: [Notebook],
        onOpenNotebook: @escaping (Notebook, NotePage?) -> Void
    ) {
        self.notebooks = notebooks
        self.onOpenNotebook = onOpenNotebook
    }

    private var totalDueCards: Int {
        reviewSummaries.reduce(0) { $0 + $1.dueCount }
    }

    private var totalMasteredCards: Int {
        reviewSummaries.reduce(0) { $0 + $1.masteredCount }
    }

    private var totalShakyCards: Int {
        reviewSummaries.reduce(0) { $0 + $1.shakyCount }
    }

    private var totalForgottenCards: Int {
        reviewSummaries.reduce(0) { $0 + $1.forgottenCount }
    }

    private var totalStudyCards: Int {
        reviewSummaries.reduce(0) { $0 + $1.totalStudyCards }
    }

    private var todayMinutes: Int {
        focusStore.todayFocusMinutes()
    }

    private var goalProgress: Double {
        guard focusStore.dailyGoalMinutes > 0 else { return 0 }
        return min(1.0, Double(todayMinutes) / Double(focusStore.dailyGoalMinutes))
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                kpiSummaryRow

                if metrics.tier == .compact || metrics.tier == .narrow {
                    VStack(spacing: 18) {
                        PomodoroTimerCardView(
                            notebooks: notebooks,
                            onOpenNotebook: onOpenNotebook
                        )
                        weeklyChartAndMasteryCard
                    }
                } else {
                    HStack(alignment: .top, spacing: 18) {
                        PomodoroTimerCardView(
                            notebooks: notebooks,
                            onOpenNotebook: onOpenNotebook
                        )
                        .frame(maxWidth: .infinity)
                        weeklyChartAndMasteryCard
                            .frame(maxWidth: .infinity)
                    }
                }

                dueReviewQueueSection
                recentFocusHistorySection
            }
            .padding(metrics.libraryGridPadding)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .onAppear {
            scanReviewDecks()
        }
        .onDisappear {
            scanDecksTask?.cancel()
        }
        .onChange(of: notebooks.count) { _, _ in
            scanReviewDecks()
        }
        .sheet(item: $activeRecallNotebook, onDismiss: {
            scanReviewDecks()
        }) { nb in
            ActiveRecallDeckSheet(
                notebook: nb,
                onJumpToPage: { targetPage in
                    onOpenNotebook(nb, targetPage)
                },
                onlyDueCards: activeRecallDueOnly
            )
        }
    }

    // MARK: - Top KPI Strip

    private var kpiSummaryRow: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: metrics.tier == .compact ? 148 : 190), spacing: 14)],
            spacing: 14
        ) {
            kpiCard(
                title: "今日专注时长",
                value: "\(todayMinutes) 分钟",
                subtitle: "目标 \(focusStore.dailyGoalMinutes) 分钟（\(Int(round(goalProgress * 100)))%）",
                symbol: "timer",
                tint: .blue
            )
            kpiCard(
                title: "连续学习天数",
                value: "\(focusStore.currentStreakDays()) 天",
                subtitle: "累计专注 \(focusStore.totalFocusMinutes) 分钟",
                symbol: "flame.fill",
                tint: .orange
            )
            kpiCard(
                title: "今日待复习卡片",
                value: "\(totalDueCards) 页",
                subtitle: "共 \(totalStudyCards) 页胶带/书签卡",
                symbol: "brain.head.profile",
                tint: totalDueCards > 0 ? .pink : .green
            )
            kpiCard(
                title: "已熟记掌握",
                value: "\(totalMasteredCards) 页",
                subtitle: "模糊 \(totalShakyCards) · 忘记 \(totalForgottenCards)",
                symbol: "checkmark.seal.fill",
                tint: .green
            )
        }
    }

    private func kpiCard(title: String, value: String, subtitle: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tint.opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.title3.monospacedDigit().weight(.bold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - 7-Day Focus Bar Chart & Mastery Breakdown

    private var weeklyChartAndMasteryCard: some View {
        let points = focusStore.last7DaysPoints()
        let maxMins = max(focusStore.dailyGoalMinutes, points.map(\.minutes).max() ?? 0, 30)

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("近 7 天学习趋势", systemImage: "chart.bar.fill")
                    .font(.headline)
                Spacer()
                let weekTotal = points.reduce(0) { $0 + $1.minutes }
                Text("本周累计 \(weekTotal) 分钟")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .bottom, spacing: 10) {
                ForEach(points) { pt in
                    let barRatio = CGFloat(pt.minutes) / CGFloat(max(1, maxMins))
                    let reachedGoal = pt.minutes >= focusStore.dailyGoalMinutes
                    VStack(spacing: 5) {
                        Text(pt.minutes > 0 ? "\(pt.minutes)" : "")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(height: 14)

                        GeometryReader { geo in
                            VStack {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(
                                        pt.minutes == 0
                                            ? Color.secondary.opacity(0.14)
                                            : (reachedGoal ? Color.green : Color.accentColor)
                                    )
                                    .frame(height: max(6, geo.size.height * barRatio))
                            }
                        }
                        .frame(height: 92)

                        Text(pt.weekdayLabel)
                            .font(.caption2.weight(pt.weekdayLabel == "今天" ? .bold : .regular))
                            .foregroundStyle(pt.weekdayLabel == "今天" ? .primary : .secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }

            Divider()

            // Daily Goal Progress
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("今日目标完成度")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(todayMinutes) / \(focusStore.dailyGoalMinutes) 分钟")
                        .font(.caption.monospacedDigit().weight(.semibold))
                }
                ProgressView(value: goalProgress)
                    .tint(goalProgress >= 1.0 ? .green : .accentColor)
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Cross-Notebook Spaced Repetition Queue

    private var dueReviewQueueSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("跨本间隔复习队列（学习胶带 & 书签）", systemImage: "rectangle.stack.badge.play")
                    .font(.headline)
                Spacer()
                if isScanningDecks {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        scanReviewDecks()
                    } label: {
                        Label("刷新队列", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            if reviewSummaries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bandage")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("暂无学习胶带或书签复习卡片")
                        .font(.subheadline.weight(.semibold))
                    Text("在任意笔记中贴上学习胶带或添加书签后，这里会自动按艾宾浩斯间隔排程今日待复习卡片。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: max(260, metrics.folderCardMinimumWidth + 90), maximum: 440), spacing: 14)],
                    spacing: 14
                ) {
                    ForEach(reviewSummaries) { summary in
                        reviewDeckCard(summary)
                    }
                }
            }
        }
    }

    private func reviewDeckCard(_ summary: NotebookReviewSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Circle()
                    .fill(Color(hex: summary.notebook.coverColorHex))
                    .frame(width: 12, height: 12)

                VStack(alignment: .leading, spacing: 2) {
                    Text(summary.notebook.title)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                    Text("\(summary.totalStudyCards) 张复习卡 · \(summary.totalTapesCount) 条学习胶带")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(summary.dueCount > 0 ? "待复习 \(summary.dueCount)" : "今日已完成")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(summary.dueCount > 0 ? Color.pink : Color.green, in: Capsule())
            }

            HStack(spacing: 10) {
                masteryPill(label: "熟记", count: summary.masteredCount, color: .green)
                masteryPill(label: "模糊", count: summary.shakyCount, color: .orange)
                masteryPill(label: "忘记", count: summary.forgottenCount, color: .red)
                Spacer()
            }

            HStack(spacing: 8) {
                Button {
                    activeRecallDueOnly = summary.dueCount > 0
                    activeRecallNotebook = summary.notebook
                } label: {
                    Label(summary.dueCount > 0 ? "复习到期卡片" : "自由巩固一轮", systemImage: "play.fill")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(summary.dueCount > 0 ? .accentColor : .green)
                .controlSize(.small)

                Button {
                    onOpenNotebook(summary.notebook, nil)
                } label: {
                    Label("打开笔记", systemImage: "book.pages")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func masteryPill(label: String, count: Int, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text("\(label) \(count)")
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Recent Study History

    @ViewBuilder
    private var recentFocusHistorySection: some View {
        if !focusStore.sessions.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("最近专注与复习记录")
                    .font(.headline)

                VStack(spacing: 8) {
                    ForEach(focusStore.sessions.prefix(8)) { session in
                        HStack(spacing: 12) {
                            Image(systemName: session.kind.symbolName)
                                .font(.body)
                                .foregroundStyle(session.kind == .pomodoro ? Color.accentColor : Color.orange)
                                .frame(width: 32, height: 32)
                                .background(
                                    (session.kind == .pomodoro ? Color.accentColor : Color.orange).opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 8)
                                )

                            VStack(alignment: .leading, spacing: 2) {
                                Text(session.notebookTitle.map { "\(session.kind.rawValue) · 《\($0)》" } ?? session.kind.rawValue)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text(session.completedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Text("+\(session.durationMinutes) 分钟")
                                .font(.caption.monospacedDigit().weight(.bold))
                                .foregroundStyle(.green)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
        }
    }

    // MARK: - Deck Aggregation (Off-Main-Thread Disk Scan)

    private func scanReviewDecks() {
        scanDecksTask?.cancel()
        isScanningDecks = true

        let activeList = notebooks.filter { $0.deletedAt == nil }
        let notebookMap = Dictionary(activeList.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let descriptors: [DeckScanNotebookDescriptor] = activeList.map { nb in
            let pageDescs = nb.pages
                .filter { $0.deletedAt == nil }
                .map {
                    DeckScanPageDescriptor(
                        pageID: $0.id,
                        elementsFileName: $0.elementsFileName,
                        isBookmarked: $0.isBookmarked
                    )
                }
            return DeckScanNotebookDescriptor(notebookID: nb.id, pages: pageDescs)
        }

        scanDecksTask = Task {
            // Scan elements.json tape counts completely off @MainActor
            let scannedByNotebook = await Task.detached(priority: .userInitiated) { () -> [(UUID, [UUID], Int)] in
                let storage = NoteStorageManager.shared
                var rows: [(UUID, [UUID], Int)] = []
                for nb in descriptors {
                    if Task.isCancelled { return [] }
                    var studyCardPageIDs: [UUID] = []
                    var totalTapes = 0
                    for page in nb.pages {
                        let overlay = storage.loadOverlayState(
                            for: page.pageID,
                            in: nb.notebookID,
                            fileName: page.elementsFileName
                        )
                        let tapeCount = overlay.tapes.count
                        totalTapes += tapeCount
                        if tapeCount > 0 || page.isBookmarked {
                            studyCardPageIDs.append(page.pageID)
                        }
                    }
                    if !studyCardPageIDs.isEmpty {
                        rows.append((nb.notebookID, studyCardPageIDs, totalTapes))
                    }
                }
                return rows
            }.value

            guard !Task.isCancelled else { return }

            var built: [NotebookReviewSummary] = []
            for (nbID, cardPageIDs, totalTapes) in scannedByNotebook {
                guard let nb = notebookMap[nbID] else { continue }
                var due = 0
                var mastered = 0
                var shaky = 0
                var forgotten = 0

                for pageID in cardPageIDs {
                    if recallStore.isDue(pageID: pageID) {
                        due += 1
                    }
                    if let rec = recallStore.record(for: pageID) {
                        switch rec.lastGrade {
                        case .mastered: mastered += 1
                        case .shaky: shaky += 1
                        case .forgotten: forgotten += 1
                        }
                    }
                }

                built.append(
                    NotebookReviewSummary(
                        notebook: nb,
                        totalStudyCards: cardPageIDs.count,
                        dueCount: due,
                        masteredCount: mastered,
                        shakyCount: shaky,
                        forgottenCount: forgotten,
                        totalTapesCount: totalTapes
                    )
                )
            }

            reviewSummaries = built.sorted { lhs, rhs in
                if lhs.dueCount != rhs.dueCount { return lhs.dueCount > rhs.dueCount }
                return lhs.totalStudyCards > rhs.totalStudyCards
            }
            isScanningDecks = false
        }
    }
}

// MARK: - Isolated Pomodoro Timer Card (Prevents 1Hz Countdown Ticks from Re-Rendering Full Study Dashboard)

private struct PomodoroTimerCardView: View {
    let notebooks: [Notebook]
    let onOpenNotebook: (Notebook, NotePage?) -> Void

    @State private var focusStore = StudyFocusStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("番茄专注计时器", systemImage: "timer")
                    .font(.headline)
                Spacer()
                Menu {
                    ForEach([30, 45, 60, 90, 120], id: \.self) { goal in
                        Button {
                            focusStore.dailyGoalMinutes = goal
                        } label: {
                            HStack {
                                Text("每日目标：\(goal) 分钟")
                                if focusStore.dailyGoalMinutes == goal {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Label("目标 \(focusStore.dailyGoalMinutes)m", systemImage: "target")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(FocusTimerPreset.allCases) { preset in
                        let isSelected = (focusStore.selectedPreset == preset)
                        Button {
                            focusStore.selectPreset(preset)
                        } label: {
                            Text(preset.displayName)
                                .font(.caption.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? .white : .primary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule()
                                        .fill(isSelected ? (preset.isBreak ? Color.teal : Color.accentColor) : Color.secondary.opacity(0.14))
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(focusStore.isTimerRunning || focusStore.isTimerPaused)
                    }
                }
            }

            HStack(spacing: 20) {
                ZStack {
                    Circle()
                        .stroke(Color.secondary.opacity(0.16), lineWidth: 10)
                    Circle()
                        .trim(from: 0, to: CGFloat(focusStore.timerProgress))
                        .stroke(
                            focusStore.selectedPreset.isBreak ? Color.teal : Color.accentColor,
                            style: StrokeStyle(lineWidth: 10, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.35), value: focusStore.timerProgress)

                    VStack(spacing: 3) {
                        Text(focusStore.formattedRemainingTime)
                            .font(.system(size: 28, weight: .bold, design: .rounded).monospacedDigit())
                        Text(focusStore.isTimerRunning ? "专注中" : (focusStore.isTimerPaused ? "已暂停" : focusStore.selectedPreset.displayName))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 128, height: 128)

                VStack(alignment: .leading, spacing: 10) {
                    Menu {
                        Button("不限定笔记本（通用学习）") {
                            focusStore.linkedNotebookID = nil
                            focusStore.linkedNotebookTitle = nil
                        }
                        ForEach(notebooks) { nb in
                            Button("《\(nb.title)》") {
                                focusStore.linkedNotebookID = nb.id
                                focusStore.linkedNotebookTitle = nb.title
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "book.closed.fill")
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                            Text(focusStore.linkedNotebookTitle.map { "绑定：《\($0)》" } ?? "选择专注笔记本（可选）")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                    }

                    HStack(spacing: 8) {
                        if focusStore.isTimerRunning {
                            Button {
                                focusStore.pauseTimer()
                            } label: {
                                Label("暂停", systemImage: "pause.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)

                            Button {
                                focusStore.finishEarlyAndLog()
                            } label: {
                                Label("结算", systemImage: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                        } else if focusStore.isTimerPaused {
                            Button {
                                focusStore.resumeTimer()
                            } label: {
                                Label("继续", systemImage: "play.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)

                            Button {
                                focusStore.finishEarlyAndLog()
                            } label: {
                                Text("结算")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)

                            Button(role: .destructive) {
                                focusStore.resetTimer()
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                            }
                            .buttonStyle(.bordered)
                        } else {
                            Button {
                                focusStore.startTimer()
                            } label: {
                                Label("开始专注", systemImage: "play.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(focusStore.selectedPreset.isBreak ? .teal : .accentColor)
                        }
                    }

                    if let linkedID = focusStore.linkedNotebookID,
                       let linkedNb = notebooks.first(where: { $0.id == linkedID }) {
                        Button {
                            onOpenNotebook(linkedNb, nil)
                        } label: {
                            Label("直接打开《\(linkedNb.title)》边写边计时", systemImage: "pencil.and.scribble")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let banner = focusStore.lastCompletionBanner {
                Label(banner, systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
