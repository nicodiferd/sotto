import Combine
import Foundation

/// An answer from the meetings, while it is written and after. In memory only,
/// like the question: neither is saved or logged.
struct AskAnswer {
    enum Phase: Equatable {
        case looking
        case writing
        /// A dictation is using the model.
        case waiting
        case done
        case stopped
        /// Why there is no written answer. The closest lines are shown instead.
        case withoutModel(String)
    }

    var question: String
    var phase = Phase.looking
    var statements: [AskStatement] = []
    /// The lines that fit best, shown below an answer and instead of one.
    var closest: [SearchHit] = []
    /// How the question was understood: "Said by Dana, Dec 7 to Dec 13".
    var understood: String?
    /// Said when there is no answer.
    var nothing: String?
    /// The meetings changed since: someone was named or a line moved.
    var isOutdated = false

    var isRunning: Bool { [.looking, .writing, .waiting].contains(phase) }

    /// What can be opened, in the order shown. The tag tells the same line apart
    /// when two statements rest on it.
    var rows: [(tag: String, hit: SearchHit)] {
        statements.flatMap { statement in statement.sources.map { ("\(statement.id)|\($0.id)", $0) } }
            + closest.map { ("closest|\($0.id)", $0) }
    }

    /// Every cited line of one meeting, in reading order.
    func cited(in item: String) -> [String] {
        var seen = Set<String>()
        return statements.flatMap(\.sources).filter { $0.item == item && seen.insert($0.line).inserted }
            .sorted { ($0.field == .note ? 0 : 1, $0.start, $0.line.count, $0.line) < ($1.field == .note ? 0 : 1, $1.start, $1.line.count, $1.line) }
            .map(\.line)
    }
}

/// Runs one question at a time.
@MainActor
final class AskController: ObservableObject {
    @Published private(set) var answer: AskAnswer?
    /// The source that is open, by its tag in `AskAnswer.rows`.
    @Published var chosen: String?

    private let store: Store
    private let models: ModelStatus
    private let settings: AppSettings
    private let model: any AnswerModel
    private let dictation: DictationController
    private var task: Task<Void, Never>?
    private var watch: AnyCancellable?

    init(store: Store, models: ModelStatus, settings: AppSettings, model: any AnswerModel, dictation: DictationController) {
        self.store = store
        self.models = models
        self.settings = settings
        self.model = model
        self.dictation = dictation
        watch = store.index.$revision.dropFirst().sink { [weak self] _ in
            Task { await self?.keepCurrent() }
        }
    }

    func ask(_ text: String, filter: SearchFilter = SearchFilter(), now: Date = Date()) {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        task?.cancel()
        chosen = nil
        answer = AskAnswer(question: text)
        task = Task { await run(question, filter: filter, now: now) }
    }

    func stop() {
        guard answer?.isRunning == true else { return }
        task?.cancel()
        answer?.phase = .stopped
    }

    /// Waits for the running question, for the self test.
    func finish() async { await task?.value }

    // MARK: Running

    private func run(_ text: String, filter: SearchFilter, now: Date) async {
        let people = await store.index.people().filter { !$0.isPlaceholder }.map { MeetingQuestion.Person(key: $0.id, name: $0.name) }
        let question = MeetingQuestion(text, people: people, now: now, isEveryday: English.isEverydayWord)
        let evidence = await store.index.evidence(for: question, base: filter)
        guard !Task.isCancelled else { return }
        answer?.closest = evidence.closest
        answer?.understood = Self.understood(question)

        if question.isEmpty {
            return finish(nothing: "Name a person, a topic or a time.")
        }
        if let stranger = question.stranger {
            return finish(nothing: "Nobody called \(stranger) says anything in your meetings.")
        }
        if evidence.isEmpty {
            return finish(nothing: Self.nothing(question))
        }
        if let reason = missingModel {
            answer?.phase = .withoutModel(reason)
            openFirst()
            return
        }

        for _ in 0..<20 {
            // Dictation goes first: wait for it, and start over when it cuts in.
            while dictation.phase.isBusy {
                answer?.phase = .waiting
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
            }
            answer?.phase = .writing
            answer?.statements = []
            do {
                let me = settings.meetingName
                let run = try await MeetingAsker.answer(question, evidence, people: people, me: me, model: model, now: now) { statement in
                    await self.show(statement)
                }
                guard !Task.isCancelled else { return }
                return finish(nothing: run.statements.isEmpty ? Self.nothing(question) : nil)
            } catch is Cleaner.GaveWay {
                continue
            } catch {
                guard !Task.isCancelled else { return }
                answer?.phase = .withoutModel(missingModel ?? error.localizedDescription)
                openFirst()
                return
            }
        }
        answer?.phase = .withoutModel("The model is busy with your dictations.")
    }

    /// Called with the task that asked, so a stopped question adds nothing.
    private func show(_ statement: AskStatement) {
        guard !Task.isCancelled, answer?.isRunning == true else { return }
        answer?.statements.append(statement)
        openFirst()
    }

    private func openFirst() {
        if chosen == nil { chosen = answer?.rows.first?.tag }
    }

    private func finish(nothing: String?) {
        answer?.nothing = nothing
        answer?.phase = .done
        // Lines already shown as a source are not repeated below.
        let used = Set(answer?.statements.flatMap(\.sources).map(\.id) ?? [])
        answer?.closest.removeAll { used.contains($0.id) }
        openFirst()
        // The answer may rest on lines read after it was asked.
        Task { await keepCurrent() }
    }

    private var missingModel: String? {
        switch models.polish {
        case .ready: return nil
        case .loading: return "The model that writes answers is still loading."
        case .downloading: return "The model that writes answers is still downloading."
        case .failed: return "The model that writes answers could not be loaded."
        case .notDownloaded:
            return settings.cleanupEnabled
                ? "The model that writes answers is not downloaded. Get it under Settings, Cleanup."
                : "The model that writes answers is off. Turn on cleanup under Settings, Cleanup."
        }
    }

    // MARK: Words around the answer

    static func understood(_ question: MeetingQuestion) -> String? {
        var parts: [String] = []
        if let speaker = question.speaker { parts.append("Said by \(speaker.name)") }
        if let time = question.time { parts.append(parts.isEmpty ? "Meetings \(time)" : "meetings \(time)") }
        let renamed = ([question.speaker].compactMap { $0 } + question.others).filter { $0.typed != nil && SearchText.fold($0.typed!) != SearchText.fold($0.name) }
        for person in renamed where person.key != question.speaker?.key { parts.append("\(person.typed ?? "") read as \(person.name)") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    static func nothing(_ question: MeetingQuestion) -> String {
        if let speaker = question.speaker {
            let who = speaker.key == SearchText.nameKey(SearchItem.me) ? "you" : speaker.name
            return question.time.map { "No line by \(who) in meetings \($0) answers this." } ?? "No line by \(who) answers this."
        }
        return question.time.map { "No meeting \($0) answers this." } ?? "Your meetings do not answer this."
    }

    // MARK: Staying true

    /// Deleted lines take the statements that rest on them along.
    private func keepCurrent() async {
        guard let shown = answer else { return }
        let hits = shown.statements.flatMap(\.sources) + shown.closest
        guard !hits.isEmpty else { return }
        let now = await store.index.current(hits)
        guard answer?.question == shown.question else { return }
        func isSame(_ hit: SearchHit) -> Bool {
            guard let line = now[hit.id] else { return false }
            // A snippet around a match is a part of the line, so only sources compare in full.
            return line.snippet == hit.snippet
        }
        answer?.statements.removeAll { !$0.sources.allSatisfy(isSame) }
        answer?.closest.removeAll { now[$0.id] == nil }
        let speakers = shown.statements.flatMap(\.sources).contains { hit in now[hit.id].map { $0.speaker != hit.speaker } ?? false }
        if speakers || answer?.statements.count ?? 0 < shown.statements.count { answer?.isOutdated = true }
        if let chosen, answer?.rows.contains(where: { $0.tag == chosen }) == false { self.chosen = answer?.rows.first?.tag }
    }
}
