import FluidAudio
import Foundation

/// The voices heard in one source (the microphone or the call audio).
struct VoiceTrack: Codable {
    /// Seconds per activity frame.
    static let frame = 0.02

    struct Print: Codable {
        var start: Double
        var end: Double
        /// Unit length numbers describing the sound of the voice.
        var vector: [Float]
        var seconds: Double { end - start }
    }

    /// How surely each voice talks in each frame, 0 to 255. Several voices can talk at once.
    var activity: [[UInt8]] = []
    /// Prints of single stretches where only that voice talks, longest first.
    var prints: [[Print]] = []

    var count: Int { activity.count }

    /// Stretches where a voice is talking.
    func spans(_ voice: Int, solo: Bool = false) -> [Range<Double>] {
        var out: [Range<Double>] = []
        var start: Int?
        let frames = activity[voice].count
        for index in 0...frames {
            let on = index < frames && activity[voice][index] >= 128
                && (!solo || !activity.indices.contains { $0 != voice && activity[$0][index] >= 128 })
            if on, start == nil { start = index }
            if !on, let from = start {
                out.append(Double(from) * Self.frame..<Double(index) * Self.frame)
                start = nil
            }
        }
        return out
    }

    /// What a voice sounds like over the whole recording. Longer turns count
    /// more, and the turns that fit worst are left out: they are often two
    /// people at once.
    func summary(_ voice: Int) -> [Float]? {
        guard voice < prints.count else { return nil }
        return Self.center(prints[voice])
    }

    static func center(_ prints: [Print]) -> [Float]? {
        guard let size = prints.first?.vector.count else { return nil }
        func mean(_ some: [Print]) -> [Float] {
            var sum = [Float](repeating: 0, count: size)
            for print in some {
                let weight = Float(min(print.seconds, 5))
                for index in 0..<size { sum[index] += print.vector[index] * weight }
            }
            return VoicePrints.normalized(sum)
        }
        let first = mean(prints)
        guard prints.count >= 4 else { return first }
        let fits = prints.map { VoicePrints.similarity($0.vector, first) }.sorted()
        let line = fits[Int(Double(fits.count) * 0.3)]
        return mean(prints.filter { VoicePrints.similarity($0.vector, first) >= line })
    }

    /// How much the turns of a voice sound like one person, from -1 to 1.
    static func steadiness(_ prints: [Print]) -> Float {
        guard let center = center(prints) else { return -1 }
        let weights = prints.map { Float(min($0.seconds, 5)) }
        let total = weights.reduce(0, +)
        return total > 0 ? zip(prints, weights).reduce(0) { $0 + VoicePrints.similarity($1.0.vector, center) * $1.1 } / total : -1
    }

    /// Listens again to who each turn sounds like. The model that follows the
    /// conversation can swap two similar voices over a long meeting; a turn
    /// that clearly sounds like another voice in the room is moved there.
    mutating func recheck(margin: Float = 0.06, minSeconds: Double = 1) {
        guard count > 1, prints.count == count else { return }
        struct Turn {
            var print: Print
            let from: Int
            var voice: Int
        }
        var turns = prints.enumerated().flatMap { voice, all in
            all.filter { $0.seconds >= minSeconds }.map { Turn(print: $0, from: voice, voice: voice) }
        }
        for _ in 0..<5 {
            let centers = (0..<count).map { voice in Self.center(turns.filter { $0.voice == voice }.map(\.print)) }
            var moved = false
            for index in turns.indices {
                let scores = centers.map { $0.map { VoicePrints.similarity(turns[index].print.vector, $0) } ?? -1 }
                let best = scores.indices.max { scores[$0] < scores[$1] }!
                let next = scores[best] - scores[turns[index].from] > margin ? best : turns[index].from
                if next != turns[index].voice {
                    turns[index].voice = next
                    moved = true
                }
            }
            if !moved { break }
        }
        for turn in turns where turn.voice != turn.from {
            let from = max(0, Int((turn.print.start - 0.1) / Self.frame))
            let to = min(activity[turn.from].count, Int((turn.print.end + 0.1) / Self.frame) + 1)
            for index in from..<max(from, to) {
                activity[turn.voice][index] = max(activity[turn.voice][index], activity[turn.from][index])
                activity[turn.from][index] = 0
            }
            prints[turn.from].removeAll { $0.start == turn.print.start && $0.end == turn.print.end }
            prints[turn.voice].append(turn.print)
        }
    }

    func seconds(_ voice: Int) -> Double {
        Double(activity[voice].reduce(0) { $0 + ($1 >= 128 ? 1 : 0) }) * Self.frame
    }
}

/// One load at a time: whoever asks while it runs waits for the same one. A
/// second download would delete what the first has so far. A load that failed
/// can be tried again.
actor SharedLoad<Value> {
    private var running: Task<Value, Error>?

    func value(_ load: @escaping @Sendable () async throws -> Value) async throws -> Value {
        if let running { return try await running.value }
        let task = Task { try await load() }
        running = task
        defer { running = nil }
        return try await task.value
    }
}

/// Tells voices apart by how they sound, on device.
///
/// Who talks when comes from NVIDIA's Nemotron 3 Diarization (up to eight
/// voices, people talking over each other included), and what each voice
/// sounds like from WeSpeaker, both as Core ML builds that FluidAudio
/// downloads once from Hugging Face. Without the first model, FluidAudio's
/// older pipeline stands in.
actor SpeakerSeparator {
    /// Prints are only comparable when the same model made them.
    static let printModel = "wespeaker-resnet34-lm"

    enum Engine: String, CaseIterable { case nemotron, clustering }

    private var models: Nemotron3Models?
    private let loading = SharedLoad<Nemotron3Models>()
    private var embedder: OfflineDiarizerManager?
    private let preparing = SharedLoad<OfflineDiarizerManager>()
    private(set) var lastEngine: Engine?

    static let config = Nemotron3Config.fast128

    /// The voices in the audio, with their prints.
    func listen(to samples: [Float], engine: Engine = .nemotron, recheck: Bool = true) async throws -> VoiceTrack {
        var track: VoiceTrack
        if engine == .nemotron, let heard = try? await nemotron(samples) {
            track = heard
            lastEngine = .nemotron
        } else {
            track = try await clustering(samples)
            lastEngine = .clustering
        }
        try await addPrints(to: &track, samples: samples)
        if recheck { track.recheck() }
        return track
    }

    /// One voice's activity: 10 ms of output, kept at 20 ms.
    static func row(_ voice: Int, _ probabilities: [Float], frames: Int) -> [UInt8] {
        probabilities.withUnsafeBufferPointer { all in
            (0..<(frames + 1) / 2).map { index in
                let first = all[index * 16 + voice]
                let second = index * 2 + 1 < frames ? all[index * 16 + 8 + voice] : first
                return UInt8(max(0, min(255, (first + second) / 2 * 255)))
            }
        }
    }

    private func nemotron(_ samples: [Float]) async throws -> VoiceTrack {
        // Each recording has its own memory of who is talking; the model is shared.
        let diarizer = Nemotron3Diarizer(config: Self.config, models: try await loadModels())
        let (probabilities, frames) = try diarizer.processComplete(samples)
        let voices = 8
        var track = VoiceTrack()
        for voice in 0..<voices {
            let row = Self.row(voice, probabilities, frames: frames)
            if row.contains(where: { $0 >= 128 }) { track.activity.append(row) }
        }
        return track
    }

    private func loadModels() async throws -> Nemotron3Models {
        if let models { return models }
        guard !Practice.isOn else { throw SottoError.message("The practice copy does not load voice models.") }
        let loaded = try await loading.value { try await Nemotron3Models.loadFromHuggingFace(config: Self.config) }
        models = models ?? loaded
        return models ?? loaded
    }

    // MARK: While a meeting runs

    private var ears: [String: [LiveEar]] = [:]

    /// Starts following the recordings of a meeting.
    func follow(_ id: String, _ files: [(track: MeetingSegment.Track, url: URL)], vault: Vault) async throws {
        let models = try await loadModels()
        ears[id] = try files.map { try LiveEar(track: $0.track, url: $0.url, vault: vault, models: models, config: Self.config) }
    }

    /// Listens to a little more of each recording, `seconds` at most.
    func hearMore(_ id: String, seconds: Double) async throws -> [LiveEar.Heard] {
        guard let ears = ears[id] else { return [] }
        do {
            for ear in ears {
                let solo = try ear.advance(seconds: seconds)
                ear.keep(try await prints(solo.audio, spans: solo.spans), from: solo)
            }
        } catch {
            // Something is missing now, so this can no longer stand in for the whole recording.
            stopFollowing(id)
            throw error
        }
        return ears.map(\.heard)
    }

    /// Hears the rest and returns what listening to each whole recording
    /// would have. Nil for all of them when anything went wrong on the way.
    func finishFollowing(_ id: String) async -> [MeetingSegment.Track: VoiceTrack]? {
        guard let ears = ears.removeValue(forKey: id) else { return nil }
        var out: [MeetingSegment.Track: VoiceTrack] = [:]
        do {
            for ear in ears {
                while true {
                    let before = ear.heard.read
                    let solo = try ear.advance(seconds: 60)
                    ear.keep(try await prints(solo.audio, spans: solo.spans), from: solo)
                    if ear.heard.read == before { break }
                }
                let last = try ear.end()
                ear.keep(try await prints(last.audio, spans: last.spans), from: last)
                var track = ear.finished()
                track.recheck()
                out[ear.track] = track
            }
        } catch {
            return nil
        }
        return out
    }

    func stopFollowing(_ id: String) { ears[id] = nil }

    private func clustering(_ samples: [Float]) async throws -> VoiceTrack {
        var config = OfflineDiarizerConfig.default
        // The careful settings: windows that overlap more, short replies kept.
        config.segmentation.stepRatio = 0.1
        config.embedding.minSegmentDurationSeconds = 0
        let manager = OfflineDiarizerManager(config: config)
        try await manager.prepareModels()
        let result = try await manager.process(audio: samples)
        var track = VoiceTrack()
        var rows: [String: Int] = [:]
        let frames = Int(Double(samples.count) / Double(AudioJournal.sampleRate) / VoiceTrack.frame) + 1
        for segment in result.segments.sorted(by: { $0.startTimeSeconds < $1.startTimeSeconds }) {
            if rows[segment.speakerId] == nil {
                rows[segment.speakerId] = track.activity.count
                track.activity.append([UInt8](repeating: 0, count: frames))
            }
            let from = max(0, Int(Double(segment.startTimeSeconds) / VoiceTrack.frame))
            let to = min(frames, Int(Double(segment.endTimeSeconds) / VoiceTrack.frame))
            for index in from..<max(from, to) { track.activity[rows[segment.speakerId]!][index] = 230 }
        }
        return track
    }

    // MARK: Prints

    /// Turns of one voice that get a print. A few thousand cover any meeting.
    static let printsPerVoice = 2_000
    /// A stretch shorter than this says nothing about a voice, in seconds.
    static let shortestPrint = 0.6

    private func addPrints(to track: inout VoiceTrack, samples: [Float]) async throws {
        track.prints = []
        for voice in 0..<track.count {
            let solo = track.spans(voice, solo: true).filter { $0.upperBound - $0.lowerBound >= Self.shortestPrint }
                .sorted { $0.upperBound - $0.lowerBound > $1.upperBound - $1.lowerBound }
                .prefix(Self.printsPerVoice)
                .map { $0.lowerBound..<min($0.upperBound, $0.lowerBound + 10) }
            track.prints.append(try await prints(samples, spans: solo))
        }
    }

    func prints(_ samples: [Float], spans: [Range<Double>]) async throws -> [VoiceTrack.Print] {
        let length = Double(samples.count) / Double(AudioJournal.sampleRate)
        let usable = spans.filter { $0.lowerBound < length }.map { $0.lowerBound..<min($0.upperBound, length) }.filter { $0.upperBound - $0.lowerBound > 0.3 }
        guard !usable.isEmpty, !Practice.isOn else { return [] }
        if embedder == nil {
            embedder = try await preparing.value {
                let fresh = OfflineDiarizerManager(config: .default)
                try await fresh.prepareModels()
                return fresh
            }
        }
        guard let embedder else { return [] }
        let vectors = try await embedder.embedSpans(audioSource: ArrayAudioSampleSource(samples: samples), spans: usable)
        return zip(usable, vectors).compactMap { span, vector in
            guard !vector.contains(where: { !$0.isFinite }) else { return nil }
            return VoiceTrack.Print(
                start: span.lowerBound, end: span.upperBound, vector: VoicePrints.normalized(vector))
        }
    }
}
