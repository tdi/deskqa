import ApplicationServices

/// One control, or one line of text in a picture.
struct Element {
    /// macOS's name for the kind of control, such as AXButton.
    var role: String
    var label: String
    /// Where it is on the screen, from the top left; empty for a page read through DevTools.
    var frame: CGRect = .zero
    var enabled = true
    /// Whether a switch or a checkbox is on; nil for everything else.
    var isOn: Bool?
    /// The live control, when it was read through Accessibility.
    var ref: AXUIElement?
    /// Chromium's number for it, when it was read through DevTools.
    var node: Int?
    /// What the dialog around it says; nil outside a dialog or when that is not known.
    var dialog: String?
}

let fieldRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]
