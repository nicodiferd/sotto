import SwiftUI

/// The keys that start a dictation, explained once in a picture.
struct ShortcutSection: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var permissions: Permissions

    var body: some View {
        Section("Keys") {
            KeysPicture()
            Toggle(isOn: $settings.modifierChordEnabled) {
                Text("Dictate with Left Control and Left Option")
                if !permissions.accessibility { Text(SettingsHelp.keysAccess) }
            }
            .settingsRow("keys")
            if !Practice.isOn {
                ShortcutRow(.dictate).settingsRow("shortcut")
                ShortcutRow(.pasteLast).settingsRow("pasteLast")
                if settings.isOn(.cursorSwap) { ShortcutRow(.swapLast) }
                if settings.isOn(.cursorFinish) { ShortcutRow(.finishAndSend) }
            }
        }
    }
}
