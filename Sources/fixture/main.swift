// DeskqaFixture: a small AppKit app for the tests to click in. It changes nothing outside its own window.
// It has no Select All in its menus on purpose, and a switch whose name is a text beside it.
import AppKit

/// Icons that Accessibility knows nothing of.
@MainActor
final class Icons: NSView {
    let names = ["gearshape.fill", "trash", "magnifyingglass", "bell", "heart", "envelope"]
    var clicked: (String) -> Void = { _ in }
    override var intrinsicContentSize: NSSize { NSSize(width: 50 * names.count, height: 36) }
    override func draw(_ dirtyRect: NSRect) {
        for (index, name) in names.enumerated() {
            let look = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular).applying(.init(paletteColors: [.labelColor]))
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(look) else { continue }
            image.draw(at: NSPoint(x: CGFloat(index) * 50 + 25 - image.size.width / 2, y: 18 - image.size.height / 2), from: .zero, operation: .sourceOver, fraction: 1)
        }
    }
    override func mouseDown(with event: NSEvent) {
        let index = Int(convert(event.locationInWindow, from: nil).x / 50)
        if names.indices.contains(index) { clicked(names[index]) }
    }
}

/// Takes what is dropped on it.
@MainActor
final class Basket: NSButton {
    var dropped: (String) -> Void = { _ in }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropped(sender.draggingPasteboard.string(forType: .string) ?? "nothing")
        return true
    }
}

@MainActor
final class Fixture: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 500), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    private let name = NSTextField(), secret = NSSecureTextField()
    private let status = NSTextField(labelWithString: "Ready"), result = NSTextField(labelWithString: "Result: 0")
    private let count = NSTextField(labelWithString: "Items: 3"), trash = NSTextField(labelWithString: "Trash: empty")
    private let table = NSTableView(), long = NSTableView()
    private var items = ["Receipt 1", "Receipt 2", "Receipt 3"], results = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bar = NSMenu()
        for (title, entries) in [("DeskqaFixture", ["Quit"]), ("Edit", ["Undo"]), ("Item", ["Export As"])] {
            let menu = NSMenu(title: title), item = NSMenuItem()
            for entry in entries {
                let command = menu.addItem(withTitle: entry, action: entry == "Quit" ? #selector(NSApplication.terminate(_:)) : nil, keyEquivalent: entry == "Quit" ? "q" : "")
                guard entry == "Export As" else { continue }
                let formats = NSMenu(title: entry)
                for format in ["PDF…", "Text…"] { formats.addItem(withTitle: format, action: #selector(export), keyEquivalent: "").target = self }
                command.submenu = formats
            }
            item.submenu = menu
            bar.addItem(item)
        }
        NSApp.mainMenu = bar

        name.placeholderString = "Enter a value"
        name.setAccessibilityLabel("Name Field")
        secret.placeholderString = "Secret word"
        status.setAccessibilityLabel("Status")
        let column = NSTableColumn(identifier: .init("item"))
        column.title = "Items"
        column.width = 500
        table.addTableColumn(column)
        (table.dataSource, table.delegate) = (self, self)
        table.setAccessibilityLabel("Items")
        let scroll = NSScrollView()
        scroll.documentView = table
        let off = button("Not Now", #selector(add))
        off.isEnabled = false
        let toggle = NSSwitch()
        (toggle.target, toggle.action) = (self, #selector(flip))
        let form = row([NSTextField(labelWithString: "Night mode"), toggle])
        let stack = NSStackView(views: [
            status, name, secret,
            row([button("Search", #selector(search)), button("Add One", #selector(add)), button("Move to Trash", #selector(discard)), off]),
            result, count, trash, form, scroll,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        let lines = NSTableColumn(identifier: .init("line"))
        lines.width = 220
        long.addTableColumn(lines)
        long.headerView = nil
        (long.dataSource, long.delegate) = (self, self)
        (long.target, long.doubleAction) = (self, #selector(open))
        long.setDraggingSourceOperationMask(.copy, forLocal: true)
        long.menu = NSMenu()
        long.menu?.addItem(withTitle: "Mark", action: #selector(mark), keyEquivalent: "").target = self
        let longScroll = NSScrollView()
        longScroll.documentView = long
        let basket = Basket(title: "Basket", target: nil, action: nil)
        basket.registerForDraggedTypes([.string])
        basket.dropped = { [status] in status.stringValue = "Dropped \($0)" }
        let icons = Icons()
        icons.clicked = { [status] in status.stringValue = "Icon \($0)" }
        let side = NSStackView(views: [icons, longScroll, basket])
        side.orientation = .vertical
        side.edgeInsets = NSEdgeInsets(top: 16, left: 0, bottom: 16, right: 20)
        longScroll.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let both = NSStackView(views: [stack, side])
        both.alignment = .top
        window.contentView = both
        for (view, width) in [(name, 360), (secret, 360), (scroll, 560)] as [(NSView, CGFloat)] { view.widthAnchor.constraint(equalToConstant: width).isActive = true }
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 130).isActive = true
        window.title = "Deskqa Fixture"
        window.center()
        window.initialFirstResponder = table   // a caret in an empty field can be read as a letter
        let before = NSWorkspace.shared.frontmostApplication
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        guard CommandLine.arguments.contains("--behind"), let before else { return }
        // Give the front back. An app that never had it would have no menu bar.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NSApp.yieldActivation(to: before)
            before.activate(from: .current, options: [])
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func button(_ title: String, _ action: Selector) -> NSButton { NSButton(title: title, target: self, action: action) }
    private func row(_ views: [NSView]) -> NSStackView { NSStackView(views: views) }

    @objc private func search() {
        results += 1
        result.stringValue = "Result: \(results)"
        status.stringValue = "Searched \(name.stringValue.isEmpty ? "everything" : name.stringValue), secret of \(secret.stringValue.count)"
    }
    @objc private func open() { status.stringValue = "Opened Line \(long.clickedRow + 1)" }
    @objc private func mark() { status.stringValue = "Marked Line \(long.clickedRow + 1)" }
    @objc private func add() {
        results += 1
        result.stringValue = "Result: \(results)"
        status.stringValue = "Added one"
    }
    @objc private func flip(_ sender: NSSwitch) { status.stringValue = "Night mode is \(sender.state == .on ? "on" : "off")" }
    @objc private func export(_ sender: NSMenuItem) { status.stringValue = "Exported \(sender.title)" }
    @objc private func discard() {
        let row = table.selectedRow >= 0 ? table.selectedRow : items.count - 1
        guard items.indices.contains(row) else { return }
        let alert = NSAlert()
        alert.messageText = "Move \"\(items[row])\" to Trash?"
        alert.informativeText = "This app asks before it deletes."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [self] answer in
            guard answer == .alertFirstButtonReturn else { return }
            trash.stringValue = "Trash: \(items.remove(at: row))"
            count.stringValue = "Items: \(items.count)"
            table.reloadData()
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tableView == long ? 60 : items.count }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        NSTextField(labelWithString: tableView == long ? "Line \(row + 1)" : items[row])
    }
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? { tableView == long ? "Line \(row + 1)" as NSString : nil }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let fixture = Fixture()
app.delegate = fixture
app.run()
