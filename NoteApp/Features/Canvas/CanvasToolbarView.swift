import SwiftUI

/// Top professional iPadOS toolbar controlling Hybrid Canvas modes, Study Tape parameters,
/// one-tap "Hide/Reveal All Tapes", unified Undo/Redo, Pencil Pro telemetry, and media insertion hooks.
public struct CanvasToolbarView: View {
    @Bindable public var viewModel: CanvasViewModel
    public let pageNumber: Int
    public let totalPages: Int
    public let isSidebarVisible: Bool

    public let onBackToLibrary: () -> Void
    public let onToggleSidebar: () -> Void
    public let onInsertRichText: () -> Void
    public let onInsertPhoto: () -> Void
    public let onImportPDF: () -> Void
    public let onImportAudio: () -> Void

    public init(
        viewModel: CanvasViewModel,
        pageNumber: Int,
        totalPages: Int,
        isSidebarVisible: Bool,
        onBackToLibrary: @escaping () -> Void,
        onToggleSidebar: @escaping () -> Void,
        onInsertRichText: @escaping () -> Void,
        onInsertPhoto: @escaping () -> Void,
        onImportPDF: @escaping () -> Void,
        onImportAudio: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.pageNumber = pageNumber
        self.totalPages = totalPages
        self.isSidebarVisible = isSidebarVisible
        self.onBackToLibrary = onBackToLibrary
        self.onToggleSidebar = onToggleSidebar
        self.onInsertRichText = onInsertRichText
        self.onInsertPhoto = onInsertPhoto
        self.onImportPDF = onImportPDF
        self.onImportAudio = onImportAudio
    }

    public var body: some View {
        VStack(spacing: 0) {
            primaryToolbarRow
            if shouldShowStudyTapeSubBar {
                Divider()
                studyTapeSubToolbar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .background(.bar)
        .overlay(alignment: .bottom) {
            Divider()
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: shouldShowStudyTapeSubBar)
    }

    private var shouldShowStudyTapeSubBar: Bool {
        viewModel.interactionMode == .studyTape
            || (viewModel.interactionMode == .review && viewModel.hasAnyStudyTapes)
    }

    // MARK: - Primary Bar

    private var primaryToolbarRow: some View {
        HStack(spacing: 12) {
            // Left: Back to Library + Page Sidebar Toggle + Page Counter
            HStack(spacing: 8) {
                Button(action: onBackToLibrary) {
                    Label("书架", systemImage: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(action: onToggleSidebar) {
                    Image(systemName: isSidebarVisible ? "sidebar.left" : "sidebar.squares.left")
                        .font(.body.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(isSidebarVisible ? .accentColor : .secondary)
                .controlSize(.small)
                .help("显示/隐藏页面缩略图侧边栏")

                Text("\(pageNumber) / \(max(1, totalPages))")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
            }

            Spacer(minLength: 8)

            // Center: 5 Core Hybrid Canvas Interaction Modes
            HStack(spacing: 4) {
                ForEach(CanvasInteractionMode.allCases) { mode in
                    let isSelected = (viewModel.interactionMode == mode)
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            viewModel.interactionMode = mode
                            if mode != .objectSelect {
                                viewModel.selectedElementID = nil
                            }
                            if mode != .richText {
                                viewModel.editingRichTextID = nil
                            }
                        }
                        HapticFeedbackEngine.shared.toolSelected()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: mode.symbolName)
                                .font(.system(size: 13, weight: .semibold))
                            Text(mode.displayName)
                                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        }
                        .foregroundStyle(isSelected ? .white : .primary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(
                            Capsule()
                                .fill(isSelected ? modeAccentColor(mode) : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Color.secondary.opacity(0.12), in: Capsule())

            Spacer(minLength: 8)

            // Right: Live Pencil Pro Telemetry + Undo/Redo + Zoom + Insert Menu + Settings
            HStack(spacing: 8) {
                if viewModel.telemetry.isHovering {
                    pencilTelemetryBadge
                        .transition(.opacity.combined(with: .scale))
                }

                // Quick global toggle for Study Tapes right in the primary bar whenever tapes exist
                if viewModel.hasAnyStudyTapes {
                    Button {
                        viewModel.toggleAllStudyTapes()
                        HapticFeedbackEngine.shared.studyTapeToggled(
                            isRevealed: viewModel.areAllStudyTapesRevealed,
                            at: .zero
                        )
                    } label: {
                        Label(
                            viewModel.areAllStudyTapesRevealed ? "全部遮挡" : "全部显隐",
                            systemImage: viewModel.areAllStudyTapesRevealed ? "eye.slash.fill" : "eye.fill"
                        )
                        .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                    .controlSize(.small)
                    .help("一键切换当前页全部学习胶带的遮挡/半透明状态")
                }

                // Unified Undo & Redo
                HStack(spacing: 2) {
                    Button {
                        viewModel.performUndo()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .frame(width: 28, height: 26)
                    }
                    .disabled(!viewModel.canUndo)

                    Button {
                        viewModel.performRedo()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                            .frame(width: 28, height: 26)
                    }
                    .disabled(!viewModel.canRedo)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                // Insert Rich Media Menu
                Menu {
                    Button(action: onInsertRichText) {
                        Label("新建富文本文本框", systemImage: "textbox")
                    }
                    Button(action: onInsertPhoto) {
                        Label("从相册插入图片", systemImage: "photo.on.rectangle.angled")
                    }
                    Button(action: onImportPDF) {
                        Label("导入 PDF 页面作为背景", systemImage: "doc.richtext")
                    }
                    Button(action: onImportAudio) {
                        Label("导入音频附件（内嵌播放条）", systemImage: "waveform.badge.plus")
                    }
                } label: {
                    Label("插入", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                // Zoom Fit Pill & Pencil Options Menu
                Menu {
                    Button {
                        viewModel.requestFitToWidth()
                    } label: {
                        Label("适配页面宽度 (Fit Width)", systemImage: "arrow.left.and.right.square")
                    }

                    Divider()

                    Toggle("允许手指绘制（关闭则仅 Apple Pencil）", isOn: $viewModel.allowsFingerDrawing)
                    Toggle("显示 Apple Pencil Pro 悬停光标", isOn: $viewModel.showsPencilHoverCursor)
                } label: {
                    Text("\(Int(round(viewModel.currentZoomScale * 100)))%")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: - Study Tape Contextual Sub-Toolbar

    private var studyTapeSubToolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                if viewModel.interactionMode == .studyTape {
                    // Draw mode: Straight Line vs Freehand
                    Picker("胶带模式", selection: $viewModel.tapeDrawMode) {
                        ForEach(TapeDrawMode.allCases) { drawMode in
                            Label(drawMode.displayName, systemImage: drawMode.symbolName)
                                .tag(drawMode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 204)

                    Divider().frame(height: 22)

                    // Width Slider
                    HStack(spacing: 8) {
                        Image(systemName: "lineweight")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Slider(value: $viewModel.tapeWidth, in: 16...80, step: 2)
                            .frame(width: 110)
                            .tint(.orange)
                        Text("\(Int(viewModel.tapeWidth))pt")
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }

                    Divider().frame(height: 22)

                    // 7 Curated Study Tape Color Swatches
                    HStack(spacing: 7) {
                        ForEach(StudyTapeColorPreset.allPresets) { preset in
                            let isSelected = viewModel.tapeColorHex.caseInsensitiveCompare(preset.hex) == .orderedSame
                            Button {
                                viewModel.tapeColorHex = preset.hex
                                HapticFeedbackEngine.shared.toolSelected()
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(Color(hex: preset.hex))
                                        .frame(width: 24, height: 24)
                                    if isSelected {
                                        Circle()
                                            .strokeBorder(Color.primary, lineWidth: 2)
                                            .frame(width: 30, height: 30)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .help(preset.name)
                        }
                    }

                    Divider().frame(height: 22)

                    // 6 Study Tape Pattern Texture Pills
                    HStack(spacing: 6) {
                        ForEach(TapePattern.allCases) { pattern in
                            let isSelected = (viewModel.tapePattern == pattern)
                            Button {
                                viewModel.tapePattern = pattern
                                HapticFeedbackEngine.shared.toolSelected()
                            } label: {
                                Text(pattern.displayName)
                                    .font(.caption.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? .white : .primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? Color.orange : Color.secondary.opacity(0.14))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    // Review mode helper hint
                    Label(
                        "复习模式：单击任意学习胶带平滑切换半透明查看答案，再次点击恢复遮挡（本页共 \(viewModel.overlayState.tapes.count) 条胶带）",
                        systemImage: "sparkles"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                }

                if viewModel.hasAnyStudyTapes {
                    Divider().frame(height: 22)

                    HStack(spacing: 8) {
                        Button {
                            viewModel.setAllStudyTapesRevealed(true)
                            HapticFeedbackEngine.shared.studyTapeToggled(isRevealed: true, at: .zero)
                        } label: {
                            Label("全部显示答案", systemImage: "eye")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(viewModel.areAllStudyTapesRevealed)

                        Button {
                            viewModel.setAllStudyTapesRevealed(false)
                            HapticFeedbackEngine.shared.studyTapeToggled(isRevealed: false, at: .zero)
                        } label: {
                            Label("全部遮挡复习", systemImage: "eye.slash")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)
                        .disabled(!viewModel.overlayState.tapes.contains(where: \.isRevealed))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private var pencilTelemetryBadge: some View {
        HStack(spacing: 6) {
            Image(systemName: "applepencil.gen2")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.blue)
            Text("侧旋 \(viewModel.telemetry.rollAngleDegrees)° · 倾角 \(viewModel.telemetry.altitudeAngleDegrees)°")
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color.blue.opacity(0.10), in: Capsule())
    }

    private func modeAccentColor(_ mode: CanvasInteractionMode) -> Color {
        switch mode {
        case .handwriting: return .accentColor
        case .studyTape: return .orange
        case .objectSelect: return .purple
        case .richText: return .teal
        case .review: return .green
        }
    }
}
