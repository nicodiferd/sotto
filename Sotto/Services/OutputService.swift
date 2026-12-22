import AppKit
import ApplicationServices

/// Puts finished text on the clipboard and, when allowed, pastes it into the
/// app the user is typing in.
@MainActor
enum OutputService {
    static var canPaste: Bool { !Practice.isOn && AXIsProcessTrusted() }

    static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// Copies the text, then pastes it if `autoPaste` is on and macOS has
    /// granted Accessibility access. Returns true when a paste was sent.
    @discardableResult
    static func deliver(_ text: String, autoPaste: Bool) async -> Bool {
        copy(text)
        guard autoPaste, canPaste else { return false }
        // Give the pasteboard a moment to settle before the keystroke lands.
        try? await Task.sleep(nanoseconds: 80_000_000)
        return sendPasteKeystroke()
    }

    private static func sendPasteKeystroke() -> Bool {
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyV: CGKeyCode = 9
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: false)
        else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    /// Shows the macOS prompt that sends the user to the Accessibility pane.
    static func requestAccessibility() {
        guard !Practice.isOn else { return }
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    static func openMicrophoneSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    static func openAutomationSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
    }

    private static func open(_ string: String) {
        if !Practice.isOn, let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}
