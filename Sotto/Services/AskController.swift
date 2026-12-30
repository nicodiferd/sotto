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

    /// Tells this question from the one before it, also when the words are the same.
    let id = UUID()
    var question: String
    var filter = SearchFilter()
    var phase = Phase.looking
    var statements: [AskStatement] = []
    /// The lines that fit best, shown below an answer and instead of one.
    var closest: [SearchHit] = []
    /// How the question was understood: "Said by Dana, Dec 7 to Dec 13".
    var understood: String?
    /// Said when there is no answer.
    var nothing: String?
    /// Why the answer may not be all of it.
    var cutShort: String?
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

    /// Tasks of the notes that are only a maybe, as `TodoList` knows them.
    var doubts: () async -> [String: Set<String>] = { [:] }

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
        let asked = AskAnswer(question: text, filter: filter)
        answer = asked
        // Nobody asks in more words than this. Longer text was pasted by mistake.
        task = Task { await run(asked.id, String(question.prefix(400)), filter: filter, now: now) }
    }

    func stop() {
        guard answer?.isRunning == true else { return }
        task?.cancel()
        answer?.phase = .stopped
        settle()
    }

    /// Back to the search results.
    func dismiss() {
        task?.cancel()
        answer = nil
        chosen = nil
    }

    /// Waits for the running question, for the self test.
    func finish() async { await task?.value }

    // MARK: Running

    /// Every change goes through here, so a question that was stopped or
    /// replaced can never write into what is shown now.
    private func change(_ id: UUID, _ change: (inout AskAnswer) -> Void) {
        guard !Task.isCancelled, var current = answer, current.id == id else { return }
        change(&current)
        answer = current
    }

    private func run(_ id: UUID, _ text: String, filter: SearchFilter, now: Date) async {
        var people = await store.index.people().filter { !$0.isPlaceholder }.map { MeetingQuestion.Person(key: $0.id, name: $0.name) }
        // The user may ask about themselves by name.
        let own = settings.meetingName.trimmingCharacters(in: .whitespaces)
        if !own.isEmpty, let me = people.first(where: { $0.key == SearchText.nameKey(SearchItem.me) }) { people.append(.init(key: me.key, name: own)) }
        // Someone renamed in the Directory is asked about by the new name.
        let book = PeopleBook(terms: store.terms, ownName: settings.meetingName)
        for person in people where person.key != SearchText.nameKey(SearchItem.me) {
            guard let known = book.person(named: person.name), !known.isMe, SearchText.nameKey(known.name) != person.key else { continue }
            people.append(.init(key: person.key, name: known.name, also: [person.name]))
        }
        let words = SearchText.tokens(text).map(\.text)
        let known = await store.index.known(words)
        let question = MeetingQuestion(
            text, people: people, now: now, isEveryday: English.isEverydayWord, isOrdinary: English.isOrdinary, isKnown: known.contains)
        let evidence = await store.index.evidence(for: question, base: filter, doubts: await doubts())
        change(id) {
            $0.closest = evidence.closest
            $0.understood = Self.understood(question, isTimeDropped: evidence.isTimeDropped)
        }
        if question.isEmpty { return finish(id) { $0.nothing = "Name a person, a topic or a time." } }
        if let stranger = question.stranger {
            return finish(id) { $0.nothing = "Nobody called \(stranger) says anything in your meetings." }
        }
        if evidence.isEmpty { return finish(id) { $0.nothing = Self.nothing(question, isTimeDropped: evidence.isTimeDropped) } }
        if let reason = missingModel { return finish(id) { $0.phase = .withoutModel(reason) } }

        for _ in 0..<200 {
            // Dictation goes first: wait for it, and start over when it cuts in.
            while dictation.isBusy, !Task.isCancelled {
                change(id) { $0.phase = .waiting }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            guard !Task.isCancelled else { return }
            change(id) {
                $0.phase = .writing
                $0.statements = []
            }
            do {
                let run = try await MeetingAsker.answer(
                    question, evidence, people: people, me: settings.meetingName, model: model, now: now
                ) { statement in
                    await self.show(statement, id)
                }
                return finish(id) { if run.statements.isEmpty { $0.nothing = Self.nothing(question, isTimeDropped: evidence.isTimeDropped) } }
            } catch is Cleaner.GaveWay {
                change(id) { $0.phase = .waiting }
                try? await Task.sleep(nanoseconds: 300_000_000)
            } catch {
                let reason = missingModel ?? error.localizedDescription
                return finish(id) {
                    if $0.statements.isEmpty { $0.phase = .withoutModel(reason) } else { $0.cutShort = reason }
                }
            }
        }
        finish(id) { $0.phase = .withoutModel("The model is busy with your dictations.") }
    }

    private func show(_ statement: AskStatement, _ id: UUID) {
        change(id) { $0.statements.append(statement) }
        settle()
    }

    private func finish(_ id: UUID, _ last: (inout AskAnswer) -> Void) {
        change(id) {
            $0.phase = .done
            last(&$0)
        }
        settle()
        // Lines may have changed since they were read.
        Task { await keepCurrent() }
    }

    /// Something that is listed is open. A close line that became a source
    /// stays open as that source.
    private func settle() {
        guard var current = answer else { return }
        if !current.isRunning {
            let used = Set(current.statements.flatMap(\.sources).map(\.id))
            if current.closest.contains(where: { used.contains($0.id) }) {
                current.closest.removeAll { used.contains($0.id) }
                answer = current
            }
        }
        // While it is still reading, nothing opens by itself.
        if current.isRunning, current.statements.isEmpty { return }
        let rows = current.rows
        if let chosen, rows.contains(where: { $0.tag == chosen }) { return }
        let open = chosen?.split(separator: "|", maxSplits: 1).last.map(String.init)
        chosen = rows.first { $0.hit.id == open }?.tag ?? rows.first?.tag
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

    static func understood(_ question: MeetingQuestion, isTimeDropped: Bool = false) -> String? {
        var parts: [String] = []
        if !question.speakers.isEmpty { parts.append("Said by " + Self.names(question.speakers).joined(separator: " or ")) }
        if question.isLatest { parts.append(parts.isEmpty ? "The last meeting" : "the last meeting") }
        if let time = question.time, !isTimeDropped { parts.append(parts.isEmpty ? "Meetings \(time)" : "meetings \(time)") }
        let renamed = question.others.filter { $0.typed != nil && SearchText.fold($0.typed!) != SearchText.fold($0.name) }
        for person in renamed { parts.append("\(person.typed ?? "") read as \(person.name)") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// Each person once, by the name they have now.
    private static func names(_ people: [MeetingQuestion.Person]) -> [String] {
        var found: [(key: String, name: String)] = []
        for person in people {
            if let at = found.firstIndex(where: { $0.key == person.key }) {
                if !person.also.isEmpty { found[at].name = person.name }
            } else {
                found.append((person.key, person.name))
            }
        }
        return found.map(\.name).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    static func nothing(_ question: MeetingQuestion, isTimeDropped: Bool = false) -> String {
        let time = question.isLatest ? "in the last meeting" : isTimeDropped ? nil : question.time.map { "in meetings \($0)" }
        if !question.speakers.isEmpty {
            let me = SearchText.nameKey(SearchItem.me)
            let who = names(question.speakers.map { $0.key == me ? .init(key: me, name: "you") : $0 }).joined(separator: " or ")
            return "No line by \(who)\(time.map { " \($0)" } ?? "") answers this."
        }
        if question.isLatest { return "Your last meeting does not answer this." }
        return isTimeDropped || question.time == nil ? "Your meetings do not answer this." : "No meeting \(question.time ?? "") answers this."
    }

    // MARK: Staying true

    /// "Dana Jones" has "Dana" in it: renamed, not somebody else.
    private static func contains(_ name: String, _ part: String) -> Bool {
        Set(SearchText.tokens(part).map(\.text)).isSubset(of: Set(SearchText.tokens(name).map(\.text)))
    }

    /// Deleted and rewritten lines take the statements that rest on them along.
    /// Renamed meetings and speakers are shown by their new names.
    private func keepCurrent() async {
        guard let shown = answer else { return }
        let hits = shown.statements.flatMap(\.sources) + shown.closest
        guard !hits.isEmpty else { return }
        let now = await store.index.current(hits)
        guard var current = answer, current.id == shown.id else { return }
        // A statement that came in while this waited is looked at next time.
        let checked = Set(hits.map(\.id))
        var renamed = false
        /// `statement` picks the piece it rests on when the line was cut in two.
        func refreshed(_ hit: SearchHit, for statement: String = "") -> SearchHit? {
            guard checked.contains(hit.id) else { return hit }
            guard let lines = now[hit.id], var line = lines.first else { return nil }
            var hit = hit
            if lines.count > 1 {
                // Said to be by one person, and a part of it was somebody else's.
                let used = lines.filter { AskCheck.shares($0, with: statement) }
                if let other = used.first(where: { $0.speaker != hit.speaker }), used.count > 1, let name = hit.speaker,
                    AskEvidence.names(statement, .init(key: "", name: name)) {
                    (hit, renamed) = (other, true)
                    return hit
                }
                line = AskCheck.closest(to: statement.isEmpty ? hit.snippet : statement, among: lines)
                (hit, renamed) = (line, true)
                return hit
            }
            if hit.title != line.title { (hit.title, hit.titleHighlights) = (line.title, []) }
            if hit.speaker != line.speaker || hit.guess != line.guess {
                (hit.speaker, hit.guess, hit.speakerHighlights) = (line.speaker, line.guess, [])
                renamed = true
            }
            hit.with = nil
            return hit
        }
        let before = current.statements.count
        current.statements = current.statements.compactMap { statement in
            let sources = statement.sources.compactMap { refreshed($0, for: statement.text) }
            guard sources.count == statement.sources.count else { return nil }
            var text = statement.text
            // One voice whose lines turned out to be two people's is neither of them.
            let now = Dictionary(grouping: zip(statement.sources, sources), by: { $0.0.speaker }).mapValues { Set($0.map(\.1.speaker)) }
            for (old, new) in now where new.count > 1 {
                if let old, AskEvidence.names(text, .init(key: "", name: old)) { return nil }
            }
            for (old, new) in zip(statement.sources, sources) {
                if let name = old.speaker, new.speaker != name {
                    if SearchIndex.Person(id: "", name: name).isPlaceholder {
                        // "Speaker 2 wants ..." goes on with the name that voice has now.
                        text = text.replacingOccurrences(of: "\\b\(NSRegularExpression.escapedPattern(for: name))\\b", with: NSRegularExpression.escapedTemplate(for: new.speaker ?? name), options: .regularExpression)
                    } else if AskEvidence.names(text, .init(key: "", name: name)), !Self.contains(new.speaker ?? "", name) {
                        // "Dana said ..." when the line turns out to be somebody else's.
                        return nil
                    }
                }
                // The same for a guess that was turned down, or was somebody else.
                if let guess = old.guess, new.guess != guess, !Self.contains(new.speaker ?? "", guess), AskEvidence.names(text, .init(key: "", name: guess)) { return nil }
            }
            var statement = statement
            (statement.sources, statement.text) = (sources, text)
            statement.isUnnamed = sources.contains {
                $0.guess != nil || $0.speaker.map { SearchIndex.Person(id: "", name: $0).isPlaceholder } ?? false
            }
            return statement
        }
        if renamed || current.statements.count < before { current.isOutdated = true }
        current.closest = current.closest.compactMap { refreshed($0) }
        answer = current
        settle()
    }
}
