import AVFoundation
import Foundation

/// Compares ways of telling people apart on public recordings with known
/// speakers. Developer command; see docs/voice-evaluation.md.
///
///     Sotto --selftest --voice-eval listen --split validation     hear every recording once
///     Sotto --selftest --voice-eval score --split validation      run the methods and compare
///     Sotto --selftest --voice-eval analyze --split validation    measurements for calibration
@MainActor
enum VoiceEvaluation {
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/sotto-eval", isDirectory: true)

    struct Entry: Codable {
        var id: String
        var split: String
        var group: String
        var owner: String
        var beside: String
        var people: [String]
        var seconds: Double
        var dictations: [String]
    }

    struct SpokenWord: Codable {
        var w: String
        var s: Double
        var e: Double
        var p: String
    }

    /// One stretch of speech as the speech model heard it, kept between runs
    /// so that every method is scored on exactly the same words.
    struct HeardChunk: Codable {
        var start: Double
        var end: Double
        var text: String
        var words: [WordTime]
    }

    static func argument(after flag: String) -> String? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    static func say(_ text: String) {
        print(text)
        fflush(stdout)
    }

    static func entries() -> [Entry] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("ami/audio/manifest.json")),
            let all = try? JSONDecoder().decode([Entry].self, from: data)
        else { return [] }
        let split = argument(after: "--split") ?? "validation"
        let only = argument(after: "--only").map { Set($0.split(separator: ",").map(String.init)) }
        return all.filter { $0.split == split && (only?.contains($0.id) ?? true) }.sorted { $0.id < $1.id }
    }

    static func folder(_ entry: Entry) -> URL { root.appendingPathComponent("ami/audio/\(entry.id)") }

    /// 16 kHz mono samples, rounded exactly as Sotto's own audio journal rounds them.
    static func audio(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { return [] }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else { return [] }
        return (0..<Int(buffer.frameLength)).map { Float(Int16(max(-1, min(1, channel[$0])) * 32767)) / 32768 }
    }

    static func words(_ entry: Entry) throws -> [SpokenWord] {
        try JSONDecoder().decode([SpokenWord].self, from: Data(contentsOf: folder(entry).appendingPathComponent("words.json")))
    }

    static func heard(_ entry: Entry, _ file: String, samples: [Float], model: AppModel) async throws -> [HeardChunk] {
        let cache = root.appendingPathComponent("cache/\(entry.id)/\(file).words.json")
        if let data = try? Data(contentsOf: cache) { return try JSONDecoder().decode([HeardChunk].self, from: data) }
        var segmenter = SpeechSegmenter()
        var chunks: [HeardChunk] = []
        var stretches = segmenter.feed(samples)
        if let last = segmenter.flush() { stretches.append(last) }
        for stretch in stretches {
            guard let heard = try? await model.transcriber.hear(stretch.samples), !heard.text.isEmpty else { continue }
            chunks.append(HeardChunk(start: stretch.start, end: stretch.end, text: heard.text, words: heard.words))
        }
        try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(chunks).write(to: cache)
        return chunks
    }

    static func run(model: AppModel) async -> Int32 {
        await model.loadSpeechModel()
        guard model.models.speech == .ready else {
            say("The speech model is not ready.")
            return 1
        }
        switch argument(after: "--voice-eval") {
        case "analyze": return await analyze(model)
        case "listen": return await listenAll(model)
        case "score": return await score(model)
        default:
            say("Unknown step.")
            return 1
        }
    }

    // MARK: Measurements for calibration

    private struct Voice: Codable {
        struct Sample: Codable {
            var s: Double
            var e: Double
            var v: [Float]
        }
        var spans: [[Double]]
        var prints: [Sample]
        var cadence: Cadence
    }

    private struct Analysis: Codable {
        struct Word: Codable {
            var w: String
            var s: Double
            var e: Double
            var c: Int
            var v: Int?
        }
        var words: [Word]
        var voices: [Voice]
        var seconds: Double
    }

    private static func analyze(_ model: AppModel) async -> Int32 {
        let separator = SpeakerSeparator()
        let engine = SpeakerSeparator.Engine(rawValue: argument(after: "--engine") ?? "nemotron") ?? .nemotron
        let files = (argument(after: "--files") ?? "far-table,near-table,headset,call,pair,call-two,headset-leak")
            .split(separator: ",").map(String.init)
        let tag = argument(after: "--tag") ?? engine.rawValue
        for entry in entries() {
            for file in files {
                let out = root.appendingPathComponent("cache/\(entry.id)/\(file).\(tag).json")
                if FileManager.default.fileExists(atPath: out.path) { continue }
                do {
                    let samples = try audio(folder(entry).appendingPathComponent(file + ".wav"))
                    let started = Date()
                    let chunks = try await heard(entry, file, samples: samples, model: model)
                    let transcribed = Date()
                    let track = try await separator.listen(to: samples, engine: engine, recheck: false)
                    let listened = Date()
                    var words: [Analysis.Word] = []
                    for (number, chunk) in chunks.enumerated() {
                        for (text, time) in zip(WordTime.split(chunk.text), chunk.words) {
                            words.append(.init(w: text, s: chunk.start + time.start, e: chunk.start + time.end, c: number))
                        }
                    }
                    let credit = WordCredit.voices(for: words.map { WordTime(start: $0.s, end: $0.e) }, in: track)
                    for index in words.indices { words[index].v = credit[index] }
                    let voices = (0..<track.count).map { voice in
                        Voice(
                            spans: track.spans(voice).map { [$0.lowerBound, $0.upperBound] },
                            prints: track.prints[voice].map { .init(s: $0.start, e: $0.end, v: $0.vector) },
                            cadence: Cadence.measure(
                                samples: samples, spans: track.spans(voice, solo: true),
                                turns: turns(words, voice: voice)))
                    }
                    let measured = Date()
                    try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try JSONEncoder().encode(
                        Analysis(words: words, voices: voices, seconds: listened.timeIntervalSince(transcribed))
                    ).write(to: out)
                    say(String(
                        format: "%@ %@ %.0f min: words %.1f s, voices %.1f s (%d heard), cadence %.1f s", entry.id, file,
                        Double(samples.count) / 960_000, transcribed.timeIntervalSince(started),
                        listened.timeIntervalSince(transcribed), track.count, measured.timeIntervalSince(listened)))
                } catch {
                    say("\(entry.id) \(file): \(error)")
                }
            }
        }
        return 0
    }

    private static func turns(_ words: [Analysis.Word], voice: Int) -> [[Cadence.Word]] {
        var out: [[Cadence.Word]] = []
        var last = -1
        for (index, word) in words.enumerated() where word.v == voice {
            let item = Cadence.Word(text: word.w, start: word.s, end: word.e)
            if last == index - 1, last >= 0, let end = out.last?.last?.end, word.s - end < 2 {
                out[out.count - 1].append(item)
            } else {
                out.append([item])
            }
            last = index
        }
        return out
    }
}
