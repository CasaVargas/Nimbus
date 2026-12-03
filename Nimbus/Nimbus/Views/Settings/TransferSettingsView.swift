import Foundation
import RcloneKit
import SwiftUI

enum BandwidthLimitValidator {
    static func validate(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        let numericValue: String
        if let suffix = trimmed.last, "kMGT".contains(suffix) {
            numericValue = String(trimmed.dropLast())
        } else {
            numericValue = trimmed
        }

        guard numericValue.range(of: #"^[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil,
              let number = Decimal(string: numericValue, locale: Locale(identifier: "en_US_POSIX")) else {
            return false
        }

        return number > 0
    }
}

/// The speed-limit menu. rclone `--bwlimit` takes bytes per second with
/// binary suffixes ("5M" = 5 MiB/s); the menu says "MB/s" because that's how
/// people read speeds. Anything that isn't a preset is Custom, so a value set
/// by hand (or by an older Nimbus) is shown as-is, never silently changed.
enum SpeedLimitChoice: Hashable, CaseIterable {
    case unlimited, mb1, mb5, mb10, mb25, mb50, custom

    static let presets: [SpeedLimitChoice] = [.unlimited, .mb1, .mb5, .mb10, .mb25, .mb50]

    /// The stored rclone value for a preset; nil for `.custom`.
    var value: String? {
        switch self {
        case .unlimited: ""
        case .mb1: "1M"
        case .mb5: "5M"
        case .mb10: "10M"
        case .mb25: "25M"
        case .mb50: "50M"
        case .custom: nil
        }
    }

    var title: String {
        switch self {
        case .unlimited: String(localized: "No limit", comment: "Choice in the speed limit menu: copy as fast as possible.")
        case .mb1: String(localized: "1 MB/s", comment: "Choice in the speed limit menu: one megabyte per second.")
        case .mb5: String(localized: "5 MB/s", comment: "Choice in the speed limit menu: five megabytes per second.")
        case .mb10: String(localized: "10 MB/s", comment: "Choice in the speed limit menu: ten megabytes per second.")
        case .mb25: String(localized: "25 MB/s", comment: "Choice in the speed limit menu: 25 megabytes per second.")
        case .mb50: String(localized: "50 MB/s", comment: "Choice in the speed limit menu: 50 megabytes per second.")
        case .custom: String(localized: "Custom…", comment: "Choice in the speed limit menu that lets the person type their own limit.")
        }
    }

    init(storedValue: String) {
        let trimmed = storedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        self = Self.presets.first { $0.value == trimmed } ?? .custom
    }
}

@MainActor
protocol TransferRuntimeConfiguring {
    func setBandwidthLimit(rate: String) async throws -> BandwidthLimitResponse
    func setConcurrentTransfers(_ transfers: Int) async throws
}

extension RcloneClient: TransferRuntimeConfiguring {}

/// Applies transfer preferences to the live daemon before persisting them.
/// This ordering keeps UserDefaults and the active rclone process consistent:
/// a failed RC call leaves the last known-good persisted preference untouched.
@MainActor
enum TransferRuntimeSettings {
    static func applyBandwidthLimit(
        _ bandwidthLimit: String,
        settings: AppSettings,
        runtime: any TransferRuntimeConfiguring
    ) async throws {
        let persistedValue = bandwidthLimit.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await runtime.setBandwidthLimit(rate: persistedValue.isEmpty ? "off" : persistedValue)
        settings.bandwidthLimit = persistedValue
    }

    static func applyConcurrentTransfers(
        _ concurrentTransfers: Int,
        settings: AppSettings,
        runtime: any TransferRuntimeConfiguring
    ) async throws {
        let clampedValue = min(max(concurrentTransfers, 1), 32)
        try await runtime.setConcurrentTransfers(clampedValue)
        settings.concurrentTransfers = clampedValue
    }
}

struct TransferSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(RcloneDaemon.self) private var daemon
    @Environment(\.transferNotifier) private var environmentNotifier
    private let notifier: (any TransferNotifying)?
    private let runtime: (any TransferRuntimeConfiguring)?
    private let initialBandwidthLimitDraft: String?
    private let initialNotificationAuthorizationStatus: NotificationAuthorizationStatus?

    @State private var bandwidthLimitDraft = ""
    @State private var speedChoice: SpeedLimitChoice = .unlimited
    @State private var bandwidthInvalid = false
    @State private var bandwidthRuntimeError: String?
    @State private var concurrentTransfersRuntimeError: String?
    @State private var isApplyingBandwidthLimit = false
    @State private var isApplyingConcurrentTransfers = false
    @State private var hasInitializedBandwidthDraft = false
    @State private var notificationAuthorizationStatus: NotificationAuthorizationStatus = .notDetermined
    @State private var notificationAuthorizationError: String?
    @State private var isRequestingNotificationAuthorization = false

    init(
        notifier: (any TransferNotifying)? = nil,
        runtime: (any TransferRuntimeConfiguring)? = nil,
        initialBandwidthLimitDraft: String? = nil,
        initialNotificationAuthorizationStatus: NotificationAuthorizationStatus? = nil
    ) {
        self.notifier = notifier
        self.runtime = runtime
        self.initialBandwidthLimitDraft = initialBandwidthLimitDraft
        self.initialNotificationAuthorizationStatus = initialNotificationAuthorizationStatus
        _notificationAuthorizationStatus = State(
            initialValue: initialNotificationAuthorizationStatus ?? .notDetermined
        )
        // A draft passed in is known now, so set the speed menu's state here
        // rather than in onAppear: the Custom field appears or not depending
        // on it, and the first frame must already be right.
        if let initialBandwidthLimitDraft {
            _bandwidthLimitDraft = State(initialValue: initialBandwidthLimitDraft)
            _speedChoice = State(initialValue: SpeedLimitChoice(storedValue: initialBandwidthLimitDraft))
            _bandwidthInvalid = State(initialValue: !BandwidthLimitValidator.validate(initialBandwidthLimitDraft))
            _hasInitializedBandwidthDraft = State(initialValue: true)
        }
    }

    var body: some View {
        @Bindable var settings = settings

        SettingsPane(tab: .transfers, identifier: "settings-transfers") {
                TransferSummaryCard(
                    concurrentTransfers: min(max(settings.concurrentTransfers, 1), 32),
                    bandwidthLimit: settings.bandwidthLimit
                )
                TransferPerformanceSection(
                    concurrentTransfers: min(max(settings.concurrentTransfers, 1), 32),
                    updateConcurrentTransfers: updateConcurrentTransfers,
                    concurrentTransfersRuntimeError: concurrentTransfersRuntimeError,
                    isApplyingConcurrentTransfers: isApplyingConcurrentTransfers,
                    speedChoice: Binding(get: { speedChoice }, set: chooseSpeed),
                    bandwidthLimitDraft: $bandwidthLimitDraft,
                    bandwidthInvalid: bandwidthInvalid,
                    bandwidthRuntimeError: bandwidthRuntimeError,
                    isApplyingBandwidthLimit: isApplyingBandwidthLimit,
                    commitBandwidthLimit: commitBandwidthLimit
                )
                TransferBehaviorSection(
                    conflictPolicy: $settings.defaultConflictPolicy,
                    notificationMode: notificationModeBinding,
                    historyRetention: $settings.transferHistoryRetention,
                    holdsBackgroundWork: $settings.holdsBackgroundWorkOnMeteredNetworks,
                    notificationAuthorizationStatus: notificationAuthorizationStatus,
                    notificationAuthorizationError: notificationAuthorizationError,
                    isRequestingNotificationAuthorization: isRequestingNotificationAuthorization
                )
        }
        .onAppear(perform: initializeBandwidthLimitDraft)
        .task {
            guard initialNotificationAuthorizationStatus == nil else { return }
            notificationAuthorizationStatus = await activeNotifier.authorizationStatus()
        }
    }

    private var notificationModeBinding: Binding<TransferNotificationMode> {
        Binding(
            get: { settings.transferNotificationMode },
            set: updateNotificationMode
        )
    }

    private var activeNotifier: any TransferNotifying {
        notifier ?? environmentNotifier ?? TransferNotificationService()
    }

    private func initializeBandwidthLimitDraft() {
        guard !hasInitializedBandwidthDraft else { return }
        bandwidthLimitDraft = initialBandwidthLimitDraft ?? settings.bandwidthLimit
        speedChoice = SpeedLimitChoice(storedValue: bandwidthLimitDraft)
        bandwidthInvalid = !BandwidthLimitValidator.validate(bandwidthLimitDraft)
        hasInitializedBandwidthDraft = true
    }

    /// A preset applies at once; Custom reveals the text field and waits for
    /// the user to type (starting empty if the old value was a preset).
    private func chooseSpeed(_ choice: SpeedLimitChoice) {
        speedChoice = choice
        if let value = choice.value {
            bandwidthLimitDraft = value
            commitBandwidthLimit()
        } else if SpeedLimitChoice(storedValue: bandwidthLimitDraft) != .custom {
            bandwidthLimitDraft = ""
            bandwidthInvalid = false
        }
    }

    private func commitBandwidthLimit() {
        let trimmed = bandwidthLimitDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard BandwidthLimitValidator.validate(trimmed) else {
            bandwidthInvalid = true
            return
        }

        bandwidthLimitDraft = trimmed
        bandwidthInvalid = false
        bandwidthRuntimeError = nil
        isApplyingBandwidthLimit = true

        let runtime = runtime ?? daemon.client
        Task { @MainActor in
            defer { isApplyingBandwidthLimit = false }
            do {
                try await TransferRuntimeSettings.applyBandwidthLimit(
                    trimmed,
                    settings: settings,
                    runtime: runtime
                )
            } catch {
                bandwidthRuntimeError = String(localized: "Couldn't apply the speed limit: \(UserFacingError.text(error))",
                                               comment: "Error under the speed limit setting. The text after the colon is the reason.")
            }
        }
    }

    private func updateConcurrentTransfers(_ concurrentTransfers: Int) {
        concurrentTransfersRuntimeError = nil
        isApplyingConcurrentTransfers = true

        let runtime = runtime ?? daemon.client
        Task { @MainActor in
            defer { isApplyingConcurrentTransfers = false }
            do {
                try await TransferRuntimeSettings.applyConcurrentTransfers(
                    concurrentTransfers,
                    settings: settings,
                    runtime: runtime
                )
            } catch {
                concurrentTransfersRuntimeError = String(localized: "Couldn't change copies at once: \(UserFacingError.text(error))",
                                                         comment: "Error under the Copies at once setting. The text after the colon is the reason.")
            }
        }
    }

    private func updateNotificationMode(_ mode: TransferNotificationMode) {
        settings.transferNotificationMode = mode
        notificationAuthorizationError = nil

        guard mode != .off else { return }

        Task { @MainActor in
            let notifier = activeNotifier
            let status = await notifier.authorizationStatus()
            notificationAuthorizationStatus = status

            guard status == .notDetermined, !isRequestingNotificationAuthorization else { return }
            isRequestingNotificationAuthorization = true
            defer { isRequestingNotificationAuthorization = false }

            do {
                notificationAuthorizationStatus = try await notifier.requestAuthorization() ? .authorized : .denied
            } catch {
                notificationAuthorizationError = UserFacingError.text(error)
            }
        }
    }
}

/// The speed settings in one line, with a bar per copy that can run at once.
private struct TransferSummaryCard: View {
    let concurrentTransfers: Int
    let bandwidthLimit: String
    @Environment(\.stratosphere) private var palette

    private static let bars = 8

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.l + 2) {
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(0..<Self.bars, id: \.self) { index in
                    let lit = index < concurrentTransfers
                    Capsule()
                        .fill(lit ? AnyShapeStyle(LinearGradient(colors: [SettingsTab.transfers.color.start.color, SettingsTab.transfers.color.end.color], startPoint: .top, endPoint: .bottom))
                                  : AnyShapeStyle(palette.track.color))
                        .frame(width: 8, height: 40)
                        .shadow(color: lit ? SettingsTab.transfers.color.start.withAlpha(0.5).color : .clear, radius: 6)
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: String(localized: "Up to \(concurrentTransfers) at once",
                                      comment: "Summary at the top of Settings > Transfers. The number is how many files Nimbus copies at the same time."))
                    .font(DesignSystem.Stratosphere.Typography.sheetTitle)
                    .foregroundStyle(palette.textPrimary.color)
                Text(verbatim: speedLine)
                    .font(DesignSystem.Stratosphere.Typography.detail)
                    .foregroundStyle(palette.textSecondary.color)
            }
            Spacer(minLength: 0)
        }
        .padding(DesignSystem.Spacing.l)
        .settingsCard()
        .accessibilityElement(children: .combine)
    }

    private var speedLine: String {
        let trimmed = bandwidthLimit.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return String(localized: "At full speed, with no speed limit.",
                          comment: "Under the summary at the top of Settings > Transfers.")
        }
        let choice = SpeedLimitChoice(storedValue: trimmed)
        let limit = choice == .custom ? trimmed : choice.title
        return String(localized: "Uploads and downloads are limited to \(limit).",
                      comment: "Under the summary at the top of Settings > Transfers. The text is a speed, such as 5 MB/s or 2M.")
    }
}

private struct TransferPerformanceSection: View {
    let concurrentTransfers: Int
    let updateConcurrentTransfers: (Int) -> Void
    let concurrentTransfersRuntimeError: String?
    let isApplyingConcurrentTransfers: Bool
    @Binding var speedChoice: SpeedLimitChoice
    @Binding var bandwidthLimitDraft: String
    let bandwidthInvalid: Bool
    let bandwidthRuntimeError: String?
    let isApplyingBandwidthLimit: Bool
    let commitBandwidthLimit: () -> Void
    @FocusState private var isBandwidthLimitFocused: Bool

    private static var customHint: String {
        String(localized: "Enter a speed like 500k, 2M or 1.5G (bytes per second).",
               comment: "Hint under the custom speed limit field. 500k, 2M and 1.5G are what the person types: k, M and G stand for kilo, mega and giga.")
    }

    var body: some View {
        FormSection(title: "Speed", footer: nil) {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                FormRow(
                    labelText: String(localized: "Copies at once", comment: "Setting: how many files are copied at the same time. Copies is a noun."),
                    help: "More is faster on a fast connection; fewer is gentler on your Mac and network."
                ) {
                    SettingsStepper(
                        label: String(localized: "Copies at once", comment: "Setting: how many files are copied at the same time. Copies is a noun."),
                        value: concurrentTransfers,
                        range: 1...32,
                        onChange: updateConcurrentTransfers
                    )
                    .disabled(isApplyingConcurrentTransfers)
                }
                .icon("square.stack.3d.up")
                if let concurrentTransfersRuntimeError {
                    runtimeError(concurrentTransfersRuntimeError)
                }
            }
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                FormRow(label: "Speed limit", help: nil) {
                    SettingsMenu(
                        label: String(localized: "Speed limit"),
                        options: SpeedLimitChoice.presets.map { .init(value: $0, title: $0.title) }
                            + [.init(value: SpeedLimitChoice.custom, title: SpeedLimitChoice.custom.title, dividerBefore: true)],
                        selection: $speedChoice
                    )
                    .disabled(isApplyingBandwidthLimit)
                }
                .icon("gauge.with.dots.needle.67percent")
                if speedChoice == .custom {
                    HStack {
                        Spacer()
                        TextField(String(localized: "e.g. 2M", comment: "Placeholder of the custom speed limit field. 2M (two megabytes per second) is what the person types and stays as it is."), text: $bandwidthLimitDraft)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 140)
                            .focused($isBandwidthLimitFocused)
                            .disabled(isApplyingBandwidthLimit)
                            .onSubmit(commitBandwidthLimit)
                            .onChange(of: isBandwidthLimitFocused) { _, isFocused in
                                if !isFocused { commitBandwidthLimit() }
                            }
                            .accessibilityLabel("Custom speed limit")
                            .accessibilityHint(Self.customHint)
                    }
                    Text(verbatim: Self.customHint)
                        .font(DesignSystem.Stratosphere.Typography.detail)
                        .foregroundStyle(bandwidthInvalid
                            ? AnyShapeStyle(DesignSystem.Color.semantic.statusError)
                            : AnyShapeStyle(.themeText(.tertiary)))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                if let bandwidthRuntimeError {
                    runtimeError(bandwidthRuntimeError)
                }
            }
        }
    }

    private func runtimeError(_ message: String) -> some View {
        Text(verbatim: message)
            .font(DesignSystem.Stratosphere.Typography.detail)
            .foregroundStyle(DesignSystem.Color.semantic.statusError)
            .accessibilityLabel(String(localized: "Transfer setting error: \(message)", comment: "VoiceOver label of an error under a transfer setting. The text is the error."))
    }
}

private struct TransferBehaviorSection: View {
    @Binding var conflictPolicy: ConflictPolicy
    @Binding var notificationMode: TransferNotificationMode
    @Binding var historyRetention: TransferHistoryRetention
    @Binding var holdsBackgroundWork: Bool
    let notificationAuthorizationStatus: NotificationAuthorizationStatus
    let notificationAuthorizationError: String?
    let isRequestingNotificationAuthorization: Bool

    var body: some View {
        FormSection(title: LocalizedStringResource("Copying", comment: "Heading in Settings above what happens when files are copied. A noun."), footer: nil) {
            FormRow(label: "If a file already exists", help: "You can still choose differently for each copy.") {
                SettingsSegmented(
                    label: String(localized: "If a file already exists"),
                    options: [
                        .init(value: ConflictPolicy.rename, title: String(localized: "Keep Both", comment: "Choice or button for when a file already exists at the destination: both files are kept, the new one under another name.")),
                        .init(value: .skip, title: String(localized: "Skip", comment: "Choice for when a file already exists at the destination: that file is not copied, and the existing one stays as it is.")),
                        .init(value: .overwrite, title: String(localized: "Replace", comment: "Choice or button for when a file already exists at the destination: it is replaced by the new one.")),
                    ],
                    selection: $conflictPolicy
                )
            }
            .icon("doc.on.doc")
        }
        FormSection(title: "Notifications and activity", footer: nil) {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                FormRow(labelText: String(localized: "Notify me", comment: "Label of a menu, followed by its choice: When something fails, After every copy, or Never."), help: nil) {
                    SettingsMenu(
                        label: String(localized: "Notify me", comment: "Label of a menu, followed by its choice: When something fails, After every copy, or Never."),
                        options: [
                            .init(value: TransferNotificationMode.failuresOnly, title: String(localized: "When something fails", comment: "Choice in the Notify me menu.")),
                            .init(value: .allTransfers, title: String(localized: "After every copy", comment: "Choice in the Notify me menu: a notification after each copy, sync, move or backup that finishes or fails. Copy is a noun.")),
                            .init(value: .off, title: String(localized: "Never notify", defaultValue: "Never",
                                                             comment: "Choice in the Notify me menu: no notifications about copies.")),
                        ],
                        selection: $notificationMode
                    )
                }
                .icon("bell")
                if notificationMode != .off,
                   notificationAuthorizationStatus == .denied
                    || notificationAuthorizationError != nil
                    || isRequestingNotificationAuthorization {
                    NotificationAuthorizationStatusRow(
                        status: notificationAuthorizationStatus,
                        error: notificationAuthorizationError,
                        isRequestingAuthorization: isRequestingNotificationAuthorization
                    )
                }
            }
            FormRow(labelText: String(localized: "Keep activity for", comment: "Label of the menu of how long Nimbus keeps its list of past transfers and backups, followed by a choice such as 30 days."), help: nil) {
                SettingsMenu(
                    label: String(localized: "Keep activity for", comment: "Label of the menu of how long Nimbus keeps its list of past transfers and backups, followed by a choice such as 30 days."),
                    options: [
                        .init(value: TransferHistoryRetention.sevenDays, title: String(localized: "7 days")),
                        .init(value: .thirtyDays, title: String(localized: "30 days")),
                        .init(value: .untilQuit, title: String(localized: "Until Nimbus quits", comment: "Choice in the Keep activity for menu: the list of past activity is kept until Nimbus quits.")),
                        .init(value: .forever, title: String(localized: "Forever", comment: "Choice in a menu of how long to keep something: the replaced and removed files of a backup, or the list of past activity.")),
                    ],
                    selection: $historyRetention
                )
            }
            .icon("clock.arrow.circlepath")
        }
        FormSection(title: "Hotspots and Low Data Mode", footer: nil) {
            FormRow(labelText: String(localized: "Scheduled backups wait for a regular network"),
                    helpText: String(localized: "They run when your Mac is off the hotspot or Low Data Mode. Back Up Now always runs right away.", comment: "Under the switch Scheduled backups wait for a regular network. They are those backups; Back Up Now is a button.")) {
                Toggle("", isOn: $holdsBackgroundWork)
                    .settingsSwitch()
                    .labelsHidden()
                    .accessibilityLabel("Scheduled backups wait for a regular network")
            }
            .icon("wifi.exclamationmark")
        }
    }
}

private struct NotificationAuthorizationStatusRow: View {
    let status: NotificationAuthorizationStatus
    let error: String?
    let isRequestingAuthorization: Bool

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            if isRequestingAuthorization {
                ProgressView()
                    .controlSize(.small)
                Text("Asking for permission to notify…")
            } else if status == .denied {
                Label("Notifications are off for Nimbus in System Settings", systemImage: "bell.slash")
                    .foregroundStyle(.themeText(.secondary))
                Spacer()
                Link(String(localized: "Turn On…", comment: "Link to System Settings, where the person can allow Nimbus's notifications."), destination: notificationSettingsURL)
            } else if let error {
                Label {
                    Text(verbatim: error)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .foregroundStyle(DesignSystem.Color.semantic.statusError)
            }
        }
        .font(DesignSystem.Stratosphere.Typography.detail)
        .padding(.vertical, DesignSystem.Spacing.xs)
    }

    private var notificationSettingsURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.notifications")!
    }
}

#Preview {
    TransferSettingsView(initialNotificationAuthorizationStatus: .authorized)
        .environment(AppSettings())
        .environment(RcloneDaemon())
        .frame(width: 680, height: 560)
}
