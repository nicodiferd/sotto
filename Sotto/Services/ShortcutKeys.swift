import KeyboardShortcuts
import SwiftUI

/// Who gets which keys. The library registers a combination once, whoever uses
/// it, and letting go of it for one shortcut takes it from all of them. So no
/// two of Sotto's shortcuts have the same keys: the ones from before 4.0 come
/// first, and a new one that would take theirs stays empty and says why.
@MainActor
enum ShortcutKeys {
    /// The library, or the self test's own: the real one reaches the whole Mac.
    struct Keyboard {
        var get: (KeyboardShortcuts.Name) -> KeyboardShortcuts.Shortcut?
        var set: (KeyboardShortcuts.Name, KeyboardShortcuts.Shortcut?) -> Void
        /// Empties a shortcut, and lets go of its keys.
        var clear: (KeyboardShortcuts.Name) -> Void
        var take: (KeyboardShortcuts.Name) -> Void
        var release: (KeyboardShortcuts.Name) -> Void
    }
    static let system = Keyboard(
        get: { KeyboardShortcuts.getShortcut(for: $0) }, set: { KeyboardShortcuts.setShortcut($1, for: $0) },
        clear: { KeyboardShortcuts.setShortcut(nil, for: $0) },
        take: { Hotkeys.take($0) }, release: { KeyboardShortcuts.disable($0) })
    static var keyboard = system

    /// From 0.3.0. Whatever the owner made of them stays.
    static let first: [(name: KeyboardShortcuts.Name, title: String)] = [
        (.dictate, "Another shortcut to dictate"), (.pasteLast, "Paste the last dictation"),
    ]
    /// Since 4.0. The earlier one keeps its keys.
    static let added: [(name: KeyboardShortcuts.Name, title: String)] = [
        (.swapLast, "What I said"), (.finishAndSend, "Finish and send"), (.teach, "Teach a word"),
        (.fixLast, "Fix last dictation"), (.quickNote, "Quick note shortcut"), (.draft, "Draft shortcut"),
        (.captions, "Show or hide captions"), (.missed, "What did I miss?"),
        (.captionsBigger, "Bigger captions"), (.captionsSmaller, "Smaller captions"),
    ]

    /// Before anything is registered at launch, and after the owner recorded other keys.
    static func settle(_ settings: AppSettings) {
        var used = Set(first.compactMap { keyboard.get($0.name) })
        var emptied = settings[.emptiedShortcuts]
        for (name, _) in added {
            guard let keys = keyboard.get(name) else { continue }
            if used.insert(keys).inserted {
                emptied[name.rawValue] = nil
            } else {
                emptied[name.rawValue] = keys
                keyboard.clear(name)
            }
        }
        if emptied != settings[.emptiedShortcuts] { settings[.emptiedShortcuts] = emptied }
        // Emptying one let go of the keys for the one that has them, too.
        first.forEach { keyboard.take($0.name) }
    }

    /// Gives the keys of a shortcut back to other apps, unless another one of Sotto's has them.
    static func release(_ name: KeyboardShortcuts.Name) {
        guard let keys = keyboard.get(name) else { return }
        let others = (first + added).map(\.name).filter { $0 != name }
        if !others.contains(where: { keyboard.get($0) == keys }) { keyboard.release(name) }
    }

    /// Why a shortcut is empty, for as long as that is the reason.
    static func note(_ name: KeyboardShortcuts.Name, _ settings: AppSettings) -> String? {
        guard keyboard.get(name) == nil, let keys = settings[.emptiedShortcuts][name.rawValue],
            let other = (first + added).first(where: { $0.name != name && keyboard.get($0.name) == keys })
        else { return nil }
        return "Empty, because \(keys.description) is already \u{201C}\(other.title)\u{201D}. Record other keys to use it."
    }
}

extension SettingKey where Value == [String: KeyboardShortcuts.Shortcut] {
    /// Shortcuts that were emptied, with the keys they had.
    static let emptiedShortcuts = SettingKey("shortcuts.emptied", [:])
}

/// One shortcut in Settings.
struct ShortcutRow: View {
    @EnvironmentObject private var settings: AppSettings
    let name: KeyboardShortcuts.Name

    init(_ name: KeyboardShortcuts.Name) { self.name = name }

    var body: some View {
        LabeledContent {
            KeyboardShortcuts.Recorder(for: name) { _ in
                ShortcutKeys.settle(settings)
                // The other rows, and the shortcuts that depend on a switch, look again.
                settings.objectWillChange.send()
            }
        } label: {
            Text((ShortcutKeys.first + ShortcutKeys.added).first { $0.name == name }?.title ?? name.rawValue)
            if let note = ShortcutKeys.note(name, settings) { Text(note) }
        }
    }
}
