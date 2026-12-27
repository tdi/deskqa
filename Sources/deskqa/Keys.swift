import AppKit
import Carbon.HIToolbox

/// "cmd+shift+p", "return", "escape": one key with its modifiers.
struct KeyPress {
    /// Where the key is on a US keyboard.
    var code: CGKeyCode
    var name: String
    var flags: CGEventFlags = []

    /// Key positions of the US layout.
    private static let codes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
        "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
        "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
        "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50, "return": 36, "tab": 48, "space": 49, "backspace": 51,
        "escape": 53, "left": 123, "right": 124, "down": 125, "up": 126,
    ]
    private static let modifiers: [String: CGEventFlags] = [
        "cmd": .maskCommand, "shift": .maskShift, "alt": .maskAlternate, "ctrl": .maskControl,
    ]
    /// What Shift makes of the keys that are not letters.
    private static let shifted = Dictionary(uniqueKeysWithValues: zip("1234567890-=[]\\;',./`", "!@#$%^&*()_+{}|:\"<>?~"))

    init(_ text: String) throws {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard let last = parts.last, let code = Self.codes[last] else {
            throw Failure(text: "unknown key \"\(text)\"; use for example return, escape, tab, up, cmd+k, shift+=")
        }
        self.code = code
        name = last
        for part in parts.dropLast() {
            guard let flag = Self.modifiers[part] else { throw Failure(text: "unknown modifier \"\(part)\" in \"\(text)\"; use cmd, shift, alt, ctrl") }
            flags.insert(flag)
        }
    }

    /// The character the key types; nil for keys such as escape.
    var character: String? {
        if name == "space" { return " " }
        guard name.count == 1 else { return nil }
        guard flags.contains(.maskShift) else { return name }
        return Self.shifted[name.first!].map(String.init) ?? name.uppercased()
    }

    /// Shortcuts that belong to macOS and act outside the app under test: Spotlight, the app switcher, log out, lock, force quit, Spaces, screenshots.
    var isSystemWide: Bool {
        let held = flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        let shift = held.subtracting(.maskShift)
        if name == "space" { return !shift.isEmpty }
        if name == "tab" { return held.contains(.maskCommand) }
        if name == "escape" { return held.contains(.maskCommand) }
        if name == "q" { return held.contains(.maskCommand) && held != .maskCommand }
        if ["left", "right", "up", "down"].contains(name) { return shift == .maskControl }
        return ["3", "4", "5"].contains(name) && held.contains([.maskCommand, .maskShift])
    }
}

/// What the keys of a keyboard layout type.
struct KeyboardLayout {
    let name: String
    private let data: Data

    init?(_ source: TISInputSource) {
        guard let layout = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData), let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        data = Unmanaged<CFData>.fromOpaque(layout).takeUnretainedValue() as Data
        name = Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
    }

    static func current() throws -> KeyboardLayout {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(), let layout = KeyboardLayout(source) else {
            throw Failure(text: "macOS does not say which keyboard layout is active, so no key can be pressed")
        }
        return layout
    }

    private func types(_ code: CGKeyCode, command: Bool, shift: Bool) -> String? {
        data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            var dead: UInt32 = 0, length = 0
            var units = [UniChar](repeating: 0, count: 4)
            let held = UInt32((command ? cmdKey : 0) | (shift ? shiftKey : 0)) >> 8
            guard UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), held, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, units.count, &length, &units) == noErr else { return nil }
            return String(utf16CodeUnits: units, count: length)
        }
    }

    /// The key to press here. On a French keyboard the US place of A holds Q, and cmd+a would quit the app.
    func code(for key: KeyPress) throws -> CGKeyCode {
        guard key.name.count == 1 else { return key.code }   // return, tab and the like are in one place everywhere
        let command = key.flags.contains(.maskCommand)
        let codes: Range<CGKeyCode> = 0..<65   // above are the number pad and the function keys
        if let code = codes.first(where: { types($0, command: command, shift: false) == key.name }) { return code }
        // A Shift that was not asked for would make it another shortcut.
        if key.flags.contains(.maskShift), let code = codes.first(where: { types($0, command: command, shift: true) == key.name }) { return code }
        throw Failure(text: "\"\(key.name)\" cannot be pressed with these modifiers on the active keyboard layout (\(name)); choose another shortcut or layout")
    }
}

/// True when keys go to this app: it is in front and nothing like Spotlight has taken the keyboard.
func hasFocus(_ pid: pid_t) -> Bool {
    func value(_ name: String, of element: AXUIElement) -> AnyObject? {
        AXUIElementSetMessagingTimeout(element, 0.25)
        var value: AnyObject?
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }
    guard value(kAXFrontmostAttribute, of: AXUIElementCreateApplication(pid)) as? Bool == true else { return false }
    guard let focused = value(kAXFocusedApplicationAttribute, of: AXUIElementCreateSystemWide()),
        CFGetTypeID(focused) == AXUIElementGetTypeID()
    else { return true }   // some apps do not answer this one
    var owner: pid_t = 0
    return AXUIElementGetPid(focused as! AXUIElement, &owner) != .success || owner == pid
}

/// With the screen locked no app can be seen or brought to the front.
func checkUnlocked() throws {
    guard (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true else {
        throw Failure(text: "the screen is locked; unlock the Mac first")
    }
}

func checkRunning(_ pid: pid_t) throws {
    var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    // Unlike kill(pid, 0) this also fails for a process that ended and that its parent has not collected.
    guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { throw Failure(text: "the app has quit") }
}

func bringToFront(_ pid: pid_t) throws {
    try checkUnlocked()
    if Background.isOn { return try checkRunning(pid) }
    let deadline = Date(timeIntervalSinceNow: 1)
    while !hasFocus(pid) {
        try checkRunning(pid)
        guard Date() < deadline else { throw Failure(text: "the app did not come to the front, or something else has the keyboard") }
        NSRunningApplication(processIdentifier: pid)?.activate()
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        usleep(20_000)
    }
}

/// Keys are sent to the process, not to whatever is in front, so they cannot land in another app.
private func post(_ code: CGKeyCode, _ flags: CGEventFlags, text: String? = nil, to pid: pid_t) throws {
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { throw Failure(text: "macOS refused to make a key press") }
        event.flags = flags
        if let units = text.map({ Array($0.utf16) }) { event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
        event.postToPid(pid)
    }
}

func postKey(_ key: KeyPress, to pid: pid_t) throws {
    guard !key.isSystemWide else { throw Failure(text: "this shortcut belongs to macOS, not to the app") }
    try bringToFront(pid)
    let code = try KeyboardLayout.current().code(for: key)   // after that: the layout can differ from app to app
    // macOS knows its screenshot shortcuts by the place of the key, 3 to 5, whatever is printed on it.
    guard !([20, 21, 23].contains(code) && key.flags.contains([.maskCommand, .maskShift])) else { throw Failure(text: "this shortcut belongs to macOS, not to the app") }
    try post(code, key.flags, to: pid)
    usleep(20_000)
}

func postText(_ text: String, to pid: pid_t) throws {
    try bringToFront(pid)
    for (index, character) in text.enumerated() {
        // An app that is not in front drops keys.
        guard Background.isOn || hasFocus(pid) else { throw Failure(text: "the app lost the keyboard after \(index) of \(text.count) characters") }
        if character.isNewline { try post(36, [], to: pid) } else { try post(0, [], text: String(character), to: pid) }
        usleep(4_000)
    }
}
