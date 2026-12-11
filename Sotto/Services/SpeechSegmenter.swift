import Foundation

/// Cuts a continuous 16 kHz stream into stretches of speech, so a long
/// meeting can be transcribed piece by piece while it is still going.
///
/// A stretch ends at a pause. Loudness is measured against a noise floor that
/// follows the room, so a steady hum is not mistaken for speech. The same
/// audio always produces the same cuts, which is what lets crash recovery
/// pick up exactly where the live transcript stopped.
struct SpeechSegmenter {
    struct Chunk {
        /// Seconds from the start of the stream.
        let start: Double
        let samples: [Float]

        var end: Double { start + Double(samples.count) / Double(AudioJournal.sampleRate) }
    }

    private static let rate = AudioJournal.sampleRate
    /// 20 ms.
    private static let frame = rate / 50
    private static let preRollFrames = 15
    /// A pause this long ends a stretch.
    private static let pauseFrames = 35
    /// Past this length, a much shorter pause is enough.
    private static let longFrames = 20 * 50
    private static let shortPauseFrames = 12
    private static let maxFrames = 30 * 50
    /// Less speech than this is a click or a cough, not something to transcribe.
    private static let minSpeechFrames = 10
    private static let keepTrailingFrames = 10

    private var leftover: [Float] = []
    private var preRoll: [Float] = []
    private var current: [Float] = []
    private var currentStart = 0
    private var inSpeech = false
    private var speechFrames = 0
    private var silenceRun = 0
    private var consumed = 0
    private var noiseFloor: Float = 0.001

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
        let speaking = rms > max(0.004, noiseFloor * 3)
        // The floor drops quickly to a quieter room and rises slowly, so speech does not drag it up.
        noiseFloor = rms < noiseFloor ? noiseFloor * 0.9 + rms * 0.1 : min(0.008, noiseFloor * 1.001 + 0.000_001)
        defer { consumed += frame.count }

        guard inSpeech else {
            if speaking {
                inSpeech = true
                currentStart = consumed - preRoll.count
                current = preRoll
                current.append(contentsOf: frame)
                preRoll = []
                speechFrames = 1
                silenceRun = 0
            } else {
                preRoll.append(contentsOf: frame)
                let limit = Self.preRollFrames * Self.frame
                if preRoll.count > limit { preRoll.removeFirst(preRoll.count - limit) }
            }
            return nil
        }

        current.append(contentsOf: frame)
        if speaking {
            speechFrames += 1
            silenceRun = 0
        } else {
            silenceRun += 1
        }
        let frames = current.count / Self.frame
        let pause = frames >= Self.longFrames ? Self.shortPauseFrames : Self.pauseFrames
        if silenceRun >= pause || frames >= Self.maxFrames { return close() }
        return nil
    }

    private mutating func close() -> Chunk? {
        guard inSpeech else { return nil }
        defer {
            inSpeech = false
            current = []
            speechFrames = 0
            silenceRun = 0
        }
        guard speechFrames >= Self.minSpeechFrames else { return nil }
        // Drop most of the closing pause; a little is kept so the last word is not clipped.
        let trim = max(0, silenceRun - Self.keepTrailingFrames) * Self.frame
        let samples = Array(current.prefix(current.count - trim))
        return Chunk(start: Double(currentStart) / Double(Self.rate), samples: samples)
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
