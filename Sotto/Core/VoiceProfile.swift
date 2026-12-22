import Foundation

/// One hearing of a voice: numbers that describe how it sounds, never audio.
struct VoiceSample: Codable, Hashable {
    /// Where it was heard. A microphone and a compressed call change a voice.
    enum Source: String, Codable, CaseIterable {
        case microphone, call, dictation
        /// Learned before Sotto kept track.
        case earlier

        init(from decoder: Decoder) throws {
            self = Source(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .earlier
        }
    }

    /// Unit length 32-bit floats, packed to keep the sealed record small.
    private var packed: Data
    /// The model that made the numbers. Prints of different models cannot be compared.
    var model: String
    /// Seconds of clear speech behind it.
    var seconds: Double
    var source: Source
    var heardAt: Date
    /// The meeting it came from, so a wrong name can be taken back.
    var meetingID: String?
    var speaker: String?
    /// The user said themselves that this is their voice.
    var confirmed: Bool?
    /// How the person talked, when there was enough speech to tell.
    var cadence: Cadence?

    init(
        print: [Float], model: String = SpeakerSeparator.printModel, seconds: Double, source: Source,
        heardAt: Date = Date(), meetingID: String? = nil, speaker: String? = nil, cadence: Cadence? = nil
    ) {
        packed = VoicePrints.normalized(print).withUnsafeBytes { Data($0) }
        self.model = model
        self.seconds = seconds
        self.source = source
        self.heardAt = heardAt
        self.meetingID = meetingID
        self.speaker = speaker
        self.cadence = cadence
    }

    var print: [Float] {
        packed.withUnsafeBytes { raw in
            (0..<raw.count / 4).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) }
        }
    }
}

/// What a person sounds like: several hearings, not one average, so a headset,
/// a room and a compressed call can each be recognized.
struct VoiceProfile: Codable, Hashable {
    var samples: [VoiceSample] = []

    static let limit = 24

    var isEmpty: Bool { samples.isEmpty }
    var seconds: Double { samples.reduce(0) { $0 + $1.seconds } }
    /// Meetings and other occasions this voice was learned from.
    var occasions: Int { Set(samples.map { $0.meetingID ?? "\($0.heardAt.timeIntervalSince1970)" }).count }

    /// Adds hearings. One meeting counts once per source, however often it is named.
    mutating func add(_ new: [VoiceSample]) {
        for sample in new where !sample.print.isEmpty {
            if let meeting = sample.meetingID {
                samples.removeAll {
                    $0.meetingID == meeting && $0.speaker == sample.speaker && $0.source == sample.source
                }
            }
            samples.append(sample)
        }
        trim()
    }

    /// Takes back what one meeting taught, for one of its voices.
    mutating func remove(meeting: String, speaker: String) {
        samples.removeAll {
            $0.meetingID == meeting && ($0.speaker == speaker || $0.speaker?.hasPrefix(speaker + "/") == true)
        }
    }

    /// Drops the weakest hearing of the best covered source until the profile fits.
    private mutating func trim() {
        while samples.count > Self.limit {
            let groups = Dictionary(grouping: samples.indices) { samples[$0].source }
            guard let crowded = groups.max(by: { ($0.value.count, $1.key.rawValue) < ($1.value.count, $0.key.rawValue) })?.value,
                let weakest = crowded.min(by: {
                    (min(samples[$0].seconds, 60), samples[$0].heardAt) < (min(samples[$1].seconds, 60), samples[$1].heardAt)
                })
            else { return }
            samples.remove(at: weakest)
        }
    }
}

extension VocabularyTerm {
    /// Everything known about this person's voice, including a print saved
    /// before profiles existed.
    var voiceProfile: VoiceProfile {
        if let profile { return profile }
        guard let voice, !voice.isEmpty else { return VoiceProfile() }
        let hearings = max(1, voiceCount ?? 1)
        return VoiceProfile(samples: [
            VoiceSample(
                print: voice, seconds: Double(min(hearings, 4)) * 15, source: .earlier, heardAt: createdAt)
        ])
    }

    var knowsVoice: Bool { !voiceProfile.isEmpty }

    /// Changes the profile. An old single print moves into it the first time.
    mutating func updateVoice(_ change: (inout VoiceProfile) -> Void) {
        var next = voiceProfile
        change(&next)
        profile = next.isEmpty ? nil : next
        voice = nil
        voiceCount = nil
    }
}

/// The voice of the person using this Mac, learned from their dictations.
///
/// A dictation is normally one person talking alone, but not always: someone
/// else can borrow the Mac or talk in the background. So every dictation is
/// kept as its own sample, and only the largest group that sounds alike is
/// taken to be the owner.
struct OwnerVoice: Codable, Hashable {
    var samples: [VoiceSample] = []

    static let limit = 40
    /// The voice counts as known after this many dictations that agree...
    static let neededSamples = 3
    /// ...with this much speech between them.
    static let neededSeconds = 20.0
    /// A voice the user pointed out themselves needs only this much speech.
    static let confirmedSeconds = 6.0
    /// Two dictations this alike (cosine) are the same person.
    static let alike: Float = 0.6

    mutating func add(_ sample: VoiceSample) {
        guard !sample.print.isEmpty else { return }
        samples.append(sample)
        guard samples.count > Self.limit else { return }
        // Prefer dropping what does not fit the owner, then what says least.
        let kept = Set(group)
        let victim = samples.indices.dropLast().min {
            (kept.contains($0) ? 1 : 0, (samples[$0].confirmed == true ? 1_000 : 0) + min(samples[$0].seconds, 20), samples[$0].heardAt)
                < (kept.contains($1) ? 1 : 0, (samples[$1].confirmed == true ? 1_000 : 0) + min(samples[$1].seconds, 20), samples[$1].heardAt)
        }
        if let victim { samples.remove(at: victim) }
    }

    /// The largest set of samples that all sound like its center.
    private var group: [Int] {
        let prints = samples.map(\.print)
        var best: [Int] = []
        var weight = 0.0
        for center in samples.indices {
            let members = samples.indices.filter {
                samples[$0].model == samples[center].model
                    && VoicePrints.similarity(prints[$0], prints[center]) >= Self.alike
            }
            // Many dictations beat one long one.
            // The user's own word beats any number of dictations.
            let total = members.reduce(0.0) { $0 + min(samples[$1].seconds, 15) + (samples[$1].confirmed == true ? 1_000 : 0) }
            if total > weight {
                weight = total
                best = members
            }
        }
        return best
    }

    /// Too little to know the owner, enough to guess.
    var hint: VoiceProfile? { samples.isEmpty || profile != nil ? nil : VoiceProfile(samples: group.map { samples[$0] }) }

    /// The owner's voice, or nil until enough dictations agree.
    var profile: VoiceProfile? {
        let chosen = group.map { samples[$0] }
        if chosen.filter({ $0.confirmed == true }).reduce(0, { $0 + $1.seconds }) >= Self.confirmedSeconds {
            return VoiceProfile(samples: chosen)
        }
        guard chosen.count >= Self.neededSamples, chosen.reduce(0, { $0 + $1.seconds }) >= Self.neededSeconds,
            chosen.count * 2 > samples.count
        else { return nil }
        return VoiceProfile(samples: chosen)
    }
}
