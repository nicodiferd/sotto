import Foundation

/// Cuts a continuous 16 kHz stream into stretches of speech, so a long
/// meeting can be transcribed piece by piece while it is still going.
///
/// A stretch ends at a pause. Loudness is measured against a noise floor that
/// follows the room, so a steady hum is not mistaken for speech. The same
/// audio always produces the same cuts, which is what lets crash recovery
/// pick up exactly where the live transcript stopped. It has to use the
/// `Cutting` the recording was made with (`Meeting.Details.cutting`).
struct SpeechSegmenter {
    /// Where stretches end and what counts as speech. Never change the numbers
    /// of one that shipped: meetings cut with it may still wait for recovery.
    enum Cutting: Int, Codable {
        /// Up to 0.3: up to 30 s in one piece, and quiet speech is left out.
        case long = 1
        /// The speech model hears 15 s at a time, so longer pieces are glued
        /// together inside it and words get lost at the seam. These stay below
        /// that, cut at the quietest point, and quiet speech is heard too.
        case short = 2
        /// Like `short`, and a very short word right after a cut is heard too.
        case close = 3

        /// As saved with a meeting; nothing saved means up to 0.3.
        init(_ saved: Int?) { self = saved.flatMap(Cutting.init(rawValue:)) ?? .long }

        /// Past this many frames, a much shorter pause is enough.
        var longFrames: Int { self == .long ? 20 * 50 : 9 * 50 }
        var maxFrames: Int { self == .long ? 30 * 50 : 725 }
        /// Speech is louder than this, whatever the room.
        var quietest: Float { self == .long ? 0.004 : 0.0015 }
        var overNoise: Float { self == .long ? 3 : 2.5 }
    }

    let cutting: Cutting

    init(_ cutting: Cutting = .long) { self.cutting = cutting }

    struct Chunk {
        /// Seconds from the start of the stream.
        let start: Double
        let samples: [Float]
        /// Too quiet for the first gate: perhaps somebody far away, perhaps
        /// only the room.
        var isQuiet = false

        var end: Double { start + Double(samples.count) / Double(AudioJournal.sampleRate) }
    }

    private static let rate = AudioJournal.sampleRate
    /// 20 ms.
    private static let frame = rate / 50
    private static let preRollFrames = 15
    /// A pause this long ends a stretch.
    private static let pauseFrames = 35
    private static let shortPauseFrames = 12
    /// A cut without a pause is made in the last part of a stretch, where 100 ms are quietest.
    private static let searchFrames = 5 * 50
    /// Less speech than this is a click or a cough, not something to transcribe.
    private static let minSpeechFrames = 10
    private static let keepTrailingFrames = 10

    private var leftover: [Float] = []
    private var preRoll: [Float] = []
    private var current: [Float] = []
    private var currentStart = 0
    private var inSpeech = false
    private var speechFrames = 0
    /// Frames loud enough for the gate of 0.3.
    private var loudFrames = 0
    /// Loudness of every frame of the stretch in progress.
    private var loudness: [Float] = []
    private var silenceRun = 0
    private var consumed = 0
    private var noiseFloor: Float = 0.001
    /// Where the last stretch ended, if that was at a short pause in a long turn.
    private var shortEnd: Int?
    /// Seconds behind such an end in which even a clipped "yep" belongs to the turn.
    private static let stillTurn = 0.7

    /// Seconds of audio seen so far.
    var position: Double { Double(consumed + leftover.count) / Double(Self.rate) }

    mutating func feed(_ samples: [Float]) -> [Chunk] {
        var chunks: [Chunk] = []
        leftover.append(contentsOf: samples)
        var offset = 0
        while leftover.count - offset >= Self.frame {
            let frame = leftover[offset..<offset + Self.frame]
            offset += Self.frame
            if let chunk = process(frame) { chunks.append(chunk) }
        }
        leftover.removeFirst(offset)
        return chunks
    }

    /// Ends the stream and returns the stretch in progress, if it holds speech.
    mutating func flush() -> Chunk? {
        defer {
            leftover = []
            preRoll = []
        }
        return close()
    }

    private mutating func process(_ frame: ArraySlice<Float>) -> Chunk? {
        var sum: Float = 0
        for sample in frame { sum += sample * sample }
        let rms = (sum / Float(frame.count)).squareRoot()
        let speaking = rms > max(cutting.quietest, noiseFloor * cutting.overNoise)
        let loud = rms > max(0.004, noiseFloor * 3)
        // The floor drops quickly to a quieter room and rises slowly, so speech does not drag it up.
        noiseFloor = rms < noiseFloor ? noiseFloor * 0.9 + rms * 0.1 : min(0.008, noiseFloor * 1.001 + 0.000_001)
        defer { consumed += frame.count }

        guard inSpeech else {
            if speaking {
                inSpeech = true
                currentStart = consumed - preRoll.count
                current = preRoll
                current.append(contentsOf: frame)
                loudness = Array(repeating: 0, count: preRoll.count / Self.frame) + [rms]
                preRoll = []
                speechFrames = 1
                loudFrames = loud ? 1 : 0
                silenceRun = 0
            } else {
                preRoll.append(contentsOf: frame)
                let limit = Self.preRollFrames * Self.frame
                if preRoll.count > limit { preRoll.removeFirst(preRoll.count - limit) }
            }
            return nil
        }

        current.append(contentsOf: frame)
        loudness.append(rms)
        if loud { loudFrames += 1 }
        if speaking {
            speechFrames += 1
            silenceRun = 0
        } else {
            silenceRun += 1
        }
        let frames = current.count / Self.frame
        let pause = frames >= cutting.longFrames ? Self.shortPauseFrames : Self.pauseFrames
        if silenceRun >= pause {
            let end = currentStart + current.count - silenceRun * Self.frame
            let chunk = close()
            shortEnd = pause == Self.shortPauseFrames && chunk != nil ? end : nil
            return chunk
        }
        if frames >= cutting.maxFrames { return cutting == .long ? close() : split() }
        return nil
    }

    /// Ends the stretch at its quietest recent point and goes on with the rest of it.
    private mutating func split() -> Chunk? {
        let count = loudness.count
        var best = (at: count - 3, level: Float.infinity)
        for middle in max(3, count - Self.searchFrames)..<(count - 5) {
            let level = loudness[middle - 2...middle + 2].reduce(0, +)
            if level < best.level { best = (middle, level) }
        }
        let cut = best.at * Self.frame
        let chunk = Chunk(
            start: Double(currentStart) / Double(Self.rate), samples: Array(current[..<cut]), isQuiet: loudFrames < Self.minSpeechFrames)
        current.removeFirst(cut)
        loudness.removeFirst(best.at)
        currentStart += cut
        speechFrames = loudness.count
        loudFrames = loudness.filter { $0 > max(0.004, noiseFloor * 3) }.count
        silenceRun = 0
        return chunk
    }

    private mutating func close() -> Chunk? {
        guard inSpeech else { return nil }
        defer {
            inSpeech = false
            current = []
            loudness = []
            speechFrames = 0
            loudFrames = 0
            silenceRun = 0
        }
        // 0.3 only cut like this after 20 s. After 9 s it happens in every other turn, and
        // a word that the pause was cut in front of must not be taken for a click.
        let spoken = loudness.firstIndex { $0 > 0 } ?? 0
        let isStillTurn = cutting == .close && speechFrames >= 2
            && shortEnd.map { Double(currentStart + spoken * Self.frame - $0) <= Self.stillTurn * Double(Self.rate) } == true
        guard speechFrames >= Self.minSpeechFrames || isStillTurn else { return nil }
        // Drop most of the closing pause; a little is kept so the last word is not clipped.
        let trim = max(0, silenceRun - Self.keepTrailingFrames) * Self.frame
        let samples = Array(current.prefix(current.count - trim))
        return Chunk(
            start: Double(currentStart) / Double(Self.rate), samples: samples, isQuiet: loudFrames < Self.minSpeechFrames)
    }
}

/// Finds microphone segments that are only the call coming out of the
/// speakers: said at the same time as a call segment, in nearly the same words.
enum EchoDetector {
    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Ids of microphone segments that repeat the call audio.
    static func echoes(in segments: [MeetingSegment]) -> Set<String> {
        let system = segments.filter { $0.track == .system }
        guard !system.isEmpty else { return [] }
        var found = Set<String>()
        for mic in segments where mic.track == .mic {
            let mine = words(mic.text)
            guard mine.count >= 3 else { continue }
            var heard: [String: Int] = [:]
            for other in system where other.start < mic.end + 1.5 && other.end > mic.start - 1.5 {
                for word in words(other.text) { heard[word, default: 0] += 1 }
            }
            guard !heard.isEmpty else { continue }
            var matched = 0
            for word in mine where (heard[word] ?? 0) > 0 {
                heard[word]! -= 1
                matched += 1
            }
            if Double(matched) / Double(mine.count) >= 0.6 { found.insert(mic.id) }
        }
        return found
    }
}
