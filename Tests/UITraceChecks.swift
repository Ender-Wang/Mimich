import AppKit

@main private struct UITraceChecks {
    @MainActor static func main() {
        setenv("MIMMICH_TRACE_UI", "1", 1)
        NSApplication.shared.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 300),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let tab = NSButton(title: "PRIVATE_PHOTO_FILENAME", target: nil, action: nil)
        tab.cell?.setAccessibilityIdentifier(MimmichUIElement.photosTab.traceIdentifier)
        tab.cell?.setAccessibilitySelected(true)
        tab.frame = CGRect(x: 24, y: 180, width: 180, height: 28)
        let disabled = NSButton(title: "Disabled", target: nil, action: nil)
        disabled.isEnabled = false
        disabled.cell?.setAccessibilityIdentifier(MimmichUIElement.historyForward.traceIdentifier)
        disabled.frame = CGRect(x: 24, y: 142, width: 180, height: 28)
        let password = NSSecureTextField(string: "PRIVATE_PASSWORD_VALUE")
        password.cell?.setAccessibilityLabel("PRIVATE_ACCOUNT_LABEL")
        password.cell?.setAccessibilityIdentifier("PRIVATE_ACCOUNT_IDENTIFIER")
        password.frame = CGRect(x: 24, y: 104, width: 180, height: 28)
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 420, height: 300))
        [tab, disabled, password].forEach(content.addSubview)
        window.contentView = content

        let snapshot = MimmichUIAccessibility.snapshot(in: window)
        let elements = Array(snapshot.elements.values)
        precondition(!snapshot.limited)
        precondition(elements.contains { $0.name == "photosTab" && $0.role == "AXButton" && $0.selected && $0.enabled },
                     "Button tags and selected state must reach the idle snapshot")
        precondition(elements.contains { $0.name == "historyForward" && !$0.enabled },
                     "Disabled controls must be described as disabled")
        precondition(elements.contains { $0.role == "AXTextField" || $0.role == "AXSecureTextField" },
                     "Protected input must be represented by role alone")
        precondition(!elements.map(\.fields).joined().contains("PRIVATE_"), "The trace must redact UI content and unknown identifiers")
        precondition(MimmichUIAccessibility.snapshot(in: window, limit: 1).limited)
        window.orderOut(nil)
        print("UI trace checks passed for accessible element state, redaction, and snapshot bounds")
    }
}
