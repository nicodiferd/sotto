import FluidAudio
import Foundation

/// On-device speech to text with NVIDIA Parakeet TDT 0.6b v3 (CoreML build
/// from `FluidInference/parakeet-tdt-0.6b-v3-coreml` on Hugging Face).
///
/// Directory words are found in two ways. 4.0 compares what was written with
/// how the words look and sound (`NameFinder`, `NameChooser`). With that switched
/// off, 3.0's way is used: a second small model (Parakeet CTC 110M) listens for
/// the words in the same audio (FluidAudio's vocabulary boosting).
actor Transcriber {
    /// Which speech model, where its files are and how long recordings are cut.
    /// The benchmark compares these; the app uses the defaults.
    struct Setup {
        var version: AsrModelVersion = .v3
        /// nil for FluidAudio's own folder.
        var folder: URL?
        /// Windows of a long recording start with 80 ms of the one before. nil leaves it to FluidAudio.
        var melChunkContext: Bool?
    }

    private var setup: Setup

    init(setup: Setup = Setup()) { self.setup = setup }

    /// The speech models of this app. Ultra is v3 trained further: the same
    /// speed and size, and fewer wrong words.
    enum Model: String, CaseIterable, Sendable {
        case v3 = "parakeet-tdt-0.6b-v3"
        case ultra = "parakeet-ultra"

        var title: String { self == .ultra ? "Parakeet Ultra" : "Parakeet v3" }
        var version: AsrModelVersion { self == .ultra ? .ultra : .v3 }
        /// What is downloaded, in GB.
        static let size = 0.6
        var isDownloaded: Bool { AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: version), version: version) }
    }

    /// The model in use, as it is saved with each dictation.
    private(set) var modelName = Model.v3.rawValue

    /// A dictionary word must win on the acoustics alone (`cbw: 0`, as
    /// FluidAudio recommends for dictation in FluidAudio #967). The spelling
    /// floor is 0.6 rather than their suggested 0.7: on test clips it recovered
    /// more misheard terms ("simple finsink" to "SimpleFIN") and swapped no
    /// correctly heard look-alikes ("cloud forecast", "work tree", "Kelsey").
    /// What the model heard before a swap is kept next to the result, see `Heard`.
    private static let boostThresholds = VocabularyBoostingSession.Thresholds(cbw: 0, minSimilarity: 0.6)

    /// FluidAudio validated boosting with up to about 230 terms.
    static let maxBoostTerms = 250

    private var manager: AsrManager?
    private var ctcModels: CtcModels?
    private var boosting: VocabularyBoostingSession?
    private var boostingSignature: [String] = []

    /// Any speech model is there to begin with.
    static var isDownloaded: Bool { Model.allCases.contains(where: \.isDownloaded) }

    static var isBoostModelDownloaded: Bool {
        CtcModels.modelsExist(at: CtcModels.defaultCacheDirectory(for: .ctc110m))
    }

    /// Downloads the model on first use, then loads it and keeps it warm.
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        guard manager == nil else { return }
        manager = try await load(setup, progress)
    }

    /// Changes to `model`, downloading it first when it is not there. The one
    /// in use goes on working until the new one is ready, and stays when this fails.
    func use(_ model: Model, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard manager == nil || modelName != model.rawValue else { return }
        let next = Setup(version: model.version)
        let loaded = try await load(next, progress)
        // The first run on the Neural Engine is slow. Spend that here, not on a dictation.
        var state = TdtDecoderState.make(decoderLayers: await loaded.decoderLayerCount)
        _ = try await loaded.transcribe([Float](repeating: 0, count: AudioJournal.sampleRate * 2), decoderState: &state)
        manager = loaded
        setup = next
        modelName = model.rawValue
    }

    private func load(_ setup: Setup, _ progress: @escaping @Sendable (Double) -> Void) async throws -> AsrManager {
        let models = try await AsrModels.downloadAndLoad(
            to: setup.folder, version: setup.version,
            progressHandler: { update in progress(update.fractionCompleted) })
        let manager = AsrManager(config: ASRConfig(melChunkContext: setup.melChunkContext))
        try await manager.loadModels(models)
        return manager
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

    /// Swaps words for dictionary words the audio supports.
    func boost(text: String, tokens: [TokenTiming], audio: [Float]) async -> (text: String, swaps: [Swap]) {
        // The cheap text check runs first, so the second model only runs when
        // something in the transcript resembles a dictionary word.
        guard let boosting, !tokens.isEmpty, boosting.hasCTCRescoringCandidates(text: text, tokenTimings: tokens),
            let output = await boosting.rescore(text: text, tokenTimings: tokens, audioSamples: audio), output.wasModified
        else { return (text, []) }
        return (output.text, output.replacements.compactMap { one in
            guard one.shouldReplace, let wanted = one.replacementWord else { return nil }
            return Swap(heard: one.originalWord, wanted: wanted)
        })
    }

    func soundReader() async throws -> SoundReader {
        let folder = ctcModels?.directory ?? CtcModels.defaultCacheDirectory(for: .ctc110m)
        return SoundReader(tokenizer: try await CtcTokenizer.load(from: folder))
    }

    /// The sound of a recording as the word spotting model hears it: for every
    /// 40 ms, how likely each piece of a word is.
    func soundScores(_ audio: [Float]) async throws -> SoundScores? {
        guard let ctcModels else { return nil }
        let spotter = CtcKeywordSpotter(models: ctcModels, blankId: ctcModels.vocabulary.count)
        let result = try await spotter.spotKeywordsWithLogProbs(
            audioSamples: audio, customVocabulary: CustomVocabularyContext(terms: []))
        guard !result.logProbs.isEmpty else { return nil }
        return SoundScores(rows: result.logProbs, frame: result.frameDuration, blank: ctcModels.vocabulary.count)
    }

    var hasBoostModel: Bool { ctcModels != nil }

    func unloadBoosting() {
        boosting = nil
        boostingSignature = []
        ctcModels = nil
    }

    // MARK: Transcription

    /// Hears with the speech model that is not in use, when its files are here.
    /// Loaded for this one recording and let go again. Nil when there is none.
    func hearWithOther(_ samples: [Float], names: NameFinder?) async throws -> (heard: Heard, model: String)? {
        guard let other = Model.allCases.first(where: { $0.rawValue != modelName && $0.isDownloaded }) else { return nil }
        let second = Transcriber()
        try await second.use(other) { _ in }
        return (try await second.hear(samples, extraPadding: true, names: names), other.rawValue)
    }

    /// A word the sound decided on: what was heard first, and the dictionary word.
    struct Swap: Codable, Hashable {
        var heard: String
        var wanted: String
    }

    /// Text with the time each of its words was said.
    struct Heard {
        /// After the sound swaps: what everything later works with.
        var text = ""
        /// One entry per whitespace-separated word of `text`, in seconds from
        /// the start of the audio that was passed in.
        var words: [WordTime] = []
        /// The model's own text when a swap changed it, or nil.
        var unswapped: String?
        var swaps: [Swap] = []
        /// How sure the model was of each word of `original`, 0 to 1.
        var sure: [Float] = []
        /// Places that may be a Directory word. They stay as heard until somebody decides.
        var doubts: [NameChooser.Spot] = []

        fileprivate var own: [String] = []
        fileprivate var ownTimes: [WordTime] = []
        fileprivate var length = 0.0
        fileprivate var chosen: [NameChooser.Spot] = []

        /// Exactly what the speech model heard. This is the original.
        var original: String { unswapped ?? text }
        /// The model was hardly sure of any of it. From a stretch that may be only the
        /// room, that is a rattle taken for a word (measured on a kitchen and a cafe).
        var isGuess: Bool { !sure.isEmpty && sure.reduce(0, +) / Float(sure.count) < 0.4 }
        /// The words of `original`, as `doubts` counts them.
        var originalWords: [String] { own }

        /// As if this had been heard, for the self test.
        static func made(_ text: String, doubts: [NameChooser.Spot]) -> Heard {
            var heard = Heard()
            (heard.text, heard.own, heard.doubts) = (text, WordTime.split(text), doubts)
            return heard
        }

        /// Puts Directory words in. What was heard stays in `unswapped`.
        mutating func put(_ spots: [NameChooser.Spot]) {
            guard !spots.isEmpty else { return }
            let first = original
            chosen += spots
            doubts.removeAll { doubt in spots.contains { $0.words.overlaps(doubt.words) } }
            text = NameChooser.apply(chosen, to: own)
            unswapped = text == first ? nil : first
            swaps = chosen.map { Swap(heard: $0.heard, wanted: $0.term.text) }
            words = WordTime.align(text, to: Array(zip(own, ownTimes)).map { (text: $0.0, time: $0.1) }, length: length)
        }
    }

    /// Transcribes 16 kHz mono samples. Returns trimmed text after sound swaps, possibly empty.
    func transcribe(_ samples: [Float], extraPadding: Bool = false) async throws -> String {
        try await hear(samples, extraPadding: extraPadding).text
    }

    /// What the speech model wrote, before the dictionary, with the audio it was given.
    struct Decoded {
        var text: String
        var tokens: [TokenTiming]
        var audio: [Float]
        /// Samples of silence put in front.
        var lead: Int
    }

    /// Runs only the speech model.
    ///
    /// A short clip gets silence on both sides: the model needs at least a
    /// second of audio, and it drops a word that starts on the very first
    /// sample. `extraPadding` adds more, for a second try at a clip that came
    /// back empty.
    func decode(_ samples: [Float], extraPadding: Bool = false, windows: BatchWindowReuseContext? = nil) async throws -> Decoded {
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
        let result = try await manager.transcribe(audio, decoderState: &state, reuse: windows)
        return Decoded(text: result.text, tokens: result.tokenTimings ?? [], audio: audio, lead: added)
    }

    /// Transcribes 16 kHz mono samples, keeping when each word was said.
    ///
    /// With `names`, words that clearly were one of them are put in, and the
    /// doubtful ones come back in `doubts`. Without, 3.0's dictionary step runs.
    func hear(
        _ samples: [Float], extraPadding: Bool = false, names: NameFinder? = nil, windows: BatchWindowReuseContext? = nil
    ) async throws -> Heard {
        let decoded = try await decode(samples, extraPadding: extraPadding, windows: windows)
        let rate = Double(AudioJournal.sampleRate)
        let offset = Double(decoded.lead) / rate
        let length = Double(samples.count) / rate
        func inside(_ time: WordTime) -> WordTime {
            WordTime(start: min(max(time.start - offset, 0), length), end: min(max(time.end - offset, 0), length))
        }
        let own = decoded.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let written = HeardWords(tokens: decoded.tokens)
        let split = WordTime.split(own)
        let isWhole = written.texts == split

        if let names, isWhole {
            var heard = Heard(text: own, words: written.times.map(inside), sure: written.sure)
            heard.own = split
            heard.ownTimes = heard.words
            heard.length = length
            let spots = NameChooser.spots(in: split, sure: written.sure, finder: names)
            heard.doubts = spots.filter { $0.chance < NameChooser.clear }
            heard.put(spots.filter { $0.chance >= NameChooser.clear })
            return heard
        }
        var boosted: (text: String, swaps: [Swap]) = (own, [])
        if names == nil { boosted = await boost(text: decoded.text, tokens: decoded.tokens, audio: decoded.audio) }
        let text = boosted.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let timed = buildWordTimings(from: decoded.tokens).map {
            (text: $0.word, time: inside(WordTime(start: $0.startTime, end: $0.endTime)))
        }
        return Heard(
            text: text, words: WordTime.align(text, to: timed, length: length), unswapped: text == own ? nil : own, swaps: boosted.swaps,
            sure: isWhole ? written.sure : [])
    }
}
