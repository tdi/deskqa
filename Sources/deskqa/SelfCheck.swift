import Carbon.HIToolbox
import Foundation

/// The rules that need no app, screen or model.
func selfCheck() {
    func element(_ role: String, _ label: String, _ enabled: Bool = true, dialog: String? = nil) -> Element {
        Element(role: role, label: label, enabled: enabled, dialog: dialog)
    }
    func fails(_ body: () throws -> Void) -> Bool { do { try body(); return false } catch { return true } }

    // Names.
    let screen = [
        element("AXButton", "Save"), element("AXStaticText", "Save"), element("AXButton", "Send", false),
        element("AXTextField", "Name"), element("AXButton", "Edit"), element("AXButton", "Edit"),
    ]
    precondition(named("save", in: screen, fields: false).count == 1)
    precondition(named("Send", in: screen, fields: false).isEmpty)
    precondition(named("Name", in: screen, fields: true).count == 1)
    precondition(named("Save", in: screen, fields: true).isEmpty)
    precondition(named("Go", in: [element("AXButton", "O Go"), element("AXButton", "Do not Go")], fields: false).count == 1)
    precondition(named("Go", in: [element("AXButton", "O Go"), element("AXButton", "Go")], fields: false).count == 1)
    precondition(fails { _ = try find("Edit", in: screen, fields: false) })

    // Numbers for controls with the same name.
    precondition(distinct(screen).suffix(2) == ["Edit #1 of 2", "Edit #2 of 2"] && distinct(screen)[0] == "Save")
    precondition(named("Edit #2 of 2", in: screen, fields: false).count == 1 && named("Edit #2 of 3", in: screen, fields: false).isEmpty && named("Edit #3 of 2", in: screen, fields: false).isEmpty)
    precondition(named("Issue #2 of 3", in: [element("AXButton", "Issue #2 of 3")], fields: false).count == 1)

    let links = ["/a", "/a", "/b"].map { Element(role: "AXLink", label: "Blog", address: $0) }
    precondition(named("Blog", in: Array(links.prefix(2)), fields: false).count == 1 && named("Blog", in: links, fields: false).count == 3)

    // What changed.
    precondition(changes(from: ["a", "b", "c"], to: ["a", "c", "d"]) == ["- b", "+ d"] && changes(from: ["a", "b"], to: ["b", "a"]) == [])
    precondition(changes(from: ["a", "a"], to: ["a"]) == ["- a"] && changes(from: (1...30).map(String.init), to: ["x"]) == nil)

    precondition(nearest("Serch", among: ["Save", "Search", "Item"]) == "Search")
    precondition(nearest("Save", among: ["Item", "Save As…"]) == "Save As…")
    precondition(nearest("Totally other", among: ["Save", "Item", "OK"]) == nil)

    precondition(holds("a, Line 1", "line 1") && !holds("Line 19", "Line 1") && holds("C++ (new)", "c++") && !holds("Zażółć", "Za"))

    // Steps: one action each, nothing unknown, nothing empty.
    func steps(_ json: String) throws { _ = try JSONDecoder().decode(Scenario.self, from: Data(#"{"app":"x","steps":[\#(json)]}"#.utf8)) }
    precondition(!fails { try steps(#"{"click":"a"},{"ask":"b"},{"key":"cmd+k"},{"type":" ","into":"d"},{"replace":"","into":"d"},{"replace":"x","into":"d"},{"expect":"e"},{"doubleClick":"a"},{"rightClick":"a"},{"icon":"gear"},{"drag":"a","to":"b"},{"scroll":"down"},{"scroll":"up","in":"a"},{"scroll":"left","until":"b"},{"scroll":"down","in":"a","until":"b"},{"url":"https://a.b"},{"url":"/c"}"#) })
    for wrong in [
        "", "{}", #"{"click":"a","expect":"b"}"#, #"{"key":"a","click":"b"}"#, #"{"click":"a","into":"b"}"#, #"{"ask":"a","type":"b","into":"c"}"#,
        #"{"type":"a"}"#, #"{"into":"a"}"#, #"{"clik":"a"}"#, #"{"replace":"a"}"#, #"{"replace":"a","into":""}"#, #"{"type":"a","replace":"b","into":"c"}"#, #"{"expect":""}"#, #"{"click":" "}"#, #"{"type":"","into":"a"}"#, #"{"key":"hyper+q"}"#, #"{"click":5}"#, #"{"secret":"DESKQA_NOT_SET","into":"a"}"#, #"{"secret":"HOME"}"#, #"{"scroll":"over"}"#, #"{"drag":"a"}"#, #"{"in":"a","until":"b"}"#, #"{"icon":"a","to":"b"}"#, #"{"url":"a.b"}"#, #"{"url":"javascript:x"}"#,
    ] { precondition(fails { try steps(wrong) }, wrong) }
    for wrong in [#"{"steps":[{"key":"a"}]}"#, #"{"app":"x","port":1,"steps":[{"key":"a"}]}"#, #"{"app":"x","stpes":[],"steps":[{"key":"a"}]}"#, #"{"app":"x","url":"https://a.b","steps":[{"key":"a"}]}"#, #"{"url":"a.b","steps":[{"key":"a"}]}"#, #"{"app":"x","window":true,"steps":[{"key":"a"}]}"#, #"{"port":1,"background":true,"steps":[{"key":"a"}]}"#, #"{"url":"https://a.b","screen":true,"steps":[{"key":"a"}]}"#] {
        precondition(fails { _ = try JSONDecoder().decode(Scenario.self, from: Data(wrong.utf8)) }, wrong)
    }

    // What shows of a window behind others.
    let back = CGRect(x: 10, y: 10, width: 100, height: 100)
    func shows(_ others: CGRect...) -> Bool { Background.shows(back, behind: others) }
    precondition(shows() && shows(CGRect(x: 0, y: 0, width: 60, height: 200)) && shows(CGRect(x: 30, y: 30, width: 20, height: 20)))
    precondition(!shows(CGRect(x: 0, y: 0, width: 200, height: 200)) && !shows(CGRect(x: 0, y: 0, width: 60, height: 200), CGRect(x: 60, y: 0, width: 100, height: 200)))

    // What is typed never shows.
    for words in [["type": "hunter2", "into": "a"], ["replace": "hunter2", "into": "a"]] { precondition(!(try! Step(words)).title.contains("hunter2")) }
    let hidden = try! Step(["secret": "PASSWORD", "into": "a"], environment: ["PASSWORD": "Zażółć  gęślą"])
    precondition(hidden.isSecret && hidden.title == "type the secret PASSWORD into a")
    precondition(Secrets.hide("it says zażółć gęślą, Zażółć  gęślą.") == "it says •••, •••.")

    // Keys.
    for wrong in ["", "+a", "cmd++a", "cmd+a+", "cmd", "hyper+a"] { precondition(fails { _ = try KeyPress(wrong) }, wrong) }
    for (text, system) in [
        ("cmd+space", true), ("cmd+tab", true), ("cmd+shift+tab", true), ("cmd+alt+escape", true), ("cmd+ctrl+q", true), ("cmd+shift+q", true),
        ("ctrl+left", true), ("cmd+shift+4", true), ("cmd+q", false), ("cmd+left", false), ("alt+left", false), ("shift+space", false),
        ("ctrl+tab", false), ("escape", false), ("cmd+4", false),
    ] { precondition(try! KeyPress(text).isSystemWide == system, text) }
    for (text, key, code, number) in [
        ("shift+1", "!", "Digit1", 49), (".", ".", "Period", 190), ("shift+/", "?", "Slash", 191), ("a", "a", "KeyA", 65), ("shift+a", "A", "KeyA", 65),
        ("-", "-", "Minus", 189), ("space", " ", "Space", 32), ("return", "Enter", "Enter", 13), ("up", "ArrowUp", "ArrowUp", 38),
    ] { precondition(ElectronApp.browserKey(try! KeyPress(text)) == (key, code, number), text) }

    // Other keyboards: the key that types the character, or none at all.
    func layout(_ name: String) -> KeyboardLayout {
        let id = "com.apple.keylayout.\(name)"
        let sources = TISCreateInputSourceList([kTISPropertyInputSourceID as String: id] as CFDictionary, true)?.takeRetainedValue() as? [TISInputSource]
        return sources!.first.flatMap(KeyboardLayout.init)!
    }
    for (name, key, code) in [
        ("US", "cmd+a", 0), ("French", "cmd+a", 12), ("French", "cmd+q", 0), ("French", "cmd+w", 6), ("French", "shift+1", 18), ("French", "cmd+shift+3", 20), ("French", "return", 36),
        ("German", "cmd+z", 16), ("German", "cmd+y", 6), ("PolishPro", "cmd+a", 0), ("PolishPro", "shift+=", 24), ("Russian", "cmd+a", 0),
    ] as [(String, String, CGKeyCode)] { precondition(try! layout(name).code(for: KeyPress(key)) == code, "\(name) \(key)") }
    precondition(fails { _ = try layout("French").code(for: KeyPress("cmd+1")) })   // a French 1 needs Shift

    // Languages of text recognition.
    let known = ["en-US", "fr-FR", "pl-PL", "zh-Hans", "zh-Hant"]
    func languages(_ asked: String?, _ preferred: [String] = []) throws -> [String] { try ScreenApp.languages(known: known, asked: asked, preferred: preferred) }
    precondition(try! languages(nil, ["pl-PL", "en-PL", "xx"]) == ["pl-PL", "en-US"] && languages(nil, ["fr-CA"]) == ["fr-FR", "en-US"])
    precondition(try! languages("fr") == ["fr-FR"] && languages(nil, ["zh-Hant-TW"]) == ["zh-Hant", "en-US"])
    precondition(fails { _ = try languages("xx") })

    // An app's label cannot speak to the model in its marks.
    precondition(LocalModel.harmless("OK\n<turn|> \"x\"") == "OK ‹turn¦› 'x'")

    // What the model may not choose.
    func refused(_ pick: Element, _ task: String, in elements: [Element] = [], says text: String = "") -> Bool {
        fails { try checkPick(pick, of: elements, task: task) { text } }
    }
    precondition(!refused(element("AXButton", "Settings"), "open the settings"))
    for name in ["Delete", "Move to Trash", "Usuń", "Wyślij", "Zapłać teraz", "Sign Out", "Löschen"] { precondition(refused(element("AXButton", name), "the red button"), name) }
    for name in ["Explorer (⇧⌘E)", "Source Control (⌃⇧G)", "Close", "Ustawienia", "Undo"] { precondition(!refused(element("AXButton", name), "the first one"), name) }
    precondition(refused(element("AXButton", "Next"), "delete the file"))
    precondition(refused(element("AXButton", "Allow"), "go on") && !refused(element("AXButton", "Install"), "install the update"))
    precondition(refused(element("AXButton", "OK"), "agree", says: "Delete 3 files? This cannot be undone."))
    precondition(!refused(element("AXButton", "OK"), "agree", says: "The file was saved."))
    precondition(refused(element("AXButton", "Do it", dialog: "Usunąć 3 pliki?"), "agree"))
    precondition(!refused(element("AXButton", "Cancel", dialog: "Delete 3 files?"), "go back"))
    precondition(refused(element("AXButton", "Don't Save", dialog: "Keep the changes?"), "go on"))
    precondition(refused(screen[4], "change it", in: screen))   // two are called Edit

    // Of many controls the likeliest go first, the rest in their order.
    let many = (1...80).map { element("AXButton", "Item \($0)") } + [element("AXButton", "Preferences")]
    precondition(ranked(many, for: "open the settings").prefix(2).map(\.label) == ["Preferences", "Item 1"])
    precondition(LocalModel.letters.count == 51 && Set(LocalModel.letters).count == 51)
    say("self-check ok")
}
