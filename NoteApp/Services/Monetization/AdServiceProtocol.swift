import Foundation
import UIKit

// MARK: - Ad Placements & Models

/// Pre-defined monetization placements reserved across the application UI.
/// Swap in production Unit IDs via `AdSDKConfiguration` when integrating AdMob, Pangle/穿山甲, or AppLovin MAX.
public enum AdPlacement: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Adaptive banner docked cleanly at the bottom of the Bookshelf (`LibraryRootView`).
    case libraryBottomBanner = "ad_slot_library_bottom_banner"
    /// Non-intrusive interstitial hook triggered after exporting a notebook to PDF (`PDFExportSheet`).
    case pdfExportInterstitial = "ad_slot_pdf_export_interstitial"
    /// Optional rewarded video hook for unlocking premium templates or extra cloud backup quota.
    case templateUnlockRewarded = "ad_slot_template_unlock_rewarded"
    /// Reserved native inline card slot inside the Library bookshelf grid/list.
    case libraryShelfNative = "ad_slot_library_shelf_native"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .libraryBottomBanner: return "书架底部横幅广告位 (Adaptive Banner)"
        case .pdfExportInterstitial: return "PDF 导出完成后插屏广告位 (Interstitial)"
        case .templateUnlockRewarded: return "模板/权益激励视频广告位 (Rewarded)"
        case .libraryShelfNative: return "书架信息流原生广告位 (Native)"
        }
    }

    public var defaultPlaceholderUnitID: String {
        switch self {
        case .libraryBottomBanner: return "ca-app-pub-REPLACE_WITH_BANNER_UNIT_ID"
        case .pdfExportInterstitial: return "ca-app-pub-REPLACE_WITH_INTERSTITIAL_UNIT_ID"
        case .templateUnlockRewarded: return "ca-app-pub-REPLACE_WITH_REWARDED_UNIT_ID"
        case .libraryShelfNative: return "ca-app-pub-REPLACE_WITH_NATIVE_UNIT_ID"
        }
    }
}

public enum AdLoadState: Equatable, Sendable {
    case idle
    case loading
    case ready
    case disabled
    case failed(String)

    public var label: String {
        switch self {
        case .idle: return "待加载"
        case .loading: return "加载中"
        case .ready: return "已就绪"
        case .disabled: return "已关闭"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

public enum AdConsentStatus: String, Sendable {
    case notDetermined = "未询问"
    case authorized = "已授权个性化广告"
    case denied = "仅非个性化广告"
    case restricted = "受系统限制"
}

public struct AdRewardResult: Sendable {
    public let placement: AdPlacement
    public let rewardType: String
    public let amount: Int
    public let granted: Bool

    public init(placement: AdPlacement, rewardType: String, amount: Int, granted: Bool) {
        self.placement = placement
        self.rewardType = rewardType
        self.amount = amount
        self.granted = granted
    }
}

/// Centralized configuration injected into `AdManager.shared.configure(...)` at app launch.
public struct AdSDKConfiguration: Codable, Equatable, Sendable {
    public var appID: String
    public var unitIDs: [AdPlacement: String]
    /// Keep `false` until real Ad SDK credentials and review approval are in place.
    public var isProductionAdsEnabled: Bool
    public var testDeviceIdentifiers: [String]
    /// Frequency cap between interstitial displays (seconds).
    public var minimumInterstitialIntervalSeconds: TimeInterval

    public init(
        appID: String = "ca-app-pub-REPLACE_WITH_APP_ID",
        unitIDs: [AdPlacement: String] = Dictionary(
            uniqueKeysWithValues: AdPlacement.allCases.map { ($0, $0.defaultPlaceholderUnitID) }
        ),
        isProductionAdsEnabled: Bool = false,
        testDeviceIdentifiers: [String] = [],
        minimumInterstitialIntervalSeconds: TimeInterval = 180
    ) {
        self.appID = appID
        self.unitIDs = unitIDs
        self.isProductionAdsEnabled = isProductionAdsEnabled
        self.testDeviceIdentifiers = testDeviceIdentifiers
        self.minimumInterstitialIntervalSeconds = minimumInterstitialIntervalSeconds
    }

    public func unitID(for placement: AdPlacement) -> String {
        unitIDs[placement] ?? placement.defaultPlaceholderUnitID
    }
}

// MARK: - Pluggable Ad Provider Protocol

/// Adapter boundary isolating all UI from third-party advertising SDKs.
/// To integrate Google AdMob (`GoogleMobileAds`), Pangle/穿山甲 (`BUAdSDK`), or AppLovin MAX:
/// 1. Implement a concrete class conforming to `AdProviderProtocol`.
/// 2. Call `AdManager.shared.registerProvider(YourLiveAdProvider(), configuration: liveConfig)` in `NoteStudioApp.init()`.
@MainActor
public protocol AdProviderProtocol: AnyObject {
    var providerName: String { get }
    var isSDKInitialized: Bool { get }
    var isLiveNetworkProvider: Bool { get }

    func initialize(configuration: AdSDKConfiguration) async
    func requestTrackingConsentIfNeeded() async -> AdConsentStatus
    func preloadAd(for placement: AdPlacement) async -> AdLoadState
    func presentInterstitial(for placement: AdPlacement, from viewController: UIViewController?) async -> Bool
    func presentRewarded(for placement: AdPlacement, from viewController: UIViewController?) async -> AdRewardResult
    /// Returns a live native SDK banner `UIView` sized for `width`, or `nil` when using the placeholder adapter.
    func makeBannerView(for placement: AdPlacement, width: CGFloat, height: CGFloat) -> UIView?
}

// MARK: - Default Reserved Stub Provider

/// Safe zero-dependency adapter active by default before a third-party Ad SDK is linked.
@MainActor
public final class PlaceholderAdProvider: AdProviderProtocol {
    public let providerName: String = "Reserved Stub Provider（已预留第三方广告 SDK 接入层）"
    public private(set) var isSDKInitialized: Bool = false
    public let isLiveNetworkProvider: Bool = false

    private var activeConfig = AdSDKConfiguration()

    public init() {}

    public func initialize(configuration: AdSDKConfiguration) async {
        activeConfig = configuration
        isSDKInitialized = true
    }

    public func requestTrackingConsentIfNeeded() async -> AdConsentStatus {
        // Production adapter invokes `ATTrackingManager.requestTrackingAuthorization()` here
        // after presenting a pre-permission explanation on iPadOS 18.
        return .notDetermined
    }

    public func preloadAd(for placement: AdPlacement) async -> AdLoadState {
        guard activeConfig.isProductionAdsEnabled else {
            return .disabled
        }
        return .ready
    }

    public func presentInterstitial(for placement: AdPlacement, from viewController: UIViewController?) async -> Bool {
        guard activeConfig.isProductionAdsEnabled else { return false }
        return true
    }

    public func presentRewarded(for placement: AdPlacement, from viewController: UIViewController?) async -> AdRewardResult {
        guard activeConfig.isProductionAdsEnabled else {
            return AdRewardResult(placement: placement, rewardType: "template_trial", amount: 1, granted: false)
        }
        return AdRewardResult(placement: placement, rewardType: "template_trial", amount: 1, granted: true)
    }

    public func makeBannerView(for placement: AdPlacement, width: CGFloat, height: CGFloat) -> UIView? {
        // Live providers return GADBannerView / BUNativeExpressBannerView here.
        return nil
    }
}
