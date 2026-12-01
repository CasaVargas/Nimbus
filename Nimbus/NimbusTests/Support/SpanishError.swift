import Foundation

/// An error whose description is in another language, as macOS gives once the
/// app has a second language. Nothing may be decided from `text`.
struct SpanishError: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}
