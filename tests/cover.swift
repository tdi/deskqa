// A panel over the whole screen for at most a minute.
// As it is: above normal windows, taking every click. --normal: a normal window; --half: only its left half. These two tell when the fixture comes to the front.
import AppKit

setvbuf(stdout, nil, _IONBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let isNormal = CommandLine.arguments.contains("--normal"), isHalf = CommandLine.arguments.contains("--half")
var frame = NSScreen.screens[0].frame
if isHalf { frame.size.width /= 2 }
let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
panel.level = isNormal || isHalf ? .normal : .popUpMenu
panel.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.3)
panel.orderFrontRegardless()
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
    let name = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.localizedName ?? ""
    if isNormal || isHalf, name == "DeskqaFixture" { print("\(name) came to the front") }
}
DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { print("covering") }
DispatchQueue.main.asyncAfter(deadline: .now() + 60) { exit(0) }
app.run()
