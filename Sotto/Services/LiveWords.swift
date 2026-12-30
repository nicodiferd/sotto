import Foundation

/// Which words of a running transcription can be trusted. A word is sure once
/// two passes in a row heard the same up to it and it lies a moment back: the
/// last words of a pass often change when more sound follows.
struct WordAgreement: Equatable {
    /// Words that will not change any more.
    private(set) var sure: [String] = []
    /// How sure the speech model was of each word, of those and then of the open ones.
    private(set) var sureness: [Float] = []
    /// What the last pass heard after them.
    private(set) var open: [String] = []
    /// Seconds from the start of the recording up to which the words are sure.
    /// The next pass listens from here.
    private(set) var from = 0.0

    /// A word has to end this long before the end of what was heard.
    static let settle = 1.0
    /// A stretch longer than this is cut, sure or not, so a pass stays short.
    static let longest = 12.0
    /// What stays open when it is cut.
    static let keep = 4.0

    /// One pass: the words heard between `from` and `end`, with the second
    /// each one ended at, counted from the start of the recording.
    mutating func take(_ words: [(text: String, end: Double)], sureness heard: [Float] = [], end: Double) {
        let heard = heard.count == words.count ? heard : Array(repeating: 1, count: words.count)
        sureness = sureness.prefix(sure.count) + heard
        var agreed = 0
        while agreed < min(open.count, words.count), Self.same(open[agreed], words[agreed].text) { agreed += 1 }
        var commit = 0
        while commit < agreed, words[commit].end <= end - Self.settle { commit += 1 }
        if end - from > Self.longest {
            while commit < words.count, words[commit].end <= end - Self.keep { commit += 1 }
        }
        if commit > 0 {
            sure += words[..<commit].map(\.text)
            from = words[commit - 1].end
        }
        open = words[commit...].map(\.text)
    }

    static func same(_ a: String, _ b: String) -> Bool {
        func bare(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        return bare(a) == bare(b)
    }

    /// The last `limit` words, the open ones marked as not sure.
    func shown(limit: Int = 40) -> [LiveWord] {
        let all = sure.map { LiveWord(text: $0, isSure: true) } + open.map { LiveWord(text: $0, isSure: false) }
        return Array(all.suffix(limit))
    }
}

/// Writes the words shown while talking the way the finished text will have
/// them: Directory words, spoken symbols, spellings. The same rules as in a
/// dictation, without questions to the cleanup model.
///
/// A name that was put in stays while the same words stand there, and also when
/// a later pass hears something else that sounds like it: how sure the model is
/// changes from pass to pass, and a word must not flicker for that.
struct LiveSpelling: Sendable {
    /// The words to look for. Nil when that is switched off.
    var names: NameFinder?
    /// See `EarlyHearing.Look`.
    var place: SpokenForms.Place?
    var spellings: [VocabularyTerm] = []
    var project: ProjectWords?
    var sparesAddresses = true

    /// Names on screen by the word they begin at, counted from the start of the recording.
    private var put: [Int: String] = [:]
    /// What was heard at the last look, and which word of the recording it begins with.
    private var last: (from: Int, words: [String]) = (0, [])

    /// The name stood there at the last look, put in or heard right. A pass that begins
    /// in the middle of a word may write one more or less in front of it.
    private func stood(_ spot: NameChooser.Spot, near index: Int) -> Bool {
        (index - 2...index + 2).contains { stood(spot, at: $0) }
    }

    private func stood(_ spot: NameChooser.Spot, at index: Int) -> Bool {
        if put[index] == spot.term.key { return true }
        let start = index - last.from
        guard last.words.indices.contains(start) else { return false }
        return (1...NameFinder.mostWords).contains { count in
            start + count <= last.words.count && VocabularyText.key(last.words[start..<start + count].joined()) == spot.term.key
        }
    }

    init(names: NameFinder? = nil, place: SpokenForms.Place? = nil, spellings: [VocabularyTerm] = [], project: ProjectWords? = nil, sparesAddresses: Bool = true) {
        (self.names, self.place, self.spellings, self.project, self.sparesAddresses) = (names, place, spellings, project, sparesAddresses)
    }

    /// Words in front of those that are shown. Enough that where the text begins changes nothing in sight.
    static let before = 80

    mutating func shown(_ heard: WordAgreement, limit: Int = 40) -> [LiveWord] {
        let all = heard.sure + heard.open
        // In steps, so that the beginning does not move with every word.
        let from = max(0, (heard.sure.count - limit - Self.before) / 50 * 50)
        let words = Array(all[from...])
        var spots: [NameChooser.Spot] = []
        if let names {
            spots = NameChooser.spots(in: words, sure: Array(heard.sureness[from...]), finder: names).filter { spot in
                spot.chance >= NameChooser.clear || !spot.isPlain && spot.chance >= 0.5 || stood(spot, near: from + spot.words.lowerBound)
            }
            put = Dictionary(spots.map { (from + $0.words.lowerBound, $0.term.key) }, uniquingKeysWith: { first, _ in first })
        }
        last = (from, words)
        let count = heard.sure.count - from
        let whole = written(words, spots)
        guard count < words.count else { return whole.suffix(limit).map { LiveWord(text: $0, isSure: true) } }
        // What the sure words alone would be written as, as far as the rest does not change it.
        let sure = written(Array(words[..<count]), spots.filter { $0.words.upperBound <= count })
        let settled = zip(sure, whole).prefix { $0 == $1 }.count
        return whole.enumerated().suffix(limit).map { LiveWord(text: $1, isSure: $0 < settled) }
    }

    private func written(_ words: [String], _ spots: [NameChooser.Spot]) -> [String] {
        var text = NameChooser.apply(spots, to: words)
        if let place { text = SpokenForms.apply(text, place: place).text }
        return DirectoryStep.spelled(text, spellings, project, sparesAddresses: sparesAddresses).text.split(whereSeparator: \.isWhitespace).map(String.init)
    }
}

/// The words shown while talking: one short pass a second over the part that
/// is not sure yet. It only ever feeds the pill. What is saved and pasted
/// comes from the full pass after the recording, so a wrong word in here
/// costs nothing.
@MainActor
final class LiveWords {
    /// Sound to words with the time each ended and how sure the model was, for the stretch passed in. The self test puts its own in.
    var hear: (([Float]) async -> [(text: String, end: Double, sure: Float)])?
    /// How the words are written, asked for once a recording, at its first pass: by then the app in front is known.
    var spelling: () -> LiveSpelling? = { nil }
    /// The Mac is hot or saving power: no passes.
    var isHot: () -> Bool = isMacHot
    static let isMacHot: @MainActor @Sendable () -> Bool = {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
    }
    /// Seconds between passes, and before the first one.
    var every = 1.0
    var firstAfter = 2.0

    private var task: Task<Void, Never>?
    /// Passes made and passes left out, for the numbers.
    private(set) var passes = 0
    private(set) var skipped = 0

    /// Starts following a recording. `samples` hands over the sound from a
    /// given sample on and says how many there are in all; `goesOn` turns
    /// false when the key is up, and from then on no pass is started: the one
    /// that may be running ends within the 0.2 s the recording runs on, so
    /// the full pass never waits for it.
    func follow(
        samples: @escaping (Int) -> (part: [Float], count: Int), goesOn: @escaping () -> Bool, show: @escaping ([LiveWord]) -> Void
    ) {
        stop()
        (passes, skipped) = (0, 0)
        task = Task { [weak self] in
            var agreement = WordAgreement()
            var spelling: LiveSpelling?
            var isFirst = true
            try? await Task.sleep(nanoseconds: UInt64((self?.firstAfter ?? 2) * 1_000_000_000))
            while !Task.isCancelled, let self, goesOn() {
                let started = Date()
                if self.isHot() {
                    self.skipped += 1
                } else {
                    let rate = Double(AudioJournal.sampleRate)
                    let first = Int(agreement.from * rate)
                    let (part, count) = samples(first)
                    if part.count >= AudioJournal.sampleRate {
                        let heard = await self.hear?(part) ?? []
                        guard !Task.isCancelled, goesOn() else { break }
                        self.passes += 1
                        let offset = agreement.from
                        agreement.take(heard.map { ($0.text, $0.end + offset) }, sureness: heard.map(\.sure), end: Double(count) / rate)
                        if isFirst { spelling = self.spelling() }
                        isFirst = false
                        var words = agreement.shown()
                        if let now = spelling {
                            // Off the main thread, and after the pass: the speech model is free meanwhile.
                            (words, spelling) = await Task.detached(priority: .userInitiated) { [agreement] in
                                var now = now
                                return (now.shown(agreement), now)
                            }.value
                            guard !Task.isCancelled, goesOn() else { break }
                        }
                        show(words)
                    }
                }
                let left = self.every - Date().timeIntervalSince(started)
                try? await Task.sleep(nanoseconds: UInt64(max(0.05, left) * 1_000_000_000))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
