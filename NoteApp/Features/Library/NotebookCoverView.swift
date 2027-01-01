import SwiftUI
import UIKit

/// Physical stationery-inspired GoodNotes-style notebook cover supporting 7 distinct craft styles,
/// automatic foreground contrast adaptation, spine detailing, and stacked page edge thickness.
public struct NotebookCoverView: View {
    public let title: String
    public let subtitle: String
    public let badgeSymbol: String
    public let coverStyle: CoverStyle
    public let primaryColorHex: String
    public let accentColorHex: String
    public let customCoverImage: UIImage?
    public let showTitleOverlayOnCustomImage: Bool
    public let customCoverDimOpacity: Double
    public let titleOffsetX: Double
    public let titleOffsetY: Double
    public var isTitleDraggable: Bool
    public var onTitleOffsetChanged: ((Double, Double) -> Void)?
    public let paperTemplate: PaperTemplate
    public let pageCount: Int
    public let isFavorite: Bool
    public var showsBadges: Bool
    private let lazyCoverNotebookID: UUID?
    private let lazyCoverFileName: String?

    @State private var asyncLoadedCoverImage: UIImage?
    @State private var dragStartOffset: CGPoint?
    @State private var isDraggingTitle: Bool = false
    @State private var snappedX: Bool = false
    @State private var snappedY: Bool = false

    public init(
        title: String,
        subtitle: String = "",
        badgeSymbol: String = "",
        coverStyle: CoverStyle,
        primaryColorHex: String,
        accentColorHex: String,
        customCoverImage: UIImage? = nil,
        showTitleOverlayOnCustomImage: Bool = true,
        customCoverDimOpacity: Double = 0.18,
        titleOffsetX: Double = 0.0,
        titleOffsetY: Double = 0.0,
        isTitleDraggable: Bool = false,
        onTitleOffsetChanged: ((Double, Double) -> Void)? = nil,
        paperTemplate: PaperTemplate,
        pageCount: Int = 1,
        isFavorite: Bool = false,
        showsBadges: Bool = true
    ) {
        self.title = title
        self.subtitle = subtitle
        self.badgeSymbol = badgeSymbol
        self.coverStyle = coverStyle
        self.primaryColorHex = primaryColorHex
        self.accentColorHex = accentColorHex
        self.customCoverImage = customCoverImage
        self.showTitleOverlayOnCustomImage = showTitleOverlayOnCustomImage
        self.customCoverDimOpacity = customCoverDimOpacity
        self.titleOffsetX = titleOffsetX
        self.titleOffsetY = titleOffsetY
        self.isTitleDraggable = isTitleDraggable
        self.onTitleOffsetChanged = onTitleOffsetChanged
        self.paperTemplate = paperTemplate
        self.pageCount = pageCount
        self.isFavorite = isFavorite
        self.showsBadges = showsBadges
        self.lazyCoverNotebookID = nil
        self.lazyCoverFileName = nil
    }

    public init(notebook: Notebook, showsBadges: Bool = true) {
        let coverFileName: String? = {
            guard let name = notebook.customCoverImageFileName, !name.isEmpty else { return nil }
            return name
        }()
        // Fast-path zero-I/O memory cache check; disk decoding happens asynchronously in `.task` on cache miss.
        let memCachedCover: UIImage? = coverFileName.flatMap {
            NoteStorageManager.shared.cachedCustomCoverImageInMemory(fileName: $0, in: notebook.id)
        }
        self.title = notebook.title
        self.subtitle = notebook.coverSubtitle
        self.badgeSymbol = notebook.coverBadgeSymbol
        self.coverStyle = notebook.coverStyle
        self.primaryColorHex = notebook.coverColorHex
        self.accentColorHex = notebook.coverAccentColorHex
        self.customCoverImage = memCachedCover
        self.showTitleOverlayOnCustomImage = notebook.customCoverShowTitleOverlay
        self.customCoverDimOpacity = notebook.customCoverDimOpacity
        self.titleOffsetX = notebook.coverTitleOffsetX
        self.titleOffsetY = notebook.coverTitleOffsetY
        self.isTitleDraggable = false
        self.onTitleOffsetChanged = nil
        self.paperTemplate = notebook.defaultPaperTemplate
        self.pageCount = notebook.pageCount
        self.isFavorite = notebook.isFavorite
        self.showsBadges = showsBadges
        self.lazyCoverNotebookID = (memCachedCover == nil && coverFileName != nil) ? notebook.id : nil
        self.lazyCoverFileName = (memCachedCover == nil) ? coverFileName : nil
    }

    private var effectiveCustomCoverImage: UIImage? {
        customCoverImage ?? asyncLoadedCoverImage
    }

    private var lazyCoverTaskKey: String {
        let hasDirectImage = (customCoverImage != nil)
        guard let nbID = lazyCoverNotebookID, let file = lazyCoverFileName else {
            return "none-\(hasDirectImage)"
        }
        return "\(nbID.uuidString)-\(file)-\(hasDirectImage)"
    }

    private var primaryColor: Color { Color(hex: primaryColorHex) }
    private var accentColor: Color { Color(hex: accentColorHex) }

    private var isLightCover: Bool {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 1
        UIColor(hex: primaryColorHex).getRed(&r, green: &g, blue: &b, alpha: &a)
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        return luminance > 0.66
    }

    private var titleTextColor: Color {
        isLightCover ? Color(hex: "#1F2430") : .white
    }

    private var subtleOverlayColor: Color {
        isLightCover ? Color.black.opacity(0.10) : Color.white.opacity(0.18)
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let cornerRadius = max(8, width * 0.06)
            let pageEdgeThickness = max(4, width * 0.025)

            ZStack(alignment: .leading) {
                // Stacked white paper edge peeking out on the right side
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: "#EFECE6"), Color(hex: "#FCFBF8"), Color(hex: "#E4DFD5")],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.75)
                    )
                    .padding(.vertical, 3)

                // Front hardcover surface
                ZStack {
                    coverSurface(width: width - pageEdgeThickness, height: height)

                    // Center magnetic snap crosshairs shown while dragging cover title
                    if isTitleDraggable && isDraggingTitle {
                        Canvas { ctx, sz in
                            var guides = Path()
                            if snappedX {
                                guides.move(to: CGPoint(x: sz.width * 0.5, y: 0))
                                guides.addLine(to: CGPoint(x: sz.width * 0.5, y: sz.height))
                            }
                            if snappedY {
                                guides.move(to: CGPoint(x: 0, y: sz.height * 0.5))
                                guides.addLine(to: CGPoint(x: sz.width, y: sz.height * 0.5))
                            }
                            ctx.stroke(
                                guides,
                                with: .color(Color.white.opacity(0.8)),
                                style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])
                            )
                        }
                        .allowsHitTesting(false)
                    }

                    coverContentOverlay(width: width - pageEdgeThickness, height: height)

                    // Subtle top-left gloss & inner bevel border
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.32), Color.black.opacity(0.16)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                }
                .frame(width: max(20, width - pageEdgeThickness), height: height)
                .coordinateSpace(name: "coverStage")
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: max(4, cornerRadius * 0.45),
                        bottomLeadingRadius: max(4, cornerRadius * 0.45),
                        bottomTrailingRadius: cornerRadius,
                        topTrailingRadius: cornerRadius,
                        style: .continuous
                    )
                )
                .shadow(color: Color.black.opacity(0.18), radius: 8, x: 2, y: 5)
            }
        }
        .aspectRatio(0.74, contentMode: .fit)
        .task(id: lazyCoverTaskKey) {
            guard customCoverImage == nil,
                  let nbID = lazyCoverNotebookID,
                  let fileName = lazyCoverFileName else {
                asyncLoadedCoverImage = nil
                return
            }
            asyncLoadedCoverImage = nil
            let decoded = await Task.detached(priority: .userInitiated) {
                NoteStorageManager.shared.loadCustomCoverImage(fileName: fileName, in: nbID)
            }.value
            if !Task.isCancelled {
                asyncLoadedCoverImage = decoded
            }
        }
    }

    @ViewBuilder
    private func coverSurface(width: CGFloat, height: CGFloat) -> some View {
        if let activeCustomCover = effectiveCustomCoverImage {
            ZStack(alignment: .leading) {
                Image(uiImage: activeCustomCover)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: max(20, width), height: max(20, height))
                    .clipped()

                // Subtle adjustable scrim for title legibility
                Color.black.opacity(max(0, min(0.65, customCoverDimOpacity)))

                // Realistic hardcover spine crease shadow along left edge
                LinearGradient(
                    colors: [Color.black.opacity(0.32), Color.white.opacity(0.16), Color.clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: max(12, width * 0.09))
            }
        } else {
            presetCoverSurface(width: width, height: height)
        }
    }

    @ViewBuilder
    private func presetCoverSurface(width: CGFloat, height: CGFloat) -> some View {
        switch coverStyle {
        case .classic:
            ZStack(alignment: .leading) {
                primaryColor
                // Contrasting bound cloth spine
                Rectangle()
                    .fill(accentColor)
                    .frame(width: max(14, width * 0.14))
                // Vertical hinge crease
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [Color.black.opacity(0.28), Color.white.opacity(0.22), Color.clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: 5)
                    .offset(x: max(14, width * 0.14))
            }

        case .minimal:
            ZStack(alignment: .leading) {
                LinearGradient(
                    colors: [primaryColor, primaryColor.opacity(0.92)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Rectangle()
                    .fill(Color.black.opacity(0.14))
                    .frame(width: 3)
                    .offset(x: max(10, width * 0.08))
            }

        case .leather:
            ZStack {
                LinearGradient(
                    colors: [primaryColor, accentColor.opacity(0.88)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                // Fine debossed leather stitching frame
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        titleTextColor.opacity(0.28),
                        style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])
                    )
                    .padding(max(8, width * 0.065))

                // Elastic closure strap on the right side
                HStack {
                    Spacer()
                    Rectangle()
                        .fill(accentColor)
                        .frame(width: max(8, width * 0.065))
                        .shadow(color: Color.black.opacity(0.25), radius: 2, x: -1, y: 0)
                        .padding(.trailing, max(10, width * 0.09))
                }
            }

        case .gradient:
            LinearGradient(
                stops: [
                    .init(color: primaryColor, location: 0.0),
                    .init(color: primaryColor.opacity(0.86), location: 0.45),
                    .init(color: accentColor, location: 1.0)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .overlay(
                Circle()
                    .fill(Color.white.opacity(0.16))
                    .frame(width: width * 0.9, height: width * 0.9)
                    .blur(radius: 26)
                    .offset(x: -width * 0.25, y: -height * 0.35)
            )

        case .gridPattern:
            ZStack {
                primaryColor
                Canvas { ctx, size in
                    let step = max(12, size.width / 10)
                    var path = Path()
                    var x: CGFloat = 0
                    while x <= size.width {
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: size.height))
                        x += step
                    }
                    var y: CGFloat = 0
                    while y <= size.height {
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                        y += step
                    }
                    ctx.stroke(path, with: .color(subtleOverlayColor), lineWidth: 0.9)
                }
            }

        case .botanical:
            ZStack {
                primaryColor
                Canvas { ctx, size in
                    // Layered organic stripe bands & leaf arcs
                    let stripeCount = 5
                    let stripeWidth = size.width / CGFloat(stripeCount * 2)
                    for i in 0..<stripeCount {
                        let rect = CGRect(
                            x: CGFloat(i * 2) * stripeWidth + stripeWidth * 0.35,
                            y: 0,
                            width: stripeWidth * 0.7,
                            height: size.height
                        )
                        ctx.fill(Path(rect), with: .color(accentColor.opacity(0.28)))
                    }

                    // Minimal botanical curved frond accent in bottom corner
                    var frond = Path()
                    frond.move(to: CGPoint(x: size.width * 0.72, y: size.height * 0.96))
                    frond.addQuadCurve(
                        to: CGPoint(x: size.width * 0.94, y: size.height * 0.64),
                        control: CGPoint(x: size.width * 0.74, y: size.height * 0.76)
                    )
                    ctx.stroke(frond, with: .color(subtleOverlayColor.opacity(1.5)), lineWidth: 1.6)

                    for step in stride(from: 0.15, through: 0.85, by: 0.22) {
                        let cx = size.width * (0.76 + step * 0.14)
                        let cy = size.height * (0.90 - step * 0.22)
                        let leaf = Path(ellipseIn: CGRect(x: cx - 9, y: cy - 4, width: 18, height: 8))
                        ctx.fill(leaf, with: .color(subtleOverlayColor))
                    }
                }
            }

        case .geometric:
            ZStack {
                primaryColor
                Canvas { ctx, size in
                    // Bauhaus diagonal block & circle composition
                    var tri = Path()
                    tri.move(to: CGPoint(x: 0, y: size.height * 0.56))
                    tri.addLine(to: CGPoint(x: size.width, y: size.height * 0.34))
                    tri.addLine(to: CGPoint(x: size.width, y: size.height))
                    tri.addLine(to: CGPoint(x: 0, y: size.height))
                    tri.closeSubpath()
                    ctx.fill(tri, with: .color(accentColor.opacity(0.65)))

                    let circleRadius = size.width * 0.32
                    let circleRect = CGRect(
                        x: size.width * 0.56 - circleRadius,
                        y: size.height * 0.22 - circleRadius * 0.4,
                        width: circleRadius * 2,
                        height: circleRadius * 2
                    )
                    ctx.fill(Path(ellipseIn: circleRect), with: .color(Color.white.opacity(isLightCover ? 0.35 : 0.14)))
                }
            }
        }
    }

    @ViewBuilder
    private func coverContentOverlay(width: CGFloat, height: CGFloat) -> some View {
        let isCompact = width < 130
        let leftInset: CGFloat = (effectiveCustomCoverImage == nil && coverStyle == .classic) ? max(22, width * 0.19) : max(12, width * 0.10)
        let cleanSubtitle = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSymbol = badgeSymbol.trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(alignment: .leading, spacing: 6) {
            // Top badges row
            if showsBadges {
                HStack {
                    if isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: isCompact ? 10 : 12, weight: .bold))
                            .foregroundStyle(.yellow)
                            .padding(5)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    Spacer()
                    Text("\(pageCount) 页")
                        .font(.system(size: isCompact ? 9 : 11, weight: .semibold, design: .rounded))
                        .foregroundStyle((effectiveCustomCoverImage != nil ? Color.white : titleTextColor).opacity(0.94))
                        .padding(.horizontal, isCompact ? 6 : 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(
                                    effectiveCustomCoverImage != nil
                                        ? Color.black.opacity(0.42)
                                        : (isLightCover ? Color.black.opacity(0.08) : Color.black.opacity(0.24))
                                )
                        )
                }
            }

            Spacer(minLength: 4)

            titleBlockView(width: width, height: height, isCompact: isCompact, cleanSubtitle: cleanSubtitle, cleanSymbol: cleanSymbol)
                .overlay {
                    if isTitleDraggable && (effectiveCustomCoverImage == nil || showTitleOverlayOnCustomImage) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isDraggingTitle ? Color.white : Color.white.opacity(0.55),
                                style: StrokeStyle(lineWidth: isDraggingTitle ? 1.8 : 1.0, dash: [4, 3])
                            )
                            .padding(-3)
                    }
                }
                .offset(
                    x: CGFloat(titleOffsetX) * width,
                    y: CGFloat(titleOffsetY) * height
                )
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("coverStage"))
                        .onChanged { value in
                            guard isTitleDraggable else { return }
                            if dragStartOffset == nil {
                                dragStartOffset = CGPoint(x: titleOffsetX, y: titleOffsetY)
                                isDraggingTitle = true
                            }
                            guard let start = dragStartOffset else { return }
                            let rawX = max(-0.34, min(0.34, Double(start.x) + Double(value.translation.width / max(1, width))))
                            let rawY = max(-0.36, min(0.36, Double(start.y) + Double(value.translation.height / max(1, height))))

                            let snapThreshold = 0.032
                            let newSnappedX = abs(rawX) < snapThreshold
                            let newSnappedY = abs(rawY) < snapThreshold
                            if (newSnappedX && !snappedX) || (newSnappedY && !snappedY) {
                                UISelectionFeedbackGenerator().selectionChanged()
                            }
                            snappedX = newSnappedX
                            snappedY = newSnappedY

                            let finalX = newSnappedX ? 0.0 : rawX
                            let finalY = newSnappedY ? 0.0 : rawY
                            onTitleOffsetChanged?(finalX, finalY)
                        }
                        .onEnded { _ in
                            dragStartOffset = nil
                            isDraggingTitle = false
                            snappedX = false
                            snappedY = false
                        }
                )

            Spacer(minLength: 4)
        }
        .padding(.leading, leftInset)
        .padding(.trailing, max(10, width * 0.09))
        .padding(.vertical, max(10, height * 0.075))
    }

    @ViewBuilder
    private func titleBlockView(
        width: CGFloat,
        height: CGFloat,
        isCompact: Bool,
        cleanSubtitle: String,
        cleanSymbol: String
    ) -> some View {
            if effectiveCustomCoverImage != nil {
                if showTitleOverlayOnCustomImage {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            if !cleanSymbol.isEmpty {
                                Image(systemName: cleanSymbol)
                                    .font(.system(size: isCompact ? 11 : 14, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                            Text(title.isEmpty ? "未命名笔记本" : title)
                                .font(.system(size: isCompact ? 12 : 16, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }

                        if !cleanSubtitle.isEmpty {
                            Text(cleanSubtitle)
                                .font(.system(size: isCompact ? 9 : 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.86))
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, isCompact ? 8 : 11)
                    .padding(.vertical, isCompact ? 7 : 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(.ultraThinMaterial)
                            .environment(\.colorScheme, .dark)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.8)
                    )
                }
            } else if coverStyle == .classic || coverStyle == .leather {
                VStack(alignment: .leading, spacing: 4) {
                    if !cleanSymbol.isEmpty {
                        Image(systemName: cleanSymbol)
                            .font(.system(size: isCompact ? 11 : 14, weight: .semibold))
                            .foregroundStyle(Color(hex: accentColorHex))
                    }

                    Text(title.isEmpty ? "未命名笔记本" : title)
                        .font(.system(size: isCompact ? 12 : 16, weight: .bold, design: .serif))
                        .foregroundStyle(Color(hex: "#1E222B"))
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)

                    if !cleanSubtitle.isEmpty {
                        Text(cleanSubtitle)
                            .font(.system(size: isCompact ? 8 : 10, weight: .medium))
                            .foregroundStyle(Color(hex: "#525866"))
                            .lineLimit(1)
                    }

                    Rectangle()
                        .fill(Color(hex: accentColorHex).opacity(0.45))
                        .frame(width: 24, height: 1.5)

                    Text(paperTemplate.displayName)
                        .font(.system(size: isCompact ? 8 : 10, weight: .medium))
                        .foregroundStyle(Color(hex: "#525866"))
                }
                .padding(.horizontal, isCompact ? 8 : 12)
                .padding(.vertical, isCompact ? 7 : 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(hex: "#FBF9F4").opacity(0.95))
                        .shadow(color: Color.black.opacity(0.14), radius: 3, x: 0, y: 1.5)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color(hex: accentColorHex).opacity(0.35), lineWidth: 1)
                )
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    if !cleanSymbol.isEmpty {
                        Image(systemName: cleanSymbol)
                            .font(.system(size: isCompact ? 13 : 17, weight: .semibold))
                            .foregroundStyle(titleTextColor.opacity(0.92))
                    }

                    Text(title.isEmpty ? "未命名笔记本" : title)
                        .font(.system(size: isCompact ? 13 : 17, weight: .bold, design: .rounded))
                        .foregroundStyle(titleTextColor)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .shadow(color: isLightCover ? .clear : Color.black.opacity(0.22), radius: 2, y: 1)

                    if !cleanSubtitle.isEmpty {
                        Text(cleanSubtitle)
                            .font(.system(size: isCompact ? 9 : 11, weight: .medium))
                            .foregroundStyle(titleTextColor.opacity(0.84))
                            .lineLimit(1)
                    }

                    HStack(spacing: 4) {
                        Image(systemName: paperTemplate.symbolName)
                            .font(.system(size: isCompact ? 8 : 10))
                        Text(paperTemplate.displayName)
                            .font(.system(size: isCompact ? 9 : 11, weight: .medium))
                    }
                    .foregroundStyle(titleTextColor.opacity(0.80))
                }
                .padding(.horizontal, coverStyle == .gradient ? 10 : 0)
                .padding(.vertical, coverStyle == .gradient ? 8 : 0)
                .background {
                    if coverStyle == .gradient {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(.ultraThinMaterial.opacity(0.65))
                    }
                }
            }
    }
}
