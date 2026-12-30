import SwiftUI

/// The words as they are said, in a window of their own.
struct CaptionsSection: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.colorScheme) private var scheme

    private var ink: CaptionInk { .of(settings[.captionLook], isMacDark: scheme == .dark) }

    var body: some View {
        Section {
            Toggle(isOn: settings.binding(for: .captions)) {
                Text(Feature.captions.title)
                Text("Both sides of the call, as they are said.")
            }
            .settingsRow("captions")
            if settings.isOn(.captions) { Toggle("Open them when a meeting starts", isOn: settings.binding(for: .captionsOpen)) }
            LabeledContent {} label: {
                Text("When you share your screen")
                Text("Sotto asks macOS to leave the captions out, but Zoom, Teams and other new apps can still show them: share one window instead of the whole screen.")
            }
            Toggle(isOn: settings.binding(for: .captionsAlone)) {
                Text(Feature.captionsAlone.title)
                Text("For what this Mac plays. Nothing is saved until you keep it.")
            }
            if settings.isOn(.captionsAlone) {
                Toggle(isOn: settings.binding(.captionsAtStart)) {
                    Text("Start captions with Sotto")
                    Text("They rest while the screen is locked and go on by themselves.")
                }
                Toggle("Caption my microphone too", isOn: settings.binding(.captionMicrophone))
            }
            ShortcutRow(.captions)
            ShortcutRow(.missed)
        }
        Section {
            Picker("Look", selection: settings.binding(.captionLook)) { ForEach(CaptionLook.allCases) { Text($0.title).tag($0) } }
            LabeledContent {
                HStack(spacing: 8) {
                    Slider(value: settings.binding(.captionSize), in: CaptionsWindowState.sizes, step: 2) { Text("Text size") }
                        .labelsHidden()
                        .frame(width: 160)
                    Text("\(Int(settings[.captionSize]))").monospacedDigit().foregroundStyle(.secondary)
                }
            } label: {
                RowLabel("Text size", help: "With the pointer on the captions, Command-plus and Command-minus do the same.")
            }
            (Text("We can move it to ").foregroundColor(Color(ink: ink.text)) + Text("Thursday").foregroundColor(Color(ink: ink.quiet)))
                .font(.system(size: settings[.captionSize], weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(ink: ink.ground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityLabel("How the captions look")
        }
    }
}
