import Foundation

/// One word of the captions, with when it was said, in seconds from the start.
struct CaptionWord: Equatable {
    var text: String
    var start: Double
    var end: Double
    /// It will not change any more.
    var isSure = false
    /// How sure the model was of it, 0 to 1.
    var chance: Float = 1

    var middle: Double { (start + end) / 2 }
}

/// The sound of one side, kept in memory only and never longer than half a
/// minute. The recording hands its samples over and goes on: whoever listens
/// takes them from here whenever it gets to it.
final class CaptionSound: @unchecked Sendable {
    /// What is known about the sound right now, in seconds from the start.
    struct Look: Equatable {
        var end = 0.0
        /// When somebody was last loud enough to be talking.
        var lastVoice: Double?
        /// When the present stretch of talking began.
        var onset: Double?
    }

    /// Longer than any pass needs. Older sound is dropped, heard or not.
    static let longest = 30.0
    /// So much quiet ends a stretch.
    static let pause = 0.7
    private static let rate = Double(AudioJournal.sampleRate)
    /// 20 ms, as in `SpeechSegmenter`.
    private static let frame = AudioJournal.sampleRate / 50

    private let lock = NSLock()
    private var samples: [Float] = []
    private var base = 0
    private var measured = 0
    private var floor: Float = 0.001
    private var state = Look()
    /// Nothing more comes, so whoever talked is done.
    private var isOver = false

    /// `from`: the clock goes on from there, after a stop.
    init(from start: Double = 0) {
        base = Int(start * Self.rate)
        measured = base
        state.end = start
    }

    /// The next look at it says that nobody talks any more, or takes that back.
    func end(_ isOver: Bool) {
        lock.lock()
        self.isOver = isOver
        lock.unlock()
    }

    /// Time went on without sound. A long time takes no memory: it is only a number.
    func pass(_ count: Int) {
        let rest = count - Int(Self.rate)
        append([Float](repeating: 0, count: min(count, Int(Self.rate))))
        if rest <= 0 { return }
        if rest <= Int(Self.longest * Self.rate) { return append([Float](repeating: 0, count: rest)) }
        lock.lock()
        defer { lock.unlock() }
        base += samples.count + rest
        samples = []
        measured = base
        state.end = Double(base) / Self.rate
    }

    func append(_ new: [Float]) {
        lock.lock()
        defer { lock.unlock() }
        samples += new
        // Loudness against a floor that follows the room, by the rule of `SpeechSegmenter.Cutting.close`.
        while measured + Self.frame <= base + samples.count {
            let from = measured - base
            var sum: Float = 0
            for index in from..<from + Self.frame { sum += samples[index] * samples[index] }
            let rms = (sum / Float(Self.frame)).squareRoot()
            let speaking = rms > max(0.0015, floor * 2.5)
            floor = rms < floor ? floor * 0.9 + rms * 0.1 : min(0.008, floor * 1.001 + 0.000_001)
            if speaking {
                let start = Double(measured) / Self.rate
                if state.onset == nil || start - (state.lastVoice ?? -10) > Self.pause { state.onset = start }
                state.lastVoice = start + 0.02
            }
            measured += Self.frame
        }
        state.end = Double(base + samples.count) / Self.rate
        let limit = Int(Self.longest * Self.rate)
        // Not on every call: moving half a minute of samples costs more than keeping five seconds.
        if samples.count > limit + 5 * AudioJournal.sampleRate { drop(samples.count - limit) }
    }

    private func drop(_ count: Int) {
        samples.removeFirst(count)
        base += count
        // The last part of a frame is dropped with the rest, measured or not.
        measured = max(measured, base)
    }

    /// Seconds of sound in memory.
    var held: Double {
        lock.lock()
        defer { lock.unlock() }
        return Double(samples.count) / Self.rate
    }

    var look: Look {
        lock.lock()
        defer { lock.unlock() }
        guard isOver else { return state }
        var over = state
        over.end += 1
        return over
    }

    /// The sound from `from` on, and the second it really begins at.
    func cut(from: Double, to: Double? = nil) -> (samples: [Float], start: Double, end: Double) {
        lock.lock()
        defer { lock.unlock() }
        let first = min(max(Int(from * Self.rate), base), base + samples.count)
        let last = to.map { min(max(Int($0 * Self.rate), first), base + samples.count) } ?? base + samples.count
        return (Array(samples[(first - base)..<(last - base)]), Double(first) / Self.rate, Double(last) / Self.rate)
    }

    /// Everything up to here was not meant for the captions, or is not needed any more.
    func forget(before: Double) {
        lock.lock()
        defer { lock.unlock() }
        let first = before.isFinite ? min(max(Int(before * Self.rate), base), base + samples.count) : base + samples.count
        drop(first - base)
        if let last = state.lastVoice, last <= before { (state.lastVoice, state.onset) = (nil, nil) }
        if let onset = state.onset, onset < before { state.onset = before }
    }
}

/// Which words of repeated passes over the same stretch are settled. A word is
/// once two passes in a row agree up to it and it ended a moment ago. The
/// sound of the last settled words stays in the next pass, so that it does not
/// begin in the middle of a sentence.
struct CaptionEar {
    /// A word has to lie this far back before it settles.
    static let settle = 0.9
    /// From this length on, words settle whether two passes agree or not.
    static let longest = 11.0
    /// What stays open then.
    static let keep = 3.0
    /// Seconds of settled sound that are heard again.
    static let context = 4.0

    /// A word heard for the first time is shown when the model is this sure of
    /// it. Otherwise it waits for a second pass that hears the same, or the
    /// screen would show many words that are another one half a second later.
    /// Tuned on public meetings, see docs/captions.md.
    static var sureEnough: Float = 0.9
    /// Right where the sound ends it is often half a word.
    static var edge = 0.2

    /// The next pass listens from here.
    private(set) var from = 0.0
    private(set) var settledUntil = 0.0
    private(set) var open: [CaptionWord] = []
    /// The ones among them that are worth showing.
    private(set) var shown: [CaptionWord] = []
    /// Settled words that are still in the window.
    private var behind: [CaptionWord] = []

    /// A new stretch begins.
    mutating func begin(at start: Double) {
        from = max(start, settledUntil)
        (open, shown) = ([], [])
        behind = []
    }

    /// One pass over everything from `from` to `end`. Returns the words that
    /// settled with it. With `isOver` nobody talks any more, and all of them do.
    mutating func take(_ words: [CaptionWord], end: Double, isOver: Bool = false) -> [CaptionWord] {
        let fresh = Array(words[begin(of: words)...])
        var agreed = 0
        while agreed < min(open.count, fresh.count), WordAgreement.same(open[agreed].text, fresh[agreed].text) { agreed += 1 }
        var count = 0
        while count < agreed, fresh[count].end <= end - Self.settle { count += 1 }
        if end - from > Self.longest {
            while count < fresh.count, fresh[count].end <= end - Self.keep { count += 1 }
        }
        if isOver { count = fresh.count }
        let settled = fresh[..<count].map { word in
            var word = word
            word.isSure = true
            return word
        }
        open = Array(fresh[count...])
        let seen = max(0, agreed - count)
        shown = Array(open.enumerated().prefix { index, word in
            index < seen || (word.chance >= Self.sureEnough && word.end <= end - Self.edge)
        }.map(\.element))
        if let last = settled.last {
            settledUntil = max(settledUntil, last.end)
            behind += settled
        }
        // The window moves on between two words, never through one.
        if end - from > Self.longest {
            if let index = behind.firstIndex(where: { $0.start >= settledUntil - Self.context }), index > 0 {
                from = max(from, (behind[index - 1].end + behind[index].start) / 2)
                behind.removeFirst(index)
            }
            // Loud, and no words for a while, like music: there is nothing to go by, and nothing to lose.
            if end - from > Self.longest + 1 {
                from = max(from, end - Self.keep - Self.context)
                behind.removeAll { $0.start < from }
            }
        }
        return settled
    }

    /// Where the words begin that did not settle yet. Times move a little from
    /// pass to pass, so the last settled words are looked for, and the time
    /// decides only between places that fit as well.
    private func begin(of words: [CaptionWord]) -> Int {
        let byTime = words.firstIndex { $0.middle > settledUntil } ?? words.count
        var best = (place: byTime, score: 0)
        for place in max(0, byTime - 2)...min(words.count, byTime + 2) {
            if place > 0, abs(words[place - 1].end - settledUntil) > 0.6 { continue }
            var score = 0
            while score < min(4, place, behind.count), WordAgreement.same(words[place - 1 - score].text, behind[behind.count - 1 - score].text) { score += 1 }
            if score > best.score || score == best.score && abs(place - byTime) < abs(best.place - byTime) { best = (place, score) }
        }
        return best.place
    }
}

/// One line of the captions: what one side said without a longer pause.
struct CaptionLine: Identifiable, Equatable {
    let id: Int
    var track: MeetingSegment.Track
    /// Settled words first.
    var words: [CaptionWord]
    /// Its words can still change, or more can follow.
    var isOpen = true
    /// The voice that says it, once that is known.
    var voice: LiveNamer.Voice?
    var isMarked = false

    var start: Double { words.first?.start ?? 0 }
    var end: Double { words.last?.end ?? 0 }
    var text: String { words.map(\.text).joined(separator: " ") }
}

/// Everything the captions window can show, oldest line first. A line keeps
/// its place and its number, and a settled word is never changed.
struct CaptionBook: Equatable {
    private(set) var lines: [CaptionLine] = []
    private var next = 0
    private var current: [Int: Int] = [:]

    /// A line this long ends with its sentence, so that a long talk stays in pieces.
    static let long = 24
    static let longest = 60

    private func place(_ track: MeetingSegment.Track) -> Int? {
        // It is among the last few.
        current[track.rawValue].flatMap { id in lines.lastIndex { $0.id == id } }
    }

    /// What a pass gave: words that settled, and what it heard after them.
    mutating func add(_ settled: [CaptionWord], open: [CaptionWord], on track: MeetingSegment.Track, isOver: Bool = false) {
        for word in settled {
            let index = place(track) ?? begin(track)
            lines[index].words.removeAll { !$0.isSure }
            lines[index].words.append(word)
            let count = lines[index].words.count
            let ends = word.text.last.map { ".?!".contains($0) } == true
            if (ends && count >= Self.long) || count >= Self.longest { close(track) }
        }
        if let index = place(track) {
            lines[index].words.removeAll { !$0.isSure }
            lines[index].words += open
            if lines[index].words.isEmpty {
                lines.remove(at: index)
                current[track.rawValue] = nil
            }
        } else if !open.isEmpty {
            lines[begin(track)].words = open
        }
        if isOver { close(track) }
    }

    private mutating func begin(_ track: MeetingSegment.Track) -> Int {
        next += 1
        current[track.rawValue] = next
        lines.append(CaptionLine(id: next, track: track, words: []))
        return lines.count - 1
    }

    private mutating func close(_ track: MeetingSegment.Track) {
        if let index = place(track) { lines[index].isOpen = false }
        current[track.rawValue] = nil
    }

    /// Takes away what was said on a side since then: it was a dictation.
    mutating func remove(_ track: MeetingSegment.Track, since start: Double) {
        for index in lines.indices.suffix(20) where lines[index].track == track { lines[index].words.removeAll { $0.end > start } }
        let gone = lines.suffix(20).filter(\.words.isEmpty).map(\.id)
        lines.removeAll { gone.contains($0.id) }
        close(track)
    }

    /// Everything so far is settled, and what comes next begins in a new line.
    mutating func carryOn(keepsOpenWords: Bool = true) {
        if !keepsOpenWords {
            for index in lines.indices { lines[index].words.removeAll { !$0.isSure } }
            lines.removeAll(where: \.words.isEmpty)
        }
        for index in lines.indices {
            lines[index].isOpen = false
            for word in lines[index].words.indices where !lines[index].words[word].isSure { lines[index].words[word].isSure = true }
        }
        current = [:]
    }

    mutating func mark(_ id: Int, _ isMarked: Bool) {
        if let index = lines.firstIndex(where: { $0.id == id }) { lines[index].isMarked = isMarked }
    }

    /// Puts a voice on each closed line, and cuts one that two people share.
    /// `voices` says who said the words of a line, or nil while that is not known yet.
    mutating func name(_ voices: (CaptionLine) -> [LiveNamer.Voice?]?) {
        // What has no voice by then stays without one.
        var index = max(0, lines.count - 40)
        while index < lines.count {
            defer { index += 1 }
            let line = lines[index]
            guard line.voice == nil, !line.words.isEmpty, !line.isOpen, let who = voices(line), who.count == line.words.count else { continue }
            var pieces: [(voice: LiveNamer.Voice?, words: [CaptionWord])] = []
            for (word, voice) in zip(line.words, who) {
                if pieces.last?.voice == voice || voice == nil && !pieces.isEmpty { pieces[pieces.count - 1].words.append(word) } else { pieces.append((voice, [word])) }
            }
            lines[index].voice = pieces[0].voice
            lines[index].words = pieces[0].words
            for piece in pieces.dropFirst() {
                next += 1
                index += 1
                lines.insert(CaptionLine(id: next, track: line.track, words: piece.words, isOpen: false, voice: piece.voice, isMarked: line.isMarked), at: index)
            }
        }
    }

    /// The lines of the last seconds before `end`.
    func since(_ start: Double) -> [CaptionLine] { Array(lines.drop { $0.end < start }) }
}

/// The call coming out of the speakers into the microphone, word by word: the
/// same word on both sides at nearly the same moment.
enum CaptionEcho {
    static let near = 0.6

    /// The words of the microphone without the ones that are only an echo of
    /// the call. Nil while there is too little to tell.
    static func own(_ words: [CaptionWord], call: [CaptionWord], callIsTalking: Bool) -> [CaptionWord]? {
        guard !words.isEmpty, !call.isEmpty else { return words }
        var left = call
        var twins = Set<Int>()
        for (index, word) in words.enumerated() {
            let key = VocabularyText.key(word.text)
            if let twin = left.firstIndex(where: { abs($0.middle - word.middle) <= near && VocabularyText.key($0.text) == key }) {
                left.remove(at: twin)
                twins.insert(index)
            }
        }
        if twins.count == words.count || twins.count * 10 >= words.count * 6 { return [] }
        // One or two words while the call talks: wait for a third.
        if words.count < 3, callIsTalking { return nil }
        guard twins.count >= 3 else { return words }
        return words.indices.filter { !twins.contains($0) }.map { words[$0] }
    }
}

/// How often the captions listen. They are the first to give way.
struct CaptionPace: Equatable {
    enum Reason: Equatable { case hot, busy }
    /// Seconds between two passes over one side.
    var every: Double
    var reason: Reason?

    static let usual = 0.6
    static let hot = 2.5
    static let slowest = 5.0

    /// `took` is how long passes take lately. All of them together never need
    /// more than about a quarter of the time.
    static func now(isHot: Bool, took: Double, sides: Int = 1) -> CaptionPace {
        let needed = min(slowest, took * 4 * Double(max(1, sides)))
        if isHot { return CaptionPace(every: max(hot, needed), reason: .hot) }
        return CaptionPace(every: max(usual, needed), reason: needed > 1.2 ? .busy : nil)
    }
}
