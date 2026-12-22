import FluidAudio
import Foundation

/// Listens to one recording while it is being made, a chunk at a time, and
/// ends up with exactly what listening to the whole recording gives.
/// Owned by `SpeakerSeparator`, which runs one call at a time.
final class LiveEar {
    /// What has been heard so far. All eight voices keep their place, so a
    /// voice has the same number for as long as the meeting runs.
    struct Heard {
        var track: MeetingSegment.Track
        var voices = VoiceTrack()
        /// Seconds of audio the voices are known for.
        var known = 0.0
        /// Seconds of audio read from the recording.
        var read = 0.0
    }

    /// Stretches that just ended where only one voice talks, and their sound.
    struct Solo {
        var audio: [Float] = []
        var spans: [Range<Double>] = []
        fileprivate var voices: [Int] = []
        fileprivate var starts: [Double] = []
    }

    static let voices = 8
    /// A print needs at most this much of a stretch.
    private static let longest = 500

    let track: MeetingSegment.Track
    private let reader: AudioJournalReader
    private let diarizer: Nemotron3Diarizer
    private(set) var heard: Heard

    /// Audio that may still be needed for a print, and where it starts.
    private var audio: [Float] = []
    /// Read from disk, not listened to yet: a gap is one long chunk of silence.
    private var waiting: [Float] = []
    private var taken = 0
    private var audioStart = 0
    /// The voice talking alone right now, and since which frame.
    private var solo: Int?
    private var soloStart = 0
    private var soloTaken = false
    private var scanned = 0

    init(track: MeetingSegment.Track, url: URL, vault: Vault, models: Nemotron3Models, config: Nemotron3Config) throws {
        self.track = track
        reader = try AudioJournalReader(url: url, vault: vault)
        diarizer = Nemotron3Diarizer(config: config, models: models)
        heard = Heard(track: track)
        heard.voices.activity = Array(repeating: [], count: Self.voices)
        heard.voices.prints = Array(repeating: [], count: Self.voices)
    }

    /// Reads up to `seconds` more and listens to what is complete.
    func advance(seconds: Double) throws -> Solo {
        let wanted = Int(seconds * Double(AudioJournal.sampleRate))
        if waiting.count < wanted { waiting += try reader.next(Double(wanted - waiting.count) / Double(AudioJournal.sampleRate)) }
        let samples = Array(waiting.prefix(wanted))
        waiting.removeFirst(samples.count)
        guard !samples.isEmpty else { return Solo() }
        audio += samples
        taken += samples.count
        heard.read = Double(taken) / Double(AudioJournal.sampleRate)
        diarizer.appendAudio(samples)
        for chunk in try diarizer.processBufferedAudio() { add(chunk) }
        return scan(final: false)
    }

    /// The recording is over: the last, shorter chunk.
    func end() throws -> Solo {
        for chunk in try diarizer.finishStream() { add(chunk) }
        return scan(final: true)
    }

    private func add(_ chunk: Nemotron3ChunkResult) {
        for voice in 0..<Self.voices {
            heard.voices.activity[voice] += SpeakerSeparator.row(voice, chunk.probabilities, frames: chunk.frameCount)
        }
        heard.known = Double(heard.voices.activity[0].count) * VoiceTrack.frame
    }

    /// Finds the stretches that ended since the last look.
    private func scan(final: Bool) -> Solo {
        var out = Solo()
        let rate = AudioJournal.sampleRate
        let perFrame = Int(VoiceTrack.frame * Double(rate))
        func take(until end: Int) {
            defer { soloTaken = true }
            guard let voice = solo, !soloTaken else { return }
            let from = Double(soloStart) * VoiceTrack.frame
            let to = Double(end) * VoiceTrack.frame
            guard to - from >= SpeakerSeparator.shortestPrint else { return }
            let stop = min(to, from + 10)
            let lower = max(0, soloStart * perFrame - audioStart)
            let upper = min(audio.count, Int((stop * Double(rate)).rounded()) - audioStart)
            guard upper > lower else { return }
            // Each stretch as its own piece of audio, back to back.
            let begin = Double(out.audio.count) / Double(rate)
            out.audio += audio[lower..<upper]
            out.spans.append(begin..<Double(out.audio.count) / Double(rate))
            out.voices.append(voice)
            out.starts.append(from)
        }
        let rows = heard.voices.activity
        let frames = rows[0].count
        for frame in scanned..<frames {
            var alone: Int?
            var several = false
            for voice in 0..<Self.voices where rows[voice][frame] >= 128 {
                if alone != nil { several = true }
                alone = voice
            }
            let now = several ? nil : alone
            if now != solo {
                take(until: frame)
                (solo, soloStart, soloTaken) = (now, frame, false)
            } else if solo != nil, !soloTaken, frame - soloStart == Self.longest {
                take(until: frame)
            }
        }
        scanned = frames
        if final { take(until: frames) }
        // Keep what an open stretch, or the audio not yet known, still needs.
        let needed = (solo != nil && !soloTaken ? soloStart : frames) * perFrame
        if needed - audioStart > rate * 5 {
            let drop = min(audio.count, needed - audioStart)
            audio.removeFirst(drop)
            audioStart += drop
        }
        return out
    }

    /// Files the prints of the stretches from `scan` under their voices.
    func keep(_ prints: [VoiceTrack.Print], from solo: Solo) {
        for print in prints {
            guard let index = solo.spans.firstIndex(where: { $0.lowerBound == print.start }) else { continue }
            var print = print
            let length = print.end - print.start
            print.start = solo.starts[index]
            print.end = print.start + length
            heard.voices.prints[solo.voices[index]].append(print)
        }
    }

    /// The same shape a whole recording gives: only voices that talk, their
    /// longest stretches first.
    func finished() -> VoiceTrack {
        var out = VoiceTrack()
        for voice in 0..<Self.voices where heard.voices.activity[voice].contains(where: { $0 >= 128 }) {
            out.activity.append(heard.voices.activity[voice])
            out.prints.append(
                Array(
                    heard.voices.prints[voice].enumerated()
                        .sorted { ($1.element.seconds, $0.offset) < ($0.element.seconds, $1.offset) }
                        .map(\.element).prefix(SpeakerSeparator.printsPerVoice)))
        }
        return out
    }
}
