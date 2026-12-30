import AVFoundation
import Foundation

/// `--selftest --only hearing`. Needs nothing from other sections, and leaves
/// the settings and the store as it found them.
@MainActor
enum HearingTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        forms(check)
        names(check)
        judge(check)
        lastWord(check)
        cutting(check)
        await listeningAhead(model, check)
        await unclear(model, check)
        await steps(model, check)
    }

    // MARK: Spoken forms

    /// What the speech model writes, and what has to come out.
    private static let typed: [(said: String, written: String)] = [
        ("Run git status dash dash short.", "Run git status --short."),
        ("add double dash dry dash run to it", "add --dry-run to it"),
        ("use double-dash strict", "use --strict"),
        ("git commit dash m fix the login", "git commit -m fix the login"),
        ("Docker compose up dash d", "Docker compose up -d"),
        ("open index dot ts", "open index.ts"),
        ("open index.t s and rename it", "open index.ts and rename it"),
        ("it is in source slash components slash button.tsx.", "it is in source/components/button.tsx."),
        ("run test slash claims slash test underscore parser dot pie dash k denial", "run test/claims/test_parser.py -k denial"),
        ("set all caps database underscore URL first", "set DATABASE_URL first"),
        ("open HTTPS colon slash slash admin dot polar gate dot example dot com slash North Star slash SCIM now", "open https://admin.polargate.example.com/northstar/scim now"),
        ("it runs on localhost colon 3000", "it runs on localhost:3000"),
        ("connect to port fifty four thirty two", "connect to port 5432"),
        ("cd dot dot slash api", "cd ../api"),
        ("add dot git ignore", "add .gitignore"),
        ("deploy slash payment dash API with double dash timeout equals 120s", "deploy/payment-api with --timeout=120s"),
        ("call it camel case refund ledger row because it is one", "call it refundLedgerRow because it is one"),
    ]
    private static let everywhere: [(said: String, written: String)] = [
        ("Write to jane dot doe at example dot com.", "Write to jane.doe@example.com."),
        ("send it to J A N E dash DOE at mail.example.org today", "send it to jane-doe@mail.example.org today"),
        ("between 240 to 340 pm", "between 2:40 to 3:40 pm"),
        ("at 9.08 a.m. on Friday", "at 9:08 a.m. on Friday"),
        ("extension two six three nine", "extension 2639"),
        ("Thanks for the update. New paragraph. I'll send it today.", "Thanks for the update.\n\nI'll send it today."),
        ("first buy milk new line then call the bank", "first buy milk\nThen call the bank"),
        ("Hello Sam comma how are you question mark", "Hello Sam, how are you?"),
        ("Hi Sam comma see you tomorrow period", "Hi Sam, see you tomorrow."),
        ("he said open quote no way close quote and left", "he said \"no way\" and left"),
    ]
    /// Ordinary sentences with the same words in them. Nothing may change, in either place.
    private static let ordinary = [
        "They announced a new line of products.", "Add a new line of code there.", "Start a new paragraph after this.",
        "She made a dash for the door.", "We lost in that period.", "The second period of the game was slow.",
        "No one knows where the key is.", "One of these days I will fix it.", "The board is 8 mm thick.",
        "He was in a coma for two weeks.", "Use a semicolon there.", "Press the question mark key.",
        "Count one two three four five.", "The slash commands are in the menu.", "Please double-check the numbers.",
        "Look at example.com for details.", "We need 100 am I right?", "It costs nineteen ninety-nine a month.",
        "He looked at the dot in the middle.", "This is plus or minus fine.", "Colon cancer is serious.",
    ]

    private static func forms(_ check: SafetyTests.Check) {
        var wrong: [String] = []
        for (said, written) in typed where SpokenForms.apply(said, place: .code).text != written {
            wrong.append(SpokenForms.apply(said, place: .code).text)
        }
        check("spoken symbols are typed in a terminal", wrong.isEmpty, wrong.joined(separator: " | "))
        wrong = []
        for place in [SpokenForms.Place.code, .prose] {
            for (said, written) in everywhere where SpokenForms.apply(said, place: place).text != written {
                wrong.append(SpokenForms.apply(said, place: place).text)
            }
        }
        check("addresses, times, line breaks and spoken marks work everywhere", wrong.isEmpty, wrong.joined(separator: " | "))
        wrong = []
        for place in [SpokenForms.Place.code, .prose] {
            for text in ordinary where SpokenForms.apply(text, place: place).text != text { wrong.append(SpokenForms.apply(text, place: place).text) }
        }
        check("ordinary sentences with those words stay as they are", wrong.isEmpty, wrong.joined(separator: " | "))
        let prose = "it went up dash d and the checkout dash timeout was fine"
        check("prose keeps a dash that a terminal would type", SpokenForms.apply(prose, place: .prose).text == prose, "")
        let kept = SpokenForms.apply("run it with double dash dry dash run on index dot ts", place: .code).kept
        check("what was typed out is listed for cleanup", kept == ["--dry-run", "index.ts"], "\(kept)")
        check("nothing said gives nothing", SpokenForms.apply("", place: .code).text.isEmpty && SpokenForms.apply("dash", place: .code).text == "dash", "")
    }

    // MARK: Directory words

    private static func term(_ text: String, note: String = "") -> VocabularyTerm { VocabularyTerm(text: text, note: note) }

    private static func spots(_ text: String, _ terms: [VocabularyTerm], sure: Float = 0.6, extra: [String] = []) -> [NameChooser.Spot] {
        let words = WordTime.split(text)
        return NameChooser.spots(in: words, sure: Array(repeating: sure, count: words.count), finder: NameFinder(terms: terms, extra: extra))
    }

    private static func corrected(_ text: String, _ terms: [VocabularyTerm], sure: Float = 0.6) -> String {
        NameChooser.apply(spots(text, terms, sure: sure).filter { $0.chance >= NameChooser.clear }, to: WordTime.split(text))
    }

    private static func names(_ check: SafetyTests.Check) {
        let terms = ["Kysely", "Vercel Blob", "react-admin", "PyQt5", "Fivetran", "Codex", "Mise", "Zadarma", "OpenAI Python SDK"].map { term($0) }
        check("a name is found by how it sounds", corrected("Rewrite that query in Kiseli, please.", terms) == "Rewrite that query in Kysely, please.",
            corrected("Rewrite that query in Kiseli, please.", terms))
        check("a name in two words is found", corrected("store it with vercell blob instead", terms) == "store it with Vercel Blob instead", "")
        check("a name is written the way the Directory has it", corrected("use React Admin for it", terms) == "use react-admin for it", "")
        check("an ending stays", corrected("Zadharma's prices went up.", terms) == "Zadarma's prices went up.", corrected("Zadharma's prices went up.", terms))
        let plain = ["There are mice in the garden shed.", "Compressed codecs sound worse.", "Five trains were late this morning.", "Open Xcode and check it."]
        let changed = plain.filter { corrected($0, terms, sure: 0.95) != $0 }
        check("ordinary words that sound alike stay", changed.isEmpty, "\(changed)")
        check("a word that is right already is left alone", spots("the OpenAI Python SDK and Kysely's docs", terms).isEmpty, "")
        check("a name does not reach across a sentence", !spots("I like versal. Blob storage is fine.", terms).contains { $0.words.count > 1 }, "")
        let clash = spots("open the versal blob page", terms)
        check("no word is claimed twice", Set(clash.flatMap { Array($0.words) }).count == clash.reduce(0) { $0 + $1.words.count }, "")
        check("names for this one time join in", spots("ask Shivon about it", [], extra: ["Shivonne", "Settings"]).map(\.term.text) == ["Shivonne"], "")
        func near(_ text: String, _ finder: NameFinder) -> [NameChooser.Spot] {
            let words = WordTime.split(text)
            return NameChooser.spots(in: words, sure: Array(repeating: 0.9, count: words.count), finder: finder)
        }
        let talk = ["Claude", "Codex", "Marek"].map { VocabularyTerm(text: $0) }
        let bold = NameFinder(terms: talk, often: ["claude", "codex"])
        let asks = ["ask cloud to fix it", "open codecs"].map { near($0, bold) }
        check("an ordinary word that sounds like a name the owner says all the time is asked about",
            asks.map { $0.map(\.term.text) } == [["Claude"], ["Codex"]] && asks.allSatisfy { $0.allSatisfy { $0.isBold && $0.isPlain && $0.chance < NameChooser.clear } },
            "\(asks.map { $0.map(\.term.text) })")
        check("and nowhere else", near("ask cloud to fix it", NameFinder(terms: talk)).isEmpty, "")
        if let spot = asks[0].first {
            let words = WordTime.split("It is late. Ask cloud to fix it. Then we go.")
            var there = spot
            there.words = 4..<5
            let question = NameJudge.question(there, words: words)
            check("the question shows both versions of that sentence and no other",
                question.contains("A: Ask cloud to fix it.\nB: Ask Claude to fix it.") && !question.contains("late"), question)
            check("and only a clear answer changes the word", !NameJudge.isTerm(spot, lean: 1.5) && NameJudge.isTerm(spot, lean: 1.9), "")
        }
        let screen = NameFinder(terms: [], extra: ["Harborline", "Quillon"])
        check("plain words that sound like a name on screen stay as they were said",
            ["the harbor line is closed", "the harbour line is closed", "the quill on the desk"].allSatisfy { near($0, screen).isEmpty }, "")
        check("a word that is no plain word still becomes the name", near("ask harberline about it", screen).map(\.term.text) == ["Harborline"], "")
        check("the owner's own Directory words are chosen as before",
            near("the harbor line is closed", NameFinder(terms: [VocabularyTerm(text: "Harborline")])).map(\.term.text) == ["Harborline"], "")
        check("plain words on screen do not", NameFinder(terms: [], extra: ["Settings", "New Tab", "ok"]).entries.isEmpty, "")
        check("an empty Directory changes nothing", spots("anything at all", []).isEmpty, "")
        let many = NameFinder(terms: (0..<1_000).map { term("Name\($0)word") })
        check("a Directory of 1,000 words is used in full", many.entries.count == 1_000, "")
        // Counted, not timed: a busy Mac has no part in it.
        let said = WordTime.split("""
            Rewrite the query in Kiseli and store it with vercell blob, then ask Shivon whether the harbor line controller waits for it. \
            I think Zadharma's webhook is broken again, so check the ledger queue and the open AI Python SDK before you deploy it to fly dot io. Thanks, that is all.
            """)
        let spelled = [
            ("it is spelled K, R, A, F, T", "it is spelled KRAFT"), ("spelled K-R-A-F-T, please", "spelled KRAFT, please"), ("The last name is K R A F T.", "The last name is Kraft."),
            ("the ticket is Q, X, V", "the ticket is QXV"), ("Ask Saoirse, S A O I R S E, about it", "Ask Saoirse, Saoirse, about it"), ("spelled K R A F T I think", "spelled KRAFT I think"),
            ("My name is Anna, A N N A.", "My name is Anna, Anna."), ("the code is K. R. A. F. T.", "the code is KRAFT."),
        ]
        let apart = spelled.filter { SpokenForms.apply($0.0, place: .prose).text != $0.1 }.map { SpokenForms.apply($0.0, place: .prose).text }
        check("letters spelled in a row are one word", apart.isEmpty, "\(apart)")
        let lists = [
            "Pick option A, B, C or D.", "the answers are A, C, F and G", "A, B, C, D", "he lives in the U S A now", "it runs on the A P I", "I, I, I think so", "plan B, K, R, T failed",
            "S, S, so what", "grade A B and C", "X, Y, Z", "the L C D screen", "a B C D order",
        ]
        let joined = lists.filter { SpokenForms.apply($0, place: .prose).text != $0 || SpokenForms.apply($0, place: .code).text != $0 }.map { SpokenForms.apply($0, place: .code).text }
        check("letters that count, a choice and abbreviations stay", joined.isEmpty, "\(joined)")
        let crowd = NameFinder(terms: OrdinarySample.directory + terms, extra: OrdinaryBench.madeUpNames(120) + ["Shivonne"])
        let (quick, slow) = (crowd.search(in: said, floor: 0.55), crowd.search(in: said, floor: 0.55, isSieved: false))
        check("leaving out what cannot be a name changes no result", quick.places == slow.places && quick.places.count > 5, "\(quick.places.count) and \(slow.places.count)")
        check("a word said is compared with a fraction of the names", quick.compared * 3 < slow.compared, "\(quick.compared) of \(slow.compared)")
        let letters = ["", "a", "kysely", "kiseli", "vercelblob", "versalblob", String(repeating: "ab", count: 40), String(repeating: "ba", count: 33)].map { Array($0.utf8) }
        check("counting changes by bits is counting them", letters.allSatisfy { a in letters.allSatisfy { SoundAlike.changes(a, $0) == SoundAlike.manyChanges(a, $0) } }, "")
    }

    /// The end of a recording, by the meter.
    private static func lastWord(_ check: SafetyTests.Check) {
        let voice: [Float] = [0.6, 0.7, 0.55, 0.65]
        check("a voice that has stopped ends the recording", LastWord.isOver(voice + [0.1, 0.05]), "")
        check("a word that is still running does not", !LastWord.isOver(voice + [0.1, 0.5]) && !LastWord.isOver(voice), "")
        check("a loud room is told from a voice", LastWord.isOver(voice + [0.3, 0.32]) && !LastWord.isOver([0.3, 0.32, 0.31, 0.3]), "")
        check("silence throughout waits the full time", !LastWord.isOver([0, 0, 0, 0]) && !LastWord.isOver([]), "")
    }

    private static func judge(_ check: SafetyTests.Check) {
        let words = WordTime.split("Run twist again so the project is new.")
        let spot = NameChooser.Spot(words: 1..<2, heard: "twist", term: term("Tuist", note: "generates Xcode projects"), chance: 0.4, text: "Tuist")
        let question = NameJudge.question(spot, words: words)
        check("a question shows the sentence, both readings and the note",
            question.contains("Run [[twist]] again") && question.contains("A: \"twist\"") && question.contains("B: \"Tuist\"") && question.contains("generates Xcode projects"), question)
        let turned = NameJudge.question(spot, words: words, turned: true)
        check("the second time the answers trade places", turned.contains("A: \"Tuist\"") && turned.contains("B: \"twist\""), turned)
        check("a strong lean decides, a weak one leaves what was heard",
            NameJudge.verdict(chance: 0.3, lean: 6) > 0 && NameJudge.verdict(chance: 0.5, lean: 1.8) < 0 && NameJudge.verdict(chance: 0.2, lean: -1) < 0, "")
    }

    // MARK: Meeting stretches

    private static func cutting(_ check: SafetyTests.Check) {
        var random = SearchSample.Random(state: 3)
        func noise(_ seconds: Double, _ gain: Float) -> [Float] {
            (0..<Int(seconds * 16_000)).map { _ in Float.random(in: -1...1, using: &random) * gain }
        }
        func cut(_ samples: [Float], _ cutting: SpeechSegmenter.Cutting, step: Int = .max) -> [SpeechSegmenter.Chunk] {
            var segmenter = SpeechSegmenter(cutting)
            var chunks: [SpeechSegmenter.Chunk] = []
            var at = 0
            while at < samples.count {
                let end = step == .max ? samples.count : min(samples.count, at + step)
                chunks += segmenter.feed(Array(samples[at..<end]))
                at = end
            }
            return chunks + [segmenter.flush()].compactMap { $0 }
        }
        // 40 s without a real pause, with a dip of 0.1 s at 11.5 s.
        let turn = noise(1, 0.0003) + noise(11.5, 0.2) + noise(0.1, 0.01) + noise(28.4, 0.2) + noise(1, 0.0003)
        let short = cut(turn, .close)
        check("no stretch is longer than the model hears at once", short.allSatisfy { $0.samples.count <= 15 * 16_000 } && short.count >= 3, "\(short.map(\.samples.count))")
        check("a long turn is cut where it is quietest", abs((short.first?.end ?? 0) - 12.55) < 0.1, "\(short.first?.end ?? 0)")
        let isWhole = zip(short, short.dropFirst()).allSatisfy { abs($0.end - $1.start) < 0.001 }
        check("nothing is lost between two pieces", isWhole && (short.last?.end ?? 0) > 40.9, "\(short.map { ($0.start, $0.end) })")
        let pieces = cut(turn, .close, step: 1_411)
        check("recovery cuts a recording as the call did",
            pieces.map(\.start) == short.map(\.start) && pieces.map(\.samples) == short.map(\.samples), "")
        let far = noise(2, 0.0002) + noise(2, 0.003) + noise(2, 0.0002)
        check("quiet speech is heard too, and marked", cut(far, .short).map(\.isQuiet) == [true] && cut(far, .long).isEmpty, "")
        // A clipped "yep" after a turn of 12 s and a breath.
        for (pause, word) in [(0.27, 0.12), (0.27, 0.16), (0.4, 0.18), (0.6, 0.1)] {
            let sound = noise(1, 0.0003) + noise(12, 0.2) + noise(pause, 0.0003) + noise(word, 0.2) + noise(1.5, 0.0003)
            let ends = cut(sound, .close).last?.end ?? 0
            check("a very short last word after a long turn is heard (\(word) s after \(pause) s)", ends >= 13 + pause + word - 0.03, "\(ends)")
        }
        let click = noise(3, 0.0003) + noise(0.1, 0.2) + noise(2, 0.0003)
        check("a click in a silent room is still none", cut(click, .close).isEmpty, "")
        check("a silent room gives nothing to hear", cut(noise(30, 0.0004), .short).isEmpty, "")
        check("a meeting from 0.3 is cut the old way", SpeechSegmenter.Cutting(nil) == .long && SpeechSegmenter.Cutting(2) == .short && SpeechSegmenter.Cutting(3) == .close && SpeechSegmenter.Cutting(9) == .long, "")
    }

    // MARK: Listening ahead

    /// A recording that grows by `step` seconds each time somebody looks.
    final class GrowingMicrophone: DictationMicrophone {
        var access: AVAuthorizationStatus { .authorized }
        var usedChosenMicrophone: Bool { true }
        var onLevel: ((MicSound) -> Void)?
        let sound: [Float]
        let step: Double
        private let lock = NSLock()
        private var seconds = 0.0
        private var looks = 0
        private var looksOnMain = 0

        init(_ sound: [Float], step: Double) { (self.sound, self.step) = (sound, step) }

        var counts: (looks: Int, onMain: Int, seconds: Double) { lock.withLock { (looks, looksOnMain, seconds) } }
        func start(writer: AudioJournalWriter?, microphone: String) throws { writer?.close() }
        func stop() -> [Float] { [Float](repeating: 0.1, count: 8_000) }
        func soFar() -> [Float] {
            lock.withLock {
                looks += 1
                if Thread.isMainThread { looksOnMain += 1 }
                seconds += step
                return Array(sound.prefix(Int(seconds * 16_000)))
            }
        }
    }

    private static func listeningAhead(_ model: AppModel, _ check: SafetyTests.Check) async {
        let every = DictationController.followEvery
        let wasOn = model.settings.isOn(.earlyHearing)
        let cleans = model.settings.cleanupEnabled
        let outlet = OutputService.outlet
        defer {
            DictationController.followEvery = every
            model.settings.setOn(.earlyHearing, wasOn)
            model.settings.cleanupEnabled = cleans
            OutputService.outlet = outlet
        }
        // A doubtful word is asked about once everything around it has been said, and only once.
        let early = EarlyHearing(model.transcriber)
        let blob = VocabularyTerm(text: "Vercel Blob", note: "file storage")
        final class Asked: @unchecked Sendable { var count = 0; var lean = 6.0 }
        let asked = Asked()
        let look = EarlyHearing.Look(names: [blob], extra: [], place: .prose, spellings: [], project: nil, ask: { _, _ in
            asked.count += 1
            return asked.lean
        })
        let start = WordTime.split("We are done with the server. Store the picture in versal blob for the table.")
        let more = WordTime.split(Array(repeating: "Then we look at the next thing on the list.", count: 4).joined(separator: " "))
        func hears(_ words: [String]) async -> String {
            _ = await early.take(words, Array(repeating: 0.6, count: words.count))
            return await early.finished(look).text
        }
        let first = await hears(start)
        check("a doubtful word holds back only its own sentence", first == "We are done with the server." && asked.count == 0, first)
        let second = await hears(start + more)
        let third = await hears(start + more + more)
        check("it is asked about while the owner goes on, once", second.contains("in Vercel Blob for") && third.hasPrefix(second) && asked.count == 1, "\(asked.count) times: \(second)")
        let question = NameChooser.spots(in: start + more + more, sure: Array(repeating: 0.6, count: 80), finder: NameFinder(terms: [blob])).first
            .map { NameJudge.question($0, words: start + more + more) } ?? ""
        let known = await early.answers
        check("the answer is there at the end", known[question] == 6 && !question.isEmpty, "\(known.count)")

        DictationController.followEvery = 0.01
        model.settings.setOn(.earlyHearing, true)
        model.settings.cleanupEnabled = false
        let (sounds, pauses) = (model.settings.playSounds, model.settings.pauseMediaWhileDictating)
        (model.settings.playSounds, model.settings.pauseMediaWhileDictating) = (false, false)
        defer { (model.settings.playSounds, model.settings.pauseMediaWhileDictating) = (sounds, pauses) }
        let microphone = GrowingMicrophone([Float](repeating: 0.1, count: 16_000 * 480), step: 60)
        guard let desk = try? DictationTests.Desk(model, recorder: microphone) else { return check("a desk to listen ahead", false, "") }
        desk.hears(["said"])
        desk.controller.start()
        await DictationTests.wait { microphone.counts.looks >= 7 }
        let atLimit = microphone.counts.looks
        await DictationTests.pause(0.3)
        let after = microphone.counts
        check("the recording is looked at off the main thread", atLimit >= 7 && after.onMain == 0, "\(after.onMain) of \(after.looks) on it")
        check("listening ahead ends once the recording is too long for it", after.looks == atLimit && after.seconds > EarlyHearing.longest, "\(after)")
        desk.controller.stop()
        await desk.settle()
        check("and the dictation still arrives", desk.pasted.map(\.text) == ["said"], "\(desk.pasted.map(\.text))")
    }

    // MARK: Quiet speech that could not be made out

    private static func unclear(_ model: AppModel, _ check: SafetyTests.Check) async {
        let (meetings, store) = (model.meetings, model.store)
        let (speech, transcript, source) = (model.models.speech, meetings.savedTranscript, meetings.savedSource)
        model.models.speech = .ready
        meetings.savedSource = { _, _ in nil }
        defer {
            model.models.speech = speech
            meetings.savedTranscript = transcript
            meetings.savedSource = source
        }
        // Loud speech for 2 s, then 12 s from far away.
        var sound = SafetyTests.sound(20, at: [1])
        for index in 5 * 16_000..<17 * 16_000 { sound[index] = Float(sin(Double(index) * 0.1)) * 0.004 }
        var sure: Float = 0.2
        meetings.savedTranscript = { _, start in
            var heard = Transcriber.Heard(text: start < 4 ? "we begin" : "mumble rattle")
            heard.sure = start < 4 ? [0.9, 0.9] : [sure, sure]
            return heard
        }
        func recovered() async -> Meeting? {
            let id = SafetyTests.interrupted(model, sound)
            store.updateMeeting(id) { $0.details.cutting = SpeechSegmenter.Cutting.close.rawValue }
            await meetings.recoverUnfinished()
            // A second crash: the quiet end is heard once more.
            store.updateMeeting(id) { $0.status = .recording }
            await meetings.recoverUnfinished()
            return store.meeting(id)
        }
        guard let quiet = await recovered() else { return check("a meeting with quiet speech", false, "") }
        check("a guess at quiet speech is not written down, and not kept for another try",
            store.segments(of: quiet.id).map(\.text) == ["we begin"] && quiet.details.missed == nil, "\(store.segments(of: quiet.id).map(\.text))")
        check("but the page says so, and counts it once", quiet.unclearLine == "About 10 seconds were too quiet to transcribe.",
            "\(quiet.unclearSeconds)")
        sure = 0.8
        if let clear = await recovered() {
            check("quiet speech that was understood is a line like any other", store.segments(of: clear.id).count == 2 && clear.unclearLine == nil, "")
            store.deleteMeeting(clear.id)
        }
        var one = quiet
        func line(_ spots: [(Int, Double, Double)]) -> String? {
            one.details.unclear = spots.map { .init(track: $0.0, start: $0.1, end: $0.2) }
            return one.unclearLine
        }
        check("under ten seconds nothing is said", line([(0, 0, 9.9)]) == nil && line([]) == nil, "")
        check("both sides at the same time count once", line([(0, 0, 30), (1, 10, 40)]) == "About 40 seconds were too quiet to transcribe.", "")
        check("long stretches are told in minutes", line([(0, 0, 58)])?.hasPrefix("About a minute was") == true && line([(0, 0, 130)])?.hasPrefix("About 2 minutes were") == true, "")
        store.deleteMeeting(quiet.id)
    }

    // MARK: Steps

    private static func steps(_ model: AppModel, _ check: SafetyTests.Check) async {
        let settings = model.settings
        let tools = DictationTools(
            store: model.store, settings: settings, models: model.models, transcriber: model.transcriber, cleaner: model.cleaner)
        let switches: [Feature] = [.names, .nameQuestions, .spokenForms, .shortStretches, .ultraModel]
        let before = switches.map { settings.isOn($0) }
        defer { for (feature, isOn) in zip(switches, before) { settings.setOn(feature, isOn) } }

        var draft = Draft(id: "forms")
        draft.heard = "run it with double dash help new line then stop"
        draft.context.appKind = .terminal
        settings.setOn(.spokenForms, true)
        let on = await SpokenFormsStep.run(draft, tools)
        check("the step fills in the typed text and keeps the original",
            on.text == "run it with --help\nThen stop" && on.heard == draft.heard && on.kept == ["--help"], on.text)
        settings.setOn(.spokenForms, false)
        let off = await SpokenFormsStep.run(draft, tools)
        check("switched off, spoken forms change nothing", off.text == draft.heard && off.spoken == nil && off.kept.isEmpty, "")

        settings.setOn(.names, false)
        check("switched off, 3.0's dictionary step is used", HearStep.names(for: DictationContext(), tools) == nil, "")
        settings.setOn(.names, true)
        var context = DictationContext()
        context.names = ["Ruaridh"]
        let own = HearStep.names(for: context, tools)?.entries.map(\.term.text) ?? []
        let next = HearStep.names(for: DictationContext(), tools)?.entries.map(\.term.text) ?? []
        check("a name on screen counts for one dictation only", own.contains("Ruaridh") && !next.contains("Ruaridh"), "")
    }
}
