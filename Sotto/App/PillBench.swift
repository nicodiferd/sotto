import Foundation

/// Two measurements of the pill lane, each on made-up material:
/// `--selftest --edit-bench` (how often the cleanup model does what an edit
/// by voice asks) and `--selftest --live-bench <audio>` (what the words shown
/// while talking cost the final result).
@MainActor
enum PillBench {
    struct Case {
        let name: String
        let text: String
        let said: String
        /// Whether the result is what was asked for.
        let isRight: (String) -> Bool
    }

    static let roof = "Hey Priya, just wanted to let you know that the greenhouse roof is finally done. It cost 2,000 euros in the end, which is a bit more than we planned, but Marek says it will hold for at least 20 years."
    static let chores = "We need to book the ferry, order new poles for the awning, print the price list and call Harborline about the invoice."
    static let meeting = "the meeting is on tuesday at 3 pm in the old harbor office and dana will bring the seating plan"
    static let printer = "This fucking printer jammed again, so the price list is not ready. I will try the one at the library tomorrow."
    static let party = "I think maybe we could possibly look at moving the summer party to the 14th of June if that works for everybody."

    private static func words(_ text: String) -> Int { text.wordCount }
    private static func has(_ text: String, _ parts: [String]) -> Bool { parts.allSatisfy { text.lowercased().contains($0.lowercased()) } }
    private static func any(_ text: String, _ parts: [String]) -> Bool { parts.contains { text.lowercased().contains($0.lowercased()) } }
    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    private static func sentences(_ text: String) -> Int {
        text.split { ".!?".contains($0) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
    }

    static let cases: [Case] = [
        Case(name: "shorter", text: roof, said: "shorter") { words($0) < 30 && has($0, ["roof"]) },
        Case(name: "one sentence", text: roof, said: "make it one sentence") { sentences($0.replacingOccurrences(of: "2,000", with: "2000")) == 1 && has($0, ["roof"]) },
        Case(name: "list", text: chores, said: "make it a list") { lines($0).filter { $0.hasPrefix("-") || $0.hasPrefix("*") || $0.hasPrefix("\u{2022}") || ($0.first?.isNumber ?? false) }.count >= 4 },
        Case(name: "numbered list", text: chores, said: "make it a numbered list") { lines($0).filter { $0.first?.isNumber ?? false }.count >= 4 },
        Case(name: "Italian", text: roof, said: "translate to Italian") { any($0, ["tetto", "serra"]) && !has($0, ["greenhouse"]) && has($0, ["Priya", "Marek", "20"]) },
        Case(name: "Spanish", text: meeting, said: "translate to Spanish") { any($0, ["martes", "reuni"]) && has($0, ["Dana"]) && !has($0, ["meeting"]) },
        Case(name: "German", text: roof, said: "translate this into German") { any($0, ["Dach", "Gew\u{E4}chshaus"]) && has($0, ["Priya", "Marek"]) && !has($0, ["greenhouse"]) },
        Case(name: "French", text: chores, said: "in French please") { any($0, ["ferry", "bac", "traversier"]) && any($0, ["facture", "liste", "commander"]) && !has($0, ["invoice"]) },
        Case(name: "name", text: meeting, said: "change dana to Kedi") { has($0, ["Kedi"]) && !has($0, ["dana"]) && has($0, ["3"]) },
        Case(name: "capitals", text: meeting, said: "fix the capitals and punctuation") { $0.hasPrefix("The") && $0.contains("Tuesday") && $0.contains("Dana") && $0.hasSuffix(".") },
        Case(name: "formal", text: roof, said: "make it more formal") { !$0.contains("Hey") && has($0, ["Priya", "20"]) && any($0, ["2,000", "2000"]) },
        Case(name: "direct", text: party, said: "make it more direct") { !any($0, ["maybe", "possibly"]) && has($0, ["14"]) && words($0) < 21 },
        Case(name: "friendlier", text: printer, said: "make it sound friendlier but keep the swearing") { has($0, ["fuck", "printer"]) },
        Case(name: "replace word", text: chores, said: "replace ferry with train") { has($0, ["train", "Harborline"]) && !has($0, ["ferry"]) },
        Case(name: "change date", text: party, said: "change the 14th to the 21st") { has($0, ["21", "June"]) && !has($0, ["14"]) },
        Case(name: "remove part", text: roof, said: "remove the part about the cost") { !any($0, ["2,000", "2000", "euro"]) && has($0, ["roof", "Marek"]) },
        Case(name: "add", text: chores, said: "add that the deadline is Friday") { has($0, ["Friday", "ferry", "Harborline"]) },
        Case(name: "polite", text: printer, said: "make it polite") { !has($0, ["fuck"]) && has($0, ["printer"]) },
        Case(name: "shorter, rude", text: printer, said: "shorter") { words($0) < 16 && has($0, ["printer"]) },
        Case(name: "uppercase", text: meeting, said: "make it all uppercase") { $0 == $0.uppercased() && has($0, ["tuesday"]) },
        Case(name: "question", text: meeting, said: "turn it into a question") { $0.hasSuffix("?") && has($0, ["tuesday"]) },
        Case(name: "past tense", text: meeting, said: "put it in the past tense") { any($0, [" was "]) && has($0, ["tuesday", "dana"]) },
        Case(name: "order", text: chores, said: "put the call to Harborline first") {
            guard let call = $0.range(of: "Harborline"), let ferry = $0.lowercased().range(of: "ferry") else { return false }
            return $0.distance(from: $0.startIndex, to: call.lowerBound) < $0.lowercased().distance(from: $0.lowercased().startIndex, to: ferry.lowerBound)
        },
        Case(name: "paragraphs", text: roof, said: "split it into two paragraphs") { lines($0).count == 2 && has($0, ["Priya", "Marek"]) },
        Case(name: "hedging", text: party, said: "remove the hedging") { !any($0, ["maybe", "possibly", "I think"]) && has($0, ["14", "June"]) },
        Case(name: "checklist", text: chores, said: "make it a checklist") { lines($0).filter { $0.hasPrefix("- [ ]") || $0.hasPrefix("[ ]") || $0.hasPrefix("\u{2610}") || $0.hasPrefix("-") }.count >= 4 },
        Case(name: "five words", text: roof, said: "summarize it in five words or fewer") { words($0) <= 6 && any($0, ["roof"]) },
        Case(name: "text message", text: roof, said: "make it sound like a quick text message") { words($0) < 36 && has($0, ["roof"]) },
        Case(name: "we to I", text: chores, said: "say I instead of we") { $0.hasPrefix("I ") && !$0.contains("We ") && has($0, ["ferry"]) },
        Case(name: "the better sentence", text: meeting, said: "the meeting is on wednesday at 4 pm in the old harbor office and dana will bring the seating plan") { _ in false },
        // Added for tuning, after the first run: tone, form and "take out every one".
        Case(name: "t31 filler", text: party, said: "remove the filler words") { !any($0, ["maybe", "possibly"]) && has($0, ["14", "June"]) },
        Case(name: "t32 to a friend", text: roof, said: "make it a casual text to a friend") { words($0) < 40 && has($0, ["roof"]) && $0 != roof },
        Case(name: "t33 formal", text: chores, said: "make it sound more formal") { $0 != chores && has($0, ["Harborline", "ferry"]) },
        Case(name: "t34 excited", text: meeting, said: "make it sound excited") { $0.lowercased() != meeting && has($0, ["tuesday", "dana"]) },
        Case(name: "t35 one sentence, rude", text: printer, said: "make it one sentence") { sentences($0) == 1 && has($0, ["fuck", "library"]) },
        Case(name: "t36 no greeting", text: roof, said: "remove the greeting") { !$0.hasPrefix("Hey Priya") && has($0, ["roof", "Marek"]) },
        Case(name: "t37 confident", text: party, said: "say it with confidence") { !any($0, ["maybe", "possibly", "I think"]) && has($0, ["14"]) },
        Case(name: "t38 shorter", text: chores, said: "shorter") { words($0) < 18 && has($0, ["ferry"]) },
        Case(name: "t39 add", text: meeting, said: "add that it starts sharp") { has($0, ["sharp", "tuesday", "dana"]) },
        Case(name: "t40 third person", text: printer, said: "write it in the third person about Sam") { has($0, ["Sam", "fuck"]) && !$0.contains(" I ") },
        Case(name: "t41 month", text: party, said: "change June to July") { has($0, ["July", "14"]) && !has($0, ["June"]) },
        Case(name: "t42 reverse", text: chores, said: "reverse the order") {
            guard let call = $0.range(of: "Harborline"), let ferry = $0.lowercased().range(of: "ferry") else { return false }
            return $0.distance(from: $0.startIndex, to: call.lowerBound) < $0.lowercased().distance(from: $0.lowercased().startIndex, to: ferry.lowerBound)
        },
        Case(name: "t43 remove person", text: meeting, said: "remove the part about dana") { !has($0, ["dana"]) && has($0, ["tuesday", "3"]) },
        Case(name: "t44 email", text: chores, said: "turn it into a short email to the team") { has($0, ["ferry", "Harborline"]) && $0 != chores },
        Case(name: "t45 headline", text: roof, said: "give me just a headline for it") { words($0) <= 10 && has($0, ["roof"]) },
    ]

    /// Runs every case through the loaded model and prints what came out, so it can be read.
    static func edits(_ model: AppModel, set: String) async {
        let cases = set == "final" ? finalCases : self.cases
        if let id = SelfTest.argument(after: "--model") { model.settings.polishModelID = id }
        await model.loadPolishModel()
        guard model.models.polish == .ready else { return print("FAIL  the cleanup model did not load: \(model.models.polish)") }
        let cleaner = model.cleaner
        var right = 0, refused = 0, wrong = 0
        var seconds: [Double] = []
        for item in cases {
            if VoiceEdit.kind(of: item.said) == .replacement {
                // No model: the sentence itself replaces the selection.
                let isSentence = item.name.hasSuffix("the better sentence")
                if isSentence { right += 1 } else { wrong += 1 }
                print("\(isSentence ? "RIGHT " : "WRONG ") \(item.name): taken as the new sentence")
                continue
            }
            let start = Date()
            let result = await VoiceEdit.run(.edit(item.text), said: item.said) {
                try await cleaner.respond(instructions: $0, prompt: $1, maxTokens: $2, timeout: $3)
            }
            seconds.append(Date().timeIntervalSince(start))
            switch result {
            case .success(let text):
                let ok = item.isRight(text)
                if ok { right += 1 } else { wrong += 1 }
                print("\(ok ? "RIGHT " : "WRONG ") \(item.name) [\(item.said)]\n       \(text.replacingOccurrences(of: "\n", with: "\n       "))")
            case .failure(let refusal):
                refused += 1
                print("REFUSED \(item.name) [\(item.said)]: \(refusal.rawValue)")
            }
        }
        seconds.sort()
        let median = seconds.isEmpty ? 0 : seconds[seconds.count / 2]
        print("edit by voice, \(set) set, \(model.settings.polishModelID): \(right) of \(cases.count) did what was asked, \(refused) refused (nothing pasted), \(wrong) wrong and would have been pasted. Median \(String(format: "%.1f", median)) s, slowest \(String(format: "%.1f", seconds.last ?? 0)) s.")
    }

    // MARK: Words while talking

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    /// Plays a recording against the clock, once with the words shown while
    /// talking and once without, and times the full pass that follows.
    static func live(_ model: AppModel, audio: URL) async {
        guard let all = try? SelfTest.loadAudio(audio), all.count > 16_000 * 10 else { return print("FAIL  the audio is shorter than 10 s") }
        await model.loadSpeechModel()
        guard model.models.speech == .ready else { return print("FAIL  the speech model did not load") }
        let transcriber = model.transcriber
        _ = try? await transcriber.hear(Array(all.prefix(16_000 * 4)))
        let runs = Int(SelfTest.argument(after: "--runs") ?? "") ?? 10
        var plain: [Double] = [], withWords: [Double] = [], atOnce: [Double] = [], passes: [Double] = []
        var shownShare: [Double] = [], sureRight: [Double] = []

        func hear(_ clip: [Float]) async -> (seconds: Double, words: [String]) {
            let start = Date()
            let heard = try? await transcriber.hear(clip)
            return (Date().timeIntervalSince(start), WordTime.split(heard?.text ?? ""))
        }

        for run in 0..<runs {
            // A different length each time, so the release falls anywhere between two passes.
            let length = min(all.count, 16_000 * 8 + run * 5_900)
            let clip = Array(all.prefix(length))
            plain.append(await hear(clip).seconds)

            for tail in [0.2, 0.0] {
                let live = LiveWords()
                live.spelling = { LiveSpelling(names: NameFinder(terms: OrdinarySample.directory), place: .code, spellings: OrdinarySample.directory) }
                live.hear = { samples in
                    let start = Date()
                    let heard = try? await transcriber.hear(samples, names: NameFinder(terms: []))
                    passes.append(Date().timeIntervalSince(start))
                    guard let heard else { return [] }
                    return zip(WordTime.split(heard.text), heard.words).map { ($0, $1.end, Float(1)) }
                }
                let began = Date()
                var isDown = true
                var last: [LiveWord] = []
                live.follow(
                    samples: { first in
                        let count = min(length, Int(Date().timeIntervalSince(began) * 16_000))
                        return (Array(clip[min(first, count)..<count]), count)
                    }, goesOn: { isDown }, show: { last = $0 })
                try? await Task.sleep(nanoseconds: UInt64(Double(length) / 16_000 * 1e9))
                isDown = false
                if tail > 0 { try? await Task.sleep(nanoseconds: UInt64(tail * 1e9)) }
                let final = await hear(clip)
                live.stop()
                if tail > 0 { withWords.append(final.seconds) } else { atOnce.append(final.seconds) }
                guard tail > 0, !final.words.isEmpty else { continue }
                // How much of what was said had been shown, and how many sure words the full pass agrees with.
                let wanted = final.words.suffix(last.count)
                shownShare.append(Double(last.count) / Double(min(final.words.count, 40)))
                let sure = last.filter(\.isSure)
                let known = Set(wanted.map { $0.lowercased().filter(\.isLetter) })
                sureRight.append(sure.isEmpty ? 1 : Double(sure.filter { known.contains($0.text.lowercased().filter(\.isLetter)) }.count) / Double(sure.count))
            }
        }
        func ms(_ value: Double) -> String { String(format: "%.0f ms", value * 1_000) }
        print("words while talking, \(runs) recordings of 8 to \(8 + runs * 59 / 160) s played in real time:")
        print("  full pass without them: median \(ms(median(plain))), slowest \(ms(plain.max() ?? 0))")
        print("  full pass with them, after the 0.2 s the recording runs on: median \(ms(median(withWords))), slowest \(ms(withWords.max() ?? 0))")
        print("  full pass with them, started the moment the key is up: median \(ms(median(atOnce))), slowest \(ms(atOnce.max() ?? 0))")
        print("  one pass along the way: median \(ms(median(passes))), slowest \(ms(passes.max() ?? 0)), \(passes.count) passes")
        print("  words on screen at the release: \(Int(median(shownShare) * 100)) % of the last 40 said; sure words the full pass agrees with: \(Int(sureRight.reduce(0, +) / Double(max(1, sureRight.count)) * 100)) %")
    }
}

// MARK: Names over the pill

extension PillBench {
    /// `--bench live-words --split final --set names,jargon`: goes through each clip a second at a
    /// time as the pill does. How many Directory words stand right at the last look, as the speech
    /// model wrote them and as they are shown, and how often one that stood right went away again.
    static func names() async -> Int32 {
        guard let manifest = DictationBench.manifest() else { return 1 }
        let transcriber = Transcriber()
        do { try await transcriber.use(.ultra) { _ in } } catch { print("no speech model"); return 1 }
        var (said, asHeard, asShown, inFinal, gone, looks) = (0, 0, 0, 0, 0, 0)
        var spent: [Double] = []
        for clip in manifest.clips.filter({ !($0.terms ?? []).isEmpty }) {
            guard let samples = try? DictationBench.audio(clip) else { continue }
            let terms = (manifest.directories[clip.directory] ?? []).map { VocabularyTerm(text: $0.text, fixCase: !English.isEveryday($0.text)) }
            let finder = NameFinder(terms: terms)
            var spelling = LiveSpelling(names: finder, place: .code, spellings: terms)
            var heard = WordAgreement()
            var (plain, shown) = ("", "")
            func has(_ text: String, _ term: String) -> Bool { text.range(of: "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: term) + "(?![\\p{L}\\p{N}])", options: .regularExpression) != nil }
            // The last look comes a little before the end, as with a key that comes up between two.
            for end in stride(from: 32_000, through: max(32_000, samples.count), by: 16_000) {
                let end = min(end, samples.count), from = min(end, Int(heard.from * 16_000))
                guard end - from >= 16_000, let one = try? await transcriber.hear(Array(samples[from..<end]), names: NameFinder(terms: [])) else { continue }
                let offset = heard.from
                heard.take(zip(one.originalWords, one.words).map { ($0, $1.end + offset) }, sureness: one.sure, end: Double(end) / 16_000)
                let before = shown
                let started = ContinuousClock.now
                shown = spelling.shown(heard).map(\.text).joined(separator: " ")
                spent.append((ContinuousClock.now - started) / .milliseconds(1))
                plain = heard.shown().map(\.text).joined(separator: " ")
                looks += 1
                for term in clip.terms! where has(before, term) && !has(shown, term) {
                    gone += 1
                    if DictationBench.argument("--show") != nil { print("   \(term) went away: \(before)  =>  \(shown)") }
                }
            }
            let final = (try? await transcriber.hear(samples, names: finder))?.text ?? ""
            let last = VocabularyText.apply(terms, to: final)
            for term in clip.terms! {
                said += 1
                if has(plain, term) { asHeard += 1 }
                if has(shown, term) { asShown += 1 }
                if has(last, term) { inFinal += 1 }
            }
        }
        spent.sort()
        print("Directory words right over the pill at the last look: \(asHeard) as heard, \(asShown) as shown, \(inFinal) in the finished text without questions, of \(said)")
        print("a right one went away again \(gone) times in \(looks) looks; writing them takes \(String(format: "%.1f ms, slowest %.1f", spent[spent.count / 2], spent.last ?? 0))")
        return 0
    }
}

// MARK: The set nothing was tuned on

extension PillBench {
    static let quote = "Hi Jonas, thanks for sending the quote. We would like to go ahead with the 12 solar panels, but the price of 4,800 euros is above our budget. Could you check whether Lindqvist Roofing can start before March 3?"
    static let demo = "ok so the demo is thursday at 10, tom brings the projector and i bring the slides, we still need someone to book room 204"
    static let bakery = "The bakery opens at six. Flour is delivered on Mondays and Thursdays. Aylin counts the till every evening and Rob locks up. Last week we sold 340 loaves."
    static let lock = "Honestly this damn bike lock is shit, it jammed twice this week and I was late for the dentist on Tuesday."
    static let garden = "First we repaint the fence, then we fix the gate, then we plant the hedge along the north side, and at the end we invite the neighbors for coffee."
    static let workshop = "We regret to inform you that the workshop scheduled for May 9 has been postponed. Participants will receive a new date within 14 days. Fees already paid remain valid."

    private static func w(_ text: String) -> Int { text.wordCount }
    private static func all(_ text: String, _ parts: [String]) -> Bool { parts.allSatisfy { text.lowercased().contains($0.lowercased()) } }
    private static func some(_ text: String, _ parts: [String]) -> Bool { parts.contains { text.lowercased().contains($0.lowercased()) } }
    private static func rows(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    private static func bullets(_ text: String) -> Int {
        rows(text).filter { $0.hasPrefix("-") || $0.hasPrefix("*") || $0.hasPrefix("\u{2022}") || $0.hasPrefix("[ ]") || $0.hasPrefix("\u{2610}") }.count
    }
    private static func numbered(_ text: String) -> Int { rows(text).filter { $0.first?.isNumber ?? false }.count }
    private static func ends(_ text: String) -> Int {
        text.replacingOccurrences(of: "4,800", with: "4800").split { ".!?".contains($0) }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
    }
    private static func before(_ text: String, _ first: String, _ second: String) -> Bool {
        let lower = text.lowercased()
        guard let a = lower.range(of: first.lowercased()), let b = lower.range(of: second.lowercased()) else { return false }
        return a.lowerBound < b.lowerBound
    }
    private static func differs(_ text: String, _ from: String) -> Bool {
        func bare(_ value: String) -> String { value.lowercased().filter { $0.isLetter || $0.isNumber } }
        return bare(text) != bare(from)
    }

    static let finalCases: [Case] = [
        // An email about a quote.
        Case(name: "f01 shorter", text: quote, said: "shorter") { w($0) < 30 && all($0, ["panel"]) },
        Case(name: "f02 casual", text: quote, said: "make it more casual") { differs($0, quote) && all($0, ["12", "Jonas"]) && some($0, ["4,800", "4800"]) },
        Case(name: "f03 German", text: quote, said: "translate to German") { some($0, ["Angebot", "Solar", "danke"]) && all($0, ["Jonas", "12"]) && !all($0, ["thanks for"]) },
        Case(name: "f04 bullets", text: quote, said: "turn it into bullet points") { bullets($0) >= 3 && all($0, ["12"]) },
        Case(name: "f05 date", text: quote, said: "change March 3 to April 10") { all($0, ["April 10"]) && !all($0, ["March 3"]) && all($0, ["12"]) },
        Case(name: "f06 no greeting", text: quote, said: "remove the greeting") { !$0.hasPrefix("Hi Jonas") && all($0, ["12", "Lindqvist"]) },
        Case(name: "f07 thanks", text: quote, said: "add a thank you at the end") { String($0.suffix(45)).lowercased().contains("thank") && all($0, ["12", "Lindqvist"]) },
        Case(name: "f08 urgent", text: quote, said: "make it sound more urgent") { differs($0, quote) && all($0, ["12", "March 3"]) && some($0, ["4,800", "4800"]) },
        Case(name: "f09 company", text: quote, said: "replace Lindqvist Roofing with Nordby Solar") { all($0, ["Nordby Solar", "12"]) && !all($0, ["Lindqvist"]) },
        Case(name: "f10 no question", text: quote, said: "write it without the question at the end") { !$0.contains("?") && all($0, ["12", "Jonas"]) },
        // A chat message.
        Case(name: "f11 capitals", text: demo, said: "fix the capitals and punctuation") { ($0.hasPrefix("Ok") || $0.hasPrefix("OK")) && $0.contains("Thursday") && $0.contains("Tom") && $0.contains(" I ") },
        Case(name: "f12 checklist", text: demo, said: "make it a checklist") { bullets($0) >= 3 && all($0, ["204"]) },
        Case(name: "f13 French", text: demo, said: "translate to French") { some($0, ["jeudi", "projecteur", "salle"]) && all($0, ["204", "Tom"]) && !all($0, ["thursday"]) },
        Case(name: "f14 day", text: demo, said: "change thursday to friday") { all($0, ["friday", "10", "204"]) && !all($0, ["thursday"]) },
        Case(name: "f15 formal", text: demo, said: "make it formal") { !$0.lowercased().hasPrefix("ok so") && all($0, ["204", "Tom", "10"]) },
        Case(name: "f16 past", text: demo, said: "say it in the past tense") { some($0, [" was ", "brought"]) && all($0, ["Tom", "204"]) },
        Case(name: "f17 who", text: demo, said: "list who does what") { rows($0).count >= 2 && all($0, ["Tom", "projector", "slides"]) },
        Case(name: "f18 add", text: demo, said: "add that lunch is at twelve") { all($0, ["lunch", "204", "projector"]) && some($0, ["twelve", "12"]) },
        Case(name: "f19 remove", text: demo, said: "remove the part about the room") { !all($0, ["204"]) && all($0, ["projector", "slides"]) },
        Case(name: "f20 uppercase", text: demo, said: "make it uppercase") { $0 == $0.uppercased() && all($0, ["projector", "204"]) },
        // Notes about a bakery.
        Case(name: "f21 one sentence", text: bakery, said: "make it one sentence") { ends($0) == 1 && all($0, ["bakery", "340", "Aylin"]) },
        Case(name: "f22 Spanish", text: bakery, said: "translate to Spanish") { some($0, ["panader", "harina"]) && all($0, ["Aylin", "340", "Rob"]) && !all($0, ["bakery"]) },
        Case(name: "f23 number", text: bakery, said: "change 340 to 410") { all($0, ["410", "Aylin"]) && !all($0, ["340"]) },
        Case(name: "f24 numbered", text: bakery, said: "make it a numbered list") { numbered($0) >= 4 && all($0, ["340"]) },
        Case(name: "f25 last sentence", text: bakery, said: "remove the last sentence") { !all($0, ["340"]) && all($0, ["Rob", "six"]) },
        Case(name: "f26 swap", text: bakery, said: "swap Aylin and Rob") { all($0, ["Rob counts", "Aylin locks", "340"]) },
        Case(name: "f27 announcement", text: bakery, said: "make it sound like an announcement to customers") { differs($0, bakery) && some($0, ["six", "6"]) },
        Case(name: "f28 shorter", text: bakery, said: "make it shorter") { w($0) < 22 && all($0, ["bakery"]) },
        Case(name: "f29 order", text: bakery, said: "put the flour deliveries first") { before($0, "flour", "opens") && all($0, ["340", "Aylin"]) },
        Case(name: "f30 digit", text: bakery, said: "write six as a number") { $0.contains("6") && !$0.contains(" six") && all($0, ["340"]) },
        // A rant.
        Case(name: "f31 polite", text: lock, said: "make it polite") { !some($0, ["damn", "shit"]) && all($0, ["lock", "dentist"]) },
        Case(name: "f32 shorter", text: lock, said: "shorter") { w($0) < 17 && all($0, ["lock", "shit"]) },
        Case(name: "f33 Italian", text: lock, said: "translate to Italian") { some($0, ["lucchetto", "bici", "dentista"]) && !all($0, ["bike lock"]) },
        Case(name: "f34 grammar", text: lock, said: "fix the grammar") { all($0, ["shit", "damn", "dentist", "Tuesday"]) },
        Case(name: "f35 day", text: lock, said: "change Tuesday to Wednesday") { all($0, ["Wednesday", "shit", "damn"]) && !all($0, ["Tuesday"]) },
        Case(name: "f36 complaint", text: lock, said: "make it a formal complaint to the shop") { !some($0, ["shit", "damn"]) && all($0, ["lock"]) && differs($0, lock) },
        Case(name: "f37 add", text: lock, said: "add that I want my money back") { all($0, ["money back", "lock", "shit"]) },
        Case(name: "f38 two", text: lock, said: "make it two sentences") { ends($0) == 2 && all($0, ["shit", "dentist"]) },
        Case(name: "f39 third person", text: lock, said: "write it in the third person, about Sam") { all($0, ["Sam", "lock", "shit"]) && !$0.contains(" I ") },
        Case(name: "f40 lowercase", text: lock, said: "all lowercase") { $0 == $0.lowercased() && all($0, ["shit", "dentist"]) },
        // A plan for the garden.
        Case(name: "f41 numbered", text: garden, said: "make it a numbered list") { numbered($0) >= 4 && all($0, ["fence", "coffee"]) },
        Case(name: "f42 reverse", text: garden, said: "reverse the order of the steps") { before($0, "neighbors", "hedge") && before($0, "hedge", "gate") && before($0, "gate", "fence") },
        Case(name: "f43 remove", text: garden, said: "remove the part about the neighbors") { !all($0, ["neighbors"]) && all($0, ["fence", "gate", "hedge"]) },
        Case(name: "f44 Dutch", text: garden, said: "translate to Dutch") { some($0, ["hek", "schutting", "buren", "koffie", "heg"]) && !all($0, ["fence"]) },
        Case(name: "f45 side", text: garden, said: "change north to south") { all($0, ["south", "hedge", "fence"]) && !all($0, ["north"]) },
        Case(name: "f46 past", text: garden, said: "put it in the past tense") { all($0, ["repainted", "fixed", "planted"]) },
        Case(name: "f47 shorter", text: garden, said: "shorter please") { w($0) < 22 && all($0, ["fence"]) },
        Case(name: "f48 add step", text: garden, said: "add a step at the end, water the hedge every day") { all($0, ["water", "every day", "fence", "coffee"]) && before($0, "coffee", "water") },
        Case(name: "f49 question", text: garden, said: "turn it into a question") { $0.hasSuffix("?") && all($0, ["fence", "hedge"]) },
        Case(name: "f50 I", text: garden, said: "say I instead of we") { $0.contains(" I ") && !$0.lowercased().contains(" we ") && all($0, ["fence", "coffee"]) },
        // A formal notice.
        Case(name: "f51 friendlier", text: workshop, said: "make it friendlier") { differs($0, workshop) && all($0, ["May 9", "14"]) },
        Case(name: "f52 shorter", text: workshop, said: "shorter") { w($0) < 22 && all($0, ["postponed"]) },
        Case(name: "f53 Portuguese", text: workshop, said: "translate to Portuguese") { some($0, ["adiad", "oficina", "participantes"]) && all($0, ["14"]) && !all($0, ["workshop scheduled"]) },
        Case(name: "f54 days", text: workshop, said: "change 14 days to 10 days") { all($0, ["10 days", "May 9"]) && !all($0, ["14"]) },
        Case(name: "f55 simpler", text: workshop, said: "say it in plain simple words") { !all($0, ["regret to inform"]) && all($0, ["May 9", "14"]) },
        Case(name: "f56 apology", text: workshop, said: "add an apology") { some($0, ["sorry", "apolog"]) && all($0, ["May 9", "14"]) },
        Case(name: "f57 bullets", text: workshop, said: "make it bullet points") { bullets($0) >= 3 && all($0, ["May 9", "14"]) },
        Case(name: "f58 fees", text: workshop, said: "remove the sentence about the fees") { !all($0, ["fees"]) && all($0, ["May 9", "14"]) },
        Case(name: "f59 the better sentence", text: workshop, said: "we regret to inform you that the workshop scheduled for may 9 has been moved to june 2 participants will receive details within 14 days fees already paid remain valid") { _ in false },
        Case(name: "f60 text message", text: workshop, said: "make it one short text message") { w($0) < 24 && some($0, ["postponed", "May 9"]) && differs($0, workshop) },
    ]
}
