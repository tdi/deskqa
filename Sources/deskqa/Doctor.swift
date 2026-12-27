import AppKit
import Vision

/// The app that macOS asks about when this program wants a permission: the nearest one above it.
func starter() -> String {
    var pid = getppid()
    while pid > 1 {
        if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular, let name = app.localizedName { return "\"\(name)\"" }
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { break }
        pid = pid_t(info.pbi_ppid)
    }
    return "the app that started this (over SSH or in tmux it is not the terminal you see)"
}

/// What is ready on this Mac and what is missing. True when every way to see a window works.
func doctor() -> Bool {
    func line(_ ok: Bool?, _ name: String, _ text: String) { say("\(ok.map { $0 ? "ok     " : "MISSING" } ?? "       ")  \(name): \(text)") }
    let settings = "System Settings > Privacy & Security"
    say("deskqa \(version), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\npermissions are those of \(starter())")
    let clicks = AXIsProcessTrusted(), sees = CGPreflightScreenCaptureAccess()
    line(clicks, "Accessibility", clicks ? "allowed" : "allow that app in \(settings) > Accessibility; every app but port:N needs it")
    line(sees, "Screen Recording", sees ? "allowed" : "allow that app in \(settings) > Screen & System Audio Recording, then restart it; pictures need it")
    do { try checkUnlocked(); line(true, "screen", "unlocked") } catch { line(false, "screen", words(for: error)) }
    do {
        let layout = try KeyboardLayout.current()
        _ = try layout.code(for: KeyPress("cmd+a"))
        line(true, "keyboard", layout.name)
    } catch { line(false, "keyboard", words(for: error)) }
    do {
        line(true, "text recognition", try ScreenApp.languages(known: VNRecognizeTextRequest().supportedRecognitionLanguages()).joined(separator: ", "))
    } catch { line(false, "text recognition", words(for: error)) }
    line(nil, "local model", LocalModel.isInstalled ? "installed in \(LocalModel.folder.path)" : "not installed; only ask and icon need it: run deskqa-model")
    return clicks && sees
}
