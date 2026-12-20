import SwiftUI

/// Linear progress bar with optional speed + ETA caption.
/// Used in TransferRow where StatusBadge's ring is too small.
/// Accent tint matches StatusBadge's downloading ring — progress is normal
/// activity, not a warning, so it must not read orange.
struct ProgressMeter: View {
    let progress: Double      // 0.0 ... 1.0 (clamped)
    let speed: Int64?         // bytes per second
    let eta: TimeInterval?    // remaining seconds

    var clampedProgress: Double { max(0, min(1, progress)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: DesignSystem.Spacing.s) {
                UsageBar(fraction: clampedProgress, color: DesignSystem.Stratosphere.CloudColors.home, height: 5)
                    .accessibilityHidden(true)
                Text(clampedProgress, format: .percent.precision(.fractionLength(0)))
                    .font(DesignSystem.Typography.caption)
                    .monospacedDigit()
                    .fixedSize()
            }

            if speed != nil || eta != nil {
                HStack(spacing: DesignSystem.Spacing.s) {
                    if let speed {
                        Text(verbatim: String(localized: "\(formatBytes(speed))/s", comment: "Transfer speed under a progress bar. The text is a size such as 1.5 MB; /s means per second."))
                    }
                    if let eta {
                        Text(verbatim: formatETA(eta))
                    }
                }
                .font(DesignSystem.Typography.caption)
                .monospacedDigit()
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Progress \(Int((clampedProgress * 100).rounded())) percent")
        .accessibilityValue(accessibilityValue)
    }

    var accessibilityValue: String {
        var pieces: [String] = []
        if let speed {
            pieces.append(String(localized: "\(formatBytes(speed)) per second",
                                 comment: "VoiceOver value of a progress bar: the transfer speed. The text is a size such as 1.5 MB."))
        }
        if let eta {
            pieces.append(String(localized: "\(Int(eta)) seconds remaining",
                                 comment: "VoiceOver value of a progress bar: time left. The number is the seconds."))
        }
        guard let first = pieces.first else { return "" }
        return pieces.dropFirst().reduce(first, CloudSummaryBuilder.joined)
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func formatETA(_ seconds: TimeInterval) -> String {
        if seconds < 60 {
            return String(localized: "\(Int(seconds))s",
                          comment: "Time left under a progress bar, short. The number is the seconds; s means seconds.")
        }
        if seconds < 3600 {
            return String(localized: "\(Int(seconds / 60))m \(Int(seconds.truncatingRemainder(dividingBy: 60)))s",
                          comment: "Time left under a progress bar, short. First: minutes (m). Second: seconds (s).")
        }
        return String(localized: "\(Int(seconds / 3600))h \(Int((seconds.truncatingRemainder(dividingBy: 3600)) / 60))m",
                      comment: "Time left under a progress bar, short. First: hours (h). Second: minutes (m).")
    }
}

#Preview("ProgressMeter states") {
    VStack(alignment: .leading, spacing: 16) {
        ProgressMeter(progress: 0.0, speed: nil, eta: nil)
        ProgressMeter(progress: 0.25, speed: 750_000, eta: 45)
        ProgressMeter(progress: 0.5, speed: 1_500_000, eta: 12)
        ProgressMeter(progress: 0.85, speed: 3_200_000, eta: 4)
        ProgressMeter(progress: 1.0, speed: nil, eta: nil)
    }
    .frame(width: 240)
    .padding()
}
