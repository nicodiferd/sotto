import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Presses keys for the owner in the app in front.
@MainActor
enum Keys {
    enum Press { case paste, `return`, delete }

    /// What macOS lets Sotto do.
    enum Access: Equatable {
        case none
        /// macOS 27.3 and later: only in the apps the owner picked.
        case chosenApps
        case full
    }

    static var access: Access {
        guard AXIsProcessTrusted() else { return .none }
        guard #available(macOS 27.3, *) else { return access(isTrusted: true, isForAll: nil) }
        return access(isTrusted: true, isForAll: isTrusted(for: kAXTrustedCheckTargetAllApplications as String))
    }

    /// `isForAll` is nil where macOS does not tell apps apart. Under the narrow
    /// grant `AXIsProcessTrusted` says yes as soon as one app may be allowed.
    static func access(isTrusted: Bool, isForAll: Bool?) -> Access {
        guard isTrusted else { return .none }
        return isForAll ?? true ? .full : .chosenApps
    }

    /// Whether Sotto may type into this app. Never brings up a question.
    static func mayControl(_ bundleID: String?) -> Bool {
        guard let bundleID, #available(macOS 27.3, *), access == .chosenApps else { return true }
        return isTrusted(for: bundleID)
    }

    @available(macOS 27.3, *)
    private static func isTrusted(for target: String) -> Bool {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier as String: target] as CFDictionary)
    }

    /// Under the narrow grant macOS drops keys posted at the lowest level and
    /// delivers those posted to the session (seen on 27.3 in
    /// github.com/cjpais/Handy/pull/2747, not tried here).
    static func tap(for access: Access) -> CGEventTapLocation { access == .chosenApps ? .cgSessionEventTap : .cghidEventTap }

    static func send(_ press: Press) -> Bool {
        // The self test may run while the owner types.
        guard !Practice.isOn, !AppModel.isSelfTest else { return false }
        let key = press == .paste ? keyCode(for: "v") : CGKeyCode(press == .return ? kVK_Return : kVK_Delete)
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        else { return false }
        down.flags = press == .paste ? .maskCommand : []
        up.flags = down.flags
        let tap = tap(for: access)
        down.post(tap: tap)
        up.post(tap: tap)
        return true
    }

    /// Control, Option, Command or Shift is held on the keyboard.
    static var isModifierHeld: Bool {
        !CGEventSource.flagsState(.combinedSessionState).intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift]).isEmpty
    }

    // MARK: Which key is V

    /// The key that types this letter together with Command, on the keyboard
    /// layout in use. V is somewhere else on Dvorak, and on "Dvorak, QWERTY
    /// Command" it is back in its place.
    static func keyCode(for letter: Character) -> CGKeyCode {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
            let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return CGKeyCode(kVK_ANSI_V) }
        return keyCode(for: letter, layout: Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data) ?? CGKeyCode(kVK_ANSI_V)
    }

    static func keyCode(for letter: Character, layout: Data) -> CGKeyCode? {
        layout.withUnsafeBytes { bytes -> CGKeyCode? in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            func typed(_ code: UInt16) -> String {
                var dead: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let result = UCKeyTranslate(
                    layout, code, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8) & 0xFF, UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &characters)
                return result == noErr ? String(utf16CodeUnits: characters, count: length).lowercased() : ""
            }
            // The usual place first.
            return ([UInt16(kVK_ANSI_V)] + Array(0..<128)).first { typed($0) == String(letter) }.map { CGKeyCode($0) }
        }
    }
}
