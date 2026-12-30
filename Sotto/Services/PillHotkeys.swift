import AppKit
import Combine
import KeyboardShortcuts

/// The pill lane's own shortcuts. Registered once at launch, never in the
/// practice copy or the self test.
@MainActor
enum PillHotkeys {
    static func register(_ model: AppModel) {
        let controller = model.controller
        let settings = model.settings

        KeyboardShortcuts.onKeyDown(for: .fixLast) {
            guard settings.isOn(.pillControls) else { return }
            // The usual trigger may have begun a recording a moment ago. Nothing was said into it.
            if controller.isRecording, let started = controller.recordingStarted, KeyTime.now.timeIntervalSince(started) < 1 {
                controller.discard()
            }
            FixLast.shared.open(model)
        }

        // Tap: the window. Hold: talk into a fresh note.
        KeyboardShortcuts.onKeyDown(for: .quickNote) {
            guard settings.isOn(.quickNote) else { return }
            controller.startHeld(for: .note, at: KeyTime.now)
        }
        KeyboardShortcuts.onKeyUp(for: .quickNote) {
            guard settings.isOn(.quickNote) else { return }
            if !controller.finishHeld(at: KeyTime.now) { QuickNoteWindow.shared.toggle(model) }
        }
        controller.onNote = { QuickNoteWindow.shared.take($0, model) }

        // Hold and say what to write. Nothing has to be selected.
        KeyboardShortcuts.onKeyDown(for: .draft) {
            guard settings.isOn(.editByVoice) else { return }
            controller.startHeld(for: .draft, at: KeyTime.now)
        }
        KeyboardShortcuts.onKeyUp(for: .draft) {
            guard settings.isOn(.editByVoice) else { return }
            controller.finishHeld(at: KeyTime.now)
        }
        controller.onEditPreview = { VoiceEditPreview.shared.show($0, controller: controller) }

        // Registering takes the keys from every other app, so only while they do something here.
        apply(settings)
        watch = settings.objectWillChange.debounce(for: .milliseconds(200), scheduler: RunLoop.main).sink { apply(settings) }
    }

    private static var watch: AnyCancellable?
    static let names: [(name: KeyboardShortcuts.Name, feature: Feature)] = [
        (.fixLast, .pillControls), (.quickNote, .quickNote), (.draft, .editByVoice),
    ]
    /// The self test puts its own in: the real ones reach the whole Mac.
    static var take: (KeyboardShortcuts.Name) -> Void = { Hotkeys.take($0) }
    static var release: (KeyboardShortcuts.Name) -> Void = { ShortcutKeys.release($0) }

    static func apply(_ settings: AppSettings) {
        for (name, feature) in names { settings.isOn(feature) ? take(name) : release(name) }
    }
}
