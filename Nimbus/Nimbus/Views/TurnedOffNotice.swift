import ServiceManagement
import SwiftUI

/// The one-time note about clouds just added to an external drive. macOS
/// starts those turned off (#206); until the user turns one on, every
/// request to it times out.
enum TurnedOffNotice {
    /// What macOS says about one of this install's domains.
    struct Domain: Equatable, Sendable {
        var remote: String
        var isExternal: Bool
        var userEnabled: Bool
    }

    /// The clouds to name: those waiting to be shown, then those of `added`
    /// that macOS reports as turned off, each once.
    static func names(shown: [String], added: [String], domains: [Domain]) -> [String] {
        let off = Set(domains.filter { $0.isExternal && !$0.userEnabled }.map(\.remote))
        return added.reduce(into: shown) { names, name in
            if off.contains(name), !names.contains(name) { names.append(name) }
        }
    }

    /// What one window shows. It takes the clouds from the bridge, so no
    /// other window shows them too, and keeps them while the alert goes away.
    struct Presentation: Equatable {
        private(set) var names: [String] = []
        var isPresented = false

        mutating func update(pending: inout [String], windowIsVisible: Bool) {
            guard !isPresented, windowIsVisible, !pending.isEmpty else { return }
            names = pending
            pending = []
            isPresented = true
        }
    }

    static func title(_ names: [String]) -> String {
        if names.count == 1, let name = names.first {
            return String(localized: "Turn on \(name) in System Settings",
                          comment: "Alert title. The text is the name of a cloud just shown in Finder.")
        }
        if names.count <= 3 {
            return String(localized: "Turn on several clouds", defaultValue: "Turn on \(NameList.complete(names)) in System Settings",
                          comment: "Alert title. The text is the names of two or three clouds just shown in Finder, such as Photos, Box.")
        }
        return String(localized: "Turn on \(names.count) clouds in System Settings",
                      comment: "Alert title. The number is how many clouds were just shown in Finder; Settings shows which.")
    }

    static func message(count: Int) -> String {
        count == 1
            ? String(localized: "Clouds on a drive start turned off. Turn it on under General, Login Items & Extensions, File Providers. Settings › Storage shows which clouds are still off.",
                     comment: "Alert text about one cloud. General, Login Items & Extensions and File Providers are macOS's names in System Settings. Settings › Storage is in Nimbus.")
            : String(localized: "Clouds on a drive start turned off. Turn them on under General, Login Items & Extensions, File Providers. Settings › Storage shows which clouds are still off.",
                     comment: "Alert text about several clouds. General, Login Items & Extensions and File Providers are macOS's names in System Settings. Settings › Storage is in Nimbus.")
    }
}

extension View {
    func turnedOffNotice(_ bridge: FileProviderBridge) -> some View {
        modifier(TurnedOffNoticeAlert(bridge: bridge))
    }
}

/// Waits for the window to be on screen. A login or background-backups
/// launch orders it out, and an alert would bring it back.
private struct TurnedOffNoticeAlert: ViewModifier {
    let bridge: FileProviderBridge
    @State private var presentation = TurnedOffNotice.Presentation()
    @State private var window: NSWindow?

    func body(content: Content) -> some View {
        content.alert(
            Text(verbatim: TurnedOffNotice.title(presentation.names)),
            isPresented: $presentation.isPresented
        ) {
            Button(String(localized: "Open System Settings", comment: "Button")) {
                SMAppService.openSystemSettingsLoginItems()
            }
            Button(String(localized: "Later", comment: "Button: do it another time."), role: .cancel) {}
        } message: {
            Text(verbatim: TurnedOffNotice.message(count: presentation.names.count))
        }
        .background(WindowReader(window: $window))
        .onChange(of: bridge.turnedOffNotice, initial: true) { update() }
        .onChange(of: presentation.isPresented) { update() }
        .onChange(of: window) { update() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in update() }
    }

    private func update() {
        guard !bridge.turnedOffNotice.isEmpty else { return }
        presentation.update(pending: &bridge.turnedOffNotice, windowIsVisible: window?.isVisible == true)
    }
}

/// The window this view is in.
private struct WindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?

    final class ReaderView: NSView {
        var onMove: (NSWindow?) -> Void = { _ in }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Not while SwiftUI is updating.
            DispatchQueue.main.async { [weak self] in self?.onMove(self?.window) }
        }
    }

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onMove = { window = $0 }
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {}
}
