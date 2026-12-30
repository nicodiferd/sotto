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
    /// The recording this chord began, and no other one.
    private var startedByChord: String?
    /// The recording this chord started was dropped; its release means nothing.
    private var backedOut = false

    // Device-specific modifier bits, which tell left keys from right keys.
    private static let leftControl: UInt = 0x0001
    private static let leftOption: UInt = 0x0020
    private static let rightControl: UInt = 0x2000
    private static let rightOption: UInt = 0x0040

    /// The self test calls `handle` itself: it must not hear the owner's keys.
    init(controller: DictationController, settings: AppSettings, permissions: Permissions, listens: Bool = true) {
        self.controller = controller
        self.settings = settings
        self.permissions = permissions
        if listens { listen() }
    }

    private let permissions: Permissions

    func listen() {
        install()
        // Global key monitoring starts working once Accessibility is granted.
        subscription = permissions.$accessibility
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.install() }
    }

    /// Hears no key any more, until `listen` is called again.
    func stop() {
        subscription = nil
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        chordDown = false
        startedByChord = nil
        backedOut = false
    }

    private func install() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]

        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let type = event.type
            let flags = event.modifierFlags
            let key = type == .keyDown ? Int(event.keyCode) : nil
            let at = KeyTime.date(uptime: event.timestamp)
            MainActor.assumeIsolated { self?.handle(type: type, flags: flags, key: key, at: at) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let type = event.type
            let flags = event.modifierFlags
            let key = type == .keyDown ? Int(event.keyCode) : nil
            let at = KeyTime.date(uptime: event.timestamp)
            MainActor.assumeIsolated { self?.handle(type: type, flags: flags, key: key, at: at) }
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

    func handle(type: NSEvent.EventType, flags: NSEvent.ModifierFlags, key: Int? = nil, at: Date = Date()) {
        if type == .keyDown, let key, !Hotkeys.isOwn(key, flags) { OwnPaste.otherKey() }
        guard settings.modifierChordEnabled else {
            if chordDown { controller.triggerReleased(.modifiers) }
            chordDown = false
            startedByChord = nil
            return
        }
        switch type {
        case .flagsChanged:
            let down = Self.isChord(flags)
            if down, !chordDown {
                chordDown = true
                chordBegan(at)
            } else if !down, chordDown {
                chordDown = false
                chordEnded(at)
            }
        case .keyDown:
            // Control-Option-Space and Control-Option-Return belong to the dictation.
            if chordDown, key.map({ Hotkeys.meaning(of: $0, settings: settings) }) != .dictation { otherKeyPressed(at) }
        default:
            break
        }
    }

    private func chordBegan(_ at: Date) {
        // Recording starts at once, so the first word is never missed. If the
        // chord turns out to be the start of another shortcut, it is dropped again.
        let before = controller.recordingID
        controller.hotkeyDown(.modifiers, at: at)
        startedByChord = controller.recordingID == before ? nil : controller.recordingID
    }

    private func chordEnded(_ at: Date) {
        if backedOut {
            backedOut = false
            controller.triggerReleased(.modifiers)
            return
        }
        controller.hotkeyUp(.modifiers, at: at)
    }

    /// Another key while the chord is held means the user is typing a normal
    /// shortcut. Back out, unless real speech has already been captured.
    private func otherKeyPressed(_ at: Date) {
        // A shortcut that was heard first may have begun a recording of its own: a note, a draft.
        guard let mine = startedByChord, controller.recordingID == mine, !controller.handsFree,
            let started = controller.recordingStarted,
            at.timeIntervalSince(started) < 1.0
        else { return }
        startedByChord = nil
        backedOut = true
        controller.discard()
    }
}
