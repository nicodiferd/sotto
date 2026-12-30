import Foundation

/// `Sotto --selftest --bench screen-names`: does knowing the names on screen
/// help to hear them, and does it harm other sentences? Made-up names in
/// made-up windows, spoken by the voices of macOS. Nothing here was tuned on:
/// the lists were written once, before the first run.
@MainActor
enum ScreenNamesBench {
    private static let voices = ["Samantha", "Daniel", "Karen", "Moira", "Rishi"]

    /// Names as they stand in a window, each in a line of its own there.
    private static let names = [
        "Thandiwe", "Oleksandr", "Quillon", "Harborline", "Seedbook", "Ilse Brandt", "Marek", "Siobhan", "Kedi", "Kavita Rao",
        "Brightwell", "Tamsin", "Fjordly", "Anselm", "Nkechi", "Loomwright", "Priyanka", "Voss", "Calloway", "Mirela",
    ]
    private static let sentences = [
        "Can you ask %@ about the invoice?", "I will send the plan to %@ tomorrow.", "The meeting with %@ moved to Friday.", "Please add %@ to the list.",
        "We talked to %@ yesterday.",
    ]
    /// Ordinary sentences with words that sound like names on screen.
    private static let ordinary = [
        "The harbor line is closed until next week.", "Bring the seed and the book to the garden.", "It was a bright and well lit room.",
        "Mark called about the van this morning.", "She read the voice message twice.", "We need a loom and a right angle ruler.",
        "The calla lilies are on the way.", "He took some sin tax money out.", "The third one is ready to go.", "I like the steady pace of this work.",
        "Else we can wait until Monday.", "Put the old lamp in the box.", "The coffee was cold when it arrived.", "They will move the table to the hall.",
        "Can you check the numbers again?", "The train leaves at half past nine.", "We should paint the fence in the spring.", "My sister wrote a long letter.",
        "The quill on the desk is broken.", "Let us meet at the market.",
    ]

    private static func spoken(_ text: String, _ voice: String) throws -> [Float] {
        let folder = DictationBench.root.appendingPathComponent("screen-names", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(voice)-\(VocabularyText.key(text).prefix(60)).wav")
        if !FileManager.default.fileExists(atPath: file.path) {
            let say = Process()
            say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            say.arguments = ["-v", voice, "-o", file.path, "--data-format=LEI16@16000", text]
            try say.run()
            say.waitUntilExit()
        }
        return try VoiceEvaluation.audio(file)
    }

    /// A second set, written once after the rule for plain words was made and
    /// before it was first run: names made of two plain words, each in a
    /// sentence that means the words and in one that means the name.
    private static let pairs: [(name: String, words: String, named: String)] = [
        ("Copperfield", "They found a copper field behind the old mine.", "Can you ask Copperfield about the invoice?"),
        ("Riverstone", "She picked up a river stone and threw it back.", "The meeting with Riverstone moved to Friday."),
        ("Bluepeak", "The chart has a blue peak in the middle.", "I will send the plan to Bluepeak tomorrow."),
        ("Fieldnote", "He wrote a field note about the birds.", "Please open the ticket in Fieldnote."),
        ("Silverlake", "We walked around the silver lake at night.", "We talked to Silverlake yesterday."),
        ("Stonegate", "The old stone gate needs repair.", "Stonegate sent us the new contract."),
        ("Brightpath", "A bright path leads through the forest.", "Please add Brightpath to the list."),
        ("Goldleaf", "The frame is covered in gold leaf.", "Is Goldleaf coming to the call today?"),
        ("Northbridge", "The north bridge is closed for traffic.", "Northbridge has not paid the invoice yet."),
        ("Papertrail", "There is no paper trail for this payment.", "Check the logs in Papertrail please."),
    ]

    /// `--with-model` loads the cleanup model, which then answers the questions about meaning.
    static func run(_ model: AppModel) async -> Int32 {
        let window = names.map { "Message from \($0) about the plan for next week." }
        let found = ScreenNames.pick(near: [], window: window)
        let second = ScreenNames.pick(near: [], window: pairs.map { "Message from \($0.name) about the plan for next week." } + window.prefix(10))
        VoiceEvaluation.say("picked from the windows: \(found.count) and \(second.count), missing \((names.filter { name in !found.contains { $0.contains(name) } }) + pairs.map(\.name).filter { !second.contains($0) })")
        let withModel = CommandLine.arguments.contains("--with-model")
        if withModel {
            model.settings.cleanupEnabled = true
            await model.loadPolishModel()
            guard model.models.polish == .ready else { return 1 }
        }
        do {
            let speech = try await DictationBench.Listener(["ultra"]).loaded()
            let tools = DictationTools(store: model.store, settings: model.settings, models: model.models, transcriber: speech, cleaner: model.cleaner)
            var questions = 0
            var waits: [Double] = []
            // The way of a dictation, questions included.
            func hear(_ samples: [Float], _ screen: [String]) async throws -> String {
                var heard = try await speech.hear(samples, names: NameFinder(terms: [], extra: screen))
                let start = Date()
                if let asked = await HearStep.settle(&heard, tools).asked {
                    questions += asked
                    waits.append(Date().timeIntervalSince(start) * 1_000)
                }
                return heard.text
            }
            func plain(_ text: String) -> [String] { text.split(separator: " ").map(String.init) }

            func named(_ list: [(String, String, String)], _ screen: [String]) async throws -> String {
                var (without, with, gained, lost, clips) = (0, 0, 0, 0, 0)
                for (name, text, voice) in list {
                    let samples = try spoken(text, voice)
                    let a = try await hear(samples, []).lowercased().contains(name.lowercased())
                    let b = try await hear(samples, screen).lowercased().contains(name.lowercased())
                    clips += 1
                    without += a ? 1 : 0
                    with += b ? 1 : 0
                    gained += b && !a ? 1 : 0
                    lost += a && !b ? 1 : 0
                }
                return "\(without) of \(clips) without, \(with) with the names on screen (\(gained) gained, \(lost) lost)"
            }
            func ordinary(_ list: [(String, String)], _ screen: [String]) async throws -> String {
                var (words, changed, clips) = (0, 0, 0)
                var examples: [String] = []
                for (text, voice) in list {
                    let samples = try spoken(text, voice)
                    let (a, b) = (plain(try await hear(samples, [])), plain(try await hear(samples, screen)))
                    let difference = b.difference(from: a).removals.count
                    words += a.count
                    changed += difference
                    if difference > 0 {
                        clips += 1
                        examples.append("\n  \(a.joined(separator: " ")) -> \(b.joined(separator: " "))")
                    }
                }
                return "\(changed) of \(words) words, in \(clips) of \(list.count) clips" + examples.prefix(12).joined()
            }

            let first = names.enumerated().flatMap { index, name in
                (0..<3).map { (name, String(format: sentences[(index + $0) % sentences.count], name), voices[(index + $0 * 2) % voices.count]) }
            }
            let everyday = Self.ordinary.enumerated().flatMap { index, text in (0..<3).map { (text, voices[(index + $0 * 2) % voices.count]) } }
            let pairNames = pairs.enumerated().flatMap { index, one in (0..<3).map { (one.name, one.named, voices[(index + $0 * 2) % voices.count]) } }
            let pairWords = pairs.enumerated().flatMap { index, one in (0..<3).map { (one.words, voices[(index + $0 * 2) % voices.count]) } }
            VoiceEvaluation.say(withModel ? "with the cleanup model" : "without the cleanup model")
            VoiceEvaluation.say("names right: " + (try await named(first, found)))
            VoiceEvaluation.say("ordinary words changed: " + (try await ordinary(everyday, found)))
            VoiceEvaluation.say("second set, names right: " + (try await named(pairNames, second)))
            VoiceEvaluation.say("second set, ordinary words changed: " + (try await ordinary(pairWords, second)))
            waits.sort()
            VoiceEvaluation.say("questions: \(questions)" + (waits.isEmpty ? "" : String(format: ", %.0f ms median, %.0f ms slowest", waits[waits.count / 2], waits.last!)))
        } catch {
            VoiceEvaluation.say("\(error)")
            return 1
        }
        return 0
    }
}
