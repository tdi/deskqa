import CoreGraphics
import Foundation
import ImageIO

/// A document in a page: the page itself, or an iframe.
struct WebFrame {
    var id: String
    /// Chromium keeps an iframe of another site in another process, with a session of its own.
    var session: String?
    /// The iframe of the session's own document that holds this one, directly or further in; nil for that document itself.
    var top: String?
}

/// An Electron app or Chrome started with --remote-debugging-port. Needs no permission.
final class ElectronApp: Driver {
    let kind: String
    private let session: URLSession
    private let socket: URLSessionWebSocketTask
    private var lastId = 0
    private var lost = false
    /// What the page handed over when a drag began.
    private var dragged: Any?
    /// The iframes with a session of their own: from the id of the frame to that of the session.
    private var sessions: [String: String] = [:]
    private var newSessions: [String] = []
    private var complaints: [String] = []
    /// Requests on their way and when they began; what never ends, such as a stream, is not waited for.
    private var requests: [String: Date] = [:]
    private var lastRequest = Date.distantPast

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) { completionHandler(nil) }
    }

    struct Page { var id: String; var title: String; var address: String; var link: URL }

    /// The pages behind a debugging port.
    static func pages(port: Int) throws -> [Page] {
        guard (1...65535).contains(port), let address = URL(string: "http://127.0.0.1:\(port)/json/list") else {
            throw Failure(text: "\(port) is not a port")
        }
        let setup = URLSessionConfiguration.ephemeral
        setup.connectionProxyDictionary = [:]
        let session = URLSession(configuration: setup, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let list: Data
        do {
            list = try wait(until: Date(timeIntervalSinceNow: 3), or: "no answer in 3 s") { done in
                session.dataTask(with: address) { data, _, error in done(data.map { .success($0) } ?? .failure(error ?? Failure(text: "no data"))) }.resume()
            }
        } catch { throw Failure(text: "nothing to test on port \(port): \((error as? Failure)?.text ?? error.localizedDescription)") }
        let targets = (try? JSONSerialization.jsonObject(with: list)) as? [[String: Any]] ?? []
        return try targets.compactMap { target in
            func value(_ key: String) -> String { target[key] as? String ?? "" }
            guard value("type") == "page", !value("url").hasPrefix("devtools://") else { return nil }
            guard let link = URL(string: value("webSocketDebuggerUrl")), link.scheme == "ws", link.port == port, ["127.0.0.1", "localhost"].contains(link.host()) else {
                throw Failure(text: "port \(port) gave no address for its page; is a debugger already attached?")
            }
            return Page(id: value("id"), title: value("title"), address: value("url"), link: link)
        }
    }

    /// `page`: part of the title or address, when the port has several pages.
    convenience init(port: Int, page: String? = nil) throws {
        let pages = try Self.pages(port: port).filter { one in
            page.map { one.title.localizedCaseInsensitiveContains($0) || one.address.localizedCaseInsensitiveContains($0) } ?? true
        }
        guard pages.count < 2 else {
            throw Failure(text: "port \(port) has \(pages.count) pages; name one with \"page\": " + pages.map { "\"\($0.title)\" \($0.address)" }.joined(separator: ", "))
        }
        guard let one = pages.first else { throw Failure(text: "no page\(page.map { " \"\($0)\"" } ?? "") on port \(port)") }
        try self.init(one, kind: "electron")
    }

    /// `kind` "browser" is one that deskqa started. Only there it may answer the page's dialogs and watch the network.
    init(_ page: Page, kind: String) throws {
        self.kind = kind
        let setup = URLSessionConfiguration.ephemeral
        setup.connectionProxyDictionary = [:]
        session = URLSession(configuration: setup, delegate: NoRedirects(), delegateQueue: nil)
        socket = session.webSocketTask(with: page.link)
        socket.maximumMessageSize = 64 << 20
        socket.resume()
        try attach(to: nil)
        if kind == "browser" {
            for domain in ["Page", "Network", "Log"] { try call("\(domain).enable") }
            try call("Page.bringToFront")
            try call("Page.addScriptToEvaluateOnNewDocument", ["source": Self.watch])
            _ = try? evaluate(Self.watch)
        }
    }

    func takeComplaints() -> [String] {
        defer { complaints = [] }
        return complaints
    }

    /// Hear of the errors in this part of the page and of the iframes in it.
    private func attach(to part: String?) throws {
        if part == nil, kind != "browser" { started = Date().timeIntervalSince1970 * 1000 }
        try call("Target.setAutoAttach", [
            "autoAttach": true, "waitForDebuggerOnStart": false, "flatten": true, "filter": [["type": "iframe", "exclude": false], ["exclude": true]],
        ], in: part)
        try call("Runtime.enable", in: part)
    }
    /// When listening to an app began: Chromium also repeats what was said before.
    private var started = 0.0

    private func heard(_ method: String, _ event: [String: Any], in part: String?) {
        func complain(_ text: String) {
            let line = String(text.split(separator: "\n").first ?? "").prefix(300)
            if complaints.count < 20, !complaints.contains(String(line)) { complaints.append(String(line)) }
        }
        switch method {
        case "Input.dragIntercepted": dragged = event["data"]
        case "Target.attachedToTarget":
            guard let id = event["sessionId"] as? String, let frame = (event["targetInfo"] as? [String: Any])?["targetId"] as? String else { return }
            sessions[frame] = id
            newSessions.append(id)
        case "Target.detachedFromTarget":
            sessions = sessions.filter { $0.value != event["sessionId"] as? String }
        case "Runtime.exceptionThrown":
            guard event["timestamp"] as? Double ?? 0 >= started, let details = event["exceptionDetails"] as? [String: Any] else { return }
            complain("error: \((details["exception"] as? [String: Any])?["description"] ?? details["text"] ?? "")")
        case "Runtime.consoleAPICalled":
            guard event["type"] as? String == "error", event["timestamp"] as? Double ?? 0 >= started else { return }
            let words = (event["args"] as? [[String: Any]] ?? []).map { "\($0["value"] ?? $0["description"] ?? "")" }
            complain("console error: " + words.joined(separator: " "))
        case "Log.entryAdded":
            guard let entry = event["entry"] as? [String: Any], entry["level"] as? String == "error" else { return }
            let address = entry["url"] as? String ?? ""
            if !address.hasSuffix("/favicon.ico") { complain("\(entry["text"] ?? "") \(address)") }
        case "Page.javascriptDialogOpening":
            // The page stands still until it is answered. No is the answer that loses nothing, except to "leave this page?", which a step asked for.
            let kind = event["type"] as? String ?? "alert"
            try? post("Page.handleJavaScriptDialog", ["accept": kind == "alert" || kind == "beforeunload"], in: part)
            complain("\(kind) \"\(event["message"] ?? "")\" was answered with \(kind == "alert" || kind == "beforeunload" ? "OK" : "Cancel")")
        case "Network.requestWillBeSent":
            guard let id = event["requestId"] as? String, !["WebSocket", "EventSource", "Ping"].contains(event["type"] as? String ?? "") else { return }
            requests[id] = Date()
            lastRequest = Date()
        case "Network.loadingFinished", "Network.loadingFailed":
            if let id = event["requestId"] as? String { requests[id] = nil }
        default: break
        }
    }

    deinit {
        socket.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()   // it would keep its delegate and the connection
    }

    /// Sends a request; the answer is read by whoever waits for one.
    private func post(_ method: String, _ params: [String: Any], in part: String?) throws {
        lastId += 1
        var message: [String: Any] = ["id": lastId, "method": method, "params": params]
        message["sessionId"] = part
        let body = String(decoding: try JSONSerialization.data(withJSONObject: message), as: UTF8.self)
        do {
            let _: Void = try wait(until: Date(timeIntervalSinceNow: 5), or: "\(method): the app did not answer in 5 s") { done in
                socket.send(.string(body)) { done($0.map { .failure($0) } ?? .success(())) }
            }
        } catch {
            lost = true
            socket.cancel()
            throw Failure(text: "the connection to the app is lost: \((error as? Failure)?.text ?? error.localizedDescription)")
        }
    }

    /// `part`: the session of an iframe; nil for the page.
    @discardableResult
    private func call(_ method: String, _ params: [String: Any] = [:], in part: String? = nil, seconds: Double = 5) throws -> [String: Any] {
        guard !lost else { throw Failure(text: "the connection to the app is lost") }
        try post(method, params, in: part)
        let id = lastId, deadline = Date(timeIntervalSinceNow: seconds), late = "\(method): the app did not answer in \(Int(seconds)) s"
        func next() throws -> URLSessionWebSocketTask.Message {
            do { return try wait(until: deadline, or: late) { socket.receive(completionHandler: $0) } } catch {
                // An answer that comes later would be taken for that of the next call.
                lost = true
                socket.cancel()
                throw (error as? Failure) ?? Failure(text: "the connection to the app is lost: \(error.localizedDescription)")
            }
        }
        while true {
            guard case .string(let text) = try next(), let reply = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { continue }
            if let event = reply["method"] as? String { heard(event, reply["params"] as? [String: Any] ?? [:], in: reply["sessionId"] as? String) }
            guard reply["id"] as? Int == id else { continue }
            if let error = reply["error"] as? [String: Any] { throw Failure(text: "\(method): \(error["message"] ?? error)") }
            let result = reply["result"] as? [String: Any] ?? [:]
            if let thrown = result["exceptionDetails"] as? [String: Any] {
                throw Failure(text: "\(method): \((thrown["exception"] as? [String: Any])?["description"] ?? thrown["text"] ?? "failed in the page")")
            }
            return result
        }
    }

    /// The page and the iframes in it, from the outside in. One that vanishes meanwhile is left out.
    private func frames() throws -> [WebFrame] {
        for _ in 0..<5 where !newSessions.isEmpty {   // an iframe can hold others
            let all = newSessions
            newSessions = []
            for part in all { try? attach(to: part) }
        }
        func inside(_ tree: [String: Any], _ part: String?, _ top: String?, _ isRoot: Bool) -> [WebFrame] {
            guard let id = (tree["frame"] as? [String: Any])?["id"] as? String else { return [] }
            let own = isRoot ? nil : top ?? id
            return [WebFrame(id: id, session: part, top: own)] + (tree["childFrames"] as? [[String: Any]] ?? []).flatMap { inside($0, part, own, false) }
        }
        var all: [WebFrame] = []
        for part in [nil] + sessions.values.sorted().map(Optional.some) {
            guard let tree = part == nil ? try call("Page.getFrameTree")["frameTree"] : try? call("Page.getFrameTree", in: part)["frameTree"] else { continue }
            all += inside(tree as? [String: Any] ?? [:], part, nil, true)
        }
        // Advertisements bring dozens, most of them of no size.
        return Array(all.filter { $0.session == nil && $0.top == nil || (try? isShown($0)) == true }.prefix(30))
    }

    /// The iframe element that holds this frame, and the session that element is in.
    private func owner(of frame: String, from part: String?) throws -> (node: [String: Any], session: String?) {
        for candidate in [part] + [nil] + sessions.values.sorted().map(Optional.some) {
            if let found = try? call("DOM.getFrameOwner", ["frameId": frame], in: candidate), let node = found["backendNodeId"] { return (["backendNodeId": node], candidate) }
        }
        throw Failure(text: "a frame of the page is gone")
    }

    private func isShown(_ frame: WebFrame) throws -> Bool {
        guard let id = frame.top ?? sessions.first(where: { $0.value == frame.session })?.key else { return true }
        let (node, part) = try owner(of: id, from: frame.top == nil ? nil : frame.session)
        let quad = try quad(of: node, in: part)
        return abs(quad[2] - quad[0]) > 4 && abs(quad[5] - quad[1]) > 4
    }

    /// The corners of an element, from the top left of the document of its session.
    private func quad(of node: [String: Any], in part: String?) throws -> [Double] {
        guard let quad = (try call("DOM.getContentQuads", node, in: part)["quads"] as? [[Double]])?.first, quad.count >= 8 else { throw Failure(text: "is not visible") }
        return quad
    }

    /// The point in the page for a point in this session's document, once nothing in the pages around lies over it.
    private func outward(_ point: CGPoint, from frame: WebFrame) throws -> CGPoint {
        func check(_ node: [String: Any], _ part: String?, _ at: CGPoint) throws {
            let corner = try quad(of: node, in: part)
            let problem = try ask(node, in: part, name: "the frame", Self.obstacle, [at.x - corner[0], at.y - corner[1]])
            guard problem.isEmpty else { throw Failure(text: problem) }
        }
        if let top = frame.top {
            let (node, part) = try owner(of: top, from: frame.session)
            try check(node, part, point)
        }
        guard let part = frame.session, let id = sessions.first(where: { $0.value == part })?.key else { return point }
        let (node, around) = try owner(of: id, from: nil)
        guard let box = (try call("DOM.getBoxModel", node, in: around)["model"] as? [String: Any])?["content"] as? [Double], box.count >= 2 else { throw Failure(text: "is not visible") }
        let further = CGPoint(x: point.x + box[0], y: point.y + box[1])
        try check(node, around, further)
        return try outward(further, from: WebFrame(id: "", session: around, top: nil))
    }

    /// Chromium's roles under the names the model was trained on.
    private static let roles = [
        "button": "AXButton", "link": "AXLink", "textbox": "AXTextField", "searchbox": "AXTextField", "spinbutton": "AXTextField",
        "combobox": "AXComboBox", "checkbox": "AXCheckBox", "switch": "AXCheckBox", "radio": "AXRadioButton",
        "tab": "AXRadioButton", "menuitem": "AXMenuItem", "menuitemcheckbox": "AXMenuItem", "menuitemradio": "AXMenuItem", "treeitem": "AXRow", "listitem": "AXRow", "option": "AXRow",
    ]

    func elements() throws -> [Element] {
        try frames().enumerated().flatMap { index, frame in
            // An iframe can go while it is read; the page itself must not.
            if index == 0 { return try elements(in: frame) }
            return (try? elements(in: frame)) ?? []
        }
    }

    private func elements(in frame: WebFrame) throws -> [Element] {
        let nodes = try call("Accessibility.getFullAXTree", frame.top == nil ? [:] : ["frameId": frame.id], in: frame.session)["nodes"] as? [[String: Any]] ?? []
        return nodes.compactMap { node in
            func value(_ key: String) -> String? { (node[key] as? [String: Any])?["value"] as? String }
            guard node["ignored"] as? Bool != true, let role = value("role").flatMap({ Self.roles[$0] }),
                let label = value("name"), !label.isEmpty, let id = node["backendDOMNodeId"] as? Int
            else { return nil }
            func property(_ name: String) -> Any? {
                ((node["properties"] as? [[String: Any]] ?? []).first { $0["name"] as? String == name }?["value"] as? [String: Any])?["value"]
            }
            return Element(
                role: role, label: label, enabled: property("disabled") as? Bool != true, isOn: (property("checked") as? String).map { $0 == "true" }, node: id, address: role == "AXLink" ? property("url") as? String : nil, web: frame
            )
        }
    }

    /// The answer of a script in one frame.
    private func evaluate(_ script: String, in frame: WebFrame) throws -> Any? {
        var params: [String: Any] = ["expression": script, "returnByValue": true]
        if frame.top != nil {
            params["contextId"] = try call("Page.createIsolatedWorld", ["frameId": frame.id, "worldName": "deskqa"], in: frame.session)["executionContextId"]
        }
        return (try call("Runtime.evaluate", params, in: frame.session)["result"] as? [String: Any])?["value"]
    }

    /// What the page shows, with what is in its fields; passwords are left out.
    func text() throws -> String {
        let script = """
            [document.body?.innerText ?? '', ...[...document.querySelectorAll('input, textarea, select')]
              .filter(e => e.getClientRects().length && !['password', 'hidden', 'checkbox', 'radio'].includes(e.type))
              .map(e => e.tagName === 'SELECT' ? e.selectedOptions[0]?.text ?? '' : e.value || e.placeholder || '')].filter(Boolean).join('\\n')
            """
        return try frames().enumerated().compactMap { index, frame in
            let text = index == 0 ? try evaluate(script, in: frame) : try? evaluate(script, in: frame)
            return (text as? String).flatMap { $0.isEmpty && index > 0 ? nil : $0 }
        }.joined(separator: "\n")
    }

    private func node(_ element: Element) -> [String: Any] { ["backendNodeId": element.node ?? 0] }

    /// The answer of a JavaScript function called on the element.
    private func ask(_ element: Element, _ function: String, _ arguments: [Any] = []) throws -> String {
        try ask(node(element), in: element.web?.session, name: "\"\(element.label)\"", function, arguments)
    }

    private func ask(_ node: [String: Any], in part: String?, name: String, _ function: String, _ arguments: [Any]) throws -> String {
        guard let object = try? call("DOM.resolveNode", node, in: part)["object"] as? [String: Any], let id = object["objectId"] as? String else {
            throw Failure(text: "\(name) is gone")
        }
        let reply = try call("Runtime.callFunctionOn", [
            "objectId": id, "functionDeclaration": function, "arguments": arguments.map { ["value": $0] }, "returnByValue": true,
        ], in: part)
        guard let answer = (reply["result"] as? [String: Any])?["value"] as? String else { throw Failure(text: "\(name) did not answer") }
        return answer
    }

    /// Why a click this far from the element's corner, or in its middle, would not reach it; empty when it would.
    private static let obstacle = """
        function(x, y) {
          const box = this.getClientRects()[0]   // in the element's own document
          if (!box) return 'is not visible'
          x = box.x + (x ?? box.width / 2), y = box.y + (y ?? box.height / 2)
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
        let part = element.web?.session
        try call("DOM.scrollIntoViewIfNeeded", node(element), in: part)
        // Something on top would take the click and the step would still look done.
        let deadline = Date(timeIntervalSinceNow: 1)
        while true {
            var problem = "is not visible"
            if let quad = try? quad(of: node(element), in: part) {
                problem = try ask(element, Self.obstacle)
                if problem.isEmpty {
                    let middle = CGPoint(x: (quad[0] + quad[4]) / 2, y: (quad[1] + quad[5]) / 2)
                    do { return try element.web.map { try outward(middle, from: $0) } ?? middle } catch { problem = words(for: error) }
                }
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
        let script = """
            (() => {
              const words = \(Self.quoted(text)).replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\$&')
              const holds = e => new RegExp(`(?<![\\\\p{L}\\\\p{N}])${words}(?![\\\\p{L}\\\\p{N}])`, 'iu').test(e.innerText ?? '')
              const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_ELEMENT)
              for (let e = walk.currentNode; e; e = walk.nextNode()) {
                if (!holds(e) || [...e.children].some(holds)) continue
                const box = e.getBoundingClientRect(), x = box.x + box.width / 2, y = box.y + box.height / 2
                const hit = box.width && box.height && document.elementFromPoint(x, y)
                if (hit && (e.contains(hit) || hit.contains(e) && hit !== document.body && hit !== document.documentElement)) return [x, y]
              }
              return null
            })()
            """
        let window = try frame()
        return try frames().contains { frame in
            guard let place = try? evaluate(script, in: frame) as? [Double], place.count == 2 else { return false }
            if frame.top == nil, frame.session == nil { return true }
            // In sight in its frame; is the frame?
            guard let id = frame.top ?? sessions.first(where: { $0.value == frame.session })?.key, let (node, part) = try? owner(of: id, from: frame.top == nil ? nil : frame.session),
                let quad = try? quad(of: node, in: part) else { return false }
            return window.intersects(CGRect(x: quad[0], y: quad[1], width: quad[4] - quad[0], height: quad[5] - quad[1]))
        }
    }

    func scrolled(at point: CGPoint) throws -> String {
        let page = try evaluate("""
            (() => {
              const all = [scrollX, scrollY], hit = document.elementFromPoint(\(point.x), \(point.y))
              for (let e = hit; e; e = e.parentElement) all.push(Math.round(e.scrollLeft), Math.round(e.scrollTop))
              return all.join() + (hit?.tagName === 'IFRAME' ? ' frame' : '')
            })()
            """) as? String ?? ""
        guard page.hasSuffix(" frame") else { return page }
        let script = "[scrollX, scrollY, ...[...document.querySelectorAll('*')].flatMap(e => e.scrollTop || e.scrollLeft ? [Math.round(e.scrollLeft), Math.round(e.scrollTop)] : [])].join()"
        return page + (try frames().dropFirst().map { (try? evaluate(script, in: $0) as? String) ?? "" }.joined(separator: ";"))
    }

    /// Remembers in the page when it last changed.
    private static let watch = """
        if (!window[Symbol.for('deskqa')]) {
          const state = { changed: performance.now() }
          Object.defineProperty(window, Symbol.for('deskqa'), { value: state })
          new MutationObserver(() => state.changed = performance.now()).observe(document, { subtree: true, childList: true, attributes: true, characterData: true })
        }
        """

    /// Waits until the page has loaded and gone quiet, at most this long. The waits are those of dev-browser (MIT): 300 ms without a request, 200 ms without a change.
    func settle(seconds: Double) throws {
        let begun = Date()
        usleep(60_000)   // what a click starts, starts now
        while !lost, Date().timeIntervalSince(begun) < seconds {
            // A page that is being replaced cannot answer.
            let answer = (try? evaluate("[document.readyState, performance.now() - (window[Symbol.for('deskqa')]?.changed ?? 0)]")) as? [Any] ?? []
            let now = Date(), idle = answer.last as? Double ?? 0
            requests = requests.filter { now.timeIntervalSince($0.value) < 2 }
            // Nothing began since the click: there is nothing to wait for.
            let isQuiet = lastRequest < begun || now.timeIntervalSince(lastRequest) > 0.3
            if answer.first as? String == "complete", requests.isEmpty, isQuiet, idle > min(200, now.timeIntervalSince(begun) * 1000) { return }
            usleep(40_000)
        }
    }

    func location() throws -> String {
        let answer = try evaluate("[document.title, location.href]") as? [String] ?? []
        return "\"\(answer.first ?? "")\" \(answer.last ?? "")"
    }

    /// Goes to an address, or on this site to a path.
    func open(_ address: String) throws -> String {
        guard kind == "browser" else { throw Failure(text: "url works only in a browser that deskqa started") }
        let here = try evaluate("location.href") as? String ?? ""
        guard let goal = URL(string: address, relativeTo: URL(string: here)), ["http", "https", "file"].contains(goal.scheme ?? "") else { throw Failure(text: "\"\(address)\" is not an address to open") }
        let answer = try call("Page.navigate", ["url": goal.absoluteString], seconds: 30)
        if let problem = answer["errorText"] as? String, !problem.isEmpty { throw Failure(text: "could not open \(goal.absoluteString): \(problem)") }
        try settle(seconds: 15)
        return try location()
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
        try call("DOM.focus", node(element), in: element.web?.session)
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
