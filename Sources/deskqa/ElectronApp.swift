import CoreGraphics
import Foundation
import ImageIO

/// An Electron app or Chrome started with --remote-debugging-port. Needs no permission.
final class ElectronApp: Driver {
    let kind = "electron"
    private let session: URLSession
    private let socket: URLSessionWebSocketTask
    private var lastId = 0
    private var lost = false
    /// What the page handed over when a drag began.
    private var dragged: Any?

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) { completionHandler(nil) }
    }

    /// `page`: part of the title or address, when the port has several pages.
    init(port: Int, page: String? = nil) throws {
        guard (1...65535).contains(port), let address = URL(string: "http://127.0.0.1:\(port)/json/list") else {
            throw Failure(text: "\(port) is not a port")
        }
        let setup = URLSessionConfiguration.ephemeral
        setup.connectionProxyDictionary = [:]
        let session = URLSession(configuration: setup, delegate: NoRedirects(), delegateQueue: nil)
        do {
            let list: Data
            do {
                list = try wait(until: Date(timeIntervalSinceNow: 3), or: "no answer in 3 s") { done in
                    session.dataTask(with: address) { data, _, error in done(data.map { .success($0) } ?? .failure(error ?? Failure(text: "no data"))) }.resume()
                }
            } catch { throw Failure(text: "nothing to test on port \(port): \((error as? Failure)?.text ?? error.localizedDescription)") }
            let targets = (try? JSONSerialization.jsonObject(with: list)) as? [[String: Any]] ?? []
            func value(_ key: String, _ target: [String: Any]) -> String { target[key] as? String ?? "" }
            let pages = targets.filter { target in
                value("type", target) == "page" && !value("url", target).hasPrefix("devtools://")
                    && (page.map { value("title", target).localizedCaseInsensitiveContains($0) || value("url", target).localizedCaseInsensitiveContains($0) } ?? true)
            }
            guard pages.count < 2 else {
                throw Failure(text: "port \(port) has \(pages.count) pages; name one with \"page\": " + pages.map { "\"\(value("title", $0))\" \(value("url", $0))" }.joined(separator: ", "))
            }
            guard let target = pages.first else { throw Failure(text: "no page\(page.map { " \"\($0)\"" } ?? "") on port \(port)") }
            guard let link = URL(string: value("webSocketDebuggerUrl", target)), link.scheme == "ws", link.port == port,
                ["127.0.0.1", "localhost"].contains(link.host())
            else { throw Failure(text: "port \(port) gave no address for its page; is a debugger already attached?") }
            socket = session.webSocketTask(with: link)
        } catch {
            session.invalidateAndCancel()
            throw error
        }
        self.session = session
        socket.maximumMessageSize = 64 << 20
        socket.resume()
    }

    deinit {
        socket.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()   // it would keep its delegate and the connection
    }

    @discardableResult
    private func call(_ method: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
        guard !lost else { throw Failure(text: "the connection to the app is lost") }
        lastId += 1
        let body = try JSONSerialization.data(withJSONObject: ["id": lastId, "method": method, "params": params])
        let deadline = Date(timeIntervalSinceNow: 5), late = "\(method): the app did not answer in 5 s"
        func next() throws -> URLSessionWebSocketTask.Message {
            do { return try wait(until: deadline, or: late) { socket.receive(completionHandler: $0) } } catch {
                // An answer that comes later would be taken for that of the next call.
                lost = true
                socket.cancel()
                throw (error as? Failure) ?? Failure(text: "the connection to the app is lost: \(error.localizedDescription)")
            }
        }
        do {
            let _: Void = try wait(until: deadline, or: late) { done in
                socket.send(.string(String(decoding: body, as: UTF8.self))) { done($0.map { .failure($0) } ?? .success(())) }
            }
        } catch {
            lost = true
            socket.cancel()
            throw Failure(text: "the connection to the app is lost: \((error as? Failure)?.text ?? error.localizedDescription)")
        }
        while true {
            guard case .string(let text) = try next(), let reply = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { continue }
            if reply["method"] as? String == "Input.dragIntercepted" { dragged = (reply["params"] as? [String: Any])?["data"] }
            guard reply["id"] as? Int == lastId else { continue }
            if let error = reply["error"] as? [String: Any] { throw Failure(text: "\(method): \(error["message"] ?? error)") }
            let result = reply["result"] as? [String: Any] ?? [:]
            if let thrown = result["exceptionDetails"] as? [String: Any] {
                throw Failure(text: "\(method): \((thrown["exception"] as? [String: Any])?["description"] ?? thrown["text"] ?? "failed in the page")")
            }
            return result
        }
    }

    /// Chromium's roles under the names the model was trained on.
    private static let roles = [
        "button": "AXButton", "link": "AXLink", "textbox": "AXTextField", "searchbox": "AXTextField",
        "combobox": "AXComboBox", "checkbox": "AXCheckBox", "switch": "AXCheckBox", "radio": "AXRadioButton",
        "tab": "AXRadioButton", "menuitem": "AXMenuItem", "treeitem": "AXRow", "listitem": "AXRow", "option": "AXRow",
    ]

    func elements() throws -> [Element] {
        let nodes = try call("Accessibility.getFullAXTree")["nodes"] as? [[String: Any]] ?? []
        return nodes.compactMap { node in
            func value(_ key: String) -> String? { (node[key] as? [String: Any])?["value"] as? String }
            guard node["ignored"] as? Bool != true, let role = value("role").flatMap({ Self.roles[$0] }),
                let label = value("name"), !label.isEmpty, let id = node["backendDOMNodeId"] as? Int
            else { return nil }
            func property(_ name: String) -> Any? {
                ((node["properties"] as? [[String: Any]] ?? []).first { $0["name"] as? String == name }?["value"] as? [String: Any])?["value"]
            }
            return Element(role: role, label: label, enabled: property("disabled") as? Bool != true, isOn: (property("checked") as? String).map { $0 == "true" }, node: id)
        }
    }

    /// What the page shows, with what is in its fields; passwords are left out.
    func text() throws -> String {
        let script = """
            [document.body?.innerText ?? '', ...[...document.querySelectorAll('input, textarea, select')]
              .filter(e => e.getClientRects().length && !['password', 'hidden', 'checkbox', 'radio'].includes(e.type))
              .map(e => e.tagName === 'SELECT' ? e.selectedOptions[0]?.text ?? '' : e.value || e.placeholder || '')].filter(Boolean).join('\\n')
            """
        let result = try call("Runtime.evaluate", ["expression": script, "returnByValue": true])
        return (result["result"] as? [String: Any])?["value"] as? String ?? ""
    }

    private func node(_ element: Element) -> [String: Any] { ["backendNodeId": element.node ?? 0] }

    /// The answer of a JavaScript function called on the element.
    private func ask(_ element: Element, _ function: String, _ arguments: [Any] = []) throws -> String {
        guard let object = try? call("DOM.resolveNode", node(element))["object"] as? [String: Any], let id = object["objectId"] as? String else {
            throw Failure(text: "\"\(element.label)\" is gone")
        }
        let reply = try call("Runtime.callFunctionOn", [
            "objectId": id, "functionDeclaration": function, "arguments": arguments.map { ["value": $0] }, "returnByValue": true,
        ])
        guard let answer = (reply["result"] as? [String: Any])?["value"] as? String else { throw Failure(text: "\"\(element.label)\" did not answer") }
        return answer
    }

    /// Why a click at this point would not reach the element; empty when it would.
    private static let obstacle = """
        function(x, y) {
          if (this.disabled || this.closest('[aria-disabled=true]')) return 'is disabled'
          let hit = this.ownerDocument.elementFromPoint(x, y)
          while (hit?.shadowRoot) {
            const inner = hit.shadowRoot.elementFromPoint(x, y)
            if (!inner || inner === hit) break
            hit = inner
          }
          if (!hit) return 'is outside the window'
          for (let up = hit; up; up = up.parentNode ?? up.host) if (up === this || up.control === this) return ''
          return `is covered by ${hit.tagName.toLowerCase()} "${hit.getAttribute('class') || hit.id}"`
        }
        """

    /// A real mouse click inside the page; the Mac's own pointer stays where it is.
    func press(_ element: Element) throws { try pointer(.click(times: 1, right: false), at: place(element, loosely: false)) }

    func place(_ element: Element, loosely: Bool) throws -> CGPoint {
        try call("DOM.scrollIntoViewIfNeeded", node(element))
        // Something on top would take the click and the step would still look done.
        let deadline = Date(timeIntervalSinceNow: 1)
        while true {
            let quad = (try? call("DOM.getContentQuads", node(element))["quads"] as? [[Double]])?.first ?? []
            var problem = "is not visible"
            if quad.count >= 6 {
                let x = (quad[0] + quad[4]) / 2, y = (quad[1] + quad[5]) / 2
                problem = try ask(element, Self.obstacle, [x, y])
                if problem.isEmpty { return CGPoint(x: x, y: y) }
            }
            guard Date() < deadline else { throw Failure(text: "\"\(element.label)\" \(problem)") }
            usleep(50_000)
        }
    }

    func pointer(_ gesture: Gesture, at point: CGPoint) throws {
        func mouse(_ type: String, _ at: CGPoint, _ more: [String: Any] = [:]) throws {
            try call("Input.dispatchMouseEvent", ["type": type, "x": at.x, "y": at.y].merging(more) { $1 })
        }
        try mouse("mouseMoved", point)
        switch gesture {
        case .click(let times, let right):
            for count in 1...times {
                for type in ["mousePressed", "mouseReleased"] { try mouse(type, point, ["button": right ? "right" : "left", "clickCount": count]) }
            }
        case .scroll(let across, let down): try mouse("mouseWheel", point, ["deltaX": across, "deltaY": down])
        case .drag(let end):
            // Chromium leaves a drag of the page's own kind to whoever sends the mouse.
            dragged = nil
            try call("Input.setInterceptDrags", ["enabled": true])
            defer { _ = try? call("Input.setInterceptDrags", ["enabled": false]) }
            try mouse("mousePressed", point, ["button": "left", "clickCount": 1])
            for part in stride(from: 0.1, through: 1, by: 0.1) {
                let here = CGPoint(x: point.x + (end.x - point.x) * part, y: point.y + (end.y - point.y) * part)
                if dragged == nil { try mouse("mouseMoved", here, ["button": "left", "buttons": 1]) }
                usleep(15_000)
            }
            // The page may still be handing it over; the answer to any call brings it along.
            if dragged == nil {
                usleep(50_000)
                try mouse("mouseMoved", end, ["button": "left", "buttons": 1])
            }
            if let dragged {
                for type in ["dragEnter", "dragOver", "drop"] { try call("Input.dispatchDragEvent", ["type": type, "x": end.x, "y": end.y, "data": dragged]) }
            }
            try mouse("mouseReleased", end, ["button": "left", "clickCount": 1])
        }
    }

    /// The answer of a script in the page.
    private func evaluate(_ script: String) throws -> Any? { (try call("Runtime.evaluate", ["expression": script, "returnByValue": true])["result"] as? [String: Any])?["value"] }

    private static func quoted(_ text: String) -> String {
        (try? JSONSerialization.data(withJSONObject: text, options: .fragmentsAllowed)).map { String(decoding: $0, as: UTF8.self) } ?? "''"
    }

    func frame() throws -> CGRect {
        guard let size = try evaluate("[innerWidth, innerHeight]") as? [Double], size.count == 2, size[0] > 0, size[1] > 0 else { throw Failure(text: "the page has no size") }
        return CGRect(x: 0, y: 0, width: size[0], height: size[1])
    }

    func view() throws -> (image: CGImage, frame: CGRect) {
        guard let data = (try call("Page.captureScreenshot", ["format": "png"])["data"] as? String).flatMap({ Data(base64Encoded: $0) }),
            let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw Failure(text: "no picture of the page") }
        return (image, try frame())
    }

    func sees(_ text: String) throws -> Bool {
        try evaluate("""
            (() => {
              const words = \(Self.quoted(text)).replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\$&')
              const holds = e => new RegExp(`(?<![\\\\p{L}\\\\p{N}])${words}(?![\\\\p{L}\\\\p{N}])`, 'iu').test(e.innerText ?? '')
              const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_ELEMENT)
              for (let e = walk.currentNode; e; e = walk.nextNode()) {
                if (!holds(e) || [...e.children].some(holds)) continue
                const box = e.getBoundingClientRect(), x = box.x + box.width / 2, y = box.y + box.height / 2
                const hit = box.width && box.height && document.elementFromPoint(x, y)
                if (hit && (e.contains(hit) || hit.contains(e) && hit !== document.body && hit !== document.documentElement)) return true
              }
              return false
            })()
            """) as? Bool == true
    }

    func scrolled(at point: CGPoint) throws -> String {
        try evaluate("""
            (() => {
              const all = [scrollX, scrollY]
              for (let e = document.elementFromPoint(\(point.x), \(point.y)); e; e = e.parentElement) all.push(Math.round(e.scrollLeft), Math.round(e.scrollTop))
              return all.join()
            })()
            """) as? String ?? ""
    }

    /// `key`, `code` and the Windows key number, as a page reads them from a key event.
    static func browserKey(_ key: KeyPress) -> (key: String, code: String, number: Int) {
        let special = [
            "return": ("Enter", 13), "escape": ("Escape", 27), "tab": ("Tab", 9), "backspace": ("Backspace", 8),
            "left": ("ArrowLeft", 37), "up": ("ArrowUp", 38), "right": ("ArrowRight", 39), "down": ("ArrowDown", 40),
        ]
        let marks = [
            ";": ("Semicolon", 186), "=": ("Equal", 187), ",": ("Comma", 188), "-": ("Minus", 189), ".": ("Period", 190), "/": ("Slash", 191),
            "`": ("Backquote", 192), "[": ("BracketLeft", 219), "\\": ("Backslash", 220), "]": ("BracketRight", 221), "'": ("Quote", 222), "space": ("Space", 32),
        ]
        if let (name, number) = special[key.name] { return (name, name, number) }
        let typed = key.character ?? key.name
        if let (code, number) = marks[key.name] { return (typed, code, number) }
        let upper = key.name.uppercased()
        return (typed, (upper.first!.isNumber ? "Digit" : "Key") + upper, Int(upper.unicodeScalars.first!.value))
    }

    func key(_ key: KeyPress) throws {
        var modifiers = 0
        for (flag, bit) in [(CGEventFlags.maskAlternate, 1), (.maskControl, 2), (.maskCommand, 4), (.maskShift, 8)] where key.flags.contains(flag) {
            modifiers |= bit
        }
        let (name, code, number) = Self.browserKey(key)
        // Without nativeVirtualKeyCode: with it Chromium hands a key the page did not use to the menu bar, garbled, where it can open "About" or hang the app.
        var event: [String: Any] = ["type": "rawKeyDown", "key": name, "code": code, "modifiers": modifiers, "windowsVirtualKeyCode": number]
        // The Edit menu does these on a Mac, and keys sent to the page do not pass through it.
        let editing = ["a": "selectAll", "c": "copy", "v": "paste", "x": "cut", "z": modifiers == 12 ? "redo" : "undo"]
        if modifiers == 4 || modifiers == 12 && key.name == "z", let command = editing[key.name] { event["commands"] = [command] }
        try call("Input.dispatchKeyEvent", event)
        event["commands"] = nil
        // The character itself, as a real key press would type it.
        if modifiers & ~8 == 0, let text = key.name == "return" ? "\r" : key.character {
            try call("Input.dispatchKeyEvent", event.merging(["type": "char", "text": text]) { $1 })
        }
        try call("Input.dispatchKeyEvent", event.merging(["type": "keyUp"]) { $1 })
    }

    func screenshot() throws -> Data {
        let reply = try call("Page.captureScreenshot", ["format": "jpeg", "quality": 70])
        guard let data = (reply["data"] as? String).flatMap({ Data(base64Encoded: $0) }) else { throw Failure(text: "no screenshot") }
        return data
    }

    func insert(_ text: String, into element: Element, replacing: Bool) throws -> String {
        let content = "function() { return String(this.value ?? this.editContext?.text ?? this.innerText ?? '') }"
        try call("DOM.focus", node(element))
        let problem = try ask(element, """
            function() {
              if (this.disabled || this.readOnly || this.closest('[aria-disabled=true]')) return 'cannot be edited'
              if (!this.matches('input, textarea') && !this.isContentEditable && !this.editContext) return 'is not a text field'
              return this.getRootNode().activeElement === this || this.contains(this.getRootNode().activeElement) ? '' : 'did not take the focus'
            }
            """)
        guard problem.isEmpty else { throw Failure(text: "\"\(element.label)\" \(problem)") }
        let before = try ask(element, content)
        if replacing {
            let selected = try ask(element, "function() { if (!this.matches('input, textarea')) return ''; this.select(); return 'yes' }")
            if selected.isEmpty { try key(KeyPress("cmd+a")) }
        }
        if !text.isEmpty { try call("Input.insertText", ["text": text]) } else if !before.isEmpty { try key(KeyPress("backspace")) }
        let deadline = Date(timeIntervalSinceNow: 1)
        func plain(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        repeat {
            let after = try ask(element, content)
            if replacing {
                if plain(after) == plain(text) { return "" }
            } else if after != before || after.contains(text) { return "" }
            usleep(30_000)
        } while Date() < deadline
        throw Failure(text: "\"\(element.label)\" \(replacing ? "does not hold just the new text" : "did not take the text")")
    }
}
