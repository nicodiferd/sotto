import Foundation

extension SpeakerSeparator {
    /// Speech needed in one dictation before it says anything about a voice.
    static let dictationSeconds = 3.0
    /// Every part of a dictation has to sound at least this much like the
    /// whole, or more than one person was talking and nothing is learned.
    static let onePerson: Float = 0.5

    /// What the speaker of a dictation sounds like, or nil when there is too
    /// little speech or more than one voice in it. Works on samples in
    /// memory; nothing is written.
    func soloPrint(_ samples: [Float], at date: Date = Date()) async throws -> VoiceSample? {
        var segmenter = SpeechSegmenter()
        var stretches = segmenter.feed(samples)
        if let last = segmenter.flush() { stretches.append(last) }
        var windows: [Range<Double>] = []
        for stretch in stretches {
            let length = stretch.end - stretch.start
            guard length >= 1.5 else { continue }
            let parts = max(1, Int((length / 4).rounded()))
            for part in 0..<parts {
                let step = length / Double(parts)
                windows.append(stretch.start + step * Double(part)..<stretch.start + step * Double(part + 1))
            }
        }
        // Spread over the whole dictation, so a second voice at the end is noticed too.
        if windows.count > 12 {
            windows = (0..<12).map { windows[$0 * (windows.count - 1) / 11] }
        }
        let prints = try await prints(samples, spans: windows)
        let seconds = prints.reduce(0) { $0 + $1.seconds }
        guard seconds >= Self.dictationSeconds, let center = VoiceTrack.center(prints),
            prints.allSatisfy({ VoicePrints.similarity($0.vector, center) >= Self.onePerson })
        else { return nil }
        return VoiceSample(print: center, seconds: seconds, source: .dictation, heardAt: date)
    }
}

extension DictationController {
    /// Learns the owner's voice from a dictation that was just transcribed.
    /// Runs in the background on the samples in memory, after the text was
    /// delivered, so dictating never waits for it. Only numbers are kept.
    func learnOwnVoice(from samples: [Float]) {
        guard settings.learnOwnVoice, Double(samples.count) / Double(AudioJournal.sampleRate) >= SpeakerSeparator.dictationSeconds
        else { return }
        // A well known voice needs a fresh sample a day, not one per dictation.
        if store.ownerVoice.samples.count >= OwnerVoice.limit / 2, store.ownerVoice.profile != nil,
            let last = store.ownerVoice.samples.map(\.heardAt).max(), Date().timeIntervalSince(last) < 86_400
        {
            return
        }
        let voices = self.voices
        let forgets = store.forgets
        Task { [weak self] in
            let sample = await Task.detached(priority: .utility) { try? await voices.soloPrint(samples) }.value
            guard let self, self.settings.learnOwnVoice, self.store.forgets == forgets, let found = sample ?? nil else { return }
            var owner = self.store.ownerVoice
            owner.add(found)
            self.store.saveOwnerVoice(owner)
        }
    }
}
