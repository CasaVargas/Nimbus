import Testing
import SwiftUI
import AppKit
@testable import Nimbus

/// The copy question as the browser and the sidebar show it: the request in
/// the host's `@State`, presented with `.sheet(item:)`.
@Suite("ConfirmCopySheet")
@MainActor
struct ConfirmCopySheetTests {
    /// The sheet draws, and its Copy button hands on, the request from its
    /// latest update, so the choice must reach that update.
    @Test func choosingAnotherPolicyUpdatesTheSheet() throws {
        let sheet = try PresentedSheet(policy: .rename)
        defer { sheet.close() }
        #expect(sheet.drawnPolicy == .rename)

        // What the Picker does when Skip is clicked.
        sheet.request.wrappedValue?.conflictPolicy = .skip
        #expect(sheet.draws(.skip))
    }
}

/// Lets the test reach the host's `@State`, and see what the sheet last drew.
@MainActor
private final class SheetProbe {
    var request: Binding<CopyRequest?>?
    var drawnPolicy: ConflictPolicy?
}

private struct SheetHost: View {
    let initial: CopyRequest
    let probe: SheetProbe
    @State private var request: CopyRequest?

    var body: some View {
        Color.black
            .sheet(item: $request) { _ in
                ConfirmCopySheet(request: $request) { _ in }
                    .background(DrawnPolicy(request: $request, probe: probe))
            }
            .onAppear {
                probe.request = $request
                request = initial
            }
    }
}

/// Sits in the sheet beside `ConfirmCopySheet` and is updated with it.
private struct DrawnPolicy: View {
    @Binding var request: CopyRequest?
    let probe: SheetProbe

    var body: some View {
        let _ = probe.drawnPolicy = request?.conflictPolicy
        Color.clear
    }
}

/// A window with the copy question presented as a sheet.
@MainActor
private struct PresentedSheet {
    let window: NSWindow
    let request: Binding<CopyRequest?>
    private let probe = SheetProbe()

    init(policy: ConflictPolicy) throws {
        let initial = CopyRequest(
            sourceRemote: "gdrive",
            target: .init(remote: "gdrive", path: "Projects/sub"),
            items: [.init(name: "notes.txt", path: "Projects/notes.txt", size: 37, isDir: false)],
            conflictPolicy: policy
        )
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 600),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SheetHost(initial: initial, probe: probe))
        let window = window
        var ready = false
        defer { if !ready { window.orderOut(nil) } }
        window.orderFront(nil)
        let probe = probe
        Self.wait(until: { window.attachedSheet != nil && probe.drawnPolicy != nil })
        _ = try #require(window.attachedSheet)
        request = try #require(probe.request)
        ready = true
    }

    var drawnPolicy: ConflictPolicy? { probe.drawnPolicy }

    /// Whether the sheet comes to draw `policy` within a few seconds.
    func draws(_ policy: ConflictPolicy) -> Bool {
        let probe = probe
        Self.wait(until: { probe.drawnPolicy == policy })
        return probe.drawnPolicy == policy
    }

    /// Dismisses the sheet as the app does, by clearing the request.
    func close() {
        request.wrappedValue = nil
        let window = window
        Self.wait(until: { window.attachedSheet == nil })
        window.orderOut(nil)
    }

    private static func wait(until done: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !done(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
    }
}
