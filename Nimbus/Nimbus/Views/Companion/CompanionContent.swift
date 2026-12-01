import SwiftUI

/// Everything the companion can ask its owner to do.
struct CompanionActions {
    var openCloud: (String) -> Void = { _ in }
    /// A recent activity line: its cloud, or Backups on its job.
    var openActivity: (AppRouter.Route) -> Void = { _ in }
    var signIn: (CloudSummary.Row) -> Void = { _ in }
    var fix: (CloudSummary.Row) -> Void = { _ in }
    var showTransfers: (String?) -> Void = { _ in }
    var addCloud: () -> Void = {}
    var showBackups: () -> Void = {}
    var openSettings: () -> Void = {}
    var openNimbus: () -> Void = {}
    var restartEngine: () -> Void = {}
    var quit: () -> Void = {}
}

/// How tall the companion's cloud list may grow. The panel hangs from the
/// menu bar, so with many clouds the list scrolls instead of running off
/// the bottom of the screen (#154).
enum CompanionLayout {
    /// Room the rest of the panel can take: header, recent activity, footer,
    /// dividers and section titles, plus a margin above the Dock.
    static let reservedHeight: CGFloat = 360
    /// Never squeeze the list below a few rows, even on a tiny screen.
    static let minimumListHeight: CGFloat = 180
    /// A guess at one row's height, used until the list has been measured.
    static let estimatedRowHeight: CGFloat = 44

    static func cloudListMaxHeight(screenHeight: CGFloat) -> CGFloat {
        max(minimumListHeight, screenHeight - reservedHeight)
    }

    /// The list's height: all of it when it fits, otherwise the cap.
    static func cloudListHeight(contentHeight: CGFloat, screenHeight: CGFloat) -> CGFloat {
        min(contentHeight, cloudListMaxHeight(screenHeight: screenHeight))
    }
}

/// The menu bar window, rendered from data only: what's happening now, each
/// cloud in one line, the last few finished copies, and the way into the app.
struct CompanionContent: View {
    let summary: CloudSummary
    let activity: [ActivityLine]
    @Binding var openAtLogin: Bool
    /// Scheduled backups are due but held back (`BackgroundWorkHold`).
    var backupsWaiting = false
    var actions = CompanionActions()

    /// Held jobs are counted on the scheduler's last pass, which can be a
    /// minute old once the network is normal again, so both must agree.
    nonisolated static func backupsWaiting(holdingBack: Bool, heldBackJobs: Int) -> Bool {
        holdingBack && heldBackJobs > 0
    }

    static let width: CGFloat = 340

    @Environment(\.stratosphere) private var palette
    @Environment(\.cloudColors) private var cloudColors
    /// The cloud rows' measured height; nil until first laid out.
    @State private var cloudListContentHeight: CGFloat?

    private typealias S = DesignSystem.Stratosphere

    /// True when the header already offers the one thing to do next (sign
    /// in, add a cloud, restart). Open Nimbus then steps back to a glass
    /// capsule so the panel keeps a single filled button.
    private var headerHasPrimaryAction: Bool {
        switch summary.overall {
        case .noClouds, .needsAttention, .engineDown: true
        case .starting, .allReady, .busy: false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if backupsWaiting {
                Divider()
                Button(action: actions.showBackups) {
                    Label("Scheduled backups wait for a regular network", systemImage: "pause.circle")
                        .font(S.Typography.detail)
                        .foregroundStyle(palette.textSecondary.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, DesignSystem.Spacing.l)
                        .padding(.vertical, DesignSystem.Spacing.s)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Your Mac is on a hotspot or in Low Data Mode. Change this in Settings > Transfers.")
            }
            if !summary.rows.isEmpty {
                Divider()
                section(String(localized: "Clouds")) { cloudList }
            }
            if !activity.isEmpty {
                Divider()
                section(String(localized: "Recent activity")) {
                    ForEach(activity.prefix(3)) { line in
                        Button { actions.openActivity(line.route) } label: {
                            HStack(alignment: .top, spacing: DesignSystem.Spacing.s) {
                                Image(systemName: line.isFailure ? "exclamationmark.triangle" : "checkmark")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(line.isFailure ? palette.error.color : palette.ok.color)
                                    .frame(width: 34)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: line.text)
                                        .foregroundStyle(palette.textPrimary.color)
                                        .lineLimit(1)
                                    Text(line.date, format: .relative(presentation: .named))
                                        .font(DesignSystem.Typography.caption)
                                        .foregroundStyle(palette.textTertiary.color)
                                }
                                Spacer(minLength: 0)
                            }
                            .font(DesignSystem.Typography.caption)
                            .padding(.horizontal, DesignSystem.Spacing.s)
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            Divider()
            footer
        }
        .frame(width: Self.width)
        .background(LinearGradient(colors: [palette.sheetTop.color, palette.sheetBottom.color],
                                   startPoint: .top, endPoint: .bottom))
    }

    // MARK: - Clouds

    /// Every cloud, scrolling once the list is taller than the screen allows.
    private var cloudList: some View {
        let estimate = CGFloat(summary.rows.count) * CompanionLayout.estimatedRowHeight
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 800
        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(summary.rows) { row in
                    CompanionCloudRow(row: row, onOpen: { actions.openCloud(row.name) },
                                      onSignIn: { actions.signIn(row) })
                }
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { cloudListContentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: CompanionLayout.cloudListHeight(contentHeight: cloudListContentHeight ?? estimate,
                                                       screenHeight: screenHeight))
    }

    // MARK: - Header

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: CompanionHeadline.title(for: summary.overall))
                    .font(S.Typography.sectionTitle)
                    .foregroundStyle(palette.textPrimary.color)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: DesignSystem.Spacing.s)
                headerAccessory
            }
            switch summary.overall {
            case .busy(let busy):
                UsageBar(fraction: busy.progress, color: busyColor(busy), height: 10)
                HStack {
                    Text(verbatim: progressLine(busy))
                        .font(S.Typography.detail)
                        .monospacedDigit()
                        .foregroundStyle(palette.textSecondary.color)
                        .lineLimit(3)
                        .minimumScaleFactor(0.8)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: DesignSystem.Spacing.s)
                    // A longer translation gives way in the line beside it, not here.
                    Button("Show Transfers") { actions.showTransfers(busy.focusCloud) }
                        .buttonStyle(.glassCapsule)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
            case .allReady:
                Text(verbatim: readyLine)
                    .font(S.Typography.detail)
                    .foregroundStyle(palette.textSecondary.color)
            case .noClouds:
                Text("Add one to see it here and in Finder.", comment: "Menu bar text when there are no clouds. One is a cloud.")
                    .font(S.Typography.detail)
                    .foregroundStyle(palette.textSecondary.color)
            case .engineDown(let message):
                Text(verbatim: message)
                    .font(S.Typography.detail)
                    .foregroundStyle(palette.textSecondary.color)
                    .lineLimit(3)
            case .needsAttention(let row):
                Text(verbatim: attentionLine(row))
                    .font(S.Typography.detail)
                    .foregroundStyle(palette.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            case .starting:
                EmptyView()
            }
        }
        .padding(DesignSystem.Spacing.l)
    }

    @ViewBuilder
    private var headerAccessory: some View {
        switch summary.overall {
        case .allReady:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(palette.ok.color)
                .accessibilityHidden(true)
        case .starting:
            ProgressView().controlSize(.small)
        case .engineDown:
            Button(String(localized: "Restart", comment: "Button that restarts the connection engine."), action: actions.restartEngine).buttonStyle(.primaryPill(.small))
        case .noClouds:
            Button("Add Cloud", action: actions.addCloud)
                .buttonStyle(.primaryPill(.small))
        case .needsAttention(let row) where row.health == .needsSignIn:
            Button("Sign In") { actions.signIn(row) }
                .buttonStyle(.primaryPill(.small))
        case .needsAttention(let row):
            Button(row.health == .failing ? String(localized: "Show Details") : String(localized: "Try Again")) { actions.fix(row) }
                .buttonStyle(.primaryPill(.small))
        case .busy:
            EmptyView()
        }
    }

    /// The bar takes the colour of the cloud the transfer is headed to.
    private func busyColor(_ busy: CloudSummary.Busy) -> S.CloudColor {
        guard let name = busy.focusCloud, let row = summary.rows.first(where: { $0.name == name }) else {
            return S.CloudColors.home
        }
        return row.color(in: cloudColors)
    }

    private var readyLine: String { Self.readyLine(cloudCount: summary.rows.count) }

    static func readyLine(cloudCount: Int) -> String {
        String(localized: "\(cloudCount) clouds, nothing waiting on you.", comment: "Menu bar, when everything is fine. The number is how many clouds there are.")
    }

    private func progressLine(_ busy: CloudSummary.Busy) -> String {
        Self.progressLine(progress: busy.progress, eta: busy.eta)
    }

    static func progressLine(progress: Double, eta: TimeInterval?) -> String {
        let percent = Int((progress * 100).rounded())
        let done = String(localized: "\(percent)% done", comment: "Menu bar progress line. The number is the percent of the transfer that is done.")
        guard let eta else { return done }
        return CloudSummaryBuilder.joined(done, CloudSummaryBuilder.roughTimeLeftText(eta))
    }

    private func attentionLine(_ row: CloudSummary.Row) -> String { Self.attentionLine(row) }

    static func attentionLine(_ row: CloudSummary.Row) -> String {
        switch row.health {
        case .needsSignIn: String(localized: "\(row.providerName) ended the session. New changes wait until you sign in.", comment: "Menu bar text. The text is the name of the service, such as Google Drive.")
        case .failing: row.errorDetail.map { $0.split(whereSeparator: \.isNewline).first.map(String.init) ?? $0 } ?? String(localized: "Open it to see what went wrong.", comment: "Under a cloud that Nimbus can't connect to. It is the cloud.")
        default: String(localized: "If it's on your home network, it reconnects when you're back.", comment: "Under a cloud that can't be reached. It is the cloud.")
        }
    }

    // MARK: - Sections and footer

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(S.Typography.segment)
                .foregroundStyle(palette.textTertiary.color)
                .padding(.horizontal, DesignSystem.Spacing.s)
                .padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(.horizontal, DesignSystem.Spacing.s)
        .padding(.vertical, DesignSystem.Spacing.s)
    }

    private var footer: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            Button("Add Cloud…", action: actions.addCloud)
                .buttonStyle(.glassCapsule)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 0)
            if headerHasPrimaryAction {
                Button("Open Nimbus", action: actions.openNimbus)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassCapsule)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            } else {
                Button("Open Nimbus", action: actions.openNimbus)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.primaryPill(.small))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            Menu {
                Button("Backups…", action: actions.showBackups)
                Button("Settings…", action: actions.openSettings)
                Toggle(String(localized: "Open at Login", comment: "Setting: Nimbus opens when the person logs in to the Mac."), isOn: $openAtLogin)
                Divider()
                Button("Quit Nimbus", action: actions.quit)
            } label: {
                Image(systemName: "gearshape")
                    .foregroundStyle(palette.textPrimary.color)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(String(localized: "More", comment: "VoiceOver label of the menu bar panel's gear menu: more commands."))
        }
        .padding(.horizontal, DesignSystem.Spacing.l)
        .padding(.vertical, DesignSystem.Spacing.m)
    }
}

/// One cloud in the companion: badge, name, one line of status, and the one
/// action that matters for its state.
struct CompanionCloudRow: View {
    let row: CloudSummary.Row
    let onOpen: () -> Void
    let onSignIn: () -> Void

    @Environment(\.stratosphere) private var palette

    var detail: String {
        if row.health == .ready, let quota = row.quota, let used = quota.usedText {
            if let total = quota.totalText { return String(localized: "\(used) of \(total)", comment: "A cloud's usage. First: space used, such as 400 GB. Second: total space, such as 1 TB.") }
            return String(localized: "\(used) stored", comment: "A cloud's usage in the menu bar, when it has no limit. The text is the space used, such as 400 GB.")
        }
        return row.sentence
    }

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            Button(action: onOpen) {
                HStack(spacing: DesignSystem.Spacing.s) {
                    LogoTile(provider: row.providerType, size: .compact)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: row.name)
                            .font(DesignSystem.Stratosphere.Typography.label)
                            .foregroundStyle(palette.textPrimary.color)
                            .lineLimit(1)
                        Text(verbatim: detail)
                            .font(DesignSystem.Stratosphere.Typography.detail)
                            .monospacedDigit()
                            .foregroundStyle(row.health == .needsSignIn ? palette.warning.color
                                                                        : palette.textSecondary.color)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            trailing
        }
        .padding(.horizontal, DesignSystem.Spacing.s)
        .padding(.vertical, 5)
        .opacity(row.health == .unreachable ? 0.6 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: accessibilityText))
    }

    var accessibilityText: String {
        row.health == .ready
            ? String(localized: "\(row.name), Ready, \(detail)",
                     comment: "VoiceOver label of a cloud in the menu bar. First: the cloud's name. Second: its usage line. Ready means it is working.")
            : String(localized: "\(row.name), \(detail)",
                     comment: "Two pieces of text joined by a comma. Used for a status sentence and its time-left clause, such as Uploading 3 items, 2 min left, and for a cloud's name and its status line in VoiceOver.")
    }

    @ViewBuilder
    private var trailing: some View {
        switch row.health {
        case .needsSignIn:
            // The header carries the filled Sign In; this one stays quiet.
            Button("Sign In", action: onSignIn)
                .buttonStyle(.glassCapsule)
        case .busy:
            ProgressView().controlSize(.mini)
        case .ready:
            Image(systemName: "checkmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.ok.color)
                .accessibilityHidden(true)
        case .failing:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(palette.error.color)
                .accessibilityHidden(true)
        case .checking, .unreachable:
            EmptyView()
        }
    }
}

// MARK: - Previews

#if DEBUG
private struct CompanionPreview: View {
    let summary: CloudSummary
    var activity: [ActivityLine] = HomePreviewData.activity
    var backupsWaiting = false
    @State private var openAtLogin = true

    var body: some View {
        CompanionContent(summary: summary, activity: activity, openAtLogin: $openAtLogin,
                         backupsWaiting: backupsWaiting)
            .preferredColorScheme(.dark)
    }
}

private enum CompanionPreviewData {
    static let dropboxReady = HomePreviewData.row("Dropbox", "dropbox", "Dropbox", .ready, "Ready",
                                                  used: 61 * HomePreviewData.gb, total: 2 * HomePreviewData.tb, tint: 2)
    static let busyRows = [HomePreviewData.personal, HomePreviewData.workReady, HomePreviewData.dropbox,
                           HomePreviewData.archive, HomePreviewData.nas]
    static let readyRows = [HomePreviewData.personal, HomePreviewData.workReady, dropboxReady, HomePreviewData.archive]
}

#Preview("Busy") {
    CompanionPreview(summary: HomePreviewData.summary(
        CompanionPreviewData.busyRows,
        overall: .busy(.init(progress: 0.34, sentence: "Copying 3 items to Dropbox", direction: .up,
                             focusCloud: "Dropbox", eta: 130))))
}

#Preview("Needs sign-in") {
    let rows = [HomePreviewData.personal, HomePreviewData.work, CompanionPreviewData.dropboxReady, HomePreviewData.nas]
    CompanionPreview(summary: HomePreviewData.summary(rows, overall: .needsAttention(HomePreviewData.work),
                                                      attention: HomePreviewData.work))
}

#Preview("All ready") {
    CompanionPreview(summary: HomePreviewData.summary(CompanionPreviewData.readyRows, overall: .allReady), activity: [])
}

#Preview("Backups waiting") {
    CompanionPreview(summary: HomePreviewData.summary(CompanionPreviewData.readyRows, overall: .allReady),
                     backupsWaiting: true)
}

#Preview("Many clouds") {
    let rows = (1...28).map { index in
        HomePreviewData.row("Cloud \(index)", "s3", "Amazon S3", .ready, "Ready",
                            used: Int64(index) * HomePreviewData.gb, total: HomePreviewData.tb, tint: index % 6)
    }
    CompanionPreview(summary: HomePreviewData.summary(rows, overall: .allReady))
}

#Preview("No clouds") {
    CompanionPreview(summary: HomePreviewData.summary([], overall: .noClouds), activity: [])
}

#Preview("Engine down") {
    CompanionPreview(summary: HomePreviewData.summary([], overall: .engineDown("rclone exited with status 1")), activity: [])
}
#endif
