import FluidAudio
import Foundation

/// On-device speech to text with NVIDIA Parakeet TDT 0.6b v3 (CoreML build
/// from `FluidInference/parakeet-tdt-0.6b-v3-coreml` on Hugging Face).
///
/// With a dictionary, a second small model (Parakeet CTC 110M) listens for
/// the dictionary words in the same audio, and a transcript word is swapped
/// for a dictionary word only when the audio supports it (FluidAudio's
/// vocabulary boosting).
actor Transcriber {
    static let modelName = "parakeet-tdt-0.6b-v3"

    /// A dictionary word must win on the acoustics alone (`cbw: 0`, as
    /// FluidAudio recommends for dictation in FluidAudio #967). The spelling
    /// floor is 0.6 rather than their suggested 0.7: on test clips it recovered
    /// more misheard terms ("simple finsink" to "SimpleFIN") and swapped no
    /// correctly heard look-alikes ("cloud forecast", "work tree", "Kelsey").
    /// The raw transcript is kept either way.
    private static let boostThresholds = VocabularyBoostingSession.Thresholds(cbw: 0, minSimilarity: 0.6)

    /// FluidAudio validated boosting with up to about 230 terms.
    static let maxBoostTerms = 250

    private var manager: AsrManager?
    private var ctcModels: CtcModels?
    private var boosting: VocabularyBoostingSession?
    private var boostingSignature: [String] = []

    static var isDownloaded: Bool {
        AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3))
    }

    static var isBoostModelDownloaded: Bool {
        CtcModels.modelsExist(at: CtcModels.defaultCacheDirectory(for: .ctc110m))
    }

    /// Downloads the model on first use, then loads it and keeps it warm.
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        guard manager == nil else { return }
        let models = try await AsrModels.downloadAndLoad(
            version: .v3,
            progressHandler: { update in progress(update.fractionCompleted) })
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        self.manager = manager
    }

    // MARK: Dictionary boosting

    /// Downloads (about 100 MB, once) and loads the keyword listening model.
    func prepareBoosting(progress: @escaping @Sendable (Double) -> Void) async throws {
        guard ctcModels == nil else { return }
        ctcModels = try await CtcModels.downloadAndLoad(
            variant: .ctc110m,
            progressHandler: { update in progress(update.fractionCompleted) })
    }

    /// Rebuilds the boosting session for a new dictionary. An empty list turns
    /// boosting off. Returns how many terms are being listened for.
    @discardableResult
    func setVocabulary(_ terms: [VocabularyTerm]) async throws -> Int {
        let chosen = Array(terms.filter(\.enabled).prefix(Self.maxBoostTerms))
        let signature = chosen.map { ([$0.text] + $0.aliases).joined(separator: "\u{1F}") }
        guard let ctcModels, !chosen.isEmpty else {
            boosting = nil
            boostingSignature = []
            return 0
        }
        if signature == boostingSignature, boosting != nil { return chosen.count }
        let vocabulary = CustomVocabularyContext(
            terms: chosen.map {
                CustomVocabularyTerm(text: $0.text, aliases: $0.aliases.isEmpty ? nil : $0.aliases)
            })
        boosting = try await VocabularyBoostingSession(
            vocabulary: vocabulary, ctcModels: ctcModels, thresholds: Self.boostThresholds)
        boostingSignature = signature
        return chosen.count
    }

    func unloadBoosting() {
        boosting = nil
        boostingSignature = []
        ctcModels = nil
    }

    // MARK: Transcription

    /// Text with the time each of its words was said.
    struct Heard {
        var text = ""
        /// One entry per whitespace-separated word of `text`, in seconds from
        /// the start of the audio that was passed in.
        var words: [WordTime] = []
    }

    /// Transcribes 16 kHz mono samples. Returns trimmed text, possibly empty.
    func transcribe(_ samples: [Float], extraPadding: Bool = false) async throws -> String {
        try await hear(samples, extraPadding: extraPadding).text
    }

    /// Transcribes 16 kHz mono samples, keeping when each word was said.
    ///
    /// A short clip gets silence on both sides: the model needs at least a
    /// second of audio, and it drops a word that starts on the very first
    /// sample. `extraPadding` adds more, for a second try at a clip that came
    /// back empty.
    func hear(_ samples: [Float], extraPadding: Bool = false) async throws -> Heard {
        guard let manager else { throw SottoError.modelNotReady }
        var audio = samples
        let rate = AudioJournal.sampleRate
        var added = 0
        if extraPadding || audio.count < rate * 2 {
            added = extraPadding ? rate * 4 / 5 : rate * 3 / 10
            let lead = [Float](repeating: 0, count: added)
            audio = lead + audio + lead
        }
        if audio.count < rate {
            audio.append(contentsOf: [Float](repeating: 0, count: rate - audio.count))
        }
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(audio, decoderState: &state)
        var text = result.text

        // The cheap text check runs first, so the second model only runs when
        // something in the transcript resembles a dictionary word.
        if let boosting, let timings = result.tokenTimings, !timings.isEmpty,
            boosting.hasCTCRescoringCandidates(text: text, tokenTimings: timings),
            let output = await boosting.rescore(text: text, tokenTimings: timings, audioSamples: audio),
            output.wasModified
        {
            text = output.text
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let offset = Double(added) / Double(rate)
        let length = Double(samples.count) / Double(rate)
        let timed = buildWordTimings(from: result.tokenTimings ?? []).map {
            (text: $0.word, time: WordTime(
                start: min(max($0.startTime - offset, 0), length), end: min(max($0.endTime - offset, 0), length)))
        }
        return Heard(text: text, words: WordTime.align(text, to: timed, length: length))
    }
}
