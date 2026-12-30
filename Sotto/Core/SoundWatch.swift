import Foundation

/// One buffer from the microphone, as far as anybody but the speech model needs to know it.
struct MicSound: Equatable {
    /// When it arrived, taken where it arrived and not on the main thread.
    var at = Date()
    var seconds: Double
    /// Loudness of the whole buffer, 0 at full scale.
    var decibels: Float
    /// Every sample is exactly zero: a muted microphone, or one that only pretends.
    var isEmpty = false

    /// 0...1 for the meter: -50 dB to 0 dB, so quiet speech still moves it.
    var level: Float { max(0, min(1, (decibels + 50) / 50)) }

    init(at: Date = Date(), seconds: Double, decibels: Float, isEmpty: Bool = false) {
        (self.at, self.seconds, self.decibels, self.isEmpty) = (at, seconds, decibels, isEmpty)
    }

    /// From a value of the meter, for a microphone that is made up.
    init(level: Float, seconds: Double = 0.2, at: Date = Date()) {
        self.init(at: at, seconds: seconds, decibels: level * 50 - 50, isEmpty: level < 0)
    }

    init(_ samples: [Float], at: Date = Date()) {
        var sum: Float = 0
        for sample in samples { sum += sample * sample }
        let rms = (sum / Float(max(1, samples.count))).squareRoot()
        self.init(
            at: at, seconds: Double(samples.count) / Double(AudioJournal.sampleRate), decibels: 20 * log10(max(rms, 0.000_01)),
            isEmpty: sum == 0)
    }
}

/// The one place that decides whether samples are coming and whether there is
/// a voice in them: at the start, after a change of microphone, hands-free
/// and at the end. Plain, and takes the time as an argument.
struct SoundWatch: Equatable {
    enum Trouble: Equatable {
        /// The microphone went away or fell silent, and another one is being opened.
        case lost
        /// There is no other one. Nothing is being recorded.
        case gone
    }

    /// Whether the microphone hears anything.
    enum Hearing: Equatable {
        case fine
        /// Samples, but no voice for 3 seconds.
        case quiet
        /// No voice for 8 seconds, or no samples at all.
        case silent
    }

    /// Seconds without a voice before the pill says so, and says so more clearly.
    static let quietAfter = 3.0
    static let silentAfter = 8.0

    private(set) var trouble: Trouble?
    /// When the first samples of the recording came. The clock counts from here.
    private(set) var startedAt: Date?
    /// The last voice of the recording, whichever microphone heard it.
    private(set) var lastVoiceAt: Date?

    // About the microphone in use. A new one starts with nothing.
    private(set) var openedAt: Date?
    private(set) var firstAt: Date?
    private(set) var lastAt: Date?
    /// The last buffer that was not all zeros.
    private(set) var signalAt: Date?
    private(set) var voiceAt: Date?
    /// The last time words that were heard came or changed.
    private(set) var wordsAt: Date?
    private var room = Room()

    init(openedAt: Date? = nil) { self.openedAt = openedAt }

    // MARK: What happens

    /// A buffer came. `isOwn`: a sound of Sotto's own is in the air, which is nobody's voice.
    /// True when there is a voice in the last moments.
    @discardableResult
    mutating func take(_ sound: MicSound, isOwn: Bool = false) -> Bool {
        if startedAt == nil { startedAt = sound.at }
        if firstAt == nil { firstAt = sound.at }
        lastAt = max(lastAt ?? sound.at, sound.at)
        if !sound.isEmpty { signalAt = sound.at }
        guard !isOwn, room.isVoice(sound) else { return false }
        voiceAt = sound.at
        lastVoiceAt = sound.at
        return true
    }

    /// What the recorder says about its last buffer: it may still be on its way to `take`.
    mutating func arrived(_ at: Date?) {
        guard let at, at > lastAt ?? .distantPast else { return }
        lastAt = at
    }

    /// The speech model wrote words. Words that will not change any more are a voice.
    mutating func heardWords(areSure: Bool, at: Date) {
        wordsAt = at
        if areSure { lastVoiceAt = at }
    }

    mutating func lost() { trouble = .lost }
    mutating func gone() { trouble = .gone }

    /// Another microphone has begun to deliver.
    mutating func switched(at: Date) {
        let (started, voice) = (startedAt, lastVoiceAt)
        self = SoundWatch(openedAt: at)
        (startedAt, lastVoiceAt) = (started, voice)
    }

    /// The owner said that they are still there.
    mutating func keptGoing(at: Date) { lastVoiceAt = at }

    // MARK: What it means

    /// Nothing is being recorded at this moment.
    func isMissing(_ now: Date) -> Bool {
        if trouble != nil { return true }
        guard let from = lastAt ?? openedAt else { return false }
        return now.timeIntervalSince(from) >= Self.quietAfter
    }

    func hearing(_ now: Date) -> Hearing {
        if isMissing(now) { return .silent }
        guard let firstAt else { return .fine }
        if now.timeIntervalSince(signalAt ?? firstAt) >= Self.silentAfter { return .silent }
        guard voiceAt == nil, wordsAt == nil else { return .fine }
        let quiet = now.timeIntervalSince(firstAt)
        return quiet >= Self.silentAfter ? .silent : quiet >= Self.quietAfter ? .quiet : .fine
    }

    /// When `hearing` may change although nothing happens.
    func nextChange(_ now: Date) -> Date? {
        guard trouble == nil else { return nil }
        var moments = [(lastAt ?? openedAt)?.addingTimeInterval(Self.quietAfter)]
        if let firstAt {
            moments.append((signalAt ?? firstAt).addingTimeInterval(Self.silentAfter))
            if voiceAt == nil, wordsAt == nil {
                moments += [firstAt.addingTimeInterval(Self.quietAfter), firstAt.addingTimeInterval(Self.silentAfter)]
            }
        }
        return moments.compactMap { $0 }.filter { $0 > now }.min()
    }
}

/// How loud the room is, to tell a quiet voice from it. A fixed line called
/// speech that Sotto writes down well silence: of the 40 quiet clips of
/// `docs/dictation-evaluation.md` none crossed -40 dB for as long as a word takes.
struct Room: Equatable {
    /// Louder than this is a voice in any room.
    static let loud: Float = -40
    /// Otherwise it has to stand this far above the quietest tenth of the last half minute.
    static let above: Float = 10
    /// Quieter than this is nobody.
    static let least: Float = -65
    /// One click is no voice: this much of the last moments has to be loud.
    static let enough = 0.15
    static let moments = 0.6

    private struct Part: Equatable {
        var seconds: Double
        var isLoud: Bool
    }
    private var seen: [Float] = []
    private var recent: [Part] = []

    mutating func isVoice(_ sound: MicSound) -> Bool {
        seen.append(sound.decibels)
        if seen.count > 350 { seen.removeFirst(seen.count - 350) }
        let floor = seen.sorted()[seen.count / 10]
        let isLoud = sound.decibels > Self.loud || (sound.decibels > floor + Self.above && sound.decibels > Self.least)
        recent.append(Part(seconds: sound.seconds, isLoud: isLoud))
        while recent.count > 1, recent.reduce(0, { $0 + $1.seconds }) > Self.moments { recent.removeFirst() }
        return isLoud && recent.reduce(0) { $0 + ($1.isLoud ? $1.seconds : 0) } >= Self.enough
    }

    /// The same question about a whole recording, in the pieces a microphone delivers.
    static func hasVoice(_ samples: [Float]) -> Bool {
        let piece = AudioJournal.sampleRate / 12
        let sounds = stride(from: 0, to: samples.count - piece + 1, by: piece).map { MicSound(Array(samples[$0..<$0 + piece])) }
        var room = Room()
        // What the room sounds like is known by now, also for a voice that began at once.
        room.seen = sounds.map(\.decibels)
        return sounds.contains { room.isVoice($0) }
    }
}

/// Holds on to something for a moment after its last use. Apple warns that an
/// audio engine must not be freed from within its own notice, because that can
/// deadlock: whoever lets go of one in there hands it over here.
enum HeldAWhile {
    static func hold(_ object: AnyObject, seconds: Double = 1) {
        nonisolated(unsafe) let object = object
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { withExtendedLifetime(object) {} }
    }
}
