import AppKit
import IOKit.ps
import Foundation

/// What the quiet learner remembers between its runs: how far it read, and
/// how often it met each word that is not everyday English. Sealed.
struct LearnerMemory: Codable, Equatable {
    struct Word: Codable, Equatable {
        /// Dictations and Claude Code sessions, where one from a month ago counts half.
        var spoken = 0.0
        var typed = 0.0
        var at: Date
        /// All of them, to say where a word comes from.
        var inSotto = 0
        var inWispr = 0
        var inPrompts = 0
        var spellings: [String: Int] = [:]
        var initial: [String: Int] = [:]

        func fading(to now: Date) -> Double { pow(0.5, max(0, now.timeIntervalSince(at)) / WordUse.halfLife) }
    }

    var lastRun: Date?
    /// The last dictation of Sotto's own that was read.
    var sottoUntil: Date?
    /// The last row of Wispr Flow's history.
    var wisprUntil: Int64?
    /// How many bytes of Claude Code's prompt list.
    var claudeUntil: UInt64?
    var words: [String: Word] = [:]
    /// Times each `WritingHabit` was seen in a correction.
    var writing: [String: Int]?
}

/// Looks for new words once a day, while the Mac is idle and on power. Reads
/// only what is new, changes nothing in other apps, and only makes proposals.
@MainActor
final class QuietLearner {
    /// Whether Wispr Flow and Claude Code are read too. Not decided until the
    /// owner has used Learn from My Data once, or switched it.
    enum OtherApps: String, Codable { case undecided, yes, no }

    private let store: Store
    private let settings: AppSettings
    private let project: ProjectContext
    private let isBusy: () -> Bool
    private var timer: Timer?
    private(set) var isRunning = false
    /// Writes lines for About me with the local model. Set by `AppModel`.
    var writer: (() async -> Void)?

    init(store: Store, settings: AppSettings, project: ProjectContext, isBusy: @escaping () -> Bool) {
        self.store = store
        self.settings = settings
        self.project = project
        self.isBusy = isBusy
    }

    func start() {
        guard !Practice.isOn else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.runIfDue() }
        }
        timer?.tolerance = 120
    }

    static func isDue(_ memory: LearnerMemory, now: Date, idle: Double, onPower: Bool, isBusy: Bool) -> Bool {
        guard onPower, !isBusy, idle >= 300 else { return false }
        return memory.lastRun.map { now.timeIntervalSince($0) > 20 * 3_600 } ?? true
    }

    private func runIfDue() async {
        guard settings.isOn(.quietLearning) else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard Self.isDue(store.personal.learner, now: Date(), idle: idle, onPower: Self.isOnPower, isBusy: isBusy()) else { return }
        await run()
    }

    static var isOnPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let kind = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue()
        else { return true }
        return kind as String == kIOPMACPowerKey
    }

    // MARK: One run

    /// Files of other apps, so that the self test can use made-up ones.
    struct Places: Sendable {
        var wispr = VocabularyMiner.wisprFlowDatabase
        var prompts = VocabularyMiner.claudeFolder.appendingPathComponent("history.jsonl")
    }

    func run(places: Places = Places(), now: Date = Date()) async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        var memory = store.personal.learner
        let reads = settings.learnsFromOthers(store) && !Practice.isOn
        // The first time, the last two weeks: older words have had their Learn.
        let since = memory.sottoUntil ?? now.addingTimeInterval(-14 * 86_400)
        let own = store.items.filter { $0.status == .done && !$0.unreadable && !$0.rawText.isEmpty && $0.createdAt > since }
        let texts = own.map { VocabularyMiner.SottoText(raw: $0.rawText, delivered: $0.deliveredText) }
        let from = memory
        let found = await Task.detached(priority: .background) { Self.read(from, texts, places: reads ? places : nil) }.value
        memory.sottoUntil = own.map(\.createdAt).max() ?? memory.sottoUntil ?? since
        memory.wisprUntil = found.wisprUntil
        memory.claudeUntil = found.claudeUntil
        memory.lastRun = now
        await Self.add(found.corpus, to: &memory, now: now)
        store.personal.setLearner(memory)

        let proposals = await Self.proposals(memory, corpus: found.corpus, existing: store.terms, now: now, personal: store.personal)
        let inProject = Set((project.words?.listen ?? []).map(VocabularyText.key))
        var asked: [Proposal] = []
        for one in proposals {
            let word = memory.words[one.text.lowercased()]
            // In the project of the moment and said again and again: as good as a yes.
            if one.kind == .word, inProject.contains(VocabularyText.key(one.text)), (word?.inSotto ?? 0) + (word?.inWispr ?? 0) >= 3 {
                store.personal.addQuietly(one)
            } else {
                asked.append(one)
            }
        }
        store.personal.propose(asked)
        if settings.isOn(.snippets) { await proposeSnippets(now) }
        if settings.isOn(.aboutMe) { await writer?() }
    }

    private func proposeSnippets(_ now: Date) async {
        let recent = store.items.filter { $0.status == .done && now.timeIntervalSince($0.createdAt) < 90 * 86_400 }
            .map { (text: $0.deliveredText, date: $0.createdAt) }
        // Comparing hundreds of texts takes a moment.
        let repeated = await Task.detached(priority: .background) { Snippets.repeated(recent) }.value
        store.personal.propose(repeated.prefix(3).map {
            Proposal(kind: .snippet, text: $0.text, from: "Dictated \($0.times) times nearly the same", score: Double($0.times))
        })
    }

    struct Found: Sendable {
        var corpus = VocabularyMiner.Corpus()
        var wisprUntil: Int64?
        var claudeUntil: UInt64?
    }

    /// What is new since the last time. Any thread.
    nonisolated static func read(_ memory: LearnerMemory, _ sotto: [VocabularyMiner.SottoText], places: Places?) -> Found {
        var found = Found(wisprUntil: memory.wisprUntil, claudeUntil: memory.claudeUntil)
        found.corpus.sotto = sotto.map(\.delivered)
        found.corpus.heard = sotto.map(\.raw)
        guard let places else { return found }

        if FileManager.default.fileExists(atPath: places.wispr.path) {
            func read(_ db: SQLiteDB) throws {
                let last = try db.query("SELECT max(rowid) FROM History") { $0.int(0) }.first ?? 0
                // The first time only the newest, and nothing when the table was made anew.
                let from = min(memory.wisprUntil ?? max(0, last - 500), last)
                let texts = try db.query(
                    "SELECT coalesce(nullif(formattedText, ''), asrText) FROM History WHERE rowid > ? "
                        + "AND coalesce(nullif(formattedText, ''), asrText) IS NOT NULL", [.int(from)]
                ) { $0.text(0) ?? "" }
                found.corpus.spoken = texts
                found.wisprUntil = last
            }
            do {
                do { try read(SQLiteDB(path: places.wispr.path, readOnly: true)) } catch {
                    // Wispr Flow is closed and its WAL database has no -shm file to share.
                    try read(SQLiteDB(path: places.wispr.path, readOnly: true, immutable: true))
                }
            } catch {
                // Next time then.
            }
        }

        if let file = try? FileHandle(forReadingFrom: places.prompts) {
            defer { try? file.close() }
            let size = (try? file.seekToEnd()) ?? 0
            let from = memory.claudeUntil ?? (size > 200_000 ? size - 200_000 : 0)
            // A shorter file is a new one.
            try? file.seek(toOffset: from <= size ? from : 0)
            let data = (try? file.read(upToCount: 20_000_000)) ?? Data()
            // The last line may still be being written.
            let whole = data.lastIndex(of: 0x0A).map { data[data.startIndex...$0] } ?? Data()
            for line in whole.split(separator: 0x0A) {
                guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let text = object["display"] as? String,
                    let own = VocabularyMiner.ownWords(text)
                else { continue }
                found.corpus.typed[object["sessionId"] as? String ?? object["project"] as? String ?? "", default: []].append(own)
            }
            found.claudeUntil = (from <= size ? from : 0) + UInt64(whole.count)
        }
        return found
    }

    /// Adds the new counts to the fading old ones. Everyday words are not kept.
    static func add(_ corpus: VocabularyMiner.Corpus, to memory: inout LearnerMemory, now: Date) async {
        let (counts, words) = await Task.detached(priority: .background) { () -> (VocabularyMiner.Counts, [String]) in
            let counts = VocabularyMiner.count(corpus)
            return (counts, Set(counts.spoken.keys).union(counts.typed.keys).sorted().filter { $0.count >= 4 && !VocabularyMiner.isShorthand($0) })
        }.value
        let isEveryday = await English.lookUp(words)
        let before = memory
        memory = await Task.detached(priority: .background) { merged(before, counts, words.filter { isEveryday[$0] != true }, now: now) }.value
    }

    nonisolated private static func merged(_ old: LearnerMemory, _ counts: VocabularyMiner.Counts, _ words: [String], now: Date) -> LearnerMemory {
        var memory = old
        for (key, word) in memory.words {
            var word = word
            let fading = word.fading(to: now)
            word.spoken *= fading
            word.typed *= fading
            word.at = now
            memory.words[key] = word.spoken + word.typed < 0.2 ? nil : word
        }
        for key in words {
            var word = memory.words[key] ?? LearnerMemory.Word(at: now)
            let (spoken, sotto, typed) = (counts.spoken[key] ?? 0, counts.sotto[key] ?? 0, counts.typed[key] ?? 0)
            word.spoken += Double(spoken)
            word.typed += Double(typed)
            word.inSotto += sotto
            word.inWispr += spoken - sotto
            word.inPrompts += typed
            word.spellings.merge(counts.spellings[key] ?? [:]) { $0 + $1 }
            word.initial.merge(counts.initialSpellings[key] ?? [:]) { $0 + $1 }
            memory.words[key] = word
        }
        if memory.words.count > 2_000 {
            let kept = memory.words.sorted { $0.value.spoken * 3 + $0.value.typed > $1.value.spoken * 3 + $1.value.typed }.prefix(2_000)
            memory.words = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        return memory
    }

    /// New rows a day.
    static let mostNew = 12

    /// The same choice of words as Learn from My Data, on the faded counts, and
    /// more careful with what it calls a mistake: nobody asked for these today.
    static func proposals(
        _ memory: LearnerMemory, corpus: VocabularyMiner.Corpus, existing: [VocabularyTerm], now: Date, personal: PersonalStore
    ) async -> [Proposal] {
        let counts = await Task.detached(priority: .background) { () -> VocabularyMiner.Counts in
            var counts = VocabularyMiner.Counts()
            for (key, word) in memory.words {
                counts.spoken[key] = Int(word.spoken.rounded())
                counts.typed[key] = Int(word.typed.rounded())
                counts.sotto[key] = min(word.inSotto, Int(word.spoken.rounded()))
                counts.spellings[key] = word.spellings
                counts.initialSpellings[key] = word.initial
            }
            counts.heard = VocabularyMiner.count(VocabularyMiner.Corpus(heard: corpus.heard)).heard
            return counts
        }.value
        let suggestions = await VocabularyMiner.suggest(counts, corpus: VocabularyMiner.Corpus(), existing: existing,
            care: .init(hearings: 2, alike: FixRule.alike, refused: personal.declined))
        let found = suggestions.filter(\.recommended).map { one in
            let word = memory.words[one.text.lowercased()]
            var parts: [String] = []
            func times(_ count: Int) -> String { count == 1 ? "once" : count == 2 ? "twice" : "\(count) times" }
            if let word {
                if word.inSotto > 0 { parts.append("said \(times(word.inSotto)) in Sotto") }
                if word.inWispr > 0 { parts.append("said \(times(word.inWispr)) in Wispr Flow") }
                if word.inPrompts > 0 { parts.append("typed in \(word.inPrompts == 1 ? "1 Claude Code session" : "\(word.inPrompts) Claude Code sessions")") }
            }
            if parts.isEmpty { parts = [one.existingID == nil ? "said lately" : "how Sotto heard it lately"] }
            let from = parts.joined(separator: ", ")
            return Proposal(
                kind: one.existingID == nil ? .word : .spelling, text: one.text, aliases: one.aliases,
                from: from.prefix(1).uppercased() + from.dropFirst(), source: one.source, at: now,
                score: Double(one.spoken * 3 + one.typed) + (one.existingID == nil ? 0 : 5))
        }
        // What was answered or still waits takes no place from a new word.
        var new = 0
        return found.filter { one in
            switch personal.standing(one) {
            case .waiting: return true
            case .answered: return false
            case .new:
                new += 1
                return new <= mostNew
            }
        }
    }
}

extension AppSettings {
    /// Undecided counts as yes for whoever has words from there already: they
    /// have used Learn from My Data, or `--learn`.
    func learnsFromOthers(_ store: Store) -> Bool {
        switch self[.learnsFromOthers] {
        case .yes: return true
        case .no: return false
        case .undecided: return store.terms.contains { $0.source == .wisprFlow || $0.source == .conversations }
        }
    }
}

extension SettingKey where Value == QuietLearner.OtherApps {
    static let learnsFromOthers = SettingKey("personal.learnsFromOthers", .undecided)
}
