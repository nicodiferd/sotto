import Foundation

/// Compares ways of cutting a meeting into stretches, on the AMI recordings of
/// the voice evaluation: `--selftest --bench cutting --split validation [--minutes 6]`.
@MainActor
enum CuttingBench {
    static func run() async -> Int32 {
        let entries = VoiceEvaluation.entries().filter { $0.id != "IB4002" }
        // One meeting per group of people.
        let picked = Dictionary(grouping: entries, by: \.group).values.compactMap { $0.min { $0.id < $1.id } }.sorted { $0.id < $1.id }
        let seconds = (VoiceEvaluation.argument(after: "--minutes").flatMap(Double.init) ?? 6) * 60
        let parts = Set((VoiceEvaluation.argument(after: "--variants") ?? "v3").split(separator: "+").map(String.init))
        guard !picked.isEmpty else { VoiceEvaluation.say("No recordings."); return 1 }
        do {
            let model = try await DictationBench.Listener(parts).loaded()
            print("recording                      words   error long   error short   quiet: words right / heard, stretches")
            var sums: [String: (words: Int, long: Int, short: Int)] = [:]
            for entry in picked {
                let spoken = try VoiceEvaluation.words(entry).filter { $0.s > 5 && $0.e < seconds }
                for (file, gain) in [("headset", Float(1)), ("near-table", 1), ("near-table", 0.18)] {
                    let folder = VoiceEvaluation.folder(entry)
                    var audio = Array(try VoiceEvaluation.audio(folder.appendingPathComponent("\(file).wav")).prefix(Int(seconds * 16_000)))
                    if gain != 1 {
                        // A quiet room heard from further away: the voices sink towards the microphone's own noise.
                        var seed: UInt64 = 5
                        audio = audio.map {
                            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                            return $0 * gain + (Float(seed >> 40) / Float(1 << 24) - 0.5) * 0.0008
                        }
                    }
                    let mine = spoken.filter { file != "headset" || $0.p == entry.owner }
                    let wanted = DictationScore.words(mine.map(\.w).joined(separator: " "))
                    var errors: [Int] = []
                    var quiet = (0, 0, 0)
                    for cutting in [SpeechSegmenter.Cutting.long, .close] {
                        var segmenter = SpeechSegmenter(cutting)
                        var chunks = segmenter.feed(audio)
                        if let last = segmenter.flush() { chunks.append(last) }
                        var text = ""
                        for chunk in chunks {
                            let decoded = try await model.decode(chunk.samples)
                            let sure = HeardWords(tokens: decoded.tokens).sure
                            // As in a meeting: a quiet stretch the model is hardly sure of is only the room.
                            if chunk.isQuiet, !sure.isEmpty, sure.reduce(0, +) / Float(sure.count) < 0.4 { continue }
                            let heard = decoded.text
                            text += " " + heard
                            if chunk.isQuiet {
                                let near = Set(DictationScore.words(mine.filter { $0.e > chunk.start - 0.5 && $0.s < chunk.end + 0.5 }.map(\.w).joined(separator: " ")))
                                let words = DictationScore.words(heard)
                                quiet = (quiet.0 + words.filter(near.contains).count, quiet.1 + words.count, quiet.2 + 1)
                            }
                        }
                        let heard = DictationScore.words(text)
                        errors.append(DictationScore.distance(wanted, heard))
                    }
                    let name = file + (gain == 1 ? "" : " far away")
                    var sum = sums[name] ?? (0, 0, 0)
                    sum = (sum.words + wanted.count, sum.long + errors[0], sum.short + errors[1])
                    sums[name] = sum
                    func rate(_ part: Int, _ all: Int) -> String { String(format: "%.1f%%", 100 * Double(part) / Double(max(1, all))) }
                    VoiceEvaluation.say("\(entry.id) \(name)".padding(toLength: 30, withPad: " ", startingAt: 0)
                        + " \(wanted.count)   \(rate(errors[0], wanted.count))   \(rate(errors[1], wanted.count))   \(quiet.0) / \(quiet.1), \(quiet.2)")
                }
            }
            for (name, sum) in sums.sorted(by: { $0.key < $1.key }) {
                VoiceEvaluation.say(String(format: "all %@: %d words, long %.1f%%, short %.1f%%", name, sum.words,
                    100 * Double(sum.long) / Double(sum.words), 100 * Double(sum.short) / Double(sum.words)))
            }
        } catch {
            VoiceEvaluation.say("Stopped: \(error)")
            return 1
        }
        return 0
    }
}
