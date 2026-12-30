import AppKit
import SwiftUI

/// The groups of Settings, in the order they are shown.
enum SettingsGroup: String, CaseIterable, Identifiable {
    case dictation, sound, pill, cleanup, directory, captions, meetings, privacy, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .dictation: return "Dictation"
        case .sound: return "Sound"
        case .pill: return "Pill"
        case .cleanup: return "Cleanup"
        case .directory: return "Directory"
        case .captions: return "Captions"
        case .meetings: return "Meetings"
        case .privacy: return "Privacy"
        case .about: return "About"
        }
    }
}

/// One setting, for the search field and for links from other screens
/// ("settings:keep"). `name` is what the row is marked with, see `settingsRow`.
struct SettingsEntry: Identifiable {
    var name: String
    var group: SettingsGroup
    var title: String
    /// Other words somebody might type for it.
    var words = ""
    var id: String { name }

    static let all: [SettingsEntry] = [
        .init(name: "keys", group: .dictation, title: "Dictate with Left Control and Left Option", words: "shortcut hotkey hold tap twice hands-free escape cancel"),
        .init(name: "shortcut", group: .dictation, title: "Another shortcut to dictate", words: "hotkey keys custom"),
        .init(name: "pasteLast", group: .dictation, title: "Paste the last dictation", words: "shortcut again"),
        .init(name: "paste", group: .dictation, title: "Paste into the app I am using", words: "clipboard copy output accessibility cursor"),
        .init(name: "cursor", group: .dictation, title: "Pasting", words: "clipboard after pasting never read text send it apps password cursor"),
        .init(name: "login", group: .dictation, title: "Open Sotto at login", words: "launch start startup"),
        .init(name: "microphone", group: .sound, title: "Microphone", words: "input device airpods"),
        .init(name: "micOrder", group: .sound, title: "Use my microphones in this order", words: "input device first connected check hears best"),
        .init(name: "sounds", group: .sound, title: "Sounds", words: "start stop tink pop quiet silent soft classic volume"),
        .init(name: "media", group: .sound, title: "Pause Spotify and Music while I dictate", words: "player playing song"),
        .init(name: "pill", group: .pill, title: "Pill: look, size and place", words: "indicator top bottom cursor appears delay words while talk quick note edit by voice fix last draft"),
        .init(name: "cleanup", group: .cleanup, title: "Cleanup: Off, Tidy or Rewrite", words: "grammar punctuation style filler polish"),
        .init(name: "model", group: .cleanup, title: "Cleanup model", words: "qwen download language llm"),
        .init(name: "speech", group: .cleanup, title: "Speech model", words: "parakeet transcription download"),
        .init(name: "apps", group: .cleanup, title: "Cleanup by app", words: "per app chat mail terminal coding notes period lists"),
        .init(name: "boost", group: .directory, title: "Listen for Directory words", words: "vocabulary names boost spelling dictionary"),
        .init(name: "projects", group: .directory, title: "Project folders", words: "repo code names teach learn wispr flow claude new words"),
        .init(name: "captions", group: .captions, title: "Captions", words: "subtitles live words window size bigger dark light missed hear accessibility start launch open microphone"),
        .init(name: "offer", group: .meetings, title: "Offer to record when a call starts", words: "zoom teams prompt panel"),
        .init(name: "calendar", group: .meetings, title: "Use my calendar", words: "events attendees title"),
        .init(name: "echo", group: .meetings, title: "Remove echo on speaker calls", words: "speakers cancellation microphone"),
        .init(name: "name", group: .meetings, title: "Your name in notes", words: "me owner"),
        .init(name: "voice", group: .meetings, title: "Learn my voice from my dictations", words: "speaker read aloud teach forget"),
        .init(name: "liveNames", group: .meetings, title: "Name speakers during a meeting", words: "live who voices"),
        .init(name: "notesModel", group: .meetings, title: "Notes model", words: "gemma summary bigger download meeting"),
        .init(name: "meetingAudio", group: .meetings, title: "Meeting recordings", words: "audio keep retention delete"),
        .init(name: "markdown", group: .meetings, title: "Save each meeting as Markdown", words: "export folder obsidian notes file"),
        .init(name: "audio", group: .privacy, title: "Dictation recordings", words: "audio keep retention delete"),
        .init(name: "keep", group: .privacy, title: "Keep for replay", words: "7 days corrected recordings play audio"),
        .init(name: "folder", group: .privacy, title: "Data folder", words: "finder files encryption where"),
        .init(name: "export", group: .privacy, title: "Export history", words: "json markdown save"),
        .init(name: "backups", group: .privacy, title: "Back up automatically", words: "backup folder snapshot"),
        .init(name: "restore", group: .privacy, title: "Restore from a backup", words: "backup undo go back snapshot"),
        .init(name: "recoveryKey", group: .privacy, title: "Recovery key", words: "import key password another mac"),
        .init(name: "words", group: .privacy, title: "Move my words to another Mac", words: "bring in directory snippets switches shortcuts transfer file passphrase new computer"),
        .init(name: "delete", group: .privacy, title: "Delete All Data", words: "erase remove everything reset"),
        .init(name: "new", group: .about, title: "What\u{2019}s new, Tests and Quality", words: "features switches version review numbers trials advanced 4.0 4.1"),
    ]

    /// Every word of what was typed has to begin a word of the setting.
    static func search(_ text: String) -> [SettingsEntry] {
        let wanted = words(text)
        guard !wanted.isEmpty else { return [] }
        return all.filter { has(wanted, in: $0.title + " " + $0.words) }
    }

    /// The switches whose title has every word that was typed. Most of them have no row in Settings,
    /// so what is found is the switch itself.
    static func switches(_ text: String) -> [Feature] {
        let wanted = words(text)
        guard !wanted.isEmpty else { return [] }
        return Feature.all.filter { has(wanted, in: $0.title) }
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    private static func has(_ wanted: [String], in text: String) -> Bool {
        let there = words(text)
        return wanted.allSatisfy { want in there.contains { $0.hasPrefix(want) } }
    }
}

/// The help shown in Settings, in one place so that it can be counted: under
/// 200 words in all for the settings 3.0 had. What needs more is behind a question mark (`MoreHelp`).
enum SettingsHelp {
    static let keysHold = "Hold to talk, let go to finish"
    static let keysTwice = "Tap twice to keep talking, once more to finish"
    static let keysCancel = "Escape cancels"
    static let keysAccess = "Needs Accessibility access, like pasting."
    static let microphone = "Also used for meetings."
    static let micOrder = "Uses the first one connected."
    static let paste = "Otherwise the text is only copied."
    /// 4.0's way of finding Directory words, and 3.0's.
    static let boost = "Also names on screen and in your project."
    static let boostBefore = "Uses a second small speech model, about 100 MB."
    static let offer = "Sotto never records on its own."
    static let calendar = "For the title and who is there."
    static let voice = "So a meeting knows which voice is yours."
    static let keep = "Play it in History or transcribe it again."
    static let older = "Stays until you delete it."
    static let before4 = "To go back, quit Sotto and open 3.0: it reads the same history, and this copy is the spare."

    static let shown = [
        keysHold, keysTwice, keysCancel, keysAccess, microphone, micOrder, paste, boost, offer, calendar, voice, keep, older, before4,
    ] + AppSettings.CleanupStyle.allCases.map(\.summary)

    static var words: Int { shown.reduce(0) { $0 + $1.wordCount } }
}

/// The rest of an explanation, for whoever asks.
struct MoreHelp: View {
    let text: String
    @State private var shows = false
    init(_ text: String) { self.text = text }

    var body: some View {
        Button("More about this", systemImage: "questionmark.circle") { shows = true }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("More about this")
            .popover(isPresented: $shows, arrowEdge: .bottom) {
                Text(text)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(width: 300, alignment: .leading)
            }
    }
}

/// The words of a row: its title with the question mark right after it, and
/// at most one short line under it.
struct RowLabel: View {
    let title: String
    var caption: String?
    var help: String?

    init(_ title: String, caption: String? = nil, help: String? = nil) {
        self.title = title
        self.caption = caption
        self.help = help
    }

    var body: some View {
        if let help {
            HStack(spacing: 4) {
                Text(title)
                MoreHelp(help)
            }
        } else {
            Text(title)
        }
        if let caption { Text(caption) }
    }
}

/// A switch with its words on the left.
struct SwitchRow: View {
    let title: String
    var caption: String?
    var help: String?
    @Binding var isOn: Bool

    init(_ title: String, caption: String? = nil, help: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.caption = caption
        self.help = help
        _isOn = isOn
    }

    var body: some View {
        LabeledContent {
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch)
        } label: {
            RowLabel(title, caption: caption, help: help)
        }
    }
}

private struct SettingsRow: ViewModifier {
    @EnvironmentObject private var navigation: DashboardNavigation
    let name: String

    func body(content: Content) -> some View {
        content
            .id("setting." + name)
            .background {
                // A link or a search result came here: show which row it meant.
                // Not for a whole group that was opened: only for a row somebody asked for.
                if navigation.settingsTarget == name, SettingsGroup(rawValue: name) == nil {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.match).padding(.horizontal, -8).padding(.vertical, -4)
                }
            }
    }
}

extension View {
    /// Gives a row of Settings its name, so that search and links find it.
    func settingsRow(_ name: String) -> some View { modifier(SettingsRow(name: name)) }
}

/// Each section is in its own file in `Settings`. A new one is a file there
/// and one line in `sections` below, under its group.
struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var navigation: DashboardNavigation
    @State private var message: String?
    @State private var group = SettingsGroup.dictation
    @State private var search: String

    /// `search`: what stands in the search field at first, for a picture.
    init(search: String = "") { _search = State(initialValue: search) }

    @ViewBuilder private func sections(_ group: SettingsGroup) -> some View {
        switch group {
        case .dictation:
            ShortcutSection()
            OutputSection()
            LoginSection(message: $message)
        case .sound:
            MicrophoneOrderSection()
            SoundsSection()
            MediaSection()
        case .pill:
            PillSection()
        case .cleanup:
            CleanupSection()
            AppsSection()
        case .directory:
            DirectorySection()
        case .captions:
            CaptionsSection()
        case .meetings:
            MeetingsSection(message: $message)
        case .privacy:
            PrivacySection(message: $message)
            BackupsSection(message: $message)
            DangerSection()
        case .about:
            AboutSection()
        }
    }

    var body: some View {
        Group {
            if settings.isOn(.settingsGroups) { grouped } else { onePage }
        }
        .navigationTitle("Settings")
        .alert("Sotto", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    /// As in 3.0: everything on one long page, in the order it had.
    private var onePage: some View {
        Form {
            ShortcutSection()
            OutputSection()
            MicrophoneOrderSection()
            SoundsSection()
            MediaSection()
            LoginSection(message: $message)
            ForEach([SettingsGroup.pill, .cleanup, .directory, .captions, .meetings]) { sections($0) }
            PrivacySection(message: $message)
            BackupsSection(message: $message)
            AboutSection()
            DangerSection()
        }
        .formStyle(.grouped)
    }

    private var grouped: some View {
        let found = SettingsEntry.search(search)
        let switches = SettingsEntry.switches(search)
        return ScrollViewReader { proxy in
            VStack(spacing: 0) {
                // In the form's own column, so the first tab stands on the cards' left edge at every width.
                tabs
                    .frame(maxWidth: Theme.pageWidth, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                Form {
                    if !search.isEmpty {
                        Section(found.isEmpty && switches.isEmpty ? "No setting matches \u{201C}\(search)\u{201D}" : counted(found.count + switches.count, "setting")) {
                            ForEach(found) { entry in
                                Button {
                                    search = ""
                                    navigation.open("settings:" + entry.name)
                                } label: {
                                    LabeledContent(entry.title) { Text(entry.group.title) }.contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(entry.title), in \(entry.group.title)")
                            }
                            ForEach(switches) { feature in
                                Toggle(isOn: Binding(get: { settings.isOn(feature) }, set: { turn(feature, $0) })) {
                                    Text(feature.title)
                                    Text(feature.line)
                                }
                            }
                        }
                    } else {
                        sections(group)
                    }
                }
                .formStyle(.grouped)
            }
            .searchable(text: $search, placement: .toolbar, prompt: "Search settings")
            .onAppear {
                show(navigation.settingsTarget, proxy)
                letGo()
            }
            .onChange(of: group) { _, _ in letGo() }
            .onChange(of: navigation.settingsTarget) { _, name in show(name, proxy) }
        }
    }

    /// A switch found by search. Off it stays when it needs a model first: then that is what opens.
    private func turn(_ feature: Feature, _ isOn: Bool) {
        if Review.turn(feature, on: isOn, settings) { return }
        search = ""
        navigation.open("settings:notesModel", hint: AppSettings.checkedNotesNeed)
    }

    private var tabs: some View {
        // Nine names, each as wide as its bold form, in the 560 points a 780 window gives.
        HStack(spacing: 0) {
            ForEach(SettingsGroup.allCases) { item in
                Button {
                    group = item
                    search = ""
                } label: {
                    // As wide as its bold form, so that the others stay where they are when it is chosen.
                    Text(item.title)
                        .fontWeight(.semibold)
                        .hidden()
                        .overlay { Text(item.title).fontWeight(group == item ? .semibold : .regular).fixedSize() }
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(group == item ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(group == item ? [.isSelected] : [])
                .accessibilityLabel("\(item.title) settings")
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Groups of settings")
    }

    /// Nothing has the keyboard on opening: a stray key must not land in a field.
    private func letGo() {
        DispatchQueue.main.async {
            for window in NSApp.windows where window.firstResponder is NSText { window.makeFirstResponder(nil) }
        }
    }

    /// Opens the group a row is in, brings the row into sight and marks it for a moment.
    private func show(_ name: String?, _ proxy: ScrollViewProxy) {
        guard let name else { return }
        if let entry = SettingsEntry.all.first(where: { $0.name == name }) {
            group = entry.group
        } else if let named = SettingsGroup(rawValue: name) {
            group = named
        }
        Task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo("setting." + name, anchor: .center) }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if navigation.settingsTarget == name { navigation.settingsTarget = nil }
        }
    }
}

/// The pages about this version: what is new, the tests and how dictations went.
struct AboutSection: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var navigation: DashboardNavigation

    var body: some View {
        Section("Sotto \(Review.version)") {
            // No count of decisions here: 4.2 asks for none, and the older ones are counted on the page.
            LabeledContent("What\u{2019}s new") { Button("Open") { navigation.open("review") }.accessibilityLabel("Open What\u{2019}s new") }
            .settingsRow("new")
            if settings.isOn(.trials) {
                LabeledContent("Tests") { Button("Open") { navigation.open("trials") }.accessibilityLabel("Open Tests") }
            }
            if settings.isOn(.quality) {
                LabeledContent("Quality") { Button("Open") { navigation.open("quality") }.accessibilityLabel("Open Quality") }
            }
        }
    }
}

/// Left Control and Left Option on a keyboard's corner, and what they do.
struct KeysPicture: View {
    private func key(_ symbol: String, _ name: String, lit: Bool) -> some View {
        VStack(spacing: 2) {
            Text(symbol).font(.system(size: 13, weight: .medium))
            if !name.isEmpty { Text(name).font(.system(size: 9, weight: .medium)) }
        }
        .frame(width: lit ? 52 : 34, height: 36)
        .foregroundStyle(lit ? Color.white : Theme.quiet)
        .background(lit ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.quaternary), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            HStack(spacing: 4) {
                key("fn", "", lit: false)
                key("\u{2303}", "control", lit: true)
                key("\u{2325}", "option", lit: true)
                key("\u{2318}", "", lit: false)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(SettingsHelp.keysHold)
                Text(SettingsHelp.keysTwice)
                Text(SettingsHelp.keysCancel)
            }
            .font(.callout)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Left Control and Left Option. \(SettingsHelp.keysHold). \(SettingsHelp.keysTwice). \(SettingsHelp.keysCancel).")
    }
}
