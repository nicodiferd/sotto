import AVFoundation
import Foundation

/// Compares ways of telling people apart on public recordings with known
/// speakers. Developer command; see docs/voice-evaluation.md.
///
///     Sotto --selftest --voice-eval listen --split validation     hear every recording once
///     Sotto --selftest --voice-eval score --split validation      run the methods and compare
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

    /// `--speech v3 --cutting long` are the transcripts of 0.3, which the numbers
    /// up to there were measured with. Without them, 0.4's.
    private static let cutting: SpeechSegmenter.Cutting = argument(after: "--cutting") == "long" ? .long : argument(after: "--cutting") == "close" ? .close : .short
    private static let isUltra = argument(after: "--speech") != "v3"

    static func wordsFile(_ entry: Entry, _ file: String) -> URL {
        let kind = !isUltra && cutting == .long ? "" : ".\(isUltra ? "ultra" : "v3").\(cutting)"
        return root.appendingPathComponent("cache/\(entry.id)/\(file)\(kind).words.json")
    }

    static func heard(_ entry: Entry, _ file: String, samples: [Float], model: AppModel) async throws -> [HeardChunk] {
        let cache = wordsFile(entry, file)
        if let data = try? Data(contentsOf: cache) { return try JSONDecoder().decode([HeardChunk].self, from: data) }
        var segmenter = SpeechSegmenter(cutting)
        var chunks: [HeardChunk] = []
        var stretches = segmenter.feed(samples)
        if let last = segmenter.flush() { stretches.append(last) }
        for stretch in stretches {
            guard let heard = try? await model.transcriber.hear(stretch.samples), !heard.text.isEmpty,
                !(stretch.isQuiet && heard.isGuess) else { continue }
            chunks.append(HeardChunk(start: stretch.start, end: stretch.end, text: heard.text, words: heard.words))
        }
        try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(chunks).write(to: cache)
        return chunks
    }

    static func run(model: AppModel) async -> Int32 {
        // Transcripts are reused; only hearing the recordings needs the speech model.
        let step = argument(after: "--voice-eval") ?? ""
        model.settings.setOn(.ultraModel, isUltra)
        if !["live", "same"].contains(step) { await model.loadSpeechModel() }
        guard ["live", "same"].contains(step) || model.models.speech == .ready else {
            say("The speech model is not ready.")
            return 1
        }
        switch argument(after: "--voice-eval") {
        case "listen": return await listenAll(model)
        case "score": return await score(model)
        case "live": return await liveAll(model)
        case "same": return await compareEars(model)
        default:
            say("Unknown step.")
            return 1
        }
    }
}
