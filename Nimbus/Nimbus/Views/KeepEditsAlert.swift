import SwiftUI

/// A hide or removal that waits for the user's answer: edits in these clouds
/// haven't uploaded (#284). `keep` removes them anyway and keeps the edits.
struct KeepEditsRequest {
    let clouds: [String]
    let keep: @MainActor () -> Void
}

enum KeepEditsText {
    static func title(_ clouds: [String]) -> String {
        let names = ListFormatter.localizedString(byJoining: clouds)
        return String(localized: "Changes in \(names) haven't been uploaded",
                      comment: "Alert title when taking clouds out of Finder. The text is the names of the clouds that have changes that weren't uploaded yet.")
    }

    static func message(_ clouds: [String]) -> String {
        clouds.count == 1
            ? String(localized: "You can wait for the upload to finish. Or remove it now: Nimbus keeps the changes in a folder and shows it in Finder.",
                     comment: "Alert text when taking a cloud out of Finder while changes in it haven't been uploaded.")
            : String(localized: "You can wait for the uploads to finish. Or remove them now: Nimbus keeps the changes in a folder and shows it in Finder.",
                     comment: "Alert text when taking several clouds out of Finder while changes in them haven't been uploaded.")
    }
}

extension View {
    /// Asks before taking clouds out of Finder with changes that weren't
    /// uploaded. Waiting is the default and changes nothing. Attach it to a
    /// view that exists once.
    func keepEditsAlert(_ request: Binding<KeepEditsRequest?>) -> some View {
        modifier(KeepEditsAlert(request: request))
    }
}

private struct KeepEditsAlert: ViewModifier {
    @Binding var request: KeepEditsRequest?
    /// The title keeps its words while the alert goes away.
    @State private var title = ""

    func body(content: Content) -> some View {
        content.alert(
            Text(verbatim: request.map { KeepEditsText.title($0.clouds) } ?? title),
            isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
            presenting: request
        ) { request in
            Button(String(localized: "Remove and Keep Changes", comment: "Button in an alert: takes the cloud out of Finder and keeps the changes that weren't uploaded in a folder."),
                   role: .destructive) { request.keep() }
            Button(String(localized: "Wait for Upload", comment: "Button in an alert: cancels taking the cloud out of Finder so its changes can finish uploading."),
                   role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: { request in
            Text(verbatim: KeepEditsText.message(request.clouds))
        }
        .onChange(of: request?.clouds, initial: true) { _, clouds in
            if let clouds { title = KeepEditsText.title(clouds) }
        }
    }
}
