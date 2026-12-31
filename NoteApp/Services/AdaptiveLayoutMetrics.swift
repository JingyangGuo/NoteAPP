import SwiftUI
import UIKit
import CoreHaptics

// MARK: - Responsive Window Width Tiers

/// Layout tier derived from the live scene/window bounds (not merely static device screen size),
/// ensuring smooth adaptation across:
/// - Slide Over / 1/3 Split View (`.compact`)
/// - iPad mini 8.3" Portrait / 1/2 Split View (`.narrow`)
/// - iPad 10.9" / iPad Air 11" / iPad Pro 11" / 2/3 Split View (`.regular`)
/// - iPad Air 13" / iPad Pro 13" / External Display / Apple Duo unfolded dual-pane (`.expanded`)
public enum AdaptiveSizeTier: String, CaseIterable, Sendable {
    case compact   // < 540 pt (Slide Over, narrow Stage Manager window, 1/3 Split View)
    case narrow    // 540 ..< 780 pt (iPad mini portrait, 1/2 Split View)
    case regular   // 780 ..< 1060 pt (10.9"-11" iPad portrait/landscape, 2/3 Split View)
    case expanded  // >= 1060 pt (12.9"-13" iPad, landscape wide, External Display, Apple Duo)

    public var displayName: String {
        switch self {
        case .compact: return "紧凑分屏 / 侧拉窗口"
        case .narrow: return "小屏 iPad / 半屏分屏"
        case .regular: return "标准 iPad 布局"
        case .expanded: return "大屏 iPad / 双屏展开"
        }
    }
}

// MARK: - Hardware Capability & Form-Factor Profile

public enum iPadDisplayClass: String, Sendable {
    case mini8_3 = "iPad mini (8.3\")"
    case standard10_9To11 = "iPad / Air / Pro (10.9\"–11\")"
    case large12_9To13 = "iPad Air / Pro (12.9\"–13\")"
    case ultraWideOrDuo = "宽幅外接屏 / 双屏形态 (Duo)"
}

/// Runtime hardware capability inspector that avoids hardcoding assumptions about
/// Apple Pencil Pro, Hover, Taptic Engine, or fixed screen dimensions.
public struct DeviceHardwareProfile: Sendable {
    public let displayClass: iPadDisplayClass
    public let isExternalDisplayScene: Bool
    public let supportsCoreHaptics: Bool
    public let nativeScreenBounds: CGSize

    @MainActor
    public static func current(for windowSize: CGSize) -> DeviceHardwareProfile {
        let windowScenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = windowScenes.first(where: { $0.activationState == .foregroundActive }) ?? windowScenes.first
        let screenSize = activeScene?.screen.bounds.size ?? windowSize
        let longEdge = max(screenSize.width, screenSize.height)
        let shortEdge = min(screenSize.width, screenSize.height)
        let activeLong = max(windowSize.width, windowSize.height)
        let activeShort = max(1, min(windowSize.width, windowSize.height))
        let aspect = activeLong / activeShort

        let displayClass: iPadDisplayClass
        if activeLong >= 1480 || (windowSize.width >= 1220 && aspect >= 1.55) {
            displayClass = .ultraWideOrDuo
        } else if longEdge >= 1340 {
            displayClass = .large12_9To13
        } else if shortEdge <= 760 && longEdge <= 1160 {
            displayClass = .mini8_3
        } else {
            displayClass = .standard10_9To11
        }

        let uniqueScreens = Set(windowScenes.map { ObjectIdentifier($0.screen) })
        let isExternal = (uniqueScreens.count > 1) && (windowSize.width > longEdge || windowSize.height > longEdge)
        let haptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics

        return DeviceHardwareProfile(
            displayClass: displayClass,
            isExternalDisplayScene: isExternal,
            supportsCoreHaptics: haptics,
            nativeScreenBounds: screenSize
        )
    }
}

// MARK: - Unified Adaptive Layout Metrics

/// Single source of truth for responsive dimensions, toolbar density, sidebar behavior,
/// sheet bounds, and dual-screen / foldable hinge safe gutters across all iPad models and Apple Duo.
public struct AdaptiveLayoutMetrics: Equatable, Sendable {
    public let viewportSize: CGSize
    public let isCompactHorizontalClass: Bool

    public init(size: CGSize, horizontalSizeClass: UserInterfaceSizeClass?) {
        self.viewportSize = size
        self.isCompactHorizontalClass = (horizontalSizeClass == .compact)
    }

    public var width: CGFloat { max(320, viewportSize.width) }
    public var height: CGFloat { max(320, viewportSize.height) }

    public var aspectRatio: CGFloat {
        width / max(1, height)
    }

    public var isLandscape: Bool {
        width > height
    }

    public var tier: AdaptiveSizeTier {
        if isCompactHorizontalClass || width < 540 {
            return .compact
        } else if width < 780 {
            return .narrow
        } else if width < 1060 {
            return .regular
        } else {
            return .expanded
        }
    }

    // MARK: - Dual-Screen / Foldable (Apple Duo) & Wide Split Ergonomics

    /// True when the window spans a wide book-like or dual-display / foldable aspect ratio
    /// where two-page spread or side-by-side windows excel.
    public var isDualPaneOptimal: Bool {
        (width >= 960 && aspectRatio >= 1.18) || width >= 1180
    }

    /// Safe center gutter between left/right pages in Two-Page Spread mode.
    /// Prevents interactive buttons, text, or canvas edges from sitting directly across
    /// a foldable display crease / dual-screen hinge seam.
    public var dualScreenHingeGutter: CGFloat {
        switch tier {
        case .compact: return 0
        case .narrow: return 10
        case .regular: return 16
        case .expanded: return isDualPaneOptimal ? 24 : 18
        }
    }

    /// Whether Two-Page Spread should stack vertically (top reference + bottom active canvas)
    /// instead of squeezing two unreadable narrow columns in Slide Over / 1/3 Split View.
    public var shouldStackSpreadVertically: Bool {
        tier == .compact || (tier == .narrow && !isLandscape)
    }

    // MARK: - Workspace & Page Sidebar

    /// In Slide Over / narrow Split View, present page sidebar as a floating overlay drawer
    /// so the writing canvas keeps 100% width.
    public var shouldOverlayPageSidebar: Bool {
        tier == .compact
    }

    /// On iPad mini portrait and 1/2 Split View, start with sidebar hidden for maximum writing space.
    public var defaultSidebarVisible: Bool {
        tier == .regular || tier == .expanded
    }

    public var pageSidebarWidth: CGFloat {
        switch tier {
        case .compact: return min(240, width * 0.72)
        case .narrow: return 168
        case .regular: return 192
        case .expanded: return 216
        }
    }

    // MARK: - Canvas Toolbar Responsiveness

    public var usesCompactToolbarLabels: Bool {
        tier == .compact || tier == .narrow
    }

    public var showsDirectExportButtonInToolbar: Bool {
        tier == .regular || tier == .expanded
    }

    public var toolbarHorizontalPadding: CGFloat {
        switch tier {
        case .compact: return 6
        case .narrow: return 8
        case .regular: return 12
        case .expanded: return 14
        }
    }

    public var modePillMaxWidth: CGFloat {
        switch tier {
        case .compact: return max(120, width - 210)
        case .narrow: return 250
        case .regular: return 400
        case .expanded: return 500
        }
    }

    // MARK: - Bookshelf / Library Grid Metrics

    public var libraryGridPadding: CGFloat {
        switch tier {
        case .compact: return 14
        case .narrow: return 18
        case .regular: return 22
        case .expanded: return 26
        }
    }

    public var notebookCardMinimumWidth: CGFloat {
        switch tier {
        case .compact: return 132
        case .narrow: return 150
        case .regular: return 168
        case .expanded: return 184
        }
    }

    public var notebookCardMaximumWidth: CGFloat {
        switch tier {
        case .compact: return 170
        case .narrow: return 190
        case .regular: return 210
        case .expanded: return 230
        }
    }

    public var folderCardMinimumWidth: CGFloat {
        switch tier {
        case .compact: return 148
        case .narrow: return 168
        case .regular: return 184
        case .expanded: return 208
        }
    }

    // MARK: - Ad Banner Ergonomics

    /// Standard IAB adaptive banner height: 50pt on compact/narrow, 60-66pt leaderboard strip on regular/expanded iPads.
    public var adaptiveBannerHeight: CGFloat {
        switch tier {
        case .compact: return 50
        case .narrow: return 54
        case .regular: return 60
        case .expanded: return 64
        }
    }

    // MARK: - Adaptive Modal Sheet Constraints

    /// Safe minimum width for sheets so they never clip off-screen in Slide Over or iPad mini.
    public func safeSheetMinWidth(ideal: CGFloat) -> CGFloat {
        min(ideal, max(300, width - 24))
    }

    public func safeSheetMinHeight(ideal: CGFloat) -> CGFloat {
        min(ideal, max(360, height - 48))
    }
}

// MARK: - SwiftUI Environment Key

private struct AdaptiveLayoutMetricsKey: EnvironmentKey {
    static let defaultValue = AdaptiveLayoutMetrics(
        size: CGSize(width: 1024, height: 768),
        horizontalSizeClass: .regular
    )
}

public extension EnvironmentValues {
    var adaptiveMetrics: AdaptiveLayoutMetrics {
        get { self[AdaptiveLayoutMetricsKey.self] }
        set { self[AdaptiveLayoutMetricsKey.self] = newValue }
    }
}

/// View modifier that measures the active scene/window container continuously
/// (handling Split View resizing, Stage Manager drag-resize, rotation, External Display, and Duo fold/unfold)
/// without stripping safe areas or shrinking when the software keyboard appears.
public struct AdaptiveMetricsInjector: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var measuredSize: CGSize = CGSize(width: 1024, height: 768)

    public init() {}

    public func body(content: Content) -> some View {
        let metrics = AdaptiveLayoutMetrics(
            size: measuredSize,
            horizontalSizeClass: horizontalSizeClass
        )
        content
            .environment(\.adaptiveMetrics, metrics)
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            updateMeasuredSize(proxy.size)
                        }
                        .onChange(of: proxy.size) { _, newSize in
                            updateMeasuredSize(newSize)
                        }
                }
                // `.all` ignores both container safe areas and keyboard insets so typing never
                // collapses `metrics.height` or tears down spread/sheet layouts.
                .ignoresSafeArea(.all)
            )
    }

    private func updateMeasuredSize(_ newSize: CGSize) {
        guard newSize.width >= 200, newSize.height >= 200 else { return }
        if abs(newSize.width - measuredSize.width) > 1 || abs(newSize.height - measuredSize.height) > 1 {
            measuredSize = newSize
        }
    }
}

public struct AdaptiveSheetFrameModifier: ViewModifier {
    @Environment(\.adaptiveMetrics) private var metrics
    let idealWidth: CGFloat
    let idealHeight: CGFloat

    public func body(content: Content) -> some View {
        content.frame(
            minWidth: metrics.safeSheetMinWidth(ideal: idealWidth),
            minHeight: metrics.safeSheetMinHeight(ideal: idealHeight)
        )
    }
}

public extension View {
    func injectAdaptiveMetrics() -> some View {
        modifier(AdaptiveMetricsInjector())
    }

    /// Adaptive modal sheet sizing that honors ideal dimensions on 11"/13"/Duo iPads
    /// while safely clamping on iPad mini, 1/2 Split View, and Slide Over windows.
    func adaptiveSheetFrame(idealWidth: CGFloat, idealHeight: CGFloat) -> some View {
        modifier(AdaptiveSheetFrameModifier(idealWidth: idealWidth, idealHeight: idealHeight))
    }
}
