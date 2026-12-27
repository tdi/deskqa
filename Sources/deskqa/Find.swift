import CoreGraphics
import Foundation

/// The label without a leading icon: icon fonts and text recognition put one there as a lone character ("O Settings").
func bare(_ label: String) -> String {
    var words = label.split(separator: " ")
    while words.count > 1, words[0].count == 1 { words.removeFirst() }
    return words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "|•·* "))
}

/// The controls a step can use; plain text and whole windows are not clickable.
func usable(_ elements: [Element], fields: Bool) -> [Element] {
    elements.filter { $0.enabled && (fields ? fieldRoles.contains($0.role) : !["AXStaticText", "AXWindow"].contains($0.role)) }
}

/// Links with one address are one choice: a page likes to have them in its menu and again in its footer.
private func oneIfSame(_ found: [Element]) -> [Element] {
    guard found.count > 1, let address = found[0].address, found.allSatisfy({ $0.address == address }) else { return found }
    return [found[0]]
}

/// Controls whose label is exactly `label`, or is once its icon is dropped.
func named(_ label: String, in elements: [Element], fields: Bool) -> [Element] {
    let usable = usable(elements, fields: fields)
    let exact = usable.filter { $0.label.caseInsensitiveCompare(label) == .orderedSame }
    if !exact.isEmpty { return oneIfSame(exact) }
    let plain = usable.filter { bare($0.label).caseInsensitiveCompare(label) == .orderedSame }
    guard plain.isEmpty, let one = Numbered(label) else { return oneIfSame(plain) }
    // Counted among all controls, as a list shows them. With one more or one less the number may mean another: then it is nobody.
    let all = one.all(in: elements)
    guard all.count == one.total, one.number <= one.total else { return [] }
    return !fields || fieldRoles.contains(all[one.number - 1].role) ? [all[one.number - 1]] : []
}

/// "Edit #2 of 3": one of several controls with the same name, from the top.
struct Numbered {
    var name: String
    var number: Int
    var total: Int

    init?(_ text: String) {
        guard let parts = text.wholeMatch(of: /(.+) #([1-9][0-9]{0,3}) of ([1-9][0-9]{0,3})/), let number = Int(parts.2), let total = Int(parts.3) else { return nil }
        (name, self.number, self.total) = (String(parts.1), number, total)
    }

    func all(in elements: [Element]) -> [Element] { usable(elements, fields: false).filter { $0.label.caseInsensitiveCompare(name) == .orderedSame } }
}

/// The names a step can use for these controls, each only for one of them.
func distinct(_ elements: [Element]) -> [String] {
    let canUse = elements.map { !usable([$0], fields: false).isEmpty }
    var totals: [String: Int] = [:], counts: [String: Int] = [:]
    for (element, isUsable) in zip(elements, canUse) where isUsable { totals[element.label.lowercased(), default: 0] += 1 }
    return zip(elements, canUse).map { element, isUsable in
        let key = element.label.lowercased()
        guard isUsable, let total = totals[key], total > 1 else { return element.label }
        counts[key, default: 0] += 1
        return "\(element.label) #\(counts[key]!) of \(total)"
    }
}

/// Whether the text holds these words, and not just the beginning of others: "Line 1" is not in "Line 19".
func holds(_ text: String, _ words: String) -> Bool {
    text.range(of: "(?<![\\p{L}\\p{N}])\(NSRegularExpression.escapedPattern(for: words))(?![\\p{L}\\p{N}])", options: [.regularExpression, .caseInsensitive]) != nil
}

/// The one control with this name.
func find(_ label: String, in elements: [Element], fields: Bool) throws -> Element {
    let found = named(label, in: elements, fields: fields)
    if found.count > 1 {
        let total = Numbered("\(label) #1 of 1")?.all(in: elements).count ?? 0
        throw Failure(text: "\(found.count) \(fields ? "fields" : "controls") are called \"\(label)\"\(total > 1 ? "; a list numbers them, such as \"\(label) #1 of \(total)\"" : "")")
    }
    if found.isEmpty, let one = Numbered(label), !one.all(in: elements).isEmpty, one.all(in: elements).count != one.total {
        throw Failure(text: "there are now \(one.all(in: elements).count) controls called \"\(one.name)\", not \(one.total); look again")
    }
    guard let one = found.first else {
        let near = nearest(label, among: usable(elements, fields: fields).map(\.label))
        throw Failure(text: "no \(fields ? "text field" : "control") is called \"\(label)\"\(near.map { "; the nearest is \"\($0)\"" } ?? "")")
    }
    return one
}

/// The name a person may have meant, or that text recognition misread; nil when none is close. Only a hint: it is never clicked.
func nearest(_ label: String, among names: [String]) -> String? {
    func plain(_ text: String) -> [Character] { Array(bare(text).lowercased().folding(options: .diacriticInsensitive, locale: nil)) }
    let wanted = plain(label)
    guard !wanted.isEmpty else { return nil }
    func distance(_ other: [Character]) -> Int {
        var row = Array(0...other.count)
        for (i, a) in wanted.enumerated() {
            var corner = row[0]
            row[0] = i + 1
            for (j, b) in other.enumerated() { (corner, row[j + 1]) = (row[j + 1], min(corner + (a == b ? 0 : 1), row[j] + 1, row[j + 1] + 1)) }
        }
        return row[other.count]
    }
    let close = names.compactMap { name -> (name: String, distance: Int)? in
        let other = plain(name)
        guard !other.isEmpty, other.count < 200 else { return nil }
        // "Save" for "Save As…": one holds the other.
        if min(wanted.count, other.count) > 2, String(other).contains(String(wanted)) || String(wanted).contains(String(other)) { return (name, abs(wanted.count - other.count)) }
        let far = distance(other)
        return far <= max(1, wanted.count / 3) ? (name, far) : nil
    }
    return close.min { $0.distance < $1.distance }?.name
}

/// The control the local model picks. `text` is what the window says.
func choose(_ task: String, in elements: [Element], text: () throws -> String) throws -> (Element, String) {
    let model = try model()
    let started = Date()
    // The model takes 51 controls at a time, the likeliest first.
    let ranked = ranked(usable(elements, fields: false), for: task)
    var best: [Element] = []
    for start in stride(from: 0, to: min(ranked.count, 4 * LocalModel.letters.count), by: LocalModel.letters.count) {
        let offered = Array(ranked[start...].prefix(LocalModel.letters.count))
        if let index = try model.choose(task, among: offered) { best.append(offered[index]) }
    }
    // Of several rounds the winners meet once more.
    if best.count > 1, let index = try model.choose(task, among: best) { best = [best[index]] }
    guard let pick = best.first else { throw Failure(text: "no control for \"\(task)\" (model: none)") }
    let took = ms(since: started)
    try checkPick(pick, of: elements, task: task, text: text)
    return (pick, "model \(took) ms")
}

/// Few enough controls stay in the order of the window. Of more, first those that share words with the task.
func ranked(_ elements: [Element], for task: String) -> [Element] {
    guard elements.count > LocalModel.letters.count else { return elements }
    let same: [Set] = [
        ["settings", "preferences", "options", "ustawienia", "opcje"], ["search", "find", "szukaj", "wyszukaj"], ["new", "create", "add", "nowy", "nowa", "dodaj", "utworz"],
        ["close", "dismiss", "zamknij"], ["edit", "change", "rename", "edytuj", "zmien"], ["next", "continue", "forward", "dalej"], ["previous", "back", "wstecz"],
        ["reload", "refresh", "odswiez"], ["login", "log", "sign", "zaloguj"], ["account", "profile", "konto", "profil"], ["help", "support", "pomoc"], ["share", "export", "udostepnij"],
    ]
    let common: Set = ["the", "a", "an", "to", "of", "in", "on", "for", "and", "it", "me", "this", "that", "with", "is", "at", "please", "click", "press", "open", "show", "button", "otworz", "pokaz", "kliknij", "na", "w", "do"]
    let asked = Set(Risk.words(task)).subtracting(common)
    func score(_ element: Element) -> Int {
        Set(Risk.words(element.label)).subtracting(common).reduce(0) { sum, word in
            if asked.contains(word) { return sum + 10 }
            if same.contains(where: { $0.contains(word) && !$0.isDisjoint(with: asked) }) { return sum + 6 }
            return sum + (word.count > 3 && asked.contains { $0.count > 3 && ($0.hasPrefix(word) || word.hasPrefix($0)) } ? 3 : 0)
        }
    }
    let scored = elements.enumerated().map { (score: score($1), index: $0, element: $1) }
    return scored.sorted { ($1.score, $0.index) < ($0.score, $1.index) }.map(\.element)
}

/// The model can be wrong and sure of it, so it may not choose what is hard to take back, nor one of several that look the same to it.
func checkPick(_ pick: Element, of elements: [Element], task: String, text: () throws -> String) throws {
    let same = oneIfSame(usable(elements, fields: false).filter { $0.role == pick.role && $0.label == pick.label })
    guard same.count < 2 else { throw Failure(text: "the choice was \"\(pick.label)\", but \(same.count) controls are called that") }
    // "OK" says nothing of what it agrees to. Accessibility gives the dialog's text; elsewhere it is somewhere in the window.
    guard !Risk.names(task), !Risk.isUnaskedChange(pick.label, for: task), try !isRisky(pick, text: text) else {
        throw Failure(text: "ask may not choose \"\(pick.label)\", which may not be undoable; use click with its exact name")
    }
}

func isRisky(_ element: Element, text: () throws -> String) throws -> Bool {
    try Risk.names(element.label) || Risk.agrees(element.label, isInDialog: element.dialog != nil, says: { try element.dialog ?? text() })
}

/// The first use compiles the model for this Mac, words and pictures each on their own. Done here, no test has to wait for it.
func prepareModel() throws {
    let model = try model()
    guard try model.choose("open the settings", among: [Element(role: "AXButton", label: "Search"), Element(role: "AXButton", label: "Settings")]) == 1 else {
        throw Failure(text: "the local model works, but gave a wrong answer to a simple question")
    }
    guard let page = CGContext(data: nil, width: 720, height: 480, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure(text: "could not draw a picture for the model") }
    page.setFillColor(CGColor(gray: 1, alpha: 1))
    page.fill(CGRect(x: 0, y: 0, width: 720, height: 480))
    page.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    page.fillEllipse(in: CGRect(x: 120, y: 180, width: 120, height: 120))
    _ = try page.makeImage().map { try model.point(to: "red circle", in: $0) }
}

nonisolated(unsafe) var loaded: LocalModel?
func model() throws -> LocalModel {
    if let loaded { return loaded }
    say("  loading the local model (up to 40 s)")
    guard LocalModel.isInstalled else { throw Failure(text: "ask and icon need the local model: run deskqa-model") }
    let new = try LocalModel(folder: LocalModel.folder)
    loaded = new
    return new
}
