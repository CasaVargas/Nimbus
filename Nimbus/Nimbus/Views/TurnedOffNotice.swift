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

    static func presents(names: [String], isPresented: Bool, windowIsVisible: Bool) -> Bool {
        !names.isEmpty && (isPresented || windowIsVisible)
    }

    static func title(_ names: [String]) -> String {
        if names.count == 1, let name = names.first {
            return String(localized: "Turn on \(name) in System Settings",
                          comment: "Alert title. The text is the name of a cloud just shown in Finder.")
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
    @State private var isPresented = false

    func body(content: Content) -> some View {
        content.alert(
            Text(verbatim: TurnedOffNotice.title(bridge.turnedOffNotice)),
            isPresented: Binding(
                get: { isPresented },
                set: { shown in
                    isPresented = shown
                    if !shown { bridge.turnedOffNotice = [] }
                }
            ),
            presenting: bridge.turnedOffNotice
        ) { _ in
            Button(String(localized: "Open System Settings", comment: "Button")) {
                SMAppService.openSystemSettingsLoginItems()
                bridge.turnedOffNotice = []
            }
            Button(String(localized: "Later", comment: "Button: do it another time."), role: .cancel) {
                bridge.turnedOffNotice = []
            }
        } message: { names in
            Text(verbatim: TurnedOffNotice.message(count: names.count))
        }
        .onChange(of: bridge.turnedOffNotice, initial: true) { update() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in update() }
    }

    private func update() {
        isPresented = TurnedOffNotice.presents(
            names: bridge.turnedOffNotice, isPresented: isPresented,
            windowIsVisible: NSApp.windows.contains {
                $0.isVisible && $0.level == .normal && $0.canBecomeMain && !($0 is NSPanel)
            }
        )
    }
}
