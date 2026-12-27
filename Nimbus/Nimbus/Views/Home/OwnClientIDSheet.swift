import RcloneKit
import SwiftUI
import UniformTypeIdentifiers

/// Saving the pair on a remote, abstracted so the sheet can be tested
/// without a daemon.
protocol ClientIDSaving: Sendable {
    func setRemoteParameters(name: String, parameters: [String: String]) async throws
}

extension RcloneClient: ClientIDSaving {}

/// Walks the user through giving Google Drive clouds their own Google
/// client ID, in place of rclone's shared one. Saving hands straight on to
/// signing in again: the old tokens belong to the shared ID.
struct OwnClientIDSheet: View {
    let cloudName: String
    /// Other Drive clouds still on the shared ID. One client ID serves
    /// them all, so they're offered in the same pass.
    var otherClouds: [String] = []
    let client: any ClientIDSaving
    /// Called with every cloud the pair was saved on; the caller signs
    /// each in again.
    let onSaved: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft = GoogleClientIDDraft()
    @State private var isSaving = false
    @State private var skipped: Set<String> = []
    /// Clouds already saved by a pass that then failed on a later one.
    @State private var saved: [String] = []

    private var targets: [String] {
        [cloudName] + otherClouds.filter { !skipped.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.l) {
            header
            GoogleClientIDSteps()
            GoogleClientIDFields(draft: $draft)
            if !otherClouds.isEmpty { others }
            footer
        }
        .padding(DesignSystem.Spacing.xl)
        .frame(width: 560)
        .googleClientFileDrop(into: $draft, cornerRadius: DesignSystem.Radius.sheet)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            Text("Use your own Google sign-in for \(cloudName)", comment: "Title of a sheet. The text is the name of a cloud.")
                .font(DesignSystem.Typography.titleEmphasized)
                .fixedSize(horizontal: false, vertical: true)
            Text("Right now it signs in through an ID shared by everyone who uses rclone, the engine Nimbus runs on. Google limits that ID, so folders can be slow to open or time out, and it stops working during 2026. Your own is free and only you use it.", comment: "Explanation under a title that names a cloud. It is that cloud; your own is your own ID.")
                .font(DesignSystem.Typography.callout)
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var others: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            Text("One client ID works for all your Google Drive clouds. Also use it for:")
                .font(DesignSystem.Typography.callout)
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
            ForEach(otherClouds, id: \.self) { name in
                Toggle(isOn: Binding(
                    get: { !skipped.contains(name) },
                    set: { if $0 { skipped.remove(name) } else { skipped.insert(name) } }
                )) {
                    Text(verbatim: name)
                }
                .toggleStyle(.checkbox)
                .disabled(saved.contains(name))
            }
        }
    }

    private var footer: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            Text(Self.signInNote(count: targets.count))
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if isSaving { ProgressView().controlSize(.small) }
            Button("Cancel") { close() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.glassCapsule)
            Button("Save and Sign In") { save() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.primaryPill(.small))
                .disabled(isSaving)
        }
    }

    static func saveFailureText(cloud: String, error: any Error) -> String {
        String(localized: "Couldn't save it for \(cloud): \(NimbusError.classify(error).message)",
               comment: "Error under the Google client ID fields. First: the name of the cloud. Second: why it failed.")
    }

    static func signInNote(count: Int) -> String {
        // No number is printed, so this is two keys and a branch, not a plural.
        count == 1
            ? String(localized: "You'll sign in to Google again next.",
                     comment: "Note beside the Save button when one cloud will get the client ID.")
            : String(localized: "You'll sign in to Google again next, once for each cloud.",
                     comment: "Note beside the Save button when several clouds will get the client ID.")
    }

    private func save() {
        guard let pair = draft.validate() else { return }
        isSaving = true
        let pending = targets.filter { !saved.contains($0) }
        Task {
            defer { isSaving = false }
            let outcome = await Self.save(pair.id, pair.secret, on: pending, with: client)
            saved += outcome.saved
            if let failure = outcome.failure {
                draft.problem = Self.saveFailureText(cloud: failure.cloud, error: failure.error)
            } else {
                close()
            }
        }
    }

    /// Closing always reports what was saved, even after a partial failure
    /// or Cancel: those clouds need their sign-in either way.
    private func close() {
        dismiss()
        if !saved.isEmpty { onSaved(saved) }
    }

    /// The only writes this sheet makes: the pair, on each cloud in turn,
    /// stopping at the first that fails.
    static func save(
        _ id: String, _ secret: String, on clouds: [String], with client: any ClientIDSaving
    ) async -> (saved: [String], failure: (cloud: String, error: any Error)?) {
        var saved: [String] = []
        for cloud in clouds {
            do {
                try await client.setRemoteParameters(
                    name: cloud, parameters: ["client_id": id, "client_secret": secret]
                )
                saved.append(cloud)
            } catch {
                return (saved, (cloud, error))
            }
        }
        return (saved, nil)
    }
}

/// The Google Cloud Console steps for making a client ID, with a link for each.
struct GoogleClientIDSteps: View {
    struct Step: Equatable {
        let text: String
        let linkTitle: String?
        let url: URL?

        init(_ text: String, _ linkTitle: String? = nil, _ url: String? = nil) {
            self.text = text
            self.linkTitle = linkTitle
            self.url = url.flatMap(URL.init(string:))
        }
    }

    /// Computed, so each read uses the language the app is running in.
    static var steps: [Step] {
        [
            Step(String(localized: "Create a project in Google Cloud Console. Any name will do."),
                 String(localized: "Create project", comment: "Link to the page of the Google Cloud console where a project is created. A verb."), "https://console.cloud.google.com/projectcreate"),
            Step(String(localized: "Enable the Google Drive API for it.", comment: "A setup step. It is the project made in the step before."),
                 String(localized: "Open Drive API", comment: "Link to the Google Drive API's page in the Google Cloud console."), "https://console.cloud.google.com/apis/library/drive.googleapis.com"),
            Step(String(localized: "Set up the OAuth consent screen as External, then publish it. Left in Testing, Google signs you out every week.", comment: "A setup step in the Google Cloud console. External and Testing are choices there."),
                 String(localized: "Open consent screen", comment: "Link to the OAuth consent screen page in the Google Cloud console. A verb."), "https://console.cloud.google.com/apis/credentials/consent"),
            Step(String(localized: "Create credentials: OAuth client ID, application type Desktop app. Then click Download JSON.", comment: "A setup step in the Google Cloud console. Create credentials, OAuth client ID, Desktop app and Download JSON are names there."),
                 String(localized: "Open credentials", comment: "Link to the Credentials page in the Google Cloud console. A verb."), "https://console.cloud.google.com/apis/credentials"),
            Step(String(localized: "Drop the downloaded file here, or paste the client ID and secret below.")),
        ]
    }
    static let guideURL = URL(string: "https://rclone.org/drive/#making-your-own-client-id")!
    static var accessBlockedHint: String {
        String(localized: "If Google says “Access blocked” when you sign in, the consent screen is still in Testing: publish it, or add your Google account under Test users.", comment: "A hint under the setup steps. Access blocked, Testing and Test users are Google's words.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
            ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: DesignSystem.Spacing.s) {
                    Text("\(index + 1).", comment: "The number of a step in a list, as in 1.")
                        .font(DesignSystem.Typography.bodyEmphasized)
                        .monospacedDigit()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.text)
                            .font(DesignSystem.Typography.body)
                            .fixedSize(horizontal: false, vertical: true)
                        if let title = step.linkTitle, let url = step.url {
                            Link(title, destination: url)
                                .font(DesignSystem.Typography.callout)
                        }
                    }
                }
            }
            Text(Self.accessBlockedHint)
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, DesignSystem.Spacing.xs)
            Link("Step-by-step guide with pictures", destination: Self.guideURL)
                .font(DesignSystem.Typography.caption)
        }
        .padding(DesignSystem.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DesignSystem.Radius.card, style: .continuous)
                .fill(DesignSystem.Color.semantic.surfaceSubtle)
        )
    }
}

/// The client ID and secret, typed, pasted or read from Google's file.
struct GoogleClientIDFields: View {
    @Binding var draft: GoogleClientIDDraft
    @State private var isChoosingFile = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
            HStack(spacing: DesignSystem.Spacing.s) {
                TextField(String(localized: "Client ID", comment: "Field for the person's own Google OAuth client ID, as the Google Cloud console calls it."), text: $draft.id)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(String(localized: "Client ID", comment: "Field for the person's own Google OAuth client ID, as the Google Cloud console calls it."))
                Button("Choose File…") { isChoosingFile = true }
                    .buttonStyle(.glassCapsule)
            }
            SecureField(String(localized: "Client secret", comment: "Field for the person's own Google OAuth client secret, as the Google Cloud console calls it."), text: $draft.secret)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(String(localized: "Client secret", comment: "Field for the person's own Google OAuth client secret, as the Google Cloud console calls it."))
            if let problem = draft.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(DesignSystem.Typography.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.json]) { result in
            if case .success(let url) = result { draft.load(url) }
        }
    }
}

/// Fills `draft` from Google's downloaded file when it is dropped on the view.
private struct GoogleClientFileDrop: ViewModifier {
    @Binding var draft: GoogleClientIDDraft
    let cornerRadius: CGFloat
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(DesignSystem.Color.semantic.selection, lineWidth: 3)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first else { return false }
                draft.load(url)
                return true
            } isTargeted: { isTargeted = $0 }
    }
}

extension View {
    func googleClientFileDrop(into draft: Binding<GoogleClientIDDraft>, cornerRadius: CGFloat) -> some View {
        modifier(GoogleClientFileDrop(draft: draft, cornerRadius: cornerRadius))
    }
}

/// The optional part of Google Drive's sign-in step in Add Cloud: the same
/// steps and fields, collapsed so signing in stays one click.
struct OwnGoogleCredentialsSection: View {
    @Binding var draft: GoogleClientIDDraft
    @Binding var isExpanded: Bool

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.m) {
                Text("Without your own, Nimbus signs in through an ID shared by everyone who uses rclone, and Google limits how often it can be used. Your own is free and only you use it.", comment: "Explanation under “Use your own Google Cloud credentials” when adding Google Drive. Your own is your own client ID.")
                    .font(DesignSystem.Typography.callout)
                    .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                GoogleClientIDSteps()
                GoogleClientIDFields(draft: $draft)
            }
            .padding(.top, DesignSystem.Spacing.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .googleClientFileDrop(into: $draft, cornerRadius: DesignSystem.Radius.card)
        } label: {
            // On macOS only the triangle toggles a DisclosureGroup by itself.
            Text("Use your own Google Cloud credentials", comment: "Title of an optional section that opens when clicked, on Google Drive's sign-in step. Credentials are a client ID and a client secret.")
                .font(DesignSystem.Typography.body)
                .contentShape(Rectangle())
                .onTapGesture { isExpanded.toggle() }
        }
    }
}
