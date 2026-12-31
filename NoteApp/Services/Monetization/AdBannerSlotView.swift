import SwiftUI
import UIKit

/// Responsive adaptive ad slot component that cleanly collapses to 0pt height when
/// ads are disabled or the user has Pro/Education membership.
/// Supports both live third-party SDK `UIView` banners and developer placeholder preview mode.
public struct AdBannerSlotView: View {
    @Environment(\.adaptiveMetrics) private var metrics

    public let placement: AdPlacement
    public var onRequestUpgradeVIP: (() -> Void)?

    @State private var adManager = AdManager.shared

    public init(
        placement: AdPlacement,
        onRequestUpgradeVIP: (() -> Void)? = nil
    ) {
        self.placement = placement
        self.onRequestUpgradeVIP = onRequestUpgradeVIP
    }

    public var body: some View {
        if adManager.shouldRenderSlot(for: placement) {
            let slotHeight = metrics.adaptiveBannerHeight
            Group {
                if adManager.configuration.isProductionAdsEnabled && adManager.provider.isLiveNetworkProvider {
                    LiveAdBannerContainer(
                        placement: placement,
                        preferredWidth: metrics.width,
                        height: slotHeight
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: slotHeight)
                } else {
                    placeholderBannerStrip(height: slotHeight)
                }
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func placeholderBannerStrip(height: CGFloat) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "megaphone.fill")
                .font(.subheadline)
                .foregroundStyle(.orange)
                .frame(width: 28, height: 28)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("预留广告位")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                    Text("AD SLOT")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }
                Text("\(placement.rawValue) · \(Int(metrics.width))×\(Int(height))pt（可在账号中心关闭预览）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if let onRequestUpgradeVIP {
                Button("升级免广告") {
                    onRequestUpgradeVIP()
                }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.mini)
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    adManager.showsPlaceholderAdSlots = false
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help("关闭广告位占位预览")
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground)
                .overlay(alignment: .top) { Divider() }
        )
    }
}

private struct LiveAdBannerContainer: UIViewRepresentable {
    let placement: AdPlacement
    let preferredWidth: CGFloat
    let height: CGFloat

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.backgroundColor = .clear
        return host
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let resolvedWidth = max(320, uiView.bounds.width > 1 ? uiView.bounds.width : preferredWidth)
        if uiView.subviews.isEmpty,
           let banner = AdManager.shared.makeLiveBannerView(for: placement, width: resolvedWidth, height: height) {
            banner.translatesAutoresizingMaskIntoConstraints = false
            uiView.addSubview(banner)
            NSLayoutConstraint.activate([
                banner.centerXAnchor.constraint(equalTo: uiView.centerXAnchor),
                banner.centerYAnchor.constraint(equalTo: uiView.centerYAnchor),
                banner.widthAnchor.constraint(lessThanOrEqualTo: uiView.widthAnchor),
                banner.heightAnchor.constraint(equalToConstant: height)
            ])
        }
    }
}
