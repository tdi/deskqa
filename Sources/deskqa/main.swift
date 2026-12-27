import AppKit

let version = "0.2.2"
let usage = """
    deskqa scenario.json...              run the steps against live apps; exit code 0 passed, 1 a step failed, 2 could not run
    deskqa --json scenario.json...       the same, with one JSON report on stdout
    deskqa --changes scenario.json...    the same, and say what changed in the window
    deskqa --list app|port:9333|https:…  the controls and the text of a running app or a web page
    deskqa --look app picture.png        save a picture of the app's window and show the text read from it
    deskqa --dry tree.txt scenario.json  only show which control each step picks from a list, one "role|name" a line
    deskqa --mcp [--allow-risky] app...  an MCP server on stdio for these apps ("browser" for web pages, "any" for all)
                                         --background there, or "background": true in a scenario, leaves an app behind your windows
    deskqa --doctor                      check permissions, keyboard, languages and the local model
    deskqa --prepare-model               make the local model ready for this Mac; deskqa-model does it after the download
    deskqa --self-check | --version | --help
    """

/// Runs the scenarios in order. The report goes out also when one of them could not run.
func runScenarios(_ paths: [String], json: Bool = false, changes: Bool = false) throws -> Bool {
    let output = json ? takeStdout() : nil
    var reports: [[String: Any]] = [], passed = true, problem: (any Error)?
    do {
        let scenarios = try paths.map { ($0, try load($0)) }   // a mistake in the last file shows before the first runs
        for (path, scenario) in scenarios {
            let started = Date()
            let app = try driver(for: scenario)
            let before = changes ? try state(of: app) : []
            let begun = Date()
            let outcome = perform(scenario.steps, on: app) { say($0.line) }
            if outcome.passed { say("PASS  \(path): \(scenario.steps.count) steps in \(ms(since: begun)) ms, \(app.kind)") }
            if !outcome.passed || changes, let text = outcome.complaintText { say(text) }
            if changes, outcome.passed { say(try report(changesIn: app, since: before).text) }
            if let window = outcome.window { say("the window says:\n" + window) }
            passed = passed && outcome.passed
            var report: [String: Any] = [
                "file": path, "passed": outcome.passed, "readBy": app.kind, "ms": ms(since: started),
                "steps": outcome.steps.map { ["step": $0.title, "status": $0.status.rawValue, "ms": $0.ms, "note": $0.note] as [String: Any] },
            ]
            report["window"] = outcome.window
            if !outcome.complaints.isEmpty { report["page"] = outcome.complaints }
            reports.append(report)
        }
    } catch { problem = error }
    if let output {
        var all: [String: Any] = ["deskqa": version, "passed": passed && problem == nil, "scenarios": reports]
        all["error"] = problem.map { Secrets.hide(words(for: $0)) }
        try output.write(contentsOf: JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8))
    }
    if let problem { throw problem }
    return passed
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    switch (arguments.first, arguments.count) {
    case ("--mcp", _):
        let server = try McpServer(Array(arguments.dropFirst()))
        server.serve()
    case ("--self-check", 1): selfCheck()
    case ("--doctor", 1): exit(doctor() ? 0 : 1)
    case ("--prepare-model", 1): try prepareModel()
    case ("--version", 1): say(version)
    case ("--help", _), ("-h", _): say(usage)
    case ("--changes", 2...): exit(try runScenarios(Array(arguments.dropFirst()), changes: true) ? 0 : 1)
    case ("--json", 2...): exit(try runScenarios(Array(arguments.dropFirst()), json: true) ? 0 : 1)
    case ("--dry", 3):
        let elements = try String(contentsOf: URL(fileURLWithPath: arguments[1]), encoding: .utf8).split(separator: "\n").compactMap { line -> Element? in
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            return parts.count < 2 || line.hasPrefix("#") ? nil : Element(role: parts[0], label: parts[1])
        }
        for step in try load(arguments[2]).steps {
            do {
                switch step.action {
                case .click(let name), .doubleClick(let name), .rightClick(let name), .drag(let name, _), .scroll(_, .some(let name), _): say("\(step.title)  ->  \"\(try find(name, in: elements, fields: false).label)\"")
                case .type(_, let name, _): say("\(step.title)  ->  \"\(try find(name, in: elements, fields: true).label)\"")
                case .ask(let task):
                    let (element, how) = try choose(task, in: elements) { elements.map(\.label).joined(separator: "\n") }
                    say("\(step.title)  ->  \"\(element.label)\" by \(how)")
                case .key, .expect, .icon, .scroll, .open: break
                }
            } catch let failure as Failure { say("\(step.title)  ->  \(failure.text)") }
        }
    case ("--list", 2):
        if Step.isAddress(arguments[1]) {
            let browser = try BrowserApp(window: false)
            _ = try browser.open(arguments[1])
            say(try describe(browser))
            let complaints = browser.takeComplaints()
            if !complaints.isEmpty { say("\nthe page reported:\n" + complaints.joined(separator: "\n")) }
        } else {
            let app = arguments[1].hasPrefix("port:")
                ? try ElectronApp(port: Int(arguments[1].dropFirst(5)) ?? 0) : try driver(pid: runningApp(arguments[1]).processIdentifier)
            say(try describe(app))
        }
    case ("--look", 3):
        let app = ScreenApp(pid: try runningApp(arguments[1]).processIdentifier)
        let started = Date()
        let picture = try app.picture()
        let took = ms(since: started)
        guard let png = NSBitmapImageRep(cgImage: picture.image).representation(using: .png, properties: [:]) else { throw Failure(text: "no picture") }
        try png.write(to: URL(fileURLWithPath: arguments[2]))
        let read = Date()
        for line in try app.read(picture) { say("\(Int(line.frame.midX)),\(Int(line.frame.midY))  \(line.label)") }
        say("picture \(took) ms, text \(ms(since: read)) ms")
    case (let first?, _) where !first.hasPrefix("-"): exit(try runScenarios(arguments) ? 0 : 1)
    default: throw Failure(text: usage)
    }
} catch {
    FileHandle.standardError.write(Data((Secrets.hide(words(for: error)) + "\n").utf8))
    exit(2)
}
