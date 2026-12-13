import Foundation

/// Holds events that arrive before the app has installed its handler (a cold
/// launch from Notification Center or a `nimbus://` link), then replays them.
struct EarlyEventBuffer<Event> {
    private var pending: [Event] = []

    /// Hands the event to `handler`, or keeps it while there is none.
    mutating func receive(_ event: Event, handler: ((Event) -> Void)?) {
        if let handler { handler(event) } else { pending.append(event) }
    }

    /// Replays held events, oldest first.
    mutating func flush(to handler: (Event) -> Void) {
        let held = pending
        pending.removeAll()
        held.forEach(handler)
    }
}
