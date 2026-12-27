import Foundation

struct Failure: Error { var text: String }

/// What a step does. A step does one thing, so that a passed step means that thing was done.
enum Action {
    /// The control with exactly this name.
    case click(String)
    /// The control the local model takes these plain words for.
    case ask(String)
    /// Adds to what is in the field, or takes its place.
    case type(String, into: String, replacing: Bool)
    case key(KeyPress)
    case doubleClick(String)
    case rightClick(String)
    /// Something without a name, by a description of how it looks; the local model finds it in a picture.
    case icon(String)
    case drag(String, to: String)
    /// An address, or a path on the site that is open.
    case open(String)
    /// Over the control `within`, or else in the middle of the window; again and again `until` this text is in sight.
    case scroll(Direction, within: String?, until: String?)
    /// Text that has to be in the window within three seconds.
    case expect(String)
}

enum Direction: String, CaseIterable { case up, down, left, right }

struct Step: Decodable {
    var action: Action
    /// For the report. What is typed may be a password, so only its length is told.
    var title: String
    var isSecret = false

    static func isAddress(_ text: String) -> Bool { ["http://", "https://", "file://"].contains { text.lowercased().hasPrefix($0) } && URL(string: text) != nil }

    private static func size(_ text: String) -> String { text.isEmpty ? "nothing" : "\(text.count) character\(text.count == 1 ? "" : "s")" }

    init(from decoder: any Decoder) throws {
        let place = decoder.codingPath.last?.intValue.map { "step \($0 + 1): " } ?? ""
        guard let words = try? decoder.singleValueContainer().decode([String: String].self) else {
            throw Failure(text: "\(place)a step is an object whose values are strings")
        }
        do { try self.init(words) } catch let failure as Failure { throw Failure(text: place + failure.text) }
    }

    /// `environment` holds the texts of `secret` steps.
    init(_ words: [String: String], environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        if let empty = words.first(where: { $0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.key != "type" && $0.key != "replace" || $0.value.isEmpty && $0.key != "replace" }) {
            throw Failure(text: "\"\(empty.key)\" is empty")
        }
        switch words.keys.sorted() {
        case ["click"]: (action, title) = (.click(words["click"]!), "click \(words["click"]!)")
        case ["ask"]: (action, title) = (.ask(words["ask"]!), "ask \(words["ask"]!)")
        case ["expect"]: (action, title) = (.expect(words["expect"]!), "expect \(words["expect"]!)")
        case ["key"]: (action, title) = (.key(try KeyPress(words["key"]!)), "key \(words["key"]!)")
        case ["into", "type"]: (action, title) = (.type(words["type"]!, into: words["into"]!, replacing: false), "type \(Self.size(words["type"]!)) into \(words["into"]!)")
        case ["into", "replace"]:
            (action, title) = (.type(words["replace"]!, into: words["into"]!, replacing: true), "replace \(words["into"]!) with \(Self.size(words["replace"]!))")
        case ["into", "secret"]:
            let name = words["secret"]!
            guard let text = environment[name], !text.isEmpty else { throw Failure(text: "the environment variable \(name) is not set") }
            Secrets.add(text)
            (action, title) = (.type(text, into: words["into"]!, replacing: false), "type the secret \(name) into \(words["into"]!)")
            isSecret = true
        case ["doubleClick"]: (action, title) = (.doubleClick(words["doubleClick"]!), "double-click \(words["doubleClick"]!)")
        case ["rightClick"]: (action, title) = (.rightClick(words["rightClick"]!), "right-click \(words["rightClick"]!)")
        case ["url"]:
            let address = words["url"]!
            guard address.hasPrefix("/") || Self.isAddress(address) else { throw Failure(text: "\"\(address)\" is not an address; it begins with https://, http://, file:// or /") }
            (action, title) = (.open(address), "url \(address)")
        case ["icon"]: (action, title) = (.icon(words["icon"]!), "icon \(words["icon"]!)")
        case ["drag", "to"]: (action, title) = (.drag(words["drag"]!, to: words["to"]!), "drag \(words["drag"]!) to \(words["to"]!)")
        case ["scroll"], ["in", "scroll"], ["scroll", "until"], ["in", "scroll", "until"]:
            guard let way = Direction(rawValue: words["scroll"]!) else { throw Failure(text: "scroll is one of \(Direction.allCases.map(\.rawValue).joined(separator: ", "))") }
            action = .scroll(way, within: words["in"], until: words["until"])
            title = "scroll \(way)" + (words["in"].map { " in \($0)" } ?? "") + (words["until"].map { " until \($0)" } ?? "")
        case let keys:
            throw Failure(text: "a step is exactly one of click, doubleClick, rightClick, icon, ask, key, expect, url, scroll (with in, until or neither), drag with to, or type, replace or secret with into; this one has \(keys.isEmpty ? "nothing" : keys.joined(separator: ", "))")
        }
    }
}

struct Scenario: Decodable {
    /// Name or bundle id of a running app.
    var app: String?
    /// Remote debugging port of an Electron app or Chrome, 1 to 65535.
    var port: Int?
    /// The page to open in a browser of its own.
    var url: String?
    /// Show that browser; without it nobody sees it.
    var window: Bool?
    /// Part of the title or address of one page, when the port has several.
    var page: String?
    /// True reads the app from a picture of its window, false through Accessibility; without it the runner decides.
    var screen: Bool?
    /// True leaves the app behind the others, and the pointer where it is.
    var background: Bool?
    var steps: [Step]

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: any Decoder) throws {
        let all = try decoder.container(keyedBy: Key.self)
        func value<T: Decodable>(_ key: String) throws -> T? { try all.decodeIfPresent(T.self, forKey: Key(stringValue: key)) }
        if let unknown = all.allKeys.first(where: { !["app", "port", "url", "window", "page", "screen", "background", "steps"].contains($0.stringValue) }) {
            throw Failure(text: "unknown \"\(unknown.stringValue)\" in the scenario")
        }
        (app, port, page, screen) = (try value("app"), try value("port"), try value("page"), try value("screen"))
        background = try value("background")
        steps = try value("steps") ?? []
        (url, window) = (try value("url"), try value("window"))
        guard [app != nil, port != nil, url != nil].count(where: { $0 }) == 1 else { throw Failure(text: "a scenario needs one of app, port and url") }
        guard url.map(Step.isAddress) ?? true else { throw Failure(text: "\"url\" begins with https://, http:// or file://") }
        guard url != nil || window == nil else { throw Failure(text: "\"window\" goes with url") }
        guard app?.isEmpty != true else { throw Failure(text: "\"app\" is empty") }
        guard port != nil || page == nil, app != nil || screen == nil && background == nil else {
            throw Failure(text: "\"page\" goes with port, \"screen\" and \"background\" with app; a page never takes the front")
        }
        guard !steps.isEmpty else { throw Failure(text: "the scenario has no steps") }
    }
}

func load(_ path: String) throws -> Scenario {
    do {
        return try JSONDecoder().decode(Scenario.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    } catch let failure as Failure {
        throw Failure(text: "\(path): \(failure.text)")
    } catch {
        throw Failure(text: "\(path): \(error.localizedDescription)")
    }
}
