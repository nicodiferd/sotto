import Foundation

/// `--bench empty [--split tuning]`: what helps a quiet dictation that came
/// back empty. Takes the quiet and whispered clips of
/// docs/dictation-evaluation.md, lowers them further towards the noise of a
/// quiet room, and tries those that nothing was heard in once more in several
/// ways. The clips without a voice say what each way invents.
@MainActor
enum QuietBench {
    struct Way {
        let name: String
        var isOther = false
        var isRaised = false
        var isPadded = false
    }
    static let ways = [
        Way(name: "again"), Way(name: "silence around", isPadded: true), Way(name: "raised", isRaised: true),
        Way(name: "raised, silence around", isRaised: true, isPadded: true), Way(name: "other model", isOther: true),
        Way(name: "other model, silence around", isOther: true, isPadded: true),
        Way(name: "other model, raised, silence around", isOther: true, isRaised: true, isPadded: true),
    ]

    static func run() async -> Int32 {
        guard let manifest = DictationBench.manifest() else {
            print("FAIL  no clips: scripts/dictation_eval_prepare.py")
            return 1
        }
        do {
            let (ultra, v3) = (Transcriber(), Transcriber())
            try await ultra.use(.ultra) { _ in }
            try await v3.use(.v3) { _ in }
            func hear(_ way: Way, _ samples: [Float]) async throws -> Transcriber.Decoded {
                try await (way.isOther ? v3 : ultra).decode(way.isRaised ? HearStep.raised(samples) : samples, extraPadding: way.isPadded)
            }
            let clips = manifest.clips.filter { ["quiet", "whisper"].contains($0.set) }
            for isShort in [false, true] {
                print(isShort ? "\nOnly the first words, about a second and a half:" : "\nWhole sentences:")
                for drop in [0, 6, 12, 18, 24] {
                    var empty: [(wanted: [String], samples: [Float])] = []
                    var random = Seeded(state: 7)
                    for clip in clips {
                        var sound = try DictationBench.audio(clip)
                        var wanted = plain(clip.text)
                        if isShort {
                            // From where the voice begins. What the clip says at its usual level is what was meant.
                            let top = stride(from: 0, to: sound.count - 320, by: 320).map { MicSound(Array(sound[$0..<$0 + 320])).decibels }
                            let begins = (top.firstIndex { $0 > (top.max() ?? 0) - 20 } ?? 0) * 320
                            sound = Array(sound[max(0, begins - 3_200)..<min(sound.count, begins + 24_000)])
                            wanted = plain(try await hear(ways[0], sound).text)
                            guard !wanted.isEmpty else { continue }
                        }
                        let factor = Float(pow(10, -Double(drop) / 20))
                        let samples = sound.map { $0 * factor + (drop == 0 ? 0 : random.noise() * 0.000_25) }
                        if try await hear(ways[0], samples).text.isEmpty { empty.append((wanted, samples)) }
                    }
                    let heard = empty.filter { HearStep.hasVoice($0.samples) }.count
                    print("\(drop) dB lower: \(empty.count) of \(clips.count) came back empty. A voice in \(heard) of them, over the old line in \(empty.filter { isOverOldLine($0.samples) }.count)")
                    for way in ways.dropFirst() where !empty.isEmpty {
                        var (some, right, words, mayHear) = (0, 0, 0, 0)
                        for one in empty {
                            let text = plain(try await hear(way, one.samples).text)
                            if !text.isEmpty { some += 1 }
                            words += one.wanted.count
                            let good = max(0, one.wanted.count - DictationScore.distance(text, one.wanted))
                            right += good
                            if good > 0, HearStep.hasVoice(one.samples) { mayHear += 1 }
                        }
                        print("  \(way.name): text for \(some), \(words == 0 ? 0 : right * 100 / words)% of the words right, some right in \(mayHear) with a voice")
                    }
                }
            }
            let without = manifest.clips.filter { $0.set == "silence" }
            var samples = try without.map { try DictationBench.audio($0) }
            // Quiet rooms too, at three levels.
            var random = Seeded(state: 11)
            for index in 0..<30 { samples.append((0..<48_000).map { _ in random.noise() * [0.000_1, 0.000_4, 0.002][index % 3] }) }
            print("\nNobody speaks in \(samples.count) recordings. A voice is suspected in \(samples.filter(HearStep.hasVoice).count)")
            for way in ways {
                var (invented, suspected) = ([String](), 0)
                for one in samples {
                    let text = try await hear(way, one).text
                    guard !text.isEmpty else { continue }
                    invented.append(text)
                    if HearStep.hasVoice(one) { suspected += 1 }
                }
                print("  \(way.name): words in \(invented.count), in \(suspected) of the suspected ones \(invented)")
            }
            return 0
        } catch {
            print("FAIL  \(error.localizedDescription)")
            return 1
        }
    }

    private static func plain(_ text: String) -> [String] { text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }

    /// What decided before: a tenth of a second above -40 dB.
    static func isOverOldLine(_ samples: [Float]) -> Bool {
        stride(from: 0, to: samples.count - 319, by: 320).filter { start in
            (samples[start..<start + 320].reduce(0) { $0 + $1 * $1 } / 320).squareRoot() > 0.01
        }.count >= 5
    }

    /// The same noise in every run.
    struct Seeded {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }
        /// Normally distributed.
        mutating func noise() -> Float { Float((-2 * log(max(next(), 1e-12))).squareRoot() * cos(2 * .pi * next())) }
    }
}
