// A panel over the whole screen, above normal windows, that takes every click for at most a minute.
import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let panel = NSPanel(contentRect: NSScreen.screens[0].frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
panel.level = .popUpMenu
panel.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.3)
panel.orderFrontRegardless()
DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { print("covering"); fflush(stdout) }
DispatchQueue.main.asyncAfter(deadline: .now() + 60) { exit(0) }
app.run()
