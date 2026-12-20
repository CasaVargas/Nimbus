import SwiftUI
import RcloneKit

/// "Sign in to <Provider> again" — the fix behind Home's needs-sign-in banner.
/// rclone opens the browser itself; this sheet is a short explanation, a
/// waiting state with a working Cancel, and a clear result.
struct ReconnectSheet: View {
    let row: CloudSummary.Row
    let onFinished: () -> Void
    let onOpenCloud: () -> Void

    @Environment(RcloneDaemon.self) private var daemon
    @Environment(\.dismiss) private var dismiss
    @State private var flow: ReconnectFlow?
    @State private var code = ""

    private var isApple: Bool {
        ["iclouddrive", "icloudphotos"].contains(row.providerType)
    }

    var body: some View {
        VStack(spacing: DesignSystem.Spacing.l) {
            ProviderBadge(provider: row.providerType, size: 48)
            Text("Sign in to \(row.providerName) again", comment: "Title of the sign-in-again sheet. The text is the name of the service, such as Google Drive.")
                .font(DesignSystem.Typography.titleEmphasized)
                .multilineTextAlignment(.center)
            content
        }
        .padding(DesignSystem.Spacing.xl)
        .frame(width: 440)
        .onAppear {
            if flow == nil { flow = ReconnectFlow(remoteName: row.name, client: daemon.client) }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch flow?.phase ?? .ready {
        case .ready:
            if isApple {
                message(String(localized: "\(row.name) is paused. Sign in again to resume syncing. Apple may send a verification code to your trusted device.",
                               comment: "Explains why an iCloud remote is paused before signing in again."))
            } else {
                message(String(localized: "\(row.name) was signed out by \(row.providerName). Your browser opens \(row.providerName)'s sign-in page; come back here when you're done. Nimbus never sees your password.",
                           comment: "Explanation in the sign-in-again sheet. First: the name of the cloud. Second and third: the name of its service, such as Google Drive."))
            }
            actions {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isApple ? String(localized: "Sign In") : String(localized: "Open \(row.providerName) Sign-In", comment: "Button that opens a service's sign-in page in the browser. The text is the name of the service, such as Google Drive.")) { start() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.primaryPill(.small))
            }
        case .verification(let question):
            message(ConfigQuestionCopy.copy(for: question.option).title)
            SecureField("Verification code", text: $code)
                .textFieldStyle(.roundedBorder)
            actions {
                Button("Cancel") { code = ""; flow?.cancel(); dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Verify") {
                    let answer = code
                    code = ""
                    Task { await flow?.verify(answer) }
                }
                .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.primaryPill(.small))
            }
        case .preparing, .waitingForBrowser:
            ProgressView().controlSize(.small)
            message(flow?.phase == .waitingForBrowser
                    ? String(localized: "Finish signing in in your browser…")
                    : String(localized: "Getting ready…", comment: "Status while Nimbus prepares to sign in to a cloud again."))
            actions {
                Button("Cancel") { flow?.cancel(); dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        case .finished:
            Label(String(localized: "Signed in", comment: "Status: the person has signed in to the cloud."), systemImage: "checkmark.circle.fill")
                .foregroundStyle(DesignSystem.Color.semantic.statusOK)
                .font(DesignSystem.Typography.headline)
            message(String(localized: "\(row.name) is ready again.", comment: "Shown after signing in again. The text is the name of a cloud."))
            actions {
                Button(String(localized: "Done", comment: "Button that closes a sheet once the person is finished with it.")) { onFinished(); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.primaryPill(.small))
            }
        case .needsSettings:
            message(String(localized: "\(row.name) needs more than a sign-in to reconnect. Open it and choose Edit to update its settings.", comment: "Shown in the sign-in-again sheet. The text is the name of a cloud. Edit is a button name in the app."))
            actions {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Open \(row.name)") { onOpenCloud(); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.primaryPill(.small))
            }
        case .failed(let reason):
            message(String(localized: "Signing in didn't finish."))
            Text(verbatim: reason)
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            actions {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Try Again") { start() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.primaryPill(.small))
            }
        }
    }

    private func start() {
        guard let flow else { return }
        Task { await flow.signIn() }
    }

    private func message(_ text: String) -> some View {
        Text(verbatim: text)
            .font(DesignSystem.Typography.body)
            .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func actions<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: DesignSystem.Spacing.s) { content() }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .buttonStyle(.glassCapsule)
            .padding(.top, DesignSystem.Spacing.s)
    }
}

#if DEBUG
#Preview("iCloud sign-in") {
    ReconnectSheet(row: HomePreviewData.row("Personal", "iclouddrive", "iCloud Drive", .needsSignIn,
                                           "Needs sign-in", used: nil, total: nil, tint: 0),
                   onFinished: {}, onOpenCloud: {})
        .environment(RcloneDaemon())
}

#Preview("Sign in again") {
    ReconnectSheet(row: HomePreviewData.work, onFinished: {}, onOpenCloud: {})
        .environment(RcloneDaemon())
}
#endif
