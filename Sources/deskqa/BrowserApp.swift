import AppKit

/// Chrome, or another Chromium browser, started for the test: an empty profile that is gone afterwards.
/// The steps go to the page in front, and follow a link into a new tab.
final class BrowserApp: Driver {
    let kind = "browser"
    private let process = Process()
    private let port: Int
    private var page: ElectronApp
    private var tab: String
    /// Tabs that were there before; a new one is gone to.
    private var seen: Set<String>
    private var earlier: [String] = []

    var isRunning: Bool { process.isRunning }

    private static func program() throws -> URL {
        // Last those that Playwright downloads, the newest first.
        let cache = NSHomeDirectory() + "/Library/Caches/ms-playwright"
        let downloaded = ((try? FileManager.default.contentsOfDirectory(atPath: cache)) ?? []).filter { $0.hasPrefix("chromium-") }
            .sorted { $0.localizedStandardCompare($1) == .orderedDescending }.flatMap { folder in
                ["arm64", "x64"].map { "chrome-mac-\($0)/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing" }
                    .map { "\(cache)/\(folder)/\($0)" } + ["\(cache)/\(folder)/chrome-mac/Chromium.app/Contents/MacOS/Chromium"]
            }
        let places = [
            ProcessInfo.processInfo.environment["DESKQA_BROWSER"] ?? "", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            NSHomeDirectory() + "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "/Applications/Chromium.app/Contents/MacOS/Chromium",
            "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser", "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
        ] + downloaded
        guard let place = places.first(where: { !$0.isEmpty && FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw Failure(text: "no Chrome, Chromium, Brave or Edge in /Applications; set DESKQA_BROWSER to the path of its program")
        }
        return URL(fileURLWithPath: place)
    }

    /// Ends and deletes what a deskqa that was killed outright left behind.
    private static func sweep(_ folder: URL) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let parts = name.split(separator: "-", maxSplits: 2)
            guard parts.count == 3, parts[0] == "deskqa", let owner = pid_t(parts[1]), UUID(uuidString: String(parts[2])) != nil, kill(owner, 0) != 0, errno == ESRCH else { continue }
            let end = try? Process.run(URL(fileURLWithPath: "/usr/bin/pkill"), arguments: ["-KILL", "-f", "user-data-dir=.*\(name)"])
            end?.waitUntilExit()
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// Without `window` the browser stays invisible and leaves the screen alone.
    init(window: Bool) throws {
        let folder = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        let profile = folder.appendingPathComponent("deskqa-\(getpid())-\(UUID().uuidString)")
        Self.sweep(folder)
        try FileManager.default.createDirectory(at: profile.appendingPathComponent("Default"), withIntermediateDirectories: true)
        // The warning about a leaked password takes every click after a login, and in an invisible browser nobody sees it.
        let choices = #"{"credentials_enable_service":false,"profile":{"password_manager_enabled":false,"password_manager_leak_detection":false},"autofill":{"profile_enabled":false,"credit_card_enabled":false}}"#
        try choices.write(to: profile.appendingPathComponent("Default/Preferences"), atomically: true, encoding: .utf8)
        process.executableURL = try Self.program()
        process.arguments = (window ? [] : ["--headless=new"]) + [
            "--remote-debugging-port=0", "--user-data-dir=\(profile.path)", "--no-first-run", "--no-default-browser-check", "--disable-sync", "--disable-background-networking",
            "--disable-component-update", "--password-store=basic", "--use-mock-keychain", "--window-size=1280,900", "about:blank",
        ]
        (process.standardInput, process.standardOutput, process.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
        try process.run()
        let running = process
        func end() {
            running.terminate()
            let deadline = Date(timeIntervalSinceNow: 3)
            while running.isRunning, Date() < deadline { usleep(20_000) }
            if running.isRunning { kill(running.processIdentifier, SIGKILL) }
            // Its helpers end a little later and may still be writing, also into a folder that has just gone.
            let last = Date(timeIntervalSinceNow: 3)
            var gone = 0
            while gone < 3, Date() < last {
                try? FileManager.default.removeItem(at: profile)
                gone = FileManager.default.fileExists(atPath: profile.path) ? 0 : gone + 1
                usleep(30_000)
            }
        }
        Cleanup.atEnd(end)
        let deadline = Date(timeIntervalSinceNow: 20)
        while true {
            // It writes down which port it took.
            if let text = try? String(contentsOf: profile.appendingPathComponent("DevToolsActivePort"), encoding: .utf8), let port = text.split(separator: "\n").first.flatMap({ Int($0) }),
                let first = try? ElectronApp.pages(port: port).first, let page = try? ElectronApp(first, kind: "browser") {
                (self.port, self.page, tab, seen) = (port, page, first.id, [first.id])
                return
            }
            guard process.isRunning, Date() < deadline else { throw Failure(text: "the browser did not start: \(process.executableURL?.path ?? "")") }
            usleep(50_000)
        }
    }

    /// Goes on in a tab that has just opened, or in another when this one was closed.
    private func follow() throws {
        let now = try ElectronApp.pages(port: port)
        let isOpen = now.contains { $0.id == tab }
        guard let next = now.first(where: { !seen.contains($0.id) }) ?? (isOpen ? nil : now.first) else {
            guard isOpen else { throw Failure(text: "the browser has no page left") }
            return
        }
        earlier += page.takeComplaints()
        page = try ElectronApp(next, kind: "browser")
        tab = next.id
        seen.formUnion(now.map(\.id))
        try page.settle(seconds: 3)
    }

    private func acting(_ action: () throws -> Void) throws {
        try action()
        try page.settle(seconds: 3)
        try follow()
    }

    func takeComplaints() -> [String] {
        defer { earlier = [] }
        return earlier + page.takeComplaints()
    }

    /// The title and the address of the page.
    func location() throws -> String {
        try page.location()
    }

    func press(_ element: Element) throws { try acting { try page.press(element) } }
    func pointer(_ gesture: Gesture, at point: CGPoint) throws {
        if case .scroll = gesture { return try page.pointer(gesture, at: point) }
        try acting { try page.pointer(gesture, at: point) }
    }
    func key(_ key: KeyPress) throws { try acting { try page.key(key) } }
    func open(_ address: String) throws -> String { try page.open(address) }
    func insert(_ text: String, into element: Element, replacing: Bool) throws -> String { try page.insert(text, into: element, replacing: replacing) }
    func elements() throws -> [Element] {
        try follow()
        return try page.elements()
    }
    func text() throws -> String {
        try follow()
        return try page.text()
    }
    func place(_ element: Element, loosely: Bool) throws -> CGPoint { try page.place(element, loosely: loosely) }
    func view() throws -> (image: CGImage, frame: CGRect) { try page.view() }
    func frame() throws -> CGRect { try page.frame() }
    func sees(_ text: String) throws -> Bool { try page.sees(text) }
    func scrolled(at point: CGPoint) throws -> String { try page.scrolled(at: point) }
    func screenshot() throws -> Data { try page.screenshot() }
}
