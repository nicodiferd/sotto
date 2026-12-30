import Foundation

/// Turns the sound of one or two sides into captions: short passes with the
/// speech model that is loaded anyway, only while somebody talks. It takes
/// the sound from `CaptionSound` and gives words to a `CaptionBook`. Nothing
/// waits for it, and all it knows is in memory.
@MainActor
final class CaptionHearer {
    struct Heard {
        var words: [CaptionWord] = []
        /// The model was hardly sure of any of it: music, a rattle, the room.
        var isGuess = false
    }

    final class Side {
        let track: MeetingSegment.Track
        let sound: CaptionSound
        fileprivate(set) var ear = CaptionEar()
        /// A stretch of talking is being followed.
        fileprivate(set) var isFollowing = false
        fileprivate var heardTo = 0.0
        /// Not listened to for the moment: a dictation is spoken into this microphone.
        var isHeld = false

        init(_ track: MeetingSegment.Track, _ sound: CaptionSound) {
            self.track = track
            self.sound = sound
        }

        /// Everything up to here is left out.
        func skip(to time: Double) {
            sound.forget(before: time)
            isFollowing = false
            heardTo = max(heardTo, time)
        }
    }

    /// The first pass begins when somebody has talked this long.
    static let first = 0.4

    /// The call first: the microphone may be its echo.
    let sides: [Side]
    private(set) var book = CaptionBook()
    var pace = CaptionPace(every: CaptionPace.usual)
    /// The sound of a stretch, and its words in seconds from its start.
    let hear: ([Float]) async -> Heard?
    /// How long passes took lately, in seconds.
    private(set) var took = 0.0
    private(set) var passes = 0
    /// The last words of the call, for the echo.
    private var call: [CaptionWord] = []

    init(sides: [Side], book: CaptionBook = CaptionBook(), hear: @escaping ([Float]) async -> Heard?) {
        self.sides = sides.sorted { $0.track.rawValue > $1.track.rawValue }
        self.hear = hear
        self.book = book
    }

    /// Whether a pass over this side would show something new.
    func isDue(_ side: Side) -> Bool {
        guard !side.isHeld else { return false }
        let look = side.sound.look
        guard let voice = look.lastVoice, let onset = look.onset else { return false }
        if side.isFollowing {
            // The last pass of a stretch, once nobody talks any more.
            if look.end - voice >= CaptionSound.pause { return true }
            return voice > side.heardTo - 0.3 && look.end - side.heardTo >= pace.every
        }
        return voice > side.heardTo && look.end - max(onset, side.heardTo) >= Self.first
    }

    var isDue: Bool { sides.contains { isDue($0) } }

    /// One pass over every side that is due. True when there was one.
    @discardableResult
    func step() async -> Bool {
        var didSomething = false
        for side in sides where isDue(side) {
            await pass(side)
            didSomething = true
        }
        return didSomething
    }

    /// `limit` ends the stretch there: what follows was a dictation.
    private func pass(_ side: Side, limit: Double? = nil) async {
        let look = side.sound.look
        if !side.isFollowing {
            side.isFollowing = true
            side.ear.begin(at: max(side.heardTo - 0.2, (look.onset ?? look.end) - 0.3))
        }
        let isOver = limit != nil || look.lastVoice.map { look.end - $0 >= CaptionSound.pause } ?? true
        let (samples, start, end) = side.sound.cut(from: side.ear.from, to: limit)
        let began = ContinuousClock.now
        // A long hole: what was left to hear is gone.
        let heard = samples.isEmpty ? nil : await hear(samples)
        let seconds = (ContinuousClock.now - began) / .seconds(1)
        took = took == 0 ? seconds : took * 0.8 + seconds * 0.2
        passes += 1
        // A dictation began while this ran: these words may be its first.
        guard !side.isHeld || limit != nil, side.isFollowing else { return }
        side.heardTo = end
        if isOver { side.isFollowing = false }
        // A pass that failed: the next one hears the same sound again.
        guard let heard else { return }
        var words = heard.isGuess ? [] : heard.words.map { CaptionWord(text: $0.text, start: $0.start + start, end: $0.end + start, chance: $0.chance) }
        if side.track == .mic, let other = sides.first(where: { $0.track == .system }) {
            let isTalking = other.sound.look.lastVoice.map { end - $0 < 1 } ?? false
            guard let own = CaptionEcho.own(words, call: call, callIsTalking: isTalking && !isOver) else { return }
            words = own
        }
        let settled = side.ear.take(words, end: end, isOver: isOver)
        if side.track == .system {
            call = (call.filter { $0.isSure && $0.end > end - 20 } + settled + side.ear.open)
        }
        book.add(settled, open: side.ear.shown, on: side.track, isOver: isOver)
    }

    /// What was said into the microphone since then was a dictation.
    /// What was said right before it is still heard.
    func leaveOut(_ track: MeetingSegment.Track, from start: Double, to end: Double) async {
        guard let side = sides.first(where: { $0.track == track }) else { return }
        if side.isFollowing, start - side.ear.settledUntil > 0.3, start - side.ear.from > 0.3 { await pass(side, limit: start) }
        book.remove(track, since: start)
        side.skip(to: end)
        side.isHeld = false
    }

    /// Words that came from elsewhere: the practice copy.
    func add(_ settled: [CaptionWord], open: [CaptionWord], on track: MeetingSegment.Track, isOver: Bool) {
        book.add(settled, open: open, on: track, isOver: isOver)
    }

    func hold(_ track: MeetingSegment.Track, _ isHeld: Bool) { sides.first { $0.track == track }?.isHeld = isHeld }

    /// Nothing more is heard of what was said so far.
    func settle(keepsOpenWords: Bool = true) { book.carryOn(keepsOpenWords: keepsOpenWords) }

    func name(_ voices: (CaptionLine) -> [LiveNamer.Voice?]?) { book.name(voices) }
    func mark(_ id: Int, _ isMarked: Bool) { book.mark(id, isMarked) }
}

extension Transcriber {
    /// One short pass for the captions, with Directory words put in like in the transcript.
    func caption(_ samples: [Float], names: NameFinder?) async -> CaptionHearer.Heard? {
        guard let heard = try? await hear(samples, names: names) else { return nil }
        var words = zip(WordTime.split(heard.text), heard.words).map { CaptionWord(text: $0, start: $1.start, end: $1.end) }
        // Without a swap, and where nothing was swapped at the end, the words are the model's own, counted from the end.
        for (place, chance) in heard.sure.reversed().enumerated() where place < words.count { words[words.count - 1 - place].chance = chance }
        return CaptionHearer.Heard(words: words, isGuess: heard.isGuess)
    }
}
