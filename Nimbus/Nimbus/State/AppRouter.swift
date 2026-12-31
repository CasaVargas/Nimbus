import AppKit
import Observation
import SwiftUI

/// A one-shot request for the main window, posted by surfaces outside it (the
/// menu bar companion, Home's toolbar) and consumed by the view that can act
/// on it. Using state instead of a notification means a request survives
/// the main window being created in response to it.
@Observable
@MainActor
final class AppRouter {
    enum Route: Equatable {
        case home
        case cloud(String)
        /// A cloud's Files tab, opened at a folder (Show Versions), with the
        /// item named `select` selected in it when set (Show Destination).
        case browse(cloud: String, path: String, select: String? = nil)
        case transfers(String)
        /// A cloud's Finder tab.
        case finder(String)
        case signIn(String)
        case addCloud
        /// The Backups screen, scrolled to a job when there is one.
        case backups(UUID?)
        /// Local files to put in a cloud (Services menu); shows the Send sheet.
        case send(SendRequest)
        /// A `nimbus://show/…` link. Once the clouds are loaded the window
        /// resolves it to a `.browse`.
        case show(NimbusLink)
        /// A `nimbus://export/…` link: Export As… for a document in Finder.
        case export(NimbusLink)
    }

    var pending: Route?
    /// Maintained by the main window's root view, so the companion knows
    /// whether to bring a window forward or ask SwiftUI for a new one.
    var isMainWindowOpen = false
    /// Set by `present(_:)` while no window is open; the menu bar label
    /// (always alive) consumes it to open one. Companion actions open their
    /// own window through `open`, so they never set this.
    var needsWindow = false

    /// Returns true once per request, so exactly one window is opened.
    func takeWindowRequest() -> Bool {
        defer { needsWindow = false }
        return needsWindow && !isMainWindowOpen
    }

    /// Returns and clears `pending` when `accepts` says this consumer owns it.
    func take(where accepts: (Route) -> Bool) -> Route? {
        guard let route = pending, accepts(route) else { return nil }
        pending = nil
        return route
    }

    /// Routes a request from outside the app (a notification click, the
    /// Services menu, a `nimbus://` link): brings the main window forward, or
    /// sets `needsWindow` when none is open, which needs no `OpenWindowAction`.
    func present(_ route: Route) {
        pending = route
        showMainWindow()
    }

    /// Brings the main window forward after a reopen (Dock icon, Finder,
    /// Spotlight), or asks the always-alive menu bar label to open exactly
    /// one when none is open.
    func reopen() {
        showMainWindow()
    }

    private func showMainWindow() {
        DockPolicy.applyForWindow()
        NSApp.activate()
        if !bringMainWindowForward() { needsWindow = true }
    }

    /// Orders the open main window front. False when there is none.
    private func bringMainWindowForward() -> Bool {
        guard isMainWindowOpen,
              let window = NSApp.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) })
        else { return false }
        window.makeKeyAndOrderFront(nil)
        return true
    }

    /// Shows the main window (re-creating it if it was closed), then routes.
    func open(_ route: Route?, openWindow: OpenWindowAction) {
        if let route { pending = route }
        DockPolicy.applyForWindow()
        if !bringMainWindowForward() { openWindow(id: Self.mainWindowID) }
        NSApp.activate()
    }

    /// Shows Settings in front. A bare `SettingsLink` in the menu bar panel
    /// opens the window without activating the app, so a menu-bar-only Nimbus
    /// put it behind whatever app was frontmost.
    /// Activating once, before the window exists, isn't enough: the panel's
    /// menu is still closing and the activation is lost, so it activates
    /// again on the next turn of the run loop and orders the window front.
    func openSettings(_ openSettings: OpenSettingsAction) {
        DockPolicy.applyForWindow()
        NSApp.activate()
        openSettings()
        Task { @MainActor in
            NSApp.activate()
            NSApp.windows.first(where: Self.isSettingsWindow)?.makeKeyAndOrderFront(nil)
        }
    }

    /// SwiftUI's Settings scene window, found by the identifier SwiftUI gives it.
    static func isSettingsWindow(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue.contains("Settings") == true
    }

    static let mainWindowID = "main"
}
