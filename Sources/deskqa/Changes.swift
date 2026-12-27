import Foundation

/// What a window holds, a line for each control and each text, to compare with later. A text that only repeats a control is left out.
func state(of app: any Driver) throws -> [String] {
    let elements = try app.elements()
    let labels = Set(elements.map(\.label))
    let texts = app.kind == "picture" ? [] : try app.text().split(separator: "\n").map(String.init).filter { !labels.contains($0) }
    return elements.map { "\($0.role.dropFirst(2))  \($0.label)\($0.condition)" } + texts.map { "text  \($0)" }
}

/// The lines that went and came; nil when so much changed that the whole window says it better.
func changes(from old: [String], to new: [String]) -> [String]? {
    var went: [String] = [], came: [String] = []
    for change in new.difference(from: old) {
        switch change {
        case .remove(_, let line, _): went.append(line)
        case .insert(_, let line, _): came.append(line)
        }
    }
    // What only moved has not changed.
    for line in went { if let same = came.firstIndex(of: line) { came.remove(at: same); went.remove(at: went.firstIndex(of: line)!) } }
    guard went.count + came.count <= max(20, (old.count + new.count) / 3) else { return nil }
    return went.map { "- " + $0 } + came.map { "+ " + $0 }
}

/// For a report: what changed since `old`, and the state to compare with next time.
func report(changesIn app: any Driver, since old: [String]) throws -> (text: String, state: [String]) {
    let new = try state(of: app)
    guard let lines = changes(from: old, to: new) else { return ("most of the window changed; now:\n" + (try describe(app)), new) }
    return (lines.isEmpty ? "nothing in the window changed" : "changed:\n" + lines.joined(separator: "\n"), new)
}
