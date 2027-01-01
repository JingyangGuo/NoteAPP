import SwiftUI
import UIKit

/// Interactive non-destructive editor for `ImageElement` supporting:
/// - Visual draggable 4-corner & center crop box (`cropRectNormalized`)
/// - Aspect ratio presets (Free, 1:1, 4:3, 16:9, Original)
/// - Opacity slider (10% - 100%)
/// - Rotation slider (-180° to +180°) + quick ±90° buttons
/// - Scale slider (0.25x - 3.0x), corner radius, and drop shadow toggle.
public struct ImageCropEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.adaptiveMetrics) private var metrics

    public let element: ImageElement
    public let sourceImage: UIImage
    public let onCommit: (ImageElement) -> Void
    public let onDelete: () -> Void

    @State private var cropX: CGFloat
    @State private var cropY: CGFloat
    @State private var cropW: CGFloat
    @State private var cropH: CGFloat

    @State private var opacity: Double
    @State private var rotationDegrees: Double
    @State private var scale: Double
    @State private var cornerRadius: Double
    @State private var showsShadow: Bool

    @State private var dragStartRect: CGRect?

    public init(
        element: ImageElement,
        sourceImage: UIImage,
        onCommit: @escaping (ImageElement) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.element = element
        self.sourceImage = sourceImage
        self.onCommit = onCommit
        self.onDelete = onDelete

        let r = element.cropRectNormalized
        let clampedX = max(0, min(0.88, CGFloat(r.x.isFinite ? r.x : 0)))
        let clampedY = max(0, min(0.88, CGFloat(r.y.isFinite ? r.y : 0)))
        let clampedW = max(0.12, min(1.0 - clampedX, CGFloat(r.width.isFinite ? r.width : 1)))
        let clampedH = max(0.12, min(1.0 - clampedY, CGFloat(r.height.isFinite ? r.height : 1)))
        _cropX = State(initialValue: clampedX)
        _cropY = State(initialValue: clampedY)
        _cropW = State(initialValue: clampedW)
        _cropH = State(initialValue: clampedH)
        _opacity = State(initialValue: max(0.1, min(1.0, element.transform.opacity.isFinite ? element.transform.opacity : 1.0)))
        let rawDeg = element.transform.rotationRadians.isFinite ? (element.transform.rotationRadians * 180.0 / .pi) : 0
        _rotationDegrees = State(initialValue: Self.normalizeDegrees(rawDeg))
        _scale = State(initialValue: max(0.25, min(3.0, element.transform.scale.isFinite ? element.transform.scale : 1.0)))
        _cornerRadius = State(initialValue: max(0, min(40, element.cornerRadius.isFinite ? element.cornerRadius : 8)))
        _showsShadow = State(initialValue: element.showsShadow)
    }

    private var imageAspectRatio: CGFloat {
        max(0.2, sourceImage.size.width / max(1, sourceImage.size.height))
    }

    public var body: some View {
        NavigationStack {
            Group {
                if metrics.tier == .compact || metrics.tier == .narrow {
                    VStack(spacing: 0) {
                        cropPreviewPane
                            .frame(minHeight: 240, maxHeight: 340)
                        Divider()
                        adjustmentFormPane
                    }
                } else {
                    HStack(spacing: 0) {
                        cropPreviewPane
                        Divider()
                        adjustmentFormPane
                            .frame(width: 310)
                    }
                }
            }
            .navigationTitle("图片裁剪与调节")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        commitChanges()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .adaptiveSheetFrame(idealWidth: 760, idealHeight: 540)
    }

    private var cropPreviewPane: some View {
        VStack(spacing: 14) {
            Text("拖动边角或框体调节非破坏性裁剪区域")
                .font(.caption)
                .foregroundStyle(.secondary)

            cropStageCanvas
                .padding(16)

            // Aspect Ratio Quick Presets
            HStack(spacing: 8) {
                presetCropButton("还原全图") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        cropX = 0; cropY = 0; cropW = 1; cropH = 1
                    }
                }
                presetCropButton("1 : 1") { applyAspectRatioCrop(1.0) }
                presetCropButton("4 : 3") { applyAspectRatioCrop(4.0 / 3.0) }
                presetCropButton("16 : 9") { applyAspectRatioCrop(16.0 / 9.0) }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private var adjustmentFormPane: some View {
        Form {
            Section("透明度") {
                HStack {
                    Image(systemName: "circle.lefthalf.filled")
                        .foregroundStyle(.secondary)
                    Slider(value: $opacity, in: 0.1...1.0, step: 0.02)
                    Text("\(Int(round(opacity * 100)))%")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .frame(width: 42, alignment: .trailing)
                }
            }

            Section("旋转角度") {
                HStack {
                    Slider(value: $rotationDegrees, in: -180...180, step: 1)
                    Text("\(Int(round(rotationDegrees)))°")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .frame(width: 44, alignment: .trailing)
                }
                HStack(spacing: 10) {
                    Button {
                        rotationDegrees = Self.normalizeDegrees(rotationDegrees - 90)
                    } label: {
                        Label("-90°", systemImage: "rotate.left")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button("归零") {
                        rotationDegrees = 0
                    }
                    .buttonStyle(.bordered)

                    Button {
                        rotationDegrees = Self.normalizeDegrees(rotationDegrees + 90)
                    } label: {
                        Label("+90°", systemImage: "rotate.right")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.small)
            }

            Section("缩放与外观") {
                HStack {
                    Text("缩放")
                        .font(.subheadline)
                    Slider(value: $scale, in: 0.25...3.0, step: 0.05)
                    Text(String(format: "%.2fx", scale))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .frame(width: 46, alignment: .trailing)
                }

                HStack {
                    Text("圆角")
                        .font(.subheadline)
                    Slider(value: $cornerRadius, in: 0...40, step: 1)
                    Text("\(Int(cornerRadius))pt")
                        .font(.caption.monospacedDigit())
                        .frame(width: 38, alignment: .trailing)
                }

                Toggle("启用投影层次感", isOn: $showsShadow)
            }

            Section {
                Button(role: .destructive) {
                    onDelete()
                    dismiss()
                } label: {
                    Label("从画布删除此图片", systemImage: "trash")
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Interactive Crop Stage

    private var cropStageCanvas: some View {
        GeometryReader { outerProxy in
            let fitted = fittedSize(for: imageAspectRatio, inside: outerProxy.size)
            ZStack {
                Image(uiImage: sourceImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: fitted.width, height: fitted.height)
                    .opacity(opacity)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 4)
                    .overlay {
                        cropMaskAndHandles(in: fitted)
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func cropMaskAndHandles(in size: CGSize) -> some View {
        let rect = CGRect(
            x: cropX * size.width,
            y: cropY * size.height,
            width: cropW * size.width,
            height: cropH * size.height
        )

        return ZStack(alignment: .topLeading) {
            // Dim exterior outside crop box
            Canvas { ctx, canvasSize in
                var path = Path(CGRect(origin: .zero, size: canvasSize))
                path.addRect(rect)
                ctx.fill(path, with: .color(Color.black.opacity(0.48)), style: FillStyle(eoFill: true))
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .allowsHitTesting(false)

            // Draggable interior crop rectangle + Rule-of-Thirds grid (uses named stage coordinateSpace to prevent offset feedback jitter)
            ZStack {
                Rectangle()
                    .strokeBorder(Color.white, lineWidth: 2)
                Canvas { ctx, boxSize in
                    var grid = Path()
                    for frac in [1.0 / 3.0, 2.0 / 3.0] {
                        grid.move(to: CGPoint(x: boxSize.width * frac, y: 0))
                        grid.addLine(to: CGPoint(x: boxSize.width * frac, y: boxSize.height))
                        grid.move(to: CGPoint(x: 0, y: boxSize.height * frac))
                        grid.addLine(to: CGPoint(x: boxSize.width, y: boxSize.height * frac))
                    }
                    ctx.stroke(grid, with: .color(Color.white.opacity(0.45)), lineWidth: 0.8)
                }
            }
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(coordinateSpace: .named("cropStage"))
                    .onChanged { value in
                        if dragStartRect == nil {
                            dragStartRect = CGRect(x: cropX, y: cropY, width: cropW, height: cropH)
                        }
                        guard let start = dragStartRect else { return }
                        let dx = value.translation.width / max(1, size.width)
                        let dy = value.translation.height / max(1, size.height)
                        cropX = max(0, min(1 - start.width, start.origin.x + dx))
                        cropY = max(0, min(1 - start.height, start.origin.y + dy))
                    }
                    .onEnded { _ in dragStartRect = nil }
            )

            // 4 Interactive Corner Handles (rendered unclipped outside image corners for effortless touch targeting)
            cropCornerHandle(position: CGPoint(x: rect.minX, y: rect.minY), in: size, corner: .topLeft)
            cropCornerHandle(position: CGPoint(x: rect.maxX, y: rect.minY), in: size, corner: .topRight)
            cropCornerHandle(position: CGPoint(x: rect.minX, y: rect.maxY), in: size, corner: .bottomLeft)
            cropCornerHandle(position: CGPoint(x: rect.maxX, y: rect.maxY), in: size, corner: .bottomRight)
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: "cropStage")
    }

    private enum CropCorner {
        case topLeft, topRight, bottomLeft, bottomRight
    }

    private func cropCornerHandle(position: CGPoint, in size: CGSize, corner: CropCorner) -> some View {
        Circle()
            .fill(Color.white)
            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 3))
            .frame(width: 24, height: 24)
            .shadow(color: Color.black.opacity(0.28), radius: 3, y: 1)
            .position(position)
            .gesture(
                DragGesture(coordinateSpace: .named("cropStage"))
                    .onChanged { value in
                        if dragStartRect == nil {
                            dragStartRect = CGRect(x: cropX, y: cropY, width: cropW, height: cropH)
                        }
                        guard let start = dragStartRect else { return }
                        let dx = value.translation.width / max(1, size.width)
                        let dy = value.translation.height / max(1, size.height)
                        let minSize: CGFloat = 0.12

                        var x = start.origin.x
                        var y = start.origin.y
                        var w = start.width
                        var h = start.height

                        switch corner {
                        case .topLeft:
                            let clampedDX = max(-x, min(w - minSize, dx))
                            let clampedDY = max(-y, min(h - minSize, dy))
                            x += clampedDX; w -= clampedDX
                            y += clampedDY; h -= clampedDY
                        case .topRight:
                            let clampedW = max(minSize, min(1 - x, w + dx))
                            let clampedDY = max(-y, min(h - minSize, dy))
                            w = clampedW
                            y += clampedDY; h -= clampedDY
                        case .bottomLeft:
                            let clampedDX = max(-x, min(w - minSize, dx))
                            let clampedH = max(minSize, min(1 - y, h + dy))
                            x += clampedDX; w -= clampedDX
                            h = clampedH
                        case .bottomRight:
                            w = max(minSize, min(1 - x, w + dx))
                            h = max(minSize, min(1 - y, h + dy))
                        }

                        cropX = x; cropY = y; cropW = w; cropH = h
                    }
                    .onEnded { _ in dragStartRect = nil }
            )
    }

    private func presetCropButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.bordered)
            .controlSize(.small)
    }

    private func applyAspectRatioCrop(_ targetRatio: CGFloat) {
        let imgW = max(1, sourceImage.size.width)
        let imgH = max(1, sourceImage.size.height)
        let currentRatio = imgW / imgH

        withAnimation(.easeInOut(duration: 0.2)) {
            if currentRatio > targetRatio {
                let normalizedW = targetRatio / currentRatio
                cropW = max(0.12, min(1, normalizedW))
                cropH = 1.0
                cropX = (1.0 - cropW) * 0.5
                cropY = 0
            } else {
                let normalizedH = currentRatio / targetRatio
                cropW = 1.0
                cropH = max(0.12, min(1, normalizedH))
                cropX = 0
                cropY = (1.0 - cropH) * 0.5
            }
        }
    }

    private func fittedSize(for aspect: CGFloat, inside bounds: CGSize) -> CGSize {
        guard bounds.width > 10 && bounds.height > 10 else { return CGSize(width: 240, height: 240) }
        let boundsAspect = bounds.width / bounds.height
        if aspect > boundsAspect {
            return CGSize(width: bounds.width, height: bounds.width / aspect)
        } else {
            return CGSize(width: bounds.height * aspect, height: bounds.height)
        }
    }

    private static func normalizeDegrees(_ raw: Double) -> Double {
        var angle = raw.truncatingRemainder(dividingBy: 360)
        if angle > 180 { angle -= 360 }
        if angle < -180 { angle += 360 }
        return angle
    }

    private func commitChanges() {
        var updated = element
        let newCrop = CodableRect(
            x: Double(cropX),
            y: Double(cropY),
            width: Double(cropW),
            height: Double(cropH)
        )
        updated.cropRectNormalized = newCrop

        // Adjust displayed aspect ratio smoothly to match the newly cropped pixel dimensions
        let croppedPixelW = sourceImage.size.width * cropW
        let croppedPixelH = sourceImage.size.height * cropH
        if croppedPixelW > 1 && croppedPixelH > 1 {
            let currentArea = updated.transform.size.width * updated.transform.size.height
            let newAspect = Double(croppedPixelW / croppedPixelH)
            if newAspect.isFinite && newAspect > 0.05 && newAspect < 20.0 {
                let newHeight = sqrt(max(3600, currentArea) / newAspect)
                let newWidth = newHeight * newAspect
                if newWidth.isFinite && newHeight.isFinite {
                    updated.transform.size = CodableSize(
                        width: max(60, min(680, round(newWidth))),
                        height: max(60, min(880, round(newHeight)))
                    )
                }
            }
        }

        updated.transform.opacity = opacity
        updated.transform.rotationRadians = rotationDegrees * .pi / 180.0
        updated.transform.scale = scale
        updated.cornerRadius = cornerRadius
        updated.showsShadow = showsShadow

        onCommit(updated)
        dismiss()
    }
}
