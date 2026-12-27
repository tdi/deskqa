import AppKit
import os

/// The app under test: what is on its screen, and what a step does to it.
protocol Driver {
    /// How the window is read: accessibility, electron, browser or picture.
    var kind: String { get }
    func elements() throws -> [Element]
    func text() throws -> String
    func press(_ element: Element) throws
    /// Where a pointer reaches the element itself; with `loosely` also something inside it.
    func place(_ element: Element, loosely: Bool) throws -> CGPoint
    func pointer(_ gesture: Gesture, at point: CGPoint) throws
    /// The window, and its frame in the coordinates of `place` and `pointer`.
    func view() throws -> (image: CGImage, frame: CGRect)
    func frame() throws -> CGRect
    /// Whether this text is in sight, not just somewhere in a long list.
    func sees(_ text: String) throws -> Bool
    /// Changes when something at this point was scrolled.
    func scrolled(at point: CGPoint) throws -> String
    /// Goes to an address; only a browser can.
    func open(_ address: String) throws -> String
    /// What the page itself complained of since the last time: errors in its scripts, and dialogs that were answered for it.
    func takeComplaints() -> [String]
    /// Types and makes sure that it arrived; `replacing` first selects all that is in the field. The answer is a note for the report, mostly empty.
    func insert(_ text: String, into element: Element, replacing: Bool) throws -> String
    func key(_ key: KeyPress) throws
    /// A JPEG of the window.
    func screenshot() throws -> Data
}

extension Driver {
    func open(_ address: String) throws -> String { throw Failure(text: "url works only in a browser that deskqa started") }
    func takeComplaints() -> [String] { [] }
}

enum Gesture {
    case click(times: Int, right: Bool)
    /// In points; down and right are positive.
    case scroll(across: CGFloat, down: CGFloat)
    case drag(to: CGPoint)
}

/// Block until a callback answers or `deadline` passes.
func wait<T>(until deadline: Date, or problem: String, _ start: (@escaping @Sendable (Result<T, any Error>) -> Void) -> Void) throws -> T {
    let done = DispatchSemaphore(value: 0)
    let answer = OSAllocatedUnfairLock<Result<T, any Error>?>(uncheckedState: nil)
    start { result in
        answer.withLockUnchecked { $0 = result }
        done.signal()
    }
    guard done.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .success, let result = answer.withLockUnchecked({ $0 }) else {
        throw Failure(text: problem)
    }
    return try result.get()
}

/// A native app, through Accessibility. Needs the permission.
struct NativeApp: Driver {
    let pid: pid_t
    var kind: String { "accessibility" }

    private func read() throws -> WindowReader {
        try checkRunning(pid)
        return WindowReader(pid: pid)
    }

    func elements() throws -> [Element] { try read().controls }
    func text() throws -> String { try read().lines.joined(separator: "\n") }
    func key(_ key: KeyPress) throws { try postKey(key, to: pid) }
    func screenshot() throws -> Data { try ScreenApp(pid: pid).screenshot() }

    /// Whether the app describes its window. Some draw everything themselves and show only the title bar.
    func describesItself() -> Bool {
        let titleBar: Set = [kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole, kAXFullScreenButtonSubrole]
        for _ in 0..<3 {   // some build the description only after the first question
            let own = (try? elements())?.filter { element in
                element.role != "AXWindow" && !element.role.hasPrefix("AXMenu")
                    && !titleBar.contains(element.ref.flatMap { AX.string(kAXSubroleAttribute, of: $0) } ?? "")
            } ?? []
            if own.count > 1 { return true }   // one may be the title
            usleep(200_000)
        }
        return false
    }

    func press(_ element: Element) throws {
        try checkRunning(pid)
        guard let ref = element.ref else { throw Failure(text: "\"\(element.label)\" is gone") }
        if !AX.canPress(ref), fieldRoles.union(["AXRow", "AXCell"]).contains(element.role) {
            return try pointer(.click(times: 1, right: false), at: place(element, loosely: false))
        }
        guard AX.press(ref) else {
            throw Failure(text: "\"\(element.label)\" (\(element.role)) cannot be pressed through Accessibility")
        }
    }

    func place(_ element: Element, loosely: Bool) throws -> CGPoint {
        try bringToFront(pid)
        let screen = ScreenApp(pid: pid), window = try screen.window()
        guard let ref = element.ref, let frame = AX.frame(AX.values([kAXPositionAttribute, kAXSizeAttribute], of: ref)) else { throw Failure(text: "\"\(element.label)\" is gone") }
        // Of a long list only a part shows.
        let shown = loosely ? frame.intersection(window.frame) : frame
        let places = [(0.5, 0.5), (0.25, 0.5), (0.1, 0.5), (0.75, 0.5)] + (loosely ? [(0.5, 0.25), (0.5, 0.75), (0.5, 0.1), (0.5, 0.9)] : [])
        for (x, y) in places {
            let point = CGPoint(x: shown.minX + shown.width * x, y: shown.minY + shown.height * y)
            guard window.frame.contains(point) else { continue }
            if !Background.isOn, let cover = screen.cover(of: window, at: point) { throw Failure(text: "\"\(element.label)\" is covered by \(cover)") }
            // Scrolled half away, or under a button of its own, the click would do something else.
            if AX.gets(ref, clickAt: point, of: pid, loosely: loosely) { return point }
        }
        throw Failure(text: "\"\(element.label)\" is not in sight\(loosely ? "" : ", or only other controls in it can be clicked"); scroll there first")
    }

    func pointer(_ gesture: Gesture, at point: CGPoint) throws { try ScreenApp(pid: pid).pointer(gesture, at: point) }
    func view() throws -> (image: CGImage, frame: CGRect) { try ScreenApp(pid: pid).view() }
    func frame() throws -> CGRect { try ScreenApp(pid: pid).frame() }

    func sees(_ text: String) throws -> Bool {
        let read = try read(), window = try frame()
        return (read.controls + read.texts).contains { element in
            guard holds(element.label, text), let ref = element.ref else { return false }
            let middle = CGPoint(x: element.frame.midX, y: element.frame.midY)
            return window.contains(middle) && AX.gets(ref, clickAt: middle, of: pid, loosely: true)
        }
    }

    func scrolled(at point: CGPoint) throws -> String {
        let read = try read()
        return (read.controls + read.texts).map { "\($0.label) \($0.frame.origin)" }.joined(separator: "\n")
    }

    func insert(_ text: String, into element: Element, replacing: Bool) throws -> String {
        try checkRunning(pid)
        guard let field = element.ref else { throw Failure(text: "\"\(element.label)\" is gone") }
        func content() -> String? { AX.string(kAXValueAttribute, of: field) }
        AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        // Many fields select all they hold when they get the focus: say where the text goes.
        let old = content() ?? "", length = old.utf16.count
        var place = replacing ? CFRange(location: 0, length: length) : CFRange(location: length, length: 0)
        if length > 0 {
            guard let range = AXValueCreate(.cfRange, &place),
                AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, range) == .success
            else { throw Failure(text: "could not select the text in \"\(element.label)\"") }
        }
        // A password reads back as dots.
        let secret = AX.string(kAXSubroleAttribute, of: field) == kAXSecureTextFieldSubrole
        let wanted = replacing ? text : old + text
        func arrived() -> Bool {
            let deadline = Date(timeIntervalSinceNow: 0.5)
            repeat {
                if let now = content(), secret ? now.count == wanted.count : now == wanted || !replacing && now != old && now.contains(text) { return true }
                usleep(20_000)
            } while Date() < deadline
            return false
        }
        let typed = AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) == .success
        if typed, content() == nil { return ", could not read it back" }
        if typed, arrived() { return "" }
        // Some fields take only a whole new value. With a password that has something in it, the old part is unknown.
        if content() == old, !secret || replacing || old.isEmpty,
            AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, wanted as CFString) == .success, arrived() { return "" }
        // A password field may take real keys only.
        if content() == old, AX.value(kAXFocusedAttribute, of: field) as? Bool == true {
            try postText(text, to: pid)
            if arrived() { return "" }
        }
        throw Failure(text: "\"\(element.label)\" \(content() == old ? "did not take the text" : "does not hold the text as it was typed")")
    }
}
