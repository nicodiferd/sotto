import FluidAudio
import Foundation

/// How Sotto told voices apart up to 0.2: the call audio only, with whole
/// transcript segments given to one voice. Kept unchanged so the old and new
/// methods can be compared on the same audio.
actor SourceSeparator {
    private var manager: OfflineDiarizerManager?
    private var maxSpeakers: Int?

    struct Voices {
        /// A speaker key ("s1", "s2"...) for each stretch of the audio,
        /// numbered in the order the voices are first heard.
        var spans: [(start: Double, end: Double, speaker: String)] = []
        /// What each voice sounds like, by speaker key.
        var prints: [String: [Float]] = [:]
        /// Seconds each voice spoke.
        var seconds: [String: Double] = [:]
    }

    /// Tells the voices in the audio apart. `maxSpeakers` is how many people
    /// are expected at most; nil lets the audio decide. Downloads the models
    /// (once) on first use.
    func voices(in samples: [Float], maxSpeakers: Int?) async throws -> Voices {
        if manager == nil || self.maxSpeakers != maxSpeakers {
            let config = maxSpeakers.map { OfflineDiarizerConfig.default.withSpeakers(max: $0) } ?? .default
            let fresh = OfflineDiarizerManager(config: config)
            try await fresh.prepareModels()
            manager = fresh
            self.maxSpeakers = maxSpeakers
        }
        guard let manager else { return Voices() }
        let result = try await manager.process(audio: samples)
        var keys: [String: String] = [:]
        var voices = Voices()
        var sums: [String: [Float]] = [:]
        for segment in result.segments.sorted(by: { $0.startTimeSeconds < $1.startTimeSeconds }) {
            if keys[segment.speakerId] == nil { keys[segment.speakerId] = "s\(keys.count + 1)" }
            let key = keys[segment.speakerId]!
            voices.spans.append((Double(segment.startTimeSeconds), Double(segment.endTimeSeconds), key))
            let length = max(0, segment.endTimeSeconds - segment.startTimeSeconds)
            voices.seconds[key, default: 0] += Double(length)
            // Longer stretches say more about a voice than a short "yeah".
            guard !segment.embedding.isEmpty else { continue }
            var sum = sums[key] ?? [Float](repeating: 0, count: segment.embedding.count)
            guard sum.count == segment.embedding.count else { continue }
            let unit = VoicePrints.normalized(segment.embedding)
            for index in sum.indices { sum[index] += unit[index] * length }
            sums[key] = sum
        }
        for (id, print) in result.speakerDatabase ?? [:] {
            if let key = keys[id], sums[key] == nil, !print.isEmpty { sums[key] = print }
        }
        voices.prints = sums.mapValues(VoicePrints.normalized)
        return voices
    }

    /// The voice that talks for most of a transcript segment.
    static func assign(
        _ segments: [MeetingSegment], from spans: [(start: Double, end: Double, speaker: String)]
    ) -> [String: String] {
        var result: [String: String] = [:]
        for segment in segments where segment.track == .system {
            var overlap: [String: Double] = [:]
            for span in spans where span.start < segment.end && span.end > segment.start {
                overlap[span.speaker, default: 0] += min(span.end, segment.end) - max(span.start, segment.start)
            }
            if let best = overlap.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) { result[segment.id] = best.key }
        }
        return result
    }
}
