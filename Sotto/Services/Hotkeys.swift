import AppKit
import Carbon.HIToolbox
import Combine
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let dictate = Self("dictate", default: .init(.space, modifiers: [.control, .option]))
    static let pasteLast = Self("pasteLast", default: .init(.v, modifiers: [.control, .option]))
    static let swapLast = Self("swapLast", default: .init(.z, modifiers: [.control, .option]))
    static let finishAndSend = Self("finishAndSend", default: .init(.return, modifiers: [.control, .option]))
    static let cancelDictation = Self("cancelDictation", default: .init(.escape))
}

/// When a key was pressed, and not when Sotto got to it: while a microphone
/// opens, the main thread is busy and the keys wait.
enum KeyTime {
    /// Of the shortcut that is being handled right now.
    static var now: Date { GetCurrentEvent().map { date(uptime: GetEventTime($0)) } ?? Date() }

    /// `uptime` is what macOS writes on an event: seconds since the start.
    static func date(uptime: Double, now: Date = Date(), clock: Double = ProcessInfo.processInfo.systemUptime) -> Date {
        let ago = clock - uptime
        return ago > 0 && ago < 10 ? now.addingTimeInterval(-ago) : now
    }
}

@MainActor
enum Hotkeys {
    /// Takes a shortcut from the other apps, but not from another Sotto that is open.
    static func take(_ name: KeyboardShortcuts.Name) {
        if !OnlyOne.isAside { KeyboardShortcuts.enable(name) }
    }

    static func register(controller: DictationController) {
        // The owner's own keys first: a new shortcut never takes them.
        ShortcutKeys.settle(controller.settings)
        KeyboardShortcuts.onKeyDown(for: .dictate) { controller.hotkeyDown(at: KeyTime.now) }
        KeyboardShortcuts.onKeyUp(for: .dictate) { controller.hotkeyUp(at: KeyTime.now) }
        KeyboardShortcuts.onKeyDown(for: .pasteLast) { controller.pasteLast(at: KeyTime.now) }
        KeyboardShortcuts.onKeyDown(for: .cancelDictation) { controller.cancel() }
        KeyboardShortcuts.onKeyDown(for: .swapLast) { controller.swapLast(at: KeyTime.now) }
        KeyboardShortcuts.onKeyDown(for: .finishAndSend) { controller.finishAndSend() }

        // Other apps use these too: they are only taken while they do something.
        follow(controller.settings)
        ShortcutKeys.release(.finishAndSend)
        controller.onRecording = { [settings = controller.settings] isRecording in
            if isRecording, settings.isOn(.cursorFinish) {
                releaseReturn?.cancel()
                take(.finishAndSend)
            } else {
                // Control and Option alone may have ended a hands-free dictation a moment before Return.
                releaseReturn = Task {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if !Task.isCancelled { ShortcutKeys.release(.finishAndSend) }
                }
            }
        }

        // Escape belongs to other apps except while a dictation is recorded or worked on.
        ShortcutKeys.release(.cancelDictation)
        controller.onCancellable = { cancellable in
            if cancellable {
                take(.cancelDictation)
            } else {
                ShortcutKeys.release(.cancelDictation)
            }
        }
    }

    private static var releaseReturn: Task<Void, Never>?
    private static var watch: AnyCancellable?

    /// The swap shortcut is only taken from other apps while its feature is on.
    private static func follow(_ settings: AppSettings) {
        func apply() {
            if settings.isOn(.cursorSwap) { take(.swapLast) } else { ShortcutKeys.release(.swapLast) }
        }
        apply()
        watch = settings.objectWillChange.debounce(for: .milliseconds(200), scheduler: RunLoop.main).sink { apply() }
    }

    /// What a key means while Control and Option are held.
    enum Meaning {
        /// The dictation goes on: it is the other trigger, or the one that finishes.
        case dictation
        /// Not a dictation.
        case other
    }

    /// A global key monitor and a registered shortcut hear of the same press
    /// in no fixed order, so both have to know what it means.
    static func meaning(of key: Int, settings: AppSettings) -> Meaning {
        guard settings.isOn(.cursorShortcuts), !Practice.isOn else { return .other }
        var names: [KeyboardShortcuts.Name] = [.dictate]
        if settings.isOn(.cursorFinish) { names.append(.finishAndSend) }
        return names.contains { name in
            // The library keeps the owner's choice in the app's real preferences: not for the self test.
            guard let shortcut = AppModel.isSelfTest ? name.defaultShortcut : KeyboardShortcuts.getShortcut(for: name) else { return false }
            return shortcut.carbonKeyCode == key && shortcut.modifiers == [.control, .option]
        } ? .dictation : .other
    }

    /// The key of the dictation shortcut, whatever the owner made of it, or the one that finishes and sends.
    static func isOwn(_ key: Int, _ flags: NSEvent.ModifierFlags) -> Bool {
        func shortcut(_ name: KeyboardShortcuts.Name) -> KeyboardShortcuts.Shortcut? {
            AppModel.isSelfTest ? name.defaultShortcut : KeyboardShortcuts.getShortcut(for: name)
        }
        if shortcut(.dictate)?.carbonKeyCode == key { return true }
        // Return alone goes to the app.
        guard let finish = shortcut(.finishAndSend) else { return false }
        return finish.carbonKeyCode == key && flags.isSuperset(of: finish.modifiers)
    }

    static var isDictateKeyDown: Bool {
        guard let shortcut = KeyboardShortcuts.getShortcut(for: .dictate) else { return false }
        return CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(shortcut.carbonKeyCode))
    }

    static var dictateDescription: String {
        if Practice.isOn { return "Left ⌃⌥" }
        return keys(chord: AppSettings.shared.modifierChordEnabled, mayWatch: AXIsProcessTrusted(), shortcut: KeyboardShortcuts.getShortcut(for: .dictate)?.description)
    }

    /// The keys that work right now. Control and Option alone are only seen with
    /// Accessibility; a shortcut with a letter works without it.
    static func keys(chord: Bool, mayWatch: Bool, shortcut: String?) -> String {
        if chord, mayWatch || shortcut == nil { return "Left ⌃⌥" }
        return shortcut ?? "No shortcut set"
    }
}
