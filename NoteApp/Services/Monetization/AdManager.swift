import Foundation
import Observation
import UIKit

/// Application-wide monetization coordinator wrapping `AdProviderProtocol`.
/// Automatically suppresses all ads for signed-in Pro/Education users (`isAdFreeUser`),
/// enforces interstitial cooldowns, and exposes a developer preview switch so reserved slots
/// can be inspected on every iPad screen size before production Ad SDK keys are installed.
@MainActor
@Observable
public final class AdManager {
    public static let shared = AdManager()

    private static let previewToggleKey = "NoteApp.Dev.ShowsPlaceholderAdSlots"

    public private(set) var provider: AdProviderProtocol
    public private(set) var configuration: AdSDKConfiguration
    public private(set) var consentStatus: AdConsentStatus = .notDetermined
    public private(set) var placementStates: [AdPlacement: AdLoadState] = [:]
    public private(set) var impressionCounts: [AdPlacement: Int] = [:]
    public private(set) var lastEventSummary: String = "广告接口已就绪（当前为预留静音模式）"

    /// Automatically synced from `AuthManager` when user signs in as Pro/Education.
    public var isAdFreeUser: Bool = false {
        didSet {
            if isAdFreeUser {
                lastEventSummary = "当前账号享免广告权益，所有广告位已自动隐藏"
            }
        }
    }

    /// Developer preview switch allowing visual inspection of reserved banner/native placements
    /// without linking an external Ad SDK. Defaults to `false` for a clean writing experience.
    public var showsPlaceholderAdSlots: Bool {
        didSet {
            UserDefaults.standard.set(showsPlaceholderAdSlots, forKey: Self.previewToggleKey)
            lastEventSummary = showsPlaceholderAdSlots
                ? "已开启预留广告位占位预览（可在账号设置中关闭）"
                : "已关闭预留广告位占位预览"
        }
    }

    private var lastInterstitialShownAt: Date?

    private init() {
        self.provider = PlaceholderAdProvider()
        self.configuration = AdSDKConfiguration()
        self.showsPlaceholderAdSlots = UserDefaults.standard.bool(forKey: Self.previewToggleKey)
        for placement in AdPlacement.allCases {
            placementStates[placement] = .disabled
        }
    }

    // MARK: - Registration & Lifecycle

    /// Injects a real production Ad SDK provider (AdMob / Pangle / MAX) during app startup.
    public func registerProvider(
        _ newProvider: AdProviderProtocol,
        configuration newConfiguration: AdSDKConfiguration
    ) {
        self.provider = newProvider
        self.configuration = newConfiguration
        Task {
            await initializeIfNeeded()
        }
    }

    public func initializeIfNeeded() async {
        if !provider.isSDKInitialized {
            await provider.initialize(configuration: configuration)
        }
        consentStatus = await provider.requestTrackingConsentIfNeeded()
        for placement in AdPlacement.allCases {
            placementStates[placement] = await provider.preloadAd(for: placement)
        }
        lastEventSummary = "广告层初始化完成：\(provider.providerName)"
    }

    // MARK: - Eligibility Helpers

    /// Whether a banner or native slot should occupy layout space.
    public func shouldRenderSlot(for placement: AdPlacement) -> Bool {
        guard !isAdFreeUser else { return false }
        if configuration.isProductionAdsEnabled && provider.isLiveNetworkProvider {
            return true
        }
        return showsPlaceholderAdSlots
    }

    public var totalImpressions: Int {
        impressionCounts.values.reduce(0, +)
    }

    // MARK: - Presentation Hooks

    /// Safe post-action interstitial trigger (e.g., after PDF export completes).
    /// Honors VIP status, production toggle, and frequency capping automatically.
    @discardableResult
    public func presentInterstitialIfEligible(
        for placement: AdPlacement,
        from viewController: UIViewController? = nil
    ) async -> Bool {
        guard !isAdFreeUser else {
            lastEventSummary = "免广告会员跳过插屏：\(placement.rawValue)"
            return false
        }
        guard configuration.isProductionAdsEnabled else {
            lastEventSummary = "已触发插屏预留钩子（\(placement.rawValue)），未开启线上广告"
            return false
        }
        if let lastShown = lastInterstitialShownAt,
           Date().timeIntervalSince(lastShown) < configuration.minimumInterstitialIntervalSeconds {
            lastEventSummary = "插屏处于频控冷却期内，跳过展示"
            return false
        }

        let presenter = viewController ?? Self.activeTopViewController()
        let shown = await provider.presentInterstitial(for: placement, from: presenter)
        if shown {
            lastInterstitialShownAt = Date()
            recordImpression(for: placement)
            _ = await provider.preloadAd(for: placement)
        }
        return shown
    }

    /// Safe rewarded ad trigger (e.g., unlock premium template pack or cloud boost).
    public func presentRewardedAd(
        for placement: AdPlacement,
        from viewController: UIViewController? = nil
    ) async -> AdRewardResult {
        if isAdFreeUser {
            return AdRewardResult(placement: placement, rewardType: "vip_direct_unlock", amount: 1, granted: true)
        }
        let presenter = viewController ?? Self.activeTopViewController()
        let result = await provider.presentRewarded(for: placement, from: presenter)
        if result.granted {
            recordImpression(for: placement)
        }
        lastEventSummary = result.granted
            ? "激励广告发放奖励：\(result.rewardType) × \(result.amount)"
            : "激励广告未完成或处于预留关闭状态"
        return result
    }

    public func makeLiveBannerView(for placement: AdPlacement, width: CGFloat, height: CGFloat) -> UIView? {
        guard !isAdFreeUser, configuration.isProductionAdsEnabled else { return nil }
        let view = provider.makeBannerView(for: placement, width: width, height: height)
        if view != nil {
            // Defer observable state mutation out of SwiftUI's `updateUIView` layout pass.
            Task { @MainActor [weak self] in
                self?.recordImpression(for: placement)
            }
        }
        return view
    }

    public func recordImpression(for placement: AdPlacement) {
        impressionCounts[placement, default: 0] += 1
        lastEventSummary = "记录展示：\(placement.rawValue)（累计 \(impressionCounts[placement, default: 0]) 次）"
    }

    private static func activeTopViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        let root = scenes.first?.windows.first(where: \.isKeyWindow)?.rootViewController
        var top = root
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
