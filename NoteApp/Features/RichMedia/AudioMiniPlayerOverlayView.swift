import SwiftUI

/// Sleek floating mini audio playback bar docked at the bottom of the notebook workspace
/// whenever an embedded audio attachment is active, supporting scrubbing, ±10s skip, and variable speed.
public struct AudioMiniPlayerOverlayView: View {
    public let playerManager: AudioPlayerManager

    @State private var isScrubbing: Bool = false
    @State private var scrubProgress: Double = 0

    public init(playerManager: AudioPlayerManager) {
        self.playerManager = playerManager
    }

    private var displayedProgress: Double {
        isScrubbing ? scrubProgress : playerManager.progress
    }

    public var body: some View {
        HStack(spacing: 14) {
            // Play / Pause circle button
            Button {
                if playerManager.isPlaying {
                    playerManager.pause()
                } else {
                    playerManager.resume()
                }
                HapticFeedbackEngine.shared.toolSelected()
            } label: {
                Image(systemName: playerManager.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.accentColor, in: Circle())
            }
            .buttonStyle(.plain)

            // Skip -10s / +10s
            HStack(spacing: 6) {
                Button {
                    playerManager.skip(by: -10)
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.body.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)

                Button {
                    playerManager.skip(by: 10)
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.body.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            // Title & Scrubber Slider
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Label(playerManager.activeTitle.isEmpty ? "音频附件" : playerManager.activeTitle, systemImage: "waveform")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                    Text("\(AudioPlayerManager.formatTime(displayedProgress * playerManager.duration)) / \(AudioPlayerManager.formatTime(playerManager.duration))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Slider(
                    value: Binding(
                        get: { displayedProgress },
                        set: { newVal in
                            scrubProgress = newVal
                            if !isScrubbing {
                                playerManager.seek(toProgress: newVal)
                            }
                        }
                    ),
                    in: 0...1,
                    onEditingChanged: { editing in
                        if editing {
                            isScrubbing = true
                            scrubProgress = playerManager.progress
                        } else {
                            isScrubbing = false
                            playerManager.seek(toProgress: scrubProgress)
                        }
                    }
                )
                .controlSize(.mini)
                .tint(.accentColor)
            }
            .frame(minWidth: 200, maxWidth: 320)

            // Playback Speed Pill
            Button {
                playerManager.cyclePlaybackRate()
                HapticFeedbackEngine.shared.toolSelected()
            } label: {
                Text(formatRate(playerManager.playbackRate))
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)

            // Dismiss player bar
            Button {
                playerManager.stop()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThickMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.16), radius: 14, x: 0, y: 6)
    }

    private func formatRate(_ rate: Float) -> String {
        if rate == floor(rate) {
            return "\(Int(rate)).0x"
        }
        return String(format: "%.2gx", rate)
    }
}
