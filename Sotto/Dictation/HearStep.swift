import Foundation

/// Sound to text. Keeps what the model heard apart from the Directory words
/// that were put in.
@MainActor
enum HearStep {
    static func run(_ draft: Draft, _ tools: DictationTools) async -> Draft {
        var draft = draft
        let names = names(for: draft.context, tools)
        do {
            var heard = Transcriber.Heard()
            var answers: [String: Double] = [:]
            if draft.isAnotherTry {
                // The first pass came back empty, and would again.
            } else if let early = draft.early {
                heard = try await early.hear(draft.samples, names: names)
                answers = await early.answers
            } else {
                heard = try await tools.transcriber.hear(draft.samples, names: names)
            }
            draft.early = nil
            // Somebody spoke, and nothing was written: once more, in another way.
            let hasVoice = heard.text.isEmpty && hasVoice(draft.samples)
            if heard.text.isEmpty, draft.isAnotherTry || hasVoice {
                for way in ways(isAnotherTry: draft.isAnotherTry, hasVoice: hasVoice) where heard.text.isEmpty {
                    let samples = way.isRaised ? raised(draft.samples) : draft.samples
                    if let hearAgain {
                        heard = await hearAgain(way)
                    } else if way.isOther {
                        guard let (other, model) = try? await tools.transcriber.hearWithOther(samples, names: names) else { continue }
                        heard = other
                        if !other.text.isEmpty { draft.speechModel = model }
                    } else {
                        heard = try await tools.transcriber.hear(samples, extraPadding: true, names: names)
                    }
                }
            }
            let settled = await settle(&heard, tools, expected: draft.context.projectWords?.listen ?? [], answers: answers)
            draft.run.asked = settled.asked
            // What the answers said was no Directory word. Cleanup is told. Where nobody answered, nothing is decided.
            draft.context.notMeant = settled.refused.map { .init(heard: $0.heard, wanted: $0.term.text) }
            take(heard, into: &draft)
        } catch {
            draft.problem = error.localizedDescription
            if case SottoError.modelNotReady = error { draft.isModelMissing = true }
        }
        return draft
    }

    /// How a recording that came back empty is heard once more. Always with more silence around it.
    struct Way: Equatable {
        /// The voice brought to a normal level first.
        var isRaised = false
        /// By the speech model that is not in use.
        var isOther = false
    }

    /// By itself at once, and what Try Again does: something that was not tried yet.
    /// What each brings is in docs/dictation-evaluation.md, "Quiet speech".
    static func ways(isAnotherTry: Bool, hasVoice: Bool = true) -> [Way] {
        guard isAnotherTry else { return [Way(isRaised: true)] }
        // Without a voice in the samples the first of them was not tried by itself.
        return (hasVoice ? [] : [Way(isRaised: true)]) + [Way(isRaised: true, isOther: true), Way()]
    }

    /// The self test hears by itself.
    static var hearAgain: ((Way) async -> Transcriber.Heard)?

    static func take(_ heard: Transcriber.Heard, into draft: inout Draft) {
        draft.heard = heard.original
        draft.swapped = heard.unswapped == nil ? nil : heard.text
        draft.swaps = heard.swaps
        draft.words = heard.words
        draft.run.swaps = heard.swaps.count
        draft.run.sure = heard.sure.isEmpty ? nil : heard.sure.map { Int(($0 * 100).rounded()) }
    }

    // MARK: Directory words

    /// The words to look for: the Directory and what belongs only to this
    /// dictation, such as names on screen. Nil means 3.0's way. A meeting makes
    /// a list of its own, so neither hears the other's names.
    static func names(for context: DictationContext, _ tools: DictationTools) -> NameFinder? {
        guard tools.settings.isOn(.names) else { return nil }
        guard tools.settings.vocabularyBoost else { return NameFinder(terms: []) }
        return NameFinder(terms: Listening.heard(tools.store, tools.settings), extra: context.names ?? [],
            often: Listening.often(tools.store, tools.settings, in: context.appKind))
    }

    /// Asks the cleanup model about the doubtful ones, a few at most. Without
    /// it, or when it takes too long, the likelier reading stands.
    /// Returns how many questions it asked, and the places an answer said no to.
    static func settle(_ heard: inout Transcriber.Heard, _ tools: DictationTools, expected: [String] = [], answers: [String: Double] = [:]) async -> (asked: Int?, refused: [NameChooser.Spot]) {
        guard !heard.doubts.isEmpty else { return (nil, []) }
        let canAsk = canAsk(tools)
        let words = heard.originalWords
        // A name of the project of the moment needs less to be believed.
        let near = Set(expected.map(VocabularyText.key))
        let deadline = Date().addingTimeInterval(1.5)
        var chosen: [NameChooser.Spot] = [], refused: [NameChooser.Spot] = []
        var asked = 0
        for spot in heard.doubts.sorted(by: { $0.chance > $1.chance }) {
            var isTerm: Bool?
            let left = deadline.timeIntervalSinceNow
            if canAsk, let lean = answers[NameJudge.question(spot, words: words)] {
                isTerm = NameJudge.isTerm(spot, lean: lean)
            } else if canAsk, asked < 4, left > 0.1 {
                asked += 1
                let lean = await NameJudge.lean(spot, words: words, cleaner: tools.cleaner, within: left)
                isTerm = lean.map { NameJudge.isTerm(spot, lean: $0) }
            }
            if isTerm ?? (!spot.isPlain && spot.chance >= (near.contains(spot.term.key) ? expectedChance : 0.5)) { chosen.append(spot) }
            if isTerm == false { refused.append(spot) }
        }
        heard.put(chosen)
        return (asked == 0 ? nil : asked, refused)
    }

    static func canAsk(_ tools: DictationTools) -> Bool {
        tools.settings.isOn(.nameQuestions) && tools.settings.cleanupEnabled && tools.models.polish == .ready
    }

    /// See `PersonalBench`, which tries others.
    static var expectedChance = MeetingController.expectedChance

    /// There is a voice in it, however quiet: the question `SoundWatch` answers while recording.
    static func hasVoice(_ samples: [Float]) -> Bool { Room.hasVoice(samples) }

    /// The voice brought to a normal level: the louder tenth of its frames at 0.1.
    nonisolated static func raised(_ samples: [Float]) -> [Float] {
        let frames = stride(from: 0, to: samples.count - 319, by: 320).map { start in
            (samples[start..<start + 320].reduce(0) { $0 + $1 * $1 } / 320).squareRoot()
        }.sorted()
        guard let loud = frames.isEmpty ? nil : frames[frames.count * 9 / 10], loud > 0.000_01, loud < 0.1 else { return samples }
        return samples.map { max(-1, min(1, $0 * 0.1 / loud)) }
    }
}
