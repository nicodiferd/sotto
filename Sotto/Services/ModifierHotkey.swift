import AppKit
import Combine

/// Dictation trigger made of modifier keys only: Left Control + Left Option.
///
/// Ordinary shortcut recorders need a letter or symbol key, so this watches
/// modifier changes directly. To stay out of the way of real shortcuts that
/// begin with the same two keys (Control-Option-V, window tiling and so on),
/// a recording that another key follows within a second is dropped silently.
@MainActor
final class ModifierHotkey {
    private let controller: DictationController
    private let settings: AppSettings
    private var monitors: [Any] = []
    private var subscription: AnyCancellable?

    private var chordDown = false
    private var startedByChord = false
    /// The recording this chord started was dropped; its release means nothing.
    private var backedOut = false

    // Device-specific modifier bits, which tell left keys from right keys.
    private static let leftControl: UInt = 0x0001
    private static let leftOption: UInt = 0x0020
    private static let rightControl: UInt = 0x2000
    private static let rightOption: UInt = 0x0040

    init(controller: DictationController, settings: AppSettings, permissions: Permissions) {
        self.controller = controller
        self.settings = settings
        install()
        // Global key monitoring starts working once Accessibility is granted.
        subscription = permissions.$accessibility
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.install() }
    }

    private func install() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]

        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let type = event.type
            let flags = event.modifierFlags
            MainActor.assumeIsolated { self?.handle(type: type, flags: flags) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let type = event.type
            let flags = event.modifierFlags
            MainActor.assumeIsolated { self?.handle(type: type, flags: flags) }
            return event
        }) {
            monitors.append(local)
        }
    }

    private static func isChord(_ flags: NSEvent.ModifierFlags) -> Bool {
        let held = flags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        guard held == [.control, .option] else { return false }
        let raw = flags.rawValue
        return raw & leftControl != 0 && raw & leftOption != 0
            && raw & rightControl == 0 && raw & rightOption == 0
    }

    private func handle(type: NSEvent.EventType, flags: NSEvent.ModifierFlags) {
        guard settings.modifierChordEnabled else {
            chordDown = false
            startedByChord = false
            return
        }
        switch type {
        case .flagsChanged:
            let down = Self.isChord(flags)
            if down, !chordDown {
                chordDown = true
                chordBegan()
            } else if !down, chordDown {
                chordDown = false
                chordEnded()
            }
        case .keyDown:
            if chordDown { otherKeyPressed() }
        default:
            break
        }
    }

    private func chordBegan() {
        // Recording starts at once, so the first word is never missed. If the
        // chord turns out to be the start of another shortcut, it is dropped again.
        let wasRecording = controller.isRecording
        controller.hotkeyDown()
        startedByChord = !wasRecording && controller.isRecording
    }

    private func chordEnded() {
        if backedOut {
            backedOut = false
            return
        }
        controller.hotkeyUp()
    }

    /// Another key while the chord is held means the user is typing a normal
    /// shortcut. Back out, unless real speech has already been captured.
    private func otherKeyPressed() {
        guard startedByChord, !controller.handsFree,
            let started = controller.recordingStarted,
            Date().timeIntervalSince(started) < 1.0
        else { return }
        startedByChord = false
        backedOut = true
        controller.discard()
    }
}
