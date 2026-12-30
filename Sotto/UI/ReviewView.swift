import SwiftUI

/// What the owner decided, as plain text, and how the What's New page is laid
/// out: what comes first, what is a small fix, and the numbers the lanes
/// reported for their switches.
@MainActor
enum Review {
    /// As the screens write it. The app's own number is 0.4.2: `plain` turns
    /// the one into the other, and the self test holds them together.
    static let version = "4.2"

    /// A version as the screens write it: "0.4.1" is "4.1", "0.3.0" is "3.0".
    nonisolated static func plain(_ version: String) -> String {
        let parts = version.split(separator: ".")
        guard parts.count == 3, parts[0] == "0" else { return version }
        return "\(parts[1]).\(parts[2])"
    }

    /// What's new opens by itself once for a version, also after going back to an older one and forth.
    nonisolated static func opensItself(_ version: String, seen: [String]) -> Bool { !seen.contains(version) }

    /// One thing 4.2 changed: what it is, and how to try it. It has no switch, so there is nothing to decide.
    struct Change: Identifiable {
        let title: String
        let line: String
        let how: String
        var id: String { title }
    }

    /// What 4.2 changed, on top of the page, the most felt first. A short list:
    /// what is not here is in the release notes. No number that was measured: those live in `Claims`.
    static let changes: [Change] = [
        Change(
            title: "Your numbers on Home",
            line: "Words dictated, dictations, time speaking and time saved against typing, and a bar for each of the last 14 days.",
            how: "Open Home and point at a bar."),
        Change(
            title: "Captions stay on",
            line: "Captions you started go on after a lock, sleep or a meeting, with the words they had. When the sound of a call stops, one line says so.",
            how: "Start them from the menu bar. Settings, Captions can start them with Sotto."),
        Change(
            title: "Recordings follow the call",
            line: "A call that began while you dictated is offered afterwards, the end of a call is asked about however the recording began, and Quit asks during a meeting.",
            how: "Record a call and hang up."),
        Change(
            title: "The right word stays",
            line: "Cleanup keeps a day, a name or a number that was heard right, also when an old fix or a word in the Directory looks like it.",
            how: "Dictate as before. History shows what was kept as you said it."),
        Change(
            title: "Requests in the middle of a sentence",
            line: "Fix, pay, reply and their like begin with a small letter there, and the words over the pill are written like the finished text.",
            how: "Dictate into the middle of a sentence."),
        Change(
            title: "Notes say who wrote them",
            line: "With the larger notes model on this Mac the notes offer it once. A draft says that it is one, and is written again by itself.",
            how: "Open a meeting and look under Notes."),
        Change(
            title: "Backups reach further back",
            line: "Besides the newest ones, one a day and one a week stay, and one from before each new version.",
            how: "Settings, Privacy says how far back you can go."),
        Change(
            title: "The first second of a dictation",
            line: "A press counts from the moment the key went down, and the start sound waits until the microphone delivers.",
            how: "Press, talk at once and let go."),
        Change(
            title: "Your words on another Mac",
            line: "The Directory and what Sotto learned travel in one file with a password.",
            how: "Settings, Privacy: Move my words to another Mac."),
        Change(
            title: "Small repairs",
            line: "Command-E fixes the dictation that is selected, a ticked task leaves Home after ten seconds, no test starts by itself, and Settings search finds every switch.",
            how: "Type home into the search of Settings."),
    ]

    /// What 4.1 adds, on top of the page: the new Home, to-dos, captions,
    /// learning from sent mail and the cleaner screens. One that is not in
    /// this build is not shown.
    static let newest = ["screens.quietHome", "screens.homeNumbers", "notes.todo", "captions.meeting", "captions.alone", "personal.mail", "screens.sidebar"]

    /// Every switch that came with 4.1. With all of them off, Sotto works as 4.0 did. A new switch goes
    /// here (the self test asks every group that is new since 4.0).
    static let since4 = [
        "screens.quietHome", "screens.homeNumbers", "screens.sidebar", "notes.todo", "captions.meeting", "captions.opens", "captions.alone", "personal.mail",
        "personal.mailStyle",
    ]
    /// Switches without a row of their own under "New in 4.1": they go off and on with the row they belong to,
    /// so that Drop on every row leaves 4.0.
    static let goesWith = ["captions.meeting": ["captions.opens"], "personal.mail": ["personal.mailStyle"]]

    /// Keep or Drop on a row: the switch, and what goes with it.
    static func followers(of feature: Feature) -> [Feature] {
        (goesWith[feature.id] ?? []).compactMap { id in Feature.all.first { $0.id == id } }
    }

    /// Keep, Drop or the switch of a row. Off takes the followers along. On brings them back only when the
    /// row itself was off: with the row on, a follower that is off is the owner's own choice in Settings.
    /// False when the switch stays off because it needs a model first.
    @discardableResult
    static func turn(_ feature: Feature, on isOn: Bool, _ settings: AppSettings) -> Bool {
        let wasOn = settings.isOn(feature)
        guard settings.turn(feature, on: isOn) else { return false }
        if !isOn || !wasOn { followers(of: feature).forEach { settings.setOn($0, isOn) } }
        return true
    }

    static var added: [Feature] { since4.compactMap { id in Feature.all.first { $0.id == id } } }

    /// "Turn 4.1 Off": only what 4.1 added, so what is left is 4.0. What it switched off is kept, for the way back.
    static func turnOff41(_ settings: AppSettings) {
        let on = added.filter(settings.isOn)
        guard !on.isEmpty else { return }
        settings[.wereOn41] = on.map(\.id)
        on.forEach { settings.setOn($0, false) }
    }

    /// Back to 3.0: everything, as the button of 4.0 did. The verdicts stay.
    static func turnEverythingOff(_ settings: AppSettings) {
        let on = Feature.all.filter(settings.isOn)
        guard !on.isEmpty else { return }
        settings[.wereOnAll] = on.map(\.id)
        settings.turnEverythingOff()
    }

    /// The way back from either, also after another page was open or Sotto was quit.
    static func turnBackOn(_ key: SettingKey<[String]>, _ settings: AppSettings) {
        let ids = Set(settings[key])
        Feature.all.filter { ids.contains($0.id) }.forEach { settings.setOn($0, true) }
        settings[key] = []
    }

    /// The ten of 4.0 that matter most in daily use, best first. Judged one by one.
    static let startHere = [
        "hearing.ultra", "hearing.spokenForms", "cleanup.prompt", "cursor.fit", "cursor.landing", "personal.project", "cursor.learn",
        "notes.checked", "pill.controls", "pill.liveWords",
    ]

    /// Fixes and polish nobody wants to judge one by one. One row per group, kept unless somebody opens it.
    static let small: Set<String> = [
        "cleanup.warm", "cleanup.quick", "cursor.shortcuts", "personal.directory", "notes.calm", "notes.dictated", "notes.page",
        "pill.escapeStops", "pill.arming", "pill.settles", "pill.stays", "pill.notHearing", "pill.endings", "pill.skipCleanup",
        "pill.cancelCare", "pill.micFollows", "pill.earlySpeech", "pill.shortSays", "pill.handsFreeAsks", "pill.speaks",
        "screens.colors", "screens.backups", "screens.keys", "screens.compare", "screens.unsure", "screens.play",
    ]

    /// The number of a switch, from `Claims`, the one place for them. One without a source is not shown.
    static func measured(_ feature: Feature) -> String? {
        guard let claim = Claims.all[feature.id], !claim.source.isEmpty else { return nil }
        return claim.measured
    }
    static func howToTry(_ feature: Feature) -> String? { Claims.all[feature.id]?.howToTry ?? feature.howToTry }
    static func opens(_ feature: Feature) -> String? { Claims.all[feature.id]?.opens ?? feature.opens }
    /// Checked on made-up fields only: the row says so.
    static func isUntried(_ feature: Feature) -> Bool { Claims.all[feature.id]?.untried == true }

    /// A switch that only shows on a screen another switch brings: the line
    /// under its row, and what Try It turns on with it. Nil when all is there.
    static func needs(_ feature: Feature, isOn: (Feature) -> Bool) -> (line: String, switches: [Feature])? {
        let stands: [Feature]
        switch feature {
        case .quietHome: stands = [.newHome]
        case .todoList, .homeNumbers: stands = [.newHome, .quietHome]
        default: return nil
        }
        let off = stands.filter { !isOn($0) }
        guard let first = off.first else { return nil }
        let names = off.count == 2 ? "\(off[0].title) and \(off[1].title)" : first.title
        return (feature == .todoList ? "On Home it needs \(names). Your page has it either way." : "Needs \(names).", off)
    }

    static let intro = "Keep or drop each one. Off is how 4.0 did it."
    static let changesIntro = "Nothing to decide here. Under each is how to try it."

    static func isSmall(_ feature: Feature) -> Bool { small.contains(feature.id) }

    static var first: [Feature] { startHere.compactMap { id in Feature.all.first { $0.id == id } } }
    static var new: [Feature] { newest.compactMap { id in Feature.all.first { $0.id == id } } }
    /// Worth a look each: what 4.1 adds, then the ten of 4.0.
    static var toDecide: [Feature] { new + first }
    /// Ship switched off: worth a try, with the reason in their line.
    static var off: [Feature] { Feature.all.filter { !$0.isOnByDefault && !startHere.contains($0.id) && !newest.contains($0.id) && !isSmall($0) } }

    /// A small fix counts as kept until somebody says otherwise.
    static func verdict(_ feature: Feature, _ settings: AppSettings) -> Feature.Verdict {
        let verdict = settings.verdict(feature)
        return verdict == .none && isSmall(feature) && settings.isOn(feature) ? .keep : verdict
    }

    static func choices(_ settings: AppSettings, trials: Trials?, now: Date = Date()) -> String {
        var lines = ["Sotto \(version): my choices (\(now.formatted(.iso8601.year().month().day())))"]
        for (verdict, title) in [(Feature.Verdict.keep, "Keep"), (.drop, "Drop"), (.none, "Not decided")] {
            let features = Feature.all.filter { Review.verdict($0, settings) == verdict }
            guard !features.isEmpty else { continue }
            lines.append("")
            lines.append("\(title) (\(features.count))")
            for feature in features {
                let untouched = verdict == .keep && settings.verdict(feature) == .none ? ", a small fix nobody opened" : ""
                // Always what the owner set. A trial never changes that.
                let tried = trials?.decides(feature) == true ? ", a test is running" : ""
                lines.append("- \(feature.id): \(feature.title) [\(settings.isOn(feature) ? "on" : "off")\(tried)\(untouched)]")
            }
        }
        if let trials, !trials.states.isEmpty {
            lines.append("")
            lines.append("Tests")
            lines.append(contentsOf: trials.report().split(separator: "\n").map { "- \($0)" })
        }
        return lines.joined(separator: "\n")
    }

    /// "3 of 15 decided": the ones that matter.
    static func summary(_ settings: AppSettings) -> String {
        let decided = toDecide.filter { settings.verdict($0) != .none }.count
        return "\(decided) of \(toDecide.count) decided"
    }
}

extension SettingKey where Value == [String] {
    /// What "Turn 4.1 Off" and "Turn Everything Off" switched off, so that one click brings it back.
    static let wereOn41 = SettingKey("screens.wereOn41", [])
    static let wereOnAll = SettingKey("screens.wereOnAll", [])
}

/// Everything new, as a review that takes minutes: what 4.1 adds, the ten of
/// 4.0 that matter, what ships switched off, then every group, folded.
struct ReviewView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var navigation: DashboardNavigation
    @EnvironmentObject private var trials: Trials
    /// Every group open, for a check that no switch is missing.
    var allOpen = false
    @State private var copied = false
    @State private var open = Set<Feature.Group>()
    @State private var openSmall = Set<Feature.Group>()

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                    Text("New in \(Review.version)")
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(Review.changesIntro)
                        .font(.callout)
                        .foregroundStyle(Theme.quiet)
                }
                .padding(.vertical, Theme.Space.s4)
                ForEach(Review.changes) { change in
                    VStack(alignment: .leading, spacing: Theme.Space.s2) {
                        Text(change.title)
                        Text(change.line)
                            .font(.callout)
                            .foregroundStyle(Theme.quiet)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(change.how)
                            .font(.caption)
                            .foregroundStyle(Theme.quiet)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, Theme.Space.s4)
                    .accessibilityElement(children: .combine)
                }
            }
            Section("New in 4.1") {
                top
                ForEach(Review.new) { FeatureRow(feature: $0) }
            }
            Section("New in 4.0") {
                backTo3
                ForEach(Review.first) { FeatureRow(feature: $0) }
            }
            if !Review.off.isEmpty {
                Section("Off by default") {
                    ForEach(Review.off) { FeatureRow(feature: $0) }
                }
            }
            Section("All changes") {
                ForEach(Feature.Group.allCases) { group in
                    let features = Feature.all.filter { $0.group == group }
                    if !features.isEmpty { groupRows(group, features) }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("What\u{2019}s new")
    }

    // MARK: Top

    private var top: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s4) {
                Text(Review.intro)
                if let whole = Claims.whole.measured, !Claims.whole.source.isEmpty {
                    MoreHelp("Measured, 4.0 against 3.0. \(whole)")
                }
                Spacer(minLength: Theme.Space.s12)
                Text(Review.summary(settings))
                    .font(.callout)
                    .foregroundStyle(Theme.quiet)
                    .monospacedDigit()
            }
            if let said = trials.said { Text(said).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: Theme.Space.s8) {
                Button(copied ? "Copied" : "Copy My Choices") {
                    OutputService.copy(Review.choices(settings, trials: trials))
                    copied = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        copied = false
                    }
                }
                .help("Copies your choices as plain text")
                if settings[.wereOn41].isEmpty {
                    Button("Turn 4.1 Off") { Review.turnOff41(settings) }
                        .disabled(!Review.added.contains(where: settings.isOn))
                        .help("Sotto works as 4.0 did. Your choices stay.")
                } else {
                    Button("Turn 4.1 Back On") { Review.turnBackOn(.wereOn41, settings) }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.vertical, Theme.Space.s4)
    }

    /// Everything off is 3.0, and says so where it stands: in the part about 4.0.
    private var backTo3: some View {
        LabeledContent {
            if settings[.wereOnAll].isEmpty {
                Button("Turn Everything Off") { Review.turnEverythingOff(settings) }
                    .disabled(!Feature.all.contains(where: settings.isOn))
            } else {
                Button("Turn Back On") { Review.turnBackOn(.wereOnAll, settings) }
            }
        } label: {
            Text("Back to 3.0")
            Text("Turns off everything on this page, also 4.1. Your choices stay, and a running test ends.")
        }
    }

    // MARK: Groups

    /// One line for a group, and its switches when it is open.
    @ViewBuilder private func groupRows(_ group: Feature.Group, _ features: [Feature]) -> some View {
        let isOpen = allOpen || open.contains(group)
        let small = features.filter(Review.isSmall)
        let decided = features.filter { Review.verdict($0, settings) != .none }.count
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
            fold(group.title, isOpen: isOpen, says: "\(group.title), \(decided) of \(features.count) decided") {
                if open.contains(group) { open.remove(group) } else { open.insert(group) }
            }
            Spacer(minLength: Theme.Space.s12)
            Text("\(decided) of \(features.count) decided").font(.callout).foregroundStyle(Theme.quiet).monospacedDigit()
            Button("Keep All") { features.forEach { decide($0, .keep) } }
                .accessibilityLabel("Keep all of \(group.title)")
            Button("Drop All") { features.forEach { decide($0, .drop) } }
                .accessibilityLabel("Drop all of \(group.title)")
        }
        .padding(.vertical, Theme.Space.s4)
        if isOpen {
            ForEach(features.filter { !Review.isSmall($0) }) { FeatureRow(feature: $0).padding(.leading, Theme.Space.s20) }
            if !small.isEmpty {
                let smallOpen = allOpen || openSmall.contains(group)
                VStack(alignment: .leading, spacing: Theme.Space.s2) {
                    fold("Small fixes (\(small.count))", isOpen: smallOpen, says: "Small fixes in \(group.title), \(small.count)") {
                        if openSmall.contains(group) { openSmall.remove(group) } else { openSmall.insert(group) }
                    }
                    Text(smallLine(small))
                        .font(.caption)
                        .foregroundStyle(Theme.quiet)
                        .lineLimit(1)
                        .padding(.leading, Theme.Space.s12)
                }
                .padding(.leading, Theme.Space.s20)
                .padding(.vertical, Theme.Space.s4)
                if smallOpen {
                    ForEach(small) { FeatureRow(feature: $0).padding(.leading, 2 * Theme.Space.s20) }
                }
            }
        }
    }

    /// A chevron and a name that open what is below.
    private func fold(_ title: String, isOpen: Bool, says: String, _ toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s4) {
                Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: Theme.Space.s8)
                    .accessibilityHidden(true)
                Text(title)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(says)
        .accessibilityValue(isOpen ? "open" : "folded")
    }

    /// "Cleanup starts at once, Leave clean sentences alone", with what is off or dropped in front.
    private func smallLine(_ small: [Feature]) -> String {
        Self.smallLine(small.map(\.title), dropped: small.filter { settings.verdict($0) == .drop }.count, off: small.filter { !settings.isOn($0) }.count)
    }

    static func smallLine(_ titles: [String], dropped: Int, off: Int) -> String {
        let state = dropped > 0 ? "\(dropped) dropped: " : off > 0 ? "\(off) off: " : ""
        return state + titles.joined(separator: ", ")
    }

    private func decide(_ feature: Feature, _ verdict: Feature.Verdict) {
        settings.setVerdict(feature, verdict)
        if !settings.turn(feature, on: verdict == .keep) { navigation.open("settings:notesModel", hint: AppSettings.checkedNotesNeed) }
    }
}

private struct FeatureRow: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var navigation: DashboardNavigation
    @EnvironmentObject private var trials: Trials
    let feature: Feature
    @State private var showsHow = false

    private var verdict: Feature.Verdict { settings.verdict(feature) }

    var body: some View {
        // The switch shows what the owner set. While a test decides, say so.
        let deciding = trials.deciding(feature)
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s12) {
            VStack(alignment: .leading, spacing: Theme.Space.s2) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s4) {
                    Text(feature.title)
                    if let measured = Review.measured(feature) { MoreHelp("Measured. \(measured)") }
                }
                Text(feature.line)
                    .font(.callout)
                    .foregroundStyle(Theme.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                if let deciding {
                    Text(deciding)
                        .font(.caption)
                        .foregroundStyle(Theme.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if Review.isUntried(feature) {
                    WarningLabel(Claims.untried).font(.callout)
                }
                if let needs = Review.needs(feature, isOn: settings.isOn) {
                    Text(needs.line).font(.caption).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
                }
                if feature == .checkedNotes, settings.readyNotesModel == nil, !NotesModel.isOnDisk(NotesModel.choices[0].id) {
                    Text(AppSettings.checkedNotesNeed).font(.caption).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: Theme.Space.s8) {
                if Review.howToTry(feature) != nil || Review.opens(feature) != nil {
                    Button("Try It") { tryIt() }
                        .popover(isPresented: $showsHow, arrowEdge: .bottom) {
                            Text(Review.howToTry(feature) ?? "")
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(Theme.Space.s12)
                                .frame(width: 300, alignment: .leading)
                        }
                        .help(Review.howToTry(feature) ?? "")
                }
                choice("Keep", .keep)
                choice("Drop", .drop)
                Toggle(feature.title, isOn: Binding(get: { settings.isOn(feature) }, set: { turn($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            .fixedSize()
        }
        .padding(.vertical, Theme.Space.s4)
    }

    private func choice(_ title: String, _ value: Feature.Verdict) -> some View {
        Toggle(title, isOn: Binding(
            get: { verdict == value },
            set: { chosen in
                settings.setVerdict(feature, chosen ? value : .none)
                // Dropped means living without it from now, kept means with it.
                if chosen { turn(value == .keep) }
            }))
            .toggleStyle(.button)
            .accessibilityLabel("\(title) \(feature.title)")
    }

    /// Off it stays when it needs a model first: then that is what opens.
    @discardableResult
    private func turn(_ isOn: Bool) -> Bool {
        if Review.turn(feature, on: isOn, settings) { return true }
        navigation.open("settings:notesModel", hint: AppSettings.checkedNotesNeed)
        return false
    }

    private func tryIt() {
        if !settings.isOn(feature), !turn(true) { return }
        // What it stands on is switched on with it, or Try It would show another screen than it names.
        Review.needs(feature, isOn: settings.isOn)?.switches.forEach { settings.setOn($0, true) }
        if let place = Review.opens(feature) {
            navigation.open(place, hint: Review.howToTry(feature))
        } else {
            showsHow = true
        }
    }
}
