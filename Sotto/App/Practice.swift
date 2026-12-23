import AppKit
import CryptoKit
import Foundation

/// The whole app on made-up data, to click through it by hand. Started with
/// `scripts/practice.sh`, which builds a copy with its own bundle id.
///
/// macOS keeps preferences, the saved window position and permissions by
/// bundle id, so only a copy with another id can stay away from the user's
/// own. The copy is always in this mode, however it is started, and Sotto
/// itself never is. In here nothing is recorded, no shortcut is registered,
/// calls, the calendar, players and other apps' data are not looked at, the
/// key stays in memory, and models are only read from this Mac.
enum Practice {
    static let bundleID = "app.sotto.practice"
    static let isOn = isPractice(Bundle.main.bundleIdentifier)
    static let ownName = "Robin"

    static func isPractice(_ id: String?) -> Bool { id == bundleID }

    private static func has(_ flag: String) -> Bool { CommandLine.arguments.contains(flag) }

    /// `--practice` on Sotto itself: say how to do it and touch nothing.
    static func refuseOutsideTheCopy() {
        guard has("--practice"), !isOn else { return }
        print("Practice mode needs a copy with its own bundle id. Run scripts/practice.sh.")
        exit(2)
    }

    /// A new folder for each run. It goes away when the copy quits.
    static func makeRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("sotto-practice-\(UUID().uuidString)", isDirectory: true)
    }

    /// The folder a model was downloaded to. The copy loads it from there
    /// instead of asking Hugging Face, and never downloads one.
    static func modelFolder(_ id: String) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let model = home.appendingPathComponent(".cache/huggingface/hub/models--" + id.replacingOccurrences(of: "/", with: "--"))
        guard let name = try? String(contentsOf: model.appendingPathComponent("refs/main"), encoding: .utf8) else { return nil }
        let folder = model.appendingPathComponent("snapshots/" + name.trimmingCharacters(in: .whitespacesAndNewlines))
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent("config.json").path) ? folder : nil
    }

    /// `--empty` starts with nothing, `--dark` and `--light` choose the look,
    /// `--no-model` leaves the cleanup model out, `--meeting` starts the
    /// pretend meeting right away.
    @MainActor
    static func start(_ model: AppModel) {
        if has("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if has("--light") { NSApp.appearance = NSAppearance(named: .aqua) }
        let settings = model.settings
        settings.hasLaunchedBefore = true
        settings.meetingName = ownName
        settings.playSounds = false
        for choice in AppSettings.polishModels where modelFolder(choice.id) != nil { settings.markPolishModelDownloaded(choice.id) }
        model.models.speech = .ready
        // Its recordings stay, so that voices can be told apart again.
        settings.meetingAudioRetention = .forever
        if !has("--empty") { PracticeData.fill(model) }
        // As at the first launch of 0.3.0, into the folder of this run.
        model.backups.keepOlderHistory()
        model.models.boost = .ready
        model.models.boostedTerms = model.store.terms.count
        if !has("--no-model"), modelFolder(settings.polishModelID) != nil { Task { await model.loadPolishModel() } }
        // `kill` quits it the normal way, so the folder goes away then too.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        quitSignal = source
        PracticeDriver.start()
        DashboardWindow.shared.show(behind: true)
        if has("--meeting") {
            DashboardWindow.shared.navigation.tab = .meetings
            model.meetings.start(title: "Summer party", people: "")
        }
    }

    @MainActor private static var quitSignal: DispatchSourceSignal?

    static func cleanUp() {
        guard isOn, let root = Paths.overrideRoot else { return }
        try? FileManager.default.removeItem(at: root)
    }
}

/// Everyone and everything in here is made up.
@MainActor
enum PracticeData {
    static let longName = "Maximiliana Featherstonehaugh-Vandenberghe van der Meulen"
    static let longTitle = "Quarterly planning for the greenhouse, the ferry timetable, the harbor crane and everything else nobody had time for in the spring"

    static func fill(_ model: AppModel) {
        let store = model.store
        SelfTest.addTalks(to: store)
        SelfTest.addPeopleMeetings(store)
        SelfTest.longMeeting(store)
        voices(store)
        PracticeMeeting.addShed(to: model)
        longNames(store)
        dictations(store)
        store.saveTerms([
            PracticeMeeting.priya,
            VocabularyTerm(text: "Marek", kind: .person),
            VocabularyTerm(text: longName, kind: .person, note: "a name that does not fit anywhere"),
            VocabularyTerm(text: "Harborline", aliases: ["harbor line"], kind: .company),
            VocabularyTerm(text: "Seedbook", kind: .software),
            VocabularyTerm(text: "pergola", kind: .term),
        ])
        // Their dates were set afterwards: in order, like after a launch.
        try? store.reload()
    }

    private static func add(
        _ store: Store, _ id: String, title: String, daysAgo: Double, names: [String: String] = [:], people: [String],
        lines: [(String, String)], change: (inout Meeting.Details) -> Void = { _ in }
    ) {
        _ = try? store.beginMeeting(id: id, micFile: "none", systemFile: "none")
        for (index, line) in lines.enumerated() {
            let start = Double(index) * 12
            var (segment, words) = VoiceTests.said(line.0 == MeetingSegment.me ? .mic : .system, start, start + 9, line.1, meeting: id)
            segment.speaker = line.0
            store.addSegment(segment)
            store.saveWords(words, for: segment)
        }
        store.updateMeeting(id) {
            $0.createdAt = Date().addingTimeInterval(-daysAgo * 86_400)
            $0.details.title = title
            $0.details.autoTitle = false
            $0.details.people = people
            $0.details.speakerNames = names
            $0.status = .done
            $0.duration = Double(lines.count) * 12
            $0.micFile = nil
            $0.systemFile = nil
            change(&$0.details)
        }
    }

    /// Voices nobody named yet, one that is really two, and two guesses.
    private static func voices(_ store: Store) {
        func heard(_ id: String, _ keys: [String]) -> [String: HeardVoice] {
            Dictionary(uniqueKeysWithValues: keys.enumerated().map { index, key in
                (key, HeardVoice(samples: [
                    VoiceSample(print: VoiceTests.voice(index), seconds: 30, source: .call, meetingID: id, speaker: key)
                ]))
            })
        }
        add(
            store, "practice-voices", title: "Market stall", daysAgo: 0.1, people: ["Ilse", "Bram", "Priya"],
            lines: [
                ("me", "Morning everyone, who is bringing the tables for the market stall?"),
                ("s1", "I can bring two tables, my van is free on Saturday."),
                ("s2", "Then I will bring the awning and the price signs."),
                ("s3", "And the awning needs new poles, I can order them today."),
                ("me", "Thank you. What do we charge for the herb pots?"),
                ("s1", "Four euros each, or three for ten."),
                ("s4", "Three for ten is easier to explain."),
                ("s2", "Fine with me."),
            ]
        ) {
            $0.heard = heard("practice-voices", ["s1", "s2", "s3", "s4"])
            $0.suggestions = [
                "s1": NameSuggestion(name: "Bram", reason: .voice), "s2": NameSuggestion(name: "Ilse", reason: .addressed),
            ]
            $0.notes = """
                ## Summary
                The market stall is on Saturday. Herb pots cost four euros each, or ten for three.

                ## Decisions
                - Herb pots are four euros each, or ten for three.

                ## Action items
                - Me: print the price list
                - Priya: order new poles for the awning
                """
        }
    }

    private static func longNames(_ store: Store) {
        add(
            store, "practice-long", title: longTitle, daysAgo: 1.2, names: ["s1": longName, "s2": "Bo"], people: [longName, "Bo"],
            lines: [
                ("s1", "I will send the seventeen page seating plan for the summer party to everybody who asked for it, and to the three people who did not."),
                ("s2", "Ok."), ("me", "Thanks, both."),
            ]
        ) {
            $0.notes = """
                ## Summary
                The seating plan is ready.

                ## Action items
                - \(longName): send the seventeen page seating plan for the summer party to everybody who asked for it, and to the three people who did not
                - Bo: nothing
                """
        }
    }

    private static func dictations(_ store: Store) {
        for (index, text) in [
            ("um remind me to book the ferry before friday", "Remind me to book the ferry before Friday."),
            ("tell priya the greenhouse roof is uh two thousand", "Tell Priya the greenhouse roof is two thousand."),
            ("the pergola needs a second coat of paint", "The pergola needs a second coat of paint."),
        ].enumerated() {
            let id = "practice-dictation-\(index)"
            _ = try? store.beginRecording(id: id, targetApp: "Mail", audioFile: "none")
            store.update(id) {
                $0.rawText = text.0
                $0.cleanText = text.1
                $0.status = .done
                $0.wordCount = text.1.wordCount
                $0.audioFile = nil
            }
        }
    }
}
