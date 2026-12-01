import SwiftUI

/// A hide that waits for the user's answer (`WaitingCloud`).
struct LettingGoRequest {
    let clouds: [WaitingCloud]
    let proceed: @MainActor () -> Void
}

extension View {
    /// Asks before letting go of clouds that wait for a drive. Cancel is the
    /// default and changes nothing. Attach it to a view that exists once.
    func lettingGoAlert(_ request: Binding<LettingGoRequest?>) -> some View {
        modifier(LettingGoAlert(request: request))
    }
}

private struct LettingGoAlert: ViewModifier {
    @Binding var request: LettingGoRequest?
    /// The title keeps its words while the alert goes away.
    @State private var title = ""

    func body(content: Content) -> some View {
        content.alert(
            Text(verbatim: request.map { WaitingCloud.title($0.clouds) } ?? title),
            isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
            presenting: request
        ) { request in
            Button(String(localized: "Stop Waiting", comment: "Button in an alert: Nimbus stops waiting for an external drive and lets go of the cloud kept on it."),
                   role: .destructive) { request.proceed() }
            Button("Cancel", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: { request in
            Text(verbatim: WaitingCloud.message(request.clouds))
        }
        .onChange(of: request?.clouds, initial: true) { _, clouds in
            if let clouds { title = WaitingCloud.title(clouds) }
        }
    }
}
