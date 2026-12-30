import FluidAudio
import Foundation

/// Hears a dictation while it is still being spoken.
///
/// The speech model takes 15 s at a time. Every such window that is complete is
/// kept, so that at the end only the last piece is left to hear. The final text
/// always comes from a pass over the whole recording in which those windows are
/// looked up, by their exact sound: it is word for word what one pass would give.
///
/// On the side it knows which sentences are finished, for cleanup to begin with.
/// Those are a guess: whoever uses them checks that the final text begins with them.
actor EarlyHearing {
    private let transcriber: Transcriber
    private let windows = BatchWindowReuseContext(maximumEntries: 32)
    private var heardUntil = 0
    /// Words of the sentences that ended a while before the end of what was heard so far.
    private var words: [String] = []
    private var sure: [Float] = []

    /// The finished sentences as the speech model wrote them.
    var finished: String { words.joined(separator: " ") }

    /// A sentence this far back does not change any more.
    static let settled = 4.0
    /// Seconds of new sound that are worth another look.
    static let step = 3.0
    /// Longer than this it stops listening ahead. 32 windows are kept, about 7 minutes:
    /// beyond that the oldest would fall out just before they are looked up again.
    static let longest = 360.0

    init(_ transcriber: Transcriber) { self.transcriber = transcriber }

    /// Nothing more to be had: the recording got longer than `longest`.
    private(set) var isOver = false

    /// Hears what is there so far. Call it as often as you like while the recording
    /// grows. `recording` is asked for in here, not on the caller's thread: it may
    /// have to wait for the disk. True when another sentence is finished.
    func follow(_ recording: @Sendable () -> [Float]) async -> Bool {
        guard !isOver else { return false }
        let samples = recording()
        let rate = Double(AudioJournal.sampleRate)
        guard Double(samples.count) <= Self.longest * rate else {
            isOver = true
            return false
        }
        guard Double(samples.count - heardUntil) >= Self.step * rate, Double(samples.count) >= 6 * rate else { return false }
        heardUntil = samples.count
        guard let decoded = try? await transcriber.decode(samples, windows: windows) else { return false }
        let heard = HeardWords(tokens: decoded.tokens)
        let limit = Double(samples.count) / rate - Self.settled
        guard let last = heard.texts.indices.last(where: { index in
            heard.times[index].end < limit && index + 1 < heard.texts.count && heard.texts[index].last.map { ".?!".contains($0) } == true
        }) else { return false }
        return take(Array(heard.texts[...last]), Array(heard.sure[...last]))
    }

    /// The sentences that are finished by now. True when they are not the same as before.
    func take(_ words: [String], _ sure: [Float]) -> Bool {
        let isNew = words != self.words
        (self.words, self.sure) = (words, sure)
        return isNew
    }

    /// What the steps before cleanup are told. Handed over, so that they do not need the main thread.
    struct Look: Sendable {
        /// The words to look for, or nil when 4.0's way of finding them is off.
        var names: [VocabularyTerm]?
        /// Names for this dictation only.
        var extra: [String]
        /// See `NameFinder.often`.
        var often: Set<String> = []
        /// Nil when spoken forms are switched off.
        var place: SpokenForms.Place?
        /// See `DirectoryStep`.
        var spellings: [VocabularyTerm]
        var project: ProjectWords?
        var sparesAddresses = true
        /// Asks about a doubtful word, or nil when that is off: then the likelier reading stands.
        var ask: (@Sendable (NameChooser.Spot, [String]) async -> Double?)?
        /// How likely a doubtful word has to be then.
        var needed: @Sendable (NameChooser.Spot) -> Double = { _ in 0.5 }
    }

    /// What the cleanup model said about doubtful words, by question. The same
    /// question at the end is not asked again. In memory only.
    private(set) var answers: [String: Double] = [:]
    /// Of the sentences `finished` gave last: places that were no Directory word after all.
    private(set) var notMeant: [Transcriber.Swap] = []

    /// The finished sentences as cleanup would get them: Directory words, spoken
    /// forms, spellings. The same as the steps do at the end, off the main thread.
    func finished(_ look: Look) async -> (text: String, kept: [String]) {
        var text = await withNames(look)
        if let place = look.place { text = SpokenForms.apply(text, place: place).text }
        return DirectoryStep.spelled(text, look.spellings, look.project, sparesAddresses: look.sparesAddresses)
    }

    /// The finished sentences with Directory words put in. A doubtful word is
    /// asked about as soon as everything the question shows has been said; until
    /// then the text ends before its sentence.
    private func withNames(_ look: Look) async -> String {
        notMeant = []
        guard let terms = look.names else { return finished }
        let (words, sure) = (words, sure)
        let spots = NameChooser.spots(in: words, sure: sure, finder: NameFinder(terms: terms, extra: look.extra, often: look.often))
        var chosen = spots.filter { $0.chance >= NameChooser.clear }
        var count = words.count
        for doubt in spots.filter({ $0.chance < NameChooser.clear }).sorted(by: { $0.words.lowerBound < $1.words.lowerBound }) {
            guard let ask = look.ask else {
                if !doubt.isPlain, doubt.chance >= look.needed(doubt) { chosen.append(doubt) }
                continue
            }
            let question = NameJudge.question(doubt, words: words)
            if answers[question] == nil, doubt.words.upperBound + NameJudge.around <= words.count { answers[question] = await ask(doubt, words) }
            if let lean = answers[question] {
                if NameJudge.isTerm(doubt, lean: lean) { chosen.append(doubt) }
            } else {
                count = words[..<doubt.words.lowerBound].lastIndex { word in word.last.map { ".?!".contains($0) } == true }.map { $0 + 1 } ?? 0
                break
            }
        }
        notMeant = spots.filter { spot in spot.words.upperBound <= count && !chosen.contains(spot) }.map { .init(heard: $0.heard, wanted: $0.term.text) }
        return NameChooser.apply(chosen.filter { $0.words.upperBound <= count }, to: Array(words[..<count]))
    }

    /// The whole recording, with everything heard before looked up.
    func hear(_ samples: [Float], names: NameFinder?) async throws -> Transcriber.Heard {
        try await transcriber.hear(samples, names: names, windows: windows)
    }
}
