import Foundation

/// The texts of `secret` steps. Nothing this program writes may show them, not even when the window under test does.
enum Secrets {
    nonisolated(unsafe) private static var texts: Set<String> = []

    static func add(_ text: String) {
        // A window's text is shown with its spaces tidied and one line at a time.
        let lines = text.split(whereSeparator: \.isNewline).map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        texts.formUnion(([text] + lines).filter { !$0.isEmpty })
    }

    static func hide(_ text: String) -> String {
        texts.sorted { $0.count > $1.count }.reduce(text) { $0.replacingOccurrences(of: $1, with: "•••", options: .caseInsensitive) }
    }
}
