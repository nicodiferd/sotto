import Accelerate
import Foundation

/// How someone talks, apart from what their voice sounds like: speed, pauses,
/// pitch and its movement, loudness rhythm, and how long they keep the floor.
/// Numbers only. It takes a good half minute of speech to mean anything, so
/// it is measured per voice over a whole meeting, never per sentence.
struct Cadence: Codable, Hashable {
    /// Vowel groups per second while talking, pauses left out.
    var rate: Float = 0
    /// Typical gap between words inside a turn, in seconds.
    var pauseLength: Float = 0
    /// Pauses per minute of talk.
    var pauseRate: Float = 0
    /// Typical pitch in semitones above 55 Hz.
    var pitch: Float = 0
    /// Distance between a low and a high pitch, in semitones.
    var pitchRange: Float = 0
    /// How fast the pitch moves, in semitones per second.
    var pitchMovement: Float = 0
    /// Spread of loudness while talking, in dB.
    var loudnessSpread: Float = 0
    /// Loudness peaks per second, which follow the syllables.
    var beat: Float = 0
    /// Typical length of a turn, in seconds.
    var turnLength: Float = 0
    /// Seconds of speech this was measured on.
    var seconds: Float = 0

    /// Speech below this says too little.
    static let enough: Float = 30

    /// The measures in a fixed order, on scales where differences add up.
    var features: [Float] {
        [
            rate, log(max(pauseLength, 0.05)), log(max(pauseRate, 0.5)), pitch, log(max(pitchRange, 0.5)),
            log(max(pitchMovement, 1)), loudnessSpread, beat, log(max(turnLength, 0.3)),
        ]
    }
    static let featureNames = [
        "speaking rate", "pause length", "pause frequency", "pitch", "pitch range", "pitch movement",
        "loudness spread", "loudness rhythm", "turn length",
    ]

    struct Word {
        var text: String
        var start: Double
        var end: Double
    }

    // MARK: Measuring

    /// Measures one voice. `spans` are the stretches where only this voice
    /// talks; `turns` hold its words, one array per turn.
    static func measure(samples: [Float], spans: [Range<Double>], turns: [[Word]]) -> Cadence {
        var cadence = Cadence()
        cadence.seconds = Float(spans.reduce(0) { $0 + $1.upperBound - $1.lowerBound })
        measureWords(turns, into: &cadence)
        measureSound(samples, spans: spans, into: &cadence)
        return cadence
    }

    private static func vowelGroups(_ word: String) -> Int {
        var count = 0
        var inside = false
        for letter in word.lowercased().folding(options: .diacriticInsensitive, locale: nil) {
            let vowel = "aeiouy".contains(letter)
            if vowel, !inside { count += 1 }
            inside = vowel
        }
        return max(1, count)
    }

    private static func measureWords(_ turns: [[Word]], into cadence: inout Cadence) {
        var vowels = 0
        var talking = 0.0
        var pauses: [Double] = []
        var lengths: [Double] = []
        for turn in turns where !turn.isEmpty {
            lengths.append(turn.last!.end - turn.first!.start)
            // One word replies have no speed worth measuring.
            guard turn.count >= 4 else { continue }
            vowels += turn.reduce(0) { $0 + vowelGroups($1.text) }
            talking += turn.last!.end - turn.first!.start
            for (word, next) in zip(turn, turn.dropFirst()) {
                let gap = next.start - word.end
                if gap >= 0.2 {
                    pauses.append(min(gap, 3))
                    talking -= gap
                }
            }
        }
        cadence.rate = talking > 1 ? Float(Double(vowels) / talking) : 0
        cadence.pauseLength = Float(median(pauses) ?? 0)
        cadence.pauseRate = talking > 1 ? Float(Double(pauses.count) / talking * 60) : 0
        cadence.turnLength = Float(median(lengths.filter { $0 > 0.5 }) ?? 0)
    }

    private static func measureSound(_ samples: [Float], spans: [Range<Double>], into cadence: inout Cadence) {
        let rate = Double(AudioJournal.sampleRate)
        var pitches: [Float] = []
        var movement: [Float] = []
        var levels: [Float] = []
        var peaks = 0
        var heard = 0.0
        // Two minutes are plenty for stable numbers.
        for span in spans.sorted(by: { $0.upperBound - $0.lowerBound > $1.upperBound - $1.lowerBound }) {
            guard heard < 120 else { break }
            let from = max(0, Int(span.lowerBound * rate))
            let to = min(samples.count, Int(min(span.upperBound, span.lowerBound + 20) * rate))
            guard to - from > Int(rate / 2) else { continue }
            let piece = Array(samples[from..<to])
            heard += Double(piece.count) / rate
            let loudness = Self.levels(piece)
            let top = percentile(loudness, 0.95) ?? 0
            levels += loudness.filter { $0 > top - 30 }.map { $0 - top }
            peaks += Self.peaks(loudness, floor: top - 25)
            var last: Float?
            for value in Self.pitchTrack(piece) {
                if let value {
                    pitches.append(value)
                    // A jump of an octave is the tracker slipping, not the voice.
                    if let last, abs(value - last) < 4 { movement.append(abs(value - last) / 0.02) }
                }
                last = value
            }
        }
        guard heard > 0 else { return }
        cadence.pitch = percentile(pitches, 0.5) ?? 0
        cadence.pitchRange = (percentile(pitches, 0.9) ?? 0) - (percentile(pitches, 0.1) ?? 0)
        cadence.pitchMovement = movement.isEmpty ? 0 : movement.reduce(0, +) / Float(movement.count)
        if levels.count > 1 {
            let mean = levels.reduce(0, +) / Float(levels.count)
            cadence.loudnessSpread =
                (levels.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(levels.count)).squareRoot()
        }
        cadence.beat = Float(Double(peaks) / heard)
    }

    /// Loudness in dB every 10 ms.
    private static func levels(_ samples: [Float]) -> [Float] {
        let hop = AudioJournal.sampleRate / 100
        let window = hop * 2
        var out: [Float] = []
        out.reserveCapacity(samples.count / hop)
        samples.withUnsafeBufferPointer { buffer in
            var index = 0
            while index + window <= buffer.count {
                var power: Float = 0
                vDSP_measqv(buffer.baseAddress! + index, 1, &power, vDSP_Length(window))
                out.append(10 * log10(max(power, 1e-10)))
                index += hop
            }
        }
        return out
    }

    /// Bumps in the smoothed loudness that stand at least 2 dB above the dip before them.
    private static func peaks(_ levels: [Float], floor: Float) -> Int {
        guard levels.count > 8 else { return 0 }
        var smooth = levels
        for index in 2..<levels.count - 2 {
            smooth[index] = (levels[index - 2] + levels[index - 1] + levels[index] + levels[index + 1] + levels[index + 2]) / 5
        }
        var count = 0
        var low = smooth[0]
        for index in 1..<smooth.count - 1 {
            low = min(low, smooth[index])
            if smooth[index] > floor, smooth[index] >= smooth[index - 1], smooth[index] > smooth[index + 1],
                smooth[index] - low >= 2
            {
                count += 1
                low = smooth[index]
            }
        }
        return count
    }

    /// Pitch in semitones above 55 Hz every 20 ms, nil where nothing is voiced.
    /// Normalized autocorrelation at 8 kHz, 65 to 400 Hz.
    static func pitchTrack(_ samples: [Float]) -> [Float?] {
        let half = samples.count / 2
        guard half > 700 else { return [] }
        var low = [Float](repeating: 0, count: half)
        for index in 0..<half { low[index] = (samples[index * 2] + samples[index * 2 + 1]) / 2 }
        let window = 320
        let shortest = 20
        let longest = 123
        var out: [Float?] = []
        low.withUnsafeBufferPointer { buffer in
            let base = buffer.baseAddress!
            var scores = [Float](repeating: 0, count: longest + 1)
            var start = 0
            while start + window + longest <= half {
                defer { start += 160 }
                var energy: Float = 0
                vDSP_svesq(base + start, 1, &energy, vDSP_Length(window))
                guard energy / Float(window) > 1e-6 else {
                    out.append(nil)
                    continue
                }
                var best: Float = 0
                for lag in shortest...longest {
                    var product: Float = 0
                    var other: Float = 0
                    vDSP_dotpr(base + start, 1, base + start + lag, 1, &product, vDSP_Length(window))
                    vDSP_svesq(base + start + lag, 1, &other, vDSP_Length(window))
                    scores[lag] = product / max((energy * other).squareRoot(), 1e-9)
                    best = max(best, scores[lag])
                }
                guard best > 0.6 else {
                    out.append(nil)
                    continue
                }
                // The shortest lag that is nearly as good is the pitch; longer ones are its multiples.
                var chosen = shortest
                for lag in shortest + 1..<longest
                where scores[lag] > best * 0.9 && scores[lag] >= scores[lag - 1] && scores[lag] >= scores[lag + 1] {
                    chosen = lag
                    break
                }
                guard chosen > shortest else {
                    out.append(nil)
                    continue
                }
                out.append(12 * log2(8_000 / Float(chosen) / 55))
            }
        }
        return out
    }

    // MARK: Small helpers

    private static func median(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.sorted()[values.count / 2]
    }

    private static func percentile(_ values: [Float], _ share: Float) -> Float? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Float(sorted.count) * share))]
    }

    /// Several measurements of one person as one, longer ones counting more.
    static func average(_ all: [Cadence]) -> Cadence? {
        let total = all.reduce(Float(0)) { $0 + $1.seconds }
        guard total > 0 else { return nil }
        func mean(_ path: KeyPath<Cadence, Float>) -> Float {
            all.reduce(Float(0)) { $0 + $1[keyPath: path] * $1.seconds } / total
        }
        return Cadence(
            rate: mean(\.rate), pauseLength: mean(\.pauseLength), pauseRate: mean(\.pauseRate), pitch: mean(\.pitch),
            pitchRange: mean(\.pitchRange), pitchMovement: mean(\.pitchMovement),
            loudnessSpread: mean(\.loudnessSpread), beat: mean(\.beat), turnLength: mean(\.turnLength),
            seconds: total)
    }
}
