import AppKit

nonisolated(unsafe) var quiet = false   // stdout belongs to MCP
func say(_ text: String) { if !quiet { print(Secrets.hide(text)); fflush(stdout) } }
func ms(since start: Date) -> Int { Int(-start.timeIntervalSinceNow * 1000) }

/// `careful` refuses to click what may not be undoable.
func run(_ step: Step, on app: any Driver, careful: Bool) throws -> String {
    /// The control called `name`; the last step may still be changing the screen, so it gets a second to appear.
    func control(_ name: String, fields: Bool) throws -> Element {
        let deadline = Date(timeIntervalSinceNow: 1)
        var elements = try app.elements()
        while named(name, in: elements, fields: fields).isEmpty, Date() < deadline {
            usleep(50_000)
            elements = try app.elements()
        }
        return try find(name, in: elements, fields: fields)
    }
    func allow(_ element: Element) throws {
        guard try !careful || !isRisky(element, text: app.text) else {
            throw Failure(text: "\"\(element.label)\" may not be undoable, and this server was started without --allow-risky. Only the user can allow it")
        }
    }
    switch step.action {
    case .expect(let text):
        let deadline = Date(timeIntervalSinceNow: 3)
        var problem: (any Error)?
        repeat {
            do {   // a page that is just loading cannot be read for a moment
                if try app.text().localizedCaseInsensitiveContains(text) { return "seen" }
                problem = nil
            } catch { problem = error }
            usleep(50_000)
        } while Date() < deadline
        throw problem ?? Failure(text: "\"\(text)\" did not appear in 3 s")
    case .doubleClick(let name), .rightClick(let name):
        let element = try control(name, fields: false)
        var right = false
        if case .rightClick = step.action { right = true }
        if !right { try allow(element) }
        try app.pointer(.click(times: right ? 1 : 2, right: right), at: app.place(element, loosely: false))
        return "\"\(element.label)\" by name"
    case .open(let address): return try app.open(address)
    case .icon(let looks):
        // Nothing says what an icon does.
        guard !careful else { throw Failure(text: "what an icon does may not be undoable, and this server was started without --allow-risky. Only the user can allow it") }
        let begun = Date(), point = try Icons.find(looks, in: app)
        try app.pointer(.click(times: 1, right: false), at: point)
        return "by its looks, model \(ms(since: begun)) ms"
    case .drag(let name, let target):
        let element = try control(name, fields: false), end = try control(target, fields: false)
        try allow(element)
        try allow(end)
        // Finding the one can scroll the other away: go on when both stay where they are.
        var from = try app.place(element, loosely: false), to = try app.place(end, loosely: true), tries = 0
        while true {
            let again = try app.place(element, loosely: false)
            if again == from { break }
            guard tries < 2 else { throw Failure(text: "\"\(element.label)\" and \"\(end.label)\" are not in sight at the same time") }
            (from, to, tries) = (again, try app.place(end, loosely: true), tries + 1)
        }
        try app.pointer(.drag(to: to), at: from)
        return "\"\(element.label)\" to \"\(end.label)\""
    case .scroll(let way, let name, let text):
        let window = try app.frame()
        let point = try name.map { try app.place(control($0, fields: false), loosely: true) } ?? CGPoint(x: window.midX, y: window.midY)
        let far: CGFloat = 240, sign: CGFloat = way == .up || way == .left ? -1 : 1, sideways = way == .left || way == .right
        var before = try app.scrolled(at: point)
        for turn in 0..<100 {
            if let text, try app.sees(text) { return "seen after \(turn) turns" }
            if text == nil, turn > 0 { return "scrolled" }
            try app.pointer(.scroll(across: sideways ? sign * far : 0, down: sideways ? 0 : sign * far), at: point)
            // Scrolling glides to its place.
            let deadline = Date(timeIntervalSinceNow: 0.6)
            var now = before
            repeat {
                usleep(80_000)
                let next = try app.scrolled(at: point)
                if next == now, next != before { break }
                now = next
            } while Date() < deadline
            guard now != before else {
                guard let text else { return "nothing moved: at the end, or not something that scrolls" }
                if try app.sees(text) { return "seen after \(turn + 1) turns" }
                throw Failure(text: "\"\(text)\" did not come in sight; the end was reached after \(turn) turns")
            }
            before = now
        }
        throw Failure(text: "\"\(text ?? "")\" did not come in sight in 100 turns")
    case .key(let key):
        try app.key(key)
        return "sent"
    case .click(let name):
        let element = try control(name, fields: false)
        try allow(element)
        try app.press(element)
        return "\"\(element.label)\" by name"
    case .ask(let task):
        var elements = try app.elements()
        if named(task, in: elements, fields: false).count == 1 {
            let element = try find(task, in: elements, fields: false)
            try checkPick(element, of: elements, task: task, text: app.text)
            try app.press(element)
            return "\"\(element.label)\" by name"
        }
        if loaded == nil {   // it takes long enough for the screen to change
            _ = try model()
            elements = try app.elements()
        }
        let (element, how) = try choose(task, in: elements, text: app.text)
        try app.press(element)
        return "\"\(element.label)\" by \(how)"
    case .type(let text, let name, let replacing):
        // A picture does not tell a field from other text.
        let element = try control(name, fields: app.kind != "picture")
        let note = try app.insert(text, into: element, replacing: replacing)
        return "\"\(element.label)\" by name\(note)"
    }
}

/// The running app with this name or bundle id. An app's helpers can share its name, so one with a Dock icon goes first.
func runningApp(_ name: String) throws -> NSRunningApplication {
    let all = NSWorkspace.shared.runningApplications.filter { $0.localizedName == name || $0.bundleIdentifier == name }
    let regular = all.filter { $0.activationPolicy == .regular }
    let found = regular.isEmpty ? all : regular
    guard found.count < 2 else { throw Failure(text: "\(found.count) running apps are called \"\(name)\"") }
    guard let app = found.first else { throw Failure(text: "\(name) is not running") }
    return app
}

func driver(pid: pid_t, screen: Bool? = nil) throws -> any Driver {
    // Asking adds the app that started this to the list in System Settings; the user still has to allow it.
    guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else {
        throw Failure(text: "No Accessibility permission. Allow \(starter()) in System Settings > Privacy & Security > Accessibility.")
    }
    let native = NativeApp(pid: pid)
    if screen != true { PageDescription.ask(pid) }
    return screen ?? !native.describesItself() ? ScreenApp(pid: pid) : native
}

func driver(for scenario: Scenario) throws -> any Driver {
    Background.isOn = scenario.background ?? false
    if let url = scenario.url {
        let browser = try BrowserApp(window: scenario.window ?? false)
        _ = try browser.open(url)
        return browser
    }
    if let port = scenario.port { return try ElectronApp(port: port, page: scenario.page) }
    return try driver(pid: runningApp(scenario.app ?? "").processIdentifier, screen: scenario.screen)
}

/// The controls and the text of the window, as an agent reads them.
func describe(_ app: any Driver) throws -> String {
    let elements = try app.elements()
    let shown = zip(elements, distinct(elements)).prefix(300).map { "\($0.role.dropFirst(2))  \($1)\($0.condition)" }
    var out = "read by: \(app.kind)\n"
    if let browser = app as? BrowserApp { out += "page: \(try browser.location())\n" }
    out += "controls:\n" + shown.joined(separator: "\n")
    if elements.count > shown.count { out += "\n(\(elements.count - shown.count) more controls not shown)" }
    if app.kind != "picture" {   // there the controls are the text
        let all = try app.text()
        out += "\n\ntext:\n" + all.prefix(8000) + (all.count > 8000 ? "\n(cut at 8000 characters)" : "")
    }
    return out
}

struct StepResult {
    enum Status: String { case passed, failed, skipped }
    var title: String
    var status = Status.skipped
    var ms = 0
    /// How it was done, or what went wrong.
    var note = ""

    var line: String {
        switch status {
        case .passed: "ok    \(ms) ms  \(title)  [\(note)]"
        case .failed: "FAIL  \(title): \(note)"
        case .skipped: "skipped  \(title)"
        }
    }
}

struct Outcome {
    var steps: [StepResult]
    /// What the window said after a failure.
    var window: String?
    /// What the page complained of.
    var complaints: [String] = []
    var passed: Bool { steps.allSatisfy { $0.status == .passed } }

    var complaintText: String? { complaints.isEmpty ? nil : "the page reported:\n" + complaints.joined(separator: "\n") }

    /// The report for people and agents; steps that did not run are left out.
    var text: String {
        (steps.filter { $0.status != .skipped }.map(\.line) + [complaintText, window.map { "the window says:\n" + $0 }].compactMap { $0 }).joined(separator: "\n")
    }
}

/// Runs the steps up to the first failure.
func perform(_ steps: [Step], on app: any Driver, careful: Bool = false, report: (StepResult) -> Void = { _ in }) -> Outcome {
    var outcome = Outcome(steps: steps.map { StepResult(title: Secrets.hide($0.title)) })
    for (index, step) in steps.enumerated() {
        let begun = Date()
        func done(_ status: StepResult.Status, _ note: String) {
            outcome.steps[index].status = status
            outcome.steps[index].note = Secrets.hide(note)
            outcome.steps[index].ms = ms(since: begun)
            report(outcome.steps[index])
        }
        do { done(.passed, try run(step, on: app, careful: careful)) } catch {
            done(.failed, words(for: error))
            outcome.window = (try? app.text()).map { String(Secrets.hide($0).prefix(8000)) }
            break
        }
    }
    outcome.complaints = app.takeComplaints().map(Secrets.hide)
    return outcome
}

func words(for error: any Error) -> String { (error as? Failure)?.text ?? "\(error)" }

/// Leaves the real stdout to the caller. Whatever a library prints goes to stderr instead.
func takeStdout() -> FileHandle {
    fflush(stdout)
    let output = FileHandle(fileDescriptor: dup(STDOUT_FILENO))
    dup2(STDERR_FILENO, STDOUT_FILENO)
    quiet = true
    return output
}
