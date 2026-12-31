import SwiftUI

/// Links or copies for one cloud, on its page and in Settings › Finder; nothing
/// for a cloud without Google documents. Each menu asks and reports by itself,
/// so the other window stays out of it.
struct GoogleDocumentsMenu: View {
    let cloud: String
    @Environment(CloudMonitor.self) private var monitor: CloudMonitor?
    @Environment(GoogleDocumentsModel.self) private var model: GoogleDocumentsModel?

    /// Picked, waiting for the question's answer.
    @State private var asking: GoogleDocumentMode?
    @State private var tried: GoogleDocumentMode?
    @State private var report: FinderModeModel.Report?

    var body: some View {
        // Read so that the mode is looked up again after each load of the clouds.
        let _ = monitor?.capabilitiesRevision
        if let model, let mode = model.shown(for: cloud) {
            HStack(spacing: DesignSystem.Spacing.s) {
                Picker(selection: Binding(get: { asking ?? mode }, set: { asking = $0 == mode ? nil : $0 })) {
                    Text("Links", comment: "Choice in the Google documents menu in Settings > Finder: they show in Finder as links that open in the browser.")
                        .tag(GoogleDocumentMode.links)
                    Text("Copies", comment: "Choice in the Google documents menu in Settings > Finder: they show in Finder as read-only files, such as Word documents.")
                        .tag(GoogleDocumentMode.copies)
                } label: {
                    Text("Google documents", comment: "Label of a menu in Settings > Finder. After it come: Links or Copies.")
                        .accessibilityLabel(Text("Google documents in \(cloud)", comment: "VoiceOver label of a menu in Settings > Finder: Links or Copies. The text is the cloud's name."))
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(model.running != nil)
                if model.running?.cloud == cloud { ProgressView().controlSize(.small) }
            }
            .font(DesignSystem.Typography.caption)
            .alert(question, isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { target in
                Button(String(localized: "Switch", comment: "Button that confirms showing Google documents in Finder as links, or as copies.")) {
                    run(target, in: model)
                }
                Button("Cancel", role: .cancel) {}
            } message: { target in
                target == .links
                    ? Text("Any downloaded copies of them are removed. The documents stay in Google Drive. Finder reloads this cloud.",
                           comment: "In the question before showing Google documents in Finder as links.")
                    : Text("They show as read-only files. Finder reloads this cloud.",
                           comment: "In the question before showing Google documents in Finder as copies.")
            }
            .alert(report?.title ?? "", isPresented: Binding(get: { report != nil }, set: { if !$0 { report = nil } }), presenting: report) { _ in
                Button("Try Again") {
                    if let tried { run(tried, in: model) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text(verbatim: $0.message) }
        }
    }

    private func run(_ target: GoogleDocumentMode, in model: GoogleDocumentsModel) {
        tried = target
        let switching = model.run(.init(cloud: cloud, target: target))
        Task { report = await switching?.value }
    }

    private var question: String {
        guard let asking else { return "" }
        return asking == .links
            ? String(localized: "Show Google documents in \(cloud) as links?",
                     comment: "Title of the question before switching. The text is the cloud's name.")
            : String(localized: "Show Google documents in \(cloud) as copies?",
                     comment: "Title of the question before switching. The text is the cloud's name.")
    }
}
