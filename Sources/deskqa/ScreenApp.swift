import AppKit
import Vision

/// Any app at all, from a picture of its window: for apps that describe no controls to Accessibility.
/// Sees text only, no bare icons. Needs Screen Recording to look and Accessibility to click.
final class ScreenApp: Driver {
    let pid: pid_t
    let kind = "picture"

    struct Window { var id: CGWindowID; var frame: CGRect }
    struct Picture { var image: CGImage; var window: Window }
    /// What the elements were last read from.
    private var seen: [(picture: Picture, lines: [Element])] = []

    init(pid: pid_t) { self.pid = pid }

    private struct Listed { var id: CGWindowID; var pid: pid_t; var layer: Int; var frame: CGRect }

    private static let openMenu = Int(CGWindowLevelForKey(.popUpMenuWindow))
    /// The visible windows of every app, front to back.
    private static func windows() -> [Listed] {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return all.compactMap { info in
            guard (info[kCGWindowAlpha as String] as? Double ?? 1) > 0, let id = info[kCGWindowNumber as String] as? CGWindowID,
                let pid = info[kCGWindowOwnerPID as String] as? pid_t, let layer = info[kCGWindowLayer as String] as? Int,
                let bounds = info[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds)
            else { return nil }
            return Listed(id: id, pid: pid, layer: layer, frame: frame)
        }
    }

    /// The app's frontmost window: a dialog goes before the window under it. Layers up to 8 are windows, panels and dialogs; above are menus, tooltips and menu bar icons.
    func window() throws -> Window {
        try checkRunning(pid)
        guard let front = Self.windows().first(where: {
            $0.pid == pid && (0...8).contains($0.layer) && $0.frame.width >= 80 && $0.frame.height >= 40
        }) else { throw Failure(text: "the app has no window on this screen (minimized, hidden, or on another Space?)") }
        return Window(id: front.id, frame: front.frame)
    }

    /// An app that draws itself stops when nothing of its window shows. Its picture is then an old one, and a click goes by what was there before.
    private func checkDrawn() throws {
        guard Background.isOn else { return }
        let window = try window()
        let front = Self.windows().prefix { $0.id != window.id }.filter { $0.layer == 0 && $0.pid != pid }.map(\.frame)
        guard Background.shows(window.frame, behind: front) else {
            throw Failure(text: "the window is all covered, so its picture may be an old one; let a part of it show, or leave \"background\" out")
        }
    }

    /// Open menus, but also what macOS suggests under a text field: they come beside the window and not in its place.
    private func menus() -> [Window] {
        Self.windows().filter { $0.pid == pid && $0.layer == Self.openMenu && $0.frame.height >= 16 }.map { Window(id: $0.id, frame: $0.frame) }
    }

    /// A dialog that is just opening or closing has no picture that fits it: wait until it has settled.
    func picture() throws -> Picture {
        let deadline = Date(timeIntervalSinceNow: 1)
        while true {
            do { return try picture(of: window()) } catch {
                guard Date() < deadline, CGPreflightScreenCaptureAccess(), (try? checkUnlocked()) != nil, (try? checkRunning(pid)) != nil else { throw error }
                usleep(50_000)
            }
        }
    }

    private func picture(of window: Window) throws -> Picture {
        try checkUnlocked()
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw Failure(text: "No Screen Recording permission. Allow \(starter()) in System Settings > Privacy & Security > Screen & System Audio Recording, then restart it.")
        }
        // Only this window (-a), without the one a dialog is attached to.
        // macOS's own tool: ScreenCaptureKit hangs in a second process of the same program while the first is alive, and two agents may be at work.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("deskqa-\(UUID().uuidString).tiff")
        defer { try? FileManager.default.removeItem(at: file) }
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        tool.arguments = ["-x", "-o", "-a", "-l\(window.id)", "-t", "tiff", file.path]
        (tool.standardInput, tool.standardOutput, tool.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
        let ended = DispatchSemaphore(value: 0)
        tool.terminationHandler = { _ in ended.signal() }
        try tool.run()
        guard ended.wait(timeout: .now() + 10) == .success else {
            tool.terminate()
            throw Failure(text: "no picture of the window in 10 s")
        }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { throw Failure(text: "macOS gave no picture of the window; has it just closed?") }
        // Were the picture of anything but this window, every click would land beside its target.
        let across = CGFloat(image.width) / window.frame.width, down = CGFloat(image.height) / window.frame.height
        guard abs(across - down) < 0.03 * across, abs(across - across.rounded()) < 0.03 else {
            throw Failure(text: "the picture (\(image.width) x \(image.height)) does not match the window (\(Int(window.frame.width)) x \(Int(window.frame.height))); was it being resized?")
        }
        return Picture(image: image, window: window)
    }

    /// Every line of text, as something to click, where it is on the screen.
    func read(_ picture: Picture) throws -> [Element] {
        let lines = try Self.lines(in: picture.image, frame: picture.window.frame)
        seen.append((picture, lines))
        return lines
    }

    static func lines(in image: CGImage, frame: CGRect) throws -> [Element] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = try languages(known: request.supportedRecognitionLanguages())
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { line -> Element? in
            guard let text = line.topCandidates(1).first?.string else { return nil }
            let box = line.boundingBox   // 0...1, from the bottom left
            return Element(role: "AXButton", label: text, frame: CGRect(
                x: frame.minX + box.minX * frame.width, y: frame.minY + (1 - box.maxY) * frame.height,
                width: box.width * frame.width, height: box.height * frame.height
            ))
        }
    }

    /// The languages to read: those of DESKQA_LANGUAGES ("de-DE,en-US"), or else those of this Mac, and English.
    static func languages(
        known: [String], asked: String? = ProcessInfo.processInfo.environment["DESKQA_LANGUAGES"], preferred: [String] = Locale.preferredLanguages
    ) throws -> [String] {
        func match(_ name: String) -> String? {
            if let same = known.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return same }
            let language = Locale.Language(identifier: name)
            return known.first {
                let other = Locale.Language(identifier: $0)
                return other.languageCode == language.languageCode && other.script == language.script
            }
        }
        var found: [String] = []
        if let asked, !asked.isEmpty {
            for name in asked.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                guard let one = match(name) else { throw Failure(text: "DESKQA_LANGUAGES: macOS cannot read \"\(name)\"; it knows \(known.joined(separator: ", "))") }
                found.append(one)
            }
        } else { found = preferred.compactMap(match) + ["en-US"].filter(known.contains) }
        return found.enumerated().filter { found.firstIndex(of: $1) == $0 }.map(\.element)
    }

    func elements() throws -> [Element] {
        seen = []
        try checkDrawn()
        // A menu can close while it is read.
        return try menus().flatMap { menu in (try? read(picture(of: menu))) ?? [] } + read(picture())
    }
    func text() throws -> String { try elements().map(\.label).joined(separator: "\n") }

    /// Where the element is now. The screen may have changed since it was read, above all while the model was choosing.
    private func locate(_ element: Element) throws -> CGPoint {
        if let old = seen.first(where: { $0.lines.contains { $0.label == element.label && $0.frame == element.frame } })?.picture,
            let place = try (menus() + [window()]).first(where: { $0.id == old.window.id }), place.frame.size == old.window.frame.size, let now = try? picture(of: place) {
            let area = element.frame.offsetBy(dx: -old.window.frame.minX, dy: -old.window.frame.minY)
            if Self.alike(old.image, now.image, area, windowWidth: place.frame.width) { return CGPoint(x: place.frame.minX + area.midX, y: place.frame.minY + area.midY) }
        }
        let found = named(element.label, in: try elements(), fields: false)
        guard found.count == 1 else { throw Failure(text: "the screen changed and \"\(element.label)\" is \(found.isEmpty ? "gone" : "there \(found.count) times")") }
        return CGPoint(x: found[0].frame.midX, y: found[0].frame.midY)
    }

    /// Whether two pictures of a window look the same in `area`, given in points from its top left.
    static func alike(_ one: CGImage, _ other: CGImage, _ area: CGRect, windowWidth: CGFloat) -> Bool {
        guard one.width == other.width, one.height == other.height, windowWidth > 0 else { return false }
        let scale = CGFloat(one.width) / windowWidth
        let part = area.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        func gray(_ image: CGImage) -> [UInt8]? {
            guard let cut = image.cropping(to: part) else { return nil }
            var pixels = [UInt8](repeating: 0, count: cut.width * cut.height)
            let drawn = pixels.withUnsafeMutableBytes { bytes in
                guard let canvas = CGContext(
                    data: bytes.baseAddress, width: cut.width, height: cut.height, bitsPerComponent: 8, bytesPerRow: cut.width,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
                ) else { return false }
                canvas.draw(cut, in: CGRect(x: 0, y: 0, width: cut.width, height: cut.height))
                return true
            }
            return drawn ? pixels : nil
        }
        guard let a = gray(one), let b = gray(other), a.count == b.count, !a.isEmpty else { return false }
        return zip(a, b).count { abs(Int($0) - Int($1)) > 30 } * 50 < a.count
    }

    /// What would take a click at this point instead of the window; nil when nothing would.
    func cover(of window: Window, at point: CGPoint) -> String? {
        var displays: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 0, nil, &displays) == .success, displays > 0 else { return "the edge of the screen" }
        func name(_ pid: pid_t) -> String { NSRunningApplication(processIdentifier: pid)?.localizedName ?? "process \(pid)" }
        let under = Self.windows().filter { $0.frame.contains(point) }
        guard let top = under.first(where: { $0.layer == 0 || $0.pid == pid }) else { return "nothing it can be seen through" }
        guard top.id == window.id else { return "a window of \(name(top.pid)) (\(Int(top.frame.width)) x \(Int(top.frame.height)))" }
        // Menus, notifications and panels are on higher layers, and so are screen-wide windows that let clicks through: ask who would get this one.
        guard under.first?.id != window.id else { return nil }
        let everything = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(everything, 0.5)
        var hit: AXUIElement?
        var owner: pid_t = 0
        guard AXUIElementCopyElementAtPosition(everything, Float(point.x), Float(point.y), &hit) == .success, let hit,
            AXUIElementGetPid(hit, &owner) == .success
        else { return "a window of \(name(under[0].pid))" }
        return owner == pid ? nil : name(owner)
    }

    /// A real click with the Mac's pointer, which then goes back.
    func press(_ element: Element) throws { try pointer(.click(times: 1, right: false), at: place(element, loosely: false)) }

    func place(_ element: Element, loosely: Bool) throws -> CGPoint {
        try bringToFront(pid)
        return try locate(element)
    }

    func frame() throws -> CGRect { try window().frame }
    func view() throws -> (image: CGImage, frame: CGRect) {
        try checkDrawn()
        let picture = try picture()
        return (picture.image, picture.window.frame)
    }
    func sees(_ text: String) throws -> Bool { try holds(self.text(), text) }
    func scrolled(at point: CGPoint) throws -> String { try elements().map { "\($0.label) \(Int($0.frame.minY / 4))" }.joined(separator: "\n") }

    /// Made only if the app's front window gets it.
    func pointer(_ gesture: Gesture, at point: CGPoint) throws {
        // Many apps spend the first click on coming to the front: wait until this one has the focus.
        try bringToFront(pid)
        let window = try menus().first { $0.frame.contains(point) } ?? window()
        var points = [point]
        if case .drag(let end) = gesture {
            guard !Background.isOn else { throw Failure(text: "drag needs the real pointer and the app in front; leave \"background\" out") }
            points.append(end)
        }
        let deadline = Date(timeIntervalSinceNow: 1)
        while !Background.isOn, let cover = points.lazy.compactMap({ self.cover(of: window, at: $0) }).first {
            guard Date() < deadline else { throw Failure(text: "that place is covered by \(cover)") }
            usleep(20_000)
        }
        let home = CGEvent(source: nil)?.location
        func mouse(_ kind: CGEventType, _ at: CGPoint, _ count: Int = 0, _ button: CGMouseButton = .left) -> CGEvent? {
            let event = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: at, mouseButton: button)
            event?.setIntegerValueField(.mouseEventClickState, value: Int64(count))
            return event
        }
        // The event, and the pause after it.
        var events: [(CGEvent?, UInt32)] = [(mouse(.mouseMoved, point), 20_000)]
        switch gesture {
        case .click(let times, let right):
            // A window behind keeps the first click from views that did not ask for it, but only one that is counted.
            for count in Background.isOn && times == 1 ? 0...0 : 1...times {
                events.append((mouse(right ? .rightMouseDown : .leftMouseDown, point, count, right ? .right : .left), 20_000))
                events.append((mouse(right ? .rightMouseUp : .leftMouseUp, point, count, right ? .right : .left), 20_000))
            }
        case .scroll(let across, let down):
            for _ in 0..<5 {
                let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(-down / 5), wheel2: Int32(-across / 5), wheel3: 0)
                event?.location = point
                events.append((event, 15_000))
            }
        case .drag(let end):
            events.append((mouse(.leftMouseDown, point, 1), 150_000))
            // First a little: a list takes what is under the pointer when it notices the drag.
            let length = max(1, hypot(end.x - point.x, end.y - point.y))
            for part in [1, 2, 3, 4, 5, 6].map({ min(1, $0 / length) }) + Array(stride(from: 0.05, through: 1, by: 0.05)) {
                events.append((mouse(.leftMouseDragged, CGPoint(x: point.x + (end.x - point.x) * part, y: point.y + (end.y - point.y) * part), 1), 15_000))
            }
            events.append((mouse(.leftMouseDragged, end, 1), 200_000))   // the target notices what hangs over it
            events.append((mouse(.leftMouseUp, end, 1), 50_000))
        }
        guard events.allSatisfy({ $0.0 != nil }) else { throw Failure(text: "macOS refused to move the pointer") }
        for (event, pause) in events {
            if Background.isOn, let event {
                try Background.aim(event, at: window)
                event.postToPid(pid)
            } else { event?.post(tap: .cghidEventTap) }
            usleep(pause)
        }
        if Background.isOn { return }
        if let home { CGWarpMouseCursorPosition(home) }
    }

    func insert(_ text: String, into element: Element, replacing: Bool) throws -> String {
        // Were this not a field after all, a delete key could remove what is selected there.
        guard !text.isEmpty else { throw Failure(text: "a field in a picture cannot be emptied safely; replace it with other text") }
        // Three clicks select a line even in an app without Select All, cmd+a the rest.
        try pointer(.click(times: replacing ? 3 : 1, right: false), at: place(element, loosely: false))
        usleep(100_000)   // the field takes the focus
        if replacing { try postKey(KeyPress("cmd+a"), to: pid) }
        let before = seen.flatMap(\.lines).map(\.label)
        try postText(text, to: pid)
        func letters(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let deadline = Date(timeIntervalSinceNow: 1)
        var after = before
        repeat {
            let lines = try elements()
            after = lines.map(\.label)
            // The field was found by the text in it, which has to be gone from that place.
            let old = letters(element.label)
            let stays = replacing && !old.isEmpty && !letters(text).contains(old) && lines.contains {
                letters($0.label).contains(old) && element.frame.intersects($0.frame)
            }
            if stays { continue }
            if letters(after.joined()).contains(letters(text)) { return "" }
        } while Date() < deadline
        if replacing { throw Failure(text: "could not see \"\(element.label)\" replaced by the new text") }
        guard after != before else { throw Failure(text: "typing into \"\(element.label)\" changed nothing in the window") }
        return ", typed text not readable"   // a password, or too long for the field
    }

    func key(_ key: KeyPress) throws { try postKey(key, to: pid) }

    func screenshot() throws -> Data {
        let image = try picture().image
        let scale = min(1, 1400 / CGFloat(image.width))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        guard let canvas = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw Failure(text: "no screenshot") }
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(origin: .zero, size: size))
        guard let small = canvas.makeImage(),
            let data = NSBitmapImageRep(cgImage: small).representation(using: .jpeg, properties: [.compressionFactor: 0.7])
        else { throw Failure(text: "no screenshot") }
        return data
    }
}
