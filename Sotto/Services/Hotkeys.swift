import AppKit
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let dictate = Self("dictate", default: .init(.space, modifiers: [.control, .option]))
    static let pasteLast = Self("pasteLast", default: .init(.v, modifiers: [.control, .option]))
    static let cancelDictation = Self("cancelDictation", default: .init(.escape))
}

@MainActor
enum Hotkeys {
    static func register(controller: DictationController) {
        KeyboardShortcuts.onKeyDown(for: .dictate) { controller.hotkeyDown() }
        KeyboardShortcuts.onKeyUp(for: .dictate) { controller.hotkeyUp() }
        KeyboardShortcuts.onKeyDown(for: .pasteLast) { controller.pasteLast() }
        KeyboardShortcuts.onKeyDown(for: .cancelDictation) { controller.cancel() }

        // Escape belongs to other apps except while a recording is running.
        KeyboardShortcuts.disable(.cancelDictation)
        controller.onRecordingChanged = { recording in
            if recording {
                KeyboardShortcuts.enable(.cancelDictation)
            } else {
                KeyboardShortcuts.disable(.cancelDictation)
            }
        }
    }

    static var dictateDescription: String {
        if Practice.isOn { return "Left ⌃⌥" }
        if AppSettings.shared.modifierChordEnabled { return "Left ⌃⌥" }
        return KeyboardShortcuts.getShortcut(for: .dictate)?.description ?? "No shortcut set"
    }
}
