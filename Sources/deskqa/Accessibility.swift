import AppKit

/// Reading and pressing native controls through macOS's Accessibility.
enum AX {
    /// Every request to an app waits at most this long for it.
    static let once: Void = { _ = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5) }()

    static func value(_ name: String, of element: AXUIElement) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    static func string(_ name: String, of element: AXUIElement) -> String? { value(name, of: element) as? String }

    static func element(_ value: AnyObject?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// Several attributes in one question; what the element does not have is left out.
    static func values(_ names: [String], of element: AXUIElement) -> [String: AnyObject] {
        var all: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(), &all) == .success,
            let all = all as? [AnyObject], all.count == names.count
        else { return [:] }
        return Dictionary(uniqueKeysWithValues: zip(names, all).filter { _, value in
            !(value is NSNull) && !(CFGetTypeID(value) == AXValueGetTypeID() && AXValueGetType(value as! AXValue) == .axError)
        })
    }

    static func frame(_ values: [String: AnyObject]) -> CGRect? {
        var point = CGPoint.zero, size = CGSize.zero
        guard let position = values[kAXPositionAttribute], let extent = values[kAXSizeAttribute],
            CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(extent) == AXValueGetTypeID(),
            AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(extent as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: point, size: size)
    }

    static func canPress(_ element: AXUIElement) -> Bool {
        var names: CFArray?
        return AXUIElementCopyActionNames(element, &names) == .success && (names as? [String])?.contains(kAXPressAction) == true
    }

    static func press(_ element: AXUIElement) -> Bool {
        guard canPress(element) else { return false }
        // An app that opens a dialog answers only once the dialog is closed; it did get the press.
        AXUIElementSetMessagingTimeout(element, 0.25)
        return [.success, .cannotComplete].contains(AXUIElementPerformAction(element, kAXPressAction as CFString))
    }
}

extension AX {
    /// Whether a click at this point is for `element` and not for something else that is there or that can be pressed inside it.
    static func gets(_ element: AXUIElement, clickAt point: CGPoint, of pid: pid_t, loosely: Bool) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(pid), Float(point.x), Float(point.y), &hit) == .success else { return false }
        for _ in 0..<20 {
            guard let here = hit else { return false }
            if CFEqual(here, element) { return true }
            guard loosely || !canPress(here) else { return false }
            hit = self.element(value(kAXParentAttribute, of: here))
        }
        return false
    }
}

/// What is in an app's window and menu bar, read in one walk from top to bottom.
struct WindowReader {
    private(set) var controls: [Element] = []
    private(set) var lines: [String] = []
    /// Plain text, with its place.
    private(set) var texts: [Element] = []
    /// True when the window holds a web page.
    private(set) var hasPage = false

    // Enough for any window a person can use; a list of a million rows must not take forever.
    private static let mostControls = 1500
    private let deadline = Date(timeIntervalSinceNow: 2)
    private var seen: Set<String> = []

    private static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXValueAttribute,
        kAXHelpAttribute, kAXEnabledAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute, kAXTitleUIElementAttribute,
    ]
    /// These hold other things or only show them; they count as controls when they can be pressed.
    private static let plain: Set = ["AXStaticText", "AXImage", "AXGroup", "AXUnknown", "AXSplitter", "AXLayoutArea", "AXLayoutItem", "AXHeading"]
    private static let dialogs: Set = ["AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog"]

    init(pid: pid_t) {
        _ = AX.once
        let app = AXUIElementCreateApplication(pid)
        let window = AX.element(AX.value(kAXFocusedWindowAttribute, of: app)) ?? (AX.value(kAXWindowsAttribute, of: app) as? [AXUIElement])?.first
        if let window { read(window, depth: 0, inside: nil) }
        let bar = AX.element(AX.value(kAXMenuBarAttribute, of: app))
        for (index, menu) in (bar.flatMap { AX.value(kAXChildrenAttribute, of: $0) as? [AXUIElement] } ?? []).enumerated() {
            // The Apple menu can restart the Mac; it is not part of the app.
            if index == 0, AX.string(kAXTitleAttribute, of: menu) == "Apple" { continue }
            let text = lines
            read(menu, depth: 0, inside: nil)
            lines = text   // menus are not what the window says
        }
    }

    /// `inside`: the name of the control around it, which often holds the same words again.
    private mutating func read(_ element: AXUIElement, depth: Int, inside: String?) {
        guard depth < 60, controls.count < Self.mostControls, Date() < deadline else { return }
        let values = AX.values(Self.attributes, of: element)
        guard let role = values[kAXRoleAttribute] as? String else { return }
        let subrole = values[kAXSubroleAttribute] as? String ?? ""
        func text(_ name: String) -> String? { (values[name] as? String).map(Self.tidy).flatMap { $0.isEmpty ? nil : $0 } }
        if role == "AXWebArea" { hasPage = true }

        let secret = subrole == kAXSecureTextFieldSubrole
        let isField = fieldRoles.contains(role)
        let frame = AX.frame(values)
        // What is closed or folded has no size, and a click there would land in the corner of the screen.
        let isShown = (frame?.width ?? 0) > 0 && (frame?.height ?? 0) > 0

        var name = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute].lazy.compactMap(text).first
            ?? AX.element(values[kAXTitleUIElementAttribute]).flatMap { AX.string(kAXValueAttribute, of: $0) }.map(Self.tidy)
        if name == nil, isField && !secret || role == "AXPopUpButton" { name = text(kAXValueAttribute) }
        // The green button of a window has a whole sentence for help and no name.
        if name == nil, subrole != kAXFullScreenButtonSubrole, subrole != kAXZoomButtonSubrole { name = text(kAXHelpAttribute) ?? (secret ? "Password" : nil) }
        if name == nil, role == "AXRow" { name = Self.rowName(element) }

        var around = inside
        if let name, let frame, isShown {
            // A label can repeat inside its own button and be pressable there too.
            // So does that of a row in its cells.
            let isControl = role == "AXCell" ? inside == nil : !Self.plain.contains(role) || name != inside && AX.canPress(element)
            if isControl, seen.insert("\(role) \(frame) \(name)").inserted {
                controls.append(Element(
                    role: Self.plain.contains(role) ? "AXButton" : role, label: name, frame: frame,
                    enabled: values[kAXEnabledAttribute] as? Bool ?? true, isOn: Self.isOn(role, values), ref: element
                ))
            }
            if name != inside { lines.append(name) }
            around = name
        }
        // What is written in a field, or what a text says when its name is another.
        if role == "AXStaticText", let frame, isShown, let says = text(kAXValueAttribute) ?? name { texts.append(Element(role: role, label: says, frame: frame, ref: element)) }
        if isField && !secret || role == "AXStaticText", let value = text(kAXValueAttribute), value != name, value != inside { lines.append(value) }

        guard role != "AXMenu" || isShown else { return }
        let firstControl = controls.count, firstLine = lines.count
        var before: [AXUIElement] = []
        // Of a long list only what shows.
        let rows = ["AXTable", "AXOutline"].contains(role) ? AX.value(kAXVisibleRowsAttribute, of: element) as? [AXUIElement] : nil
        let children = values[kAXChildrenAttribute] as? [AXUIElement] ?? []
        // An open context menu hangs on the list, beside its rows.
        let menus = rows?.isEmpty == false ? children.suffix(3).filter { AX.string(kAXRoleAttribute, of: $0) == kAXMenuRole } : []
        for child in rows.flatMap({ $0.isEmpty ? nil : $0 + menus }) ?? children {
            let count = controls.count
            read(child, depth: depth + 1, inside: around)
            if controls.count == count, let named = Self.switchNamed(by: before, child) { controls.append(named) }
            before.append(child)
        }
        if role == "AXSheet" || Self.dialogs.contains(subrole) {
            let says = lines[firstLine...].joined(separator: " ")
            for index in firstControl..<controls.count where controls[index].dialog == nil { controls[index].dialog = says }
        }
    }

    private static func isOn(_ role: String, _ values: [String: AnyObject]) -> Bool? {
        ["AXCheckBox", "AXSwitch", "AXRadioButton"].contains(role) ? (values[kAXValueAttribute] as? NSNumber).map { $0.intValue == 1 } : nil
    }

    /// Rows of a list seldom have a name; the first texts in them are what a person would call them.
    private static func rowName(_ row: AXUIElement) -> String? {
        var texts: [String] = [], waiting = [row], reads = 0
        while !waiting.isEmpty, texts.count < 2, reads < 8 {
            let next = waiting.removeFirst()
            reads += 1
            let values = AX.values([kAXRoleAttribute, kAXValueAttribute, kAXChildrenAttribute], of: next)
            if values[kAXRoleAttribute] as? String == "AXStaticText" {
                if let text = (values[kAXValueAttribute] as? String).map(tidy), !text.isEmpty { texts.append(text) }
            } else { waiting += values[kAXChildrenAttribute] as? [AXUIElement] ?? [] }
        }
        return texts.isEmpty ? nil : texts.joined(separator: ", ")
    }

    /// A switch in a settings form: its name is a separate text to its left.
    private static func switchNamed(by before: [AXUIElement], _ element: AXUIElement) -> Element? {
        let values = AX.values([kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXEnabledAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXValueAttribute], of: element)
        guard ["AXCheckBox", "AXSwitch"].contains(where: { $0 == values[kAXRoleAttribute] as? String || $0 == values[kAXSubroleAttribute] as? String }), let frame = AX.frame(values), frame.width > 0,
            [kAXTitleAttribute, kAXDescriptionAttribute].allSatisfy({ (values[$0] as? String ?? "").isEmpty })
        else { return nil }
        for text in before.suffix(4).reversed() {
            let found = AX.values([kAXRoleAttribute, kAXValueAttribute, kAXPositionAttribute, kAXSizeAttribute], of: text)
            guard found[kAXRoleAttribute] as? String == "AXStaticText", let name = (found[kAXValueAttribute] as? String).map(tidy), !name.isEmpty,
                let place = AX.frame(found), place.minX < frame.minX, abs(place.minY - frame.minY) <= max(6, frame.height / 2)
            else { continue }
            return Element(role: "AXCheckBox", label: name, frame: frame, enabled: values[kAXEnabledAttribute] as? Bool ?? true, isOn: isOn("AXCheckBox", values), ref: element)
        }
        return nil
    }

    private static func tidy(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}

/// Electron apps and Chromium browsers describe their pages only when asked. The question costs them speed, so it is taken back at the end.
enum PageDescription {
    nonisolated(unsafe) private static var asked: [pid_t: String] = [:]

    static func ask(_ pid: pid_t) {
        guard asked[pid] == nil, let app = NSRunningApplication(processIdentifier: pid) else { return }
        let id = app.bundleIdentifier?.lowercased() ?? ""
        let browsers = ["com.google.chrome", "org.chromium.chromium", "com.microsoft.edgemac", "com.brave.browser", "company.thebrowser.browser", "com.vivaldi.vivaldi", "com.operasoftware.opera"]
        let electron = app.bundleURL?.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path
        let flag: String
        if browsers.contains(where: { id == $0 || id.hasPrefix($0 + ".") }) {
            flag = "AXEnhancedUserInterface"
        } else if let electron, FileManager.default.fileExists(atPath: electron) {
            flag = "AXManualAccessibility"
        } else { return }
        let element = AXUIElementCreateApplication(pid)
        guard AX.value(flag, of: element) as? Bool != true else { return }   // on already, for VoiceOver
        if asked.isEmpty {
            atexit { PageDescription.takeBack() }
            for number in [SIGINT, SIGTERM, SIGHUP] { onSignal(number) }
        }
        asked[pid] = flag
        AXUIElementSetAttributeValue(element, flag as CFString, kCFBooleanTrue)
        // The page comes a second or two later, and then grows.
        let deadline = Date(timeIntervalSinceNow: 4)
        var last = -1
        while Date() < deadline {
            let now = WindowReader(pid: pid)
            if now.hasPage, now.controls.count > 0, now.controls.count == last { return }
            last = now.controls.count
            usleep(150_000)
        }
    }

    nonisolated(unsafe) private static var sources: [any DispatchSourceSignal] = []

    private static func onSignal(_ number: Int32) {
        signal(number, SIG_IGN)   // the source gets it instead
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler {
            PageDescription.takeBack()
            _exit(128 + number)
        }
        source.resume()
        sources.append(source)
    }

    private static func takeBack() {
        for (pid, flag) in asked { AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), flag as CFString, kCFBooleanFalse) }
    }
}
