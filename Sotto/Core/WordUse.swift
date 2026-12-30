import Foundation

/// How often a Directory word earns its place. Numbers only, sealed with the
/// rest of `PersonalStore`, by the id of the entry.
struct WordUse: Codable, Equatable {
    /// Dictations it was in.
    var said = 0
    /// Times Sotto put it in for something else it heard.
    var swapped = 0
    /// Times the owner took that back.
    var undone = 0
    var last: Date?
    /// Uses, where one from a month ago counts half. As of `weighedAt`.
    var weight = 0.0
    var weighedAt: Date?
    /// Sotto stopped listening for it by itself, after it was undone twice.
    var stopped: Bool?
    /// How often each misheard form turned out to be what was said, by key.
    var wrong: [String: Int]?

    static let halfLife = 30.0 * 86_400
    /// Taken back this often, a word does more harm than good.
    static let mostUndone = 2

    func weight(at now: Date) -> Double {
        guard let weighedAt else { return 0 }
        return weight * pow(0.5, max(0, now.timeIntervalSince(weighedAt)) / Self.halfLife)
    }

    mutating func add(at date: Date, swapped isSwapped: Bool = false) {
        // Past uses may be counted in any order.
        let end = max(date, weighedAt ?? date)
        weight = weight(at: end) + pow(0.5, end.timeIntervalSince(date) / Self.halfLife)
        weighedAt = end
        said += 1
        if isSwapped { swapped += 1 }
        last = max(last ?? date, date)
    }

    /// The owner changed back what one of the entry's own misheard forms had
    /// written. True when that form does more harm than good.
    mutating func undo(form: String) -> Bool {
        let key = VocabularyText.key(form)
        let times = (wrong?[key] ?? 0) + 1
        wrong = (wrong ?? [:]).merging([key: times]) { $1 }
        guard times >= Self.mostUndone else { return false }
        wrong?[key] = nil
        return true
    }

    /// The owner changed back what the sound had decided. True when Sotto stops listening for it now.
    mutating func undoSwap() -> Bool {
        undone += 1
        guard undone >= Self.mostUndone, stopped != true else { return false }
        stopped = true
        return true
    }

    /// The owner wants it listened for again.
    mutating func startAgain() {
        stopped = nil
        undone = 0
    }

    mutating func join(_ other: WordUse) {
        let end = max(weighedAt ?? .distantPast, other.weighedAt ?? .distantPast)
        if end > .distantPast { (weight, weighedAt) = (weight(at: end) + other.weight(at: end), end) }
        said += other.said
        swapped += other.swapped
        undone = max(undone, other.undone)
        last = [last, other.last].compactMap { $0 }.max()
    }
}

/// Which words the speech model listens for. It has a limited number of
/// places, and they go to the words that are used.
enum Listening {
    enum State: Equatable {
        case listening
        /// More words than places, and others are used more.
        case waiting
        /// Taken back by the owner too often.
        case stopped
        case off
    }

    struct Plan {
        var terms: [VocabularyTerm] = []
        /// By entry id, for the Directory.
        var states: [String: State] = [:]
    }

    /// 3.0's order: words the owner chose or corrected first, word packs last,
    /// the oldest first in each.
    static func asBefore(_ terms: [VocabularyTerm]) -> [VocabularyTerm] {
        func rank(_ term: VocabularyTerm) -> Int {
            if !term.pack.isEmpty { return 3 }
            switch term.source {
            case .manual, .corrections: return 0
            case .wisprFlow, .sotto: return 1
            default: return 2
            }
        }
        return terms.filter(\.enabled).enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// The words of the project first, then pinned words, then use weighted by
    /// age. A new word has not had its chance yet, so it starts with a little.
    static func plan(
        terms: [VocabularyTerm], uses: [String: WordUse], project: [String] = [], limit: Int, now: Date = Date()
    ) -> Plan {
        var plan = Plan()
        let inProject = Set(project.map(VocabularyText.key))
        func isStopped(_ term: VocabularyTerm) -> Bool { uses[term.id]?.stopped == true }
        func score(_ term: VocabularyTerm) -> Double {
            let used = uses[term.id]?.weight(at: now) ?? 0
            let start: Double
            if !term.pack.isEmpty {
                start = 0.1
            } else {
                switch term.source {
                case .manual, .corrections: start = 3
                case .wisprFlow, .sotto, .mail: start = 0.5
                default: start = 0.3
                }
            }
            let age = max(0, now.timeIntervalSince(term.createdAt))
            return used + start * pow(0.5, age / WordUse.halfLife)
        }
        func group(_ term: VocabularyTerm) -> Int { inProject.contains(term.key) ? 0 : term.isPinned ? 1 : 2 }
        let able = terms.filter { $0.enabled && !isStopped($0) }
        let sorted = able.map { (term: $0, group: group($0), score: score($0)) }.enumerated().sorted {
            ($0.element.group, -$0.element.score, $0.offset) < ($1.element.group, -$1.element.score, $1.offset)
        }.map(\.element.term)
        let known = Set(terms.map(\.key))
        let extra = project.filter { !known.contains(VocabularyText.key($0)) }.map { VocabularyTerm(text: $0) }
        // The project never takes more than a third of the places.
        let guests = Array(extra.prefix(limit / 3))
        let own = sorted.prefix(max(0, limit - guests.count))
        plan.terms = guests + own
        for term in terms {
            plan.states[term.id] = !term.enabled ? .off : isStopped(term) ? .stopped : .waiting
        }
        for term in own { plan.states[term.id] = .listening }
        return plan
    }

    /// Every entry that is on, without those Sotto stopped listening for.
    @MainActor
    static func heard(_ store: Store, _ settings: AppSettings) -> [VocabularyTerm] {
        let isOn = settings.isOn(.listening)
        return store.terms.filter { $0.enabled && !(isOn && store.personal.uses[$0.id]?.stopped == true) }
    }

    /// Said about this often in the last weeks, a name is worth a question where an ordinary
    /// word was heard. See `NameFinder.often`.
    static let oftenWeight = 3.0

    /// Keys of the names the owner says all the time, where tools are what is talked about:
    /// AI apps, editors and terminals. Empty everywhere else. No people: that was not measured.
    @MainActor
    static func often(_ store: Store, _ settings: AppSettings, in kind: AppKind?, now: Date = Date()) -> Set<String> {
        guard SpokenFormsStep.place(kind) == .code, settings.isOn(.listening), settings.isOn(.nameQuestions) else { return [] }
        return Set(heard(store, settings).filter { $0.kind != .person && ($0.isPinned || (store.personal.uses[$0.id]?.weight(at: now) ?? 0) >= oftenWeight) }.map(\.key))
    }

    /// Entries that are in a text, as whole words.
    static func said(_ terms: [VocabularyTerm], in text: String) -> [VocabularyTerm] {
        let row = row(text)
        return terms.filter { row.contains(self.row($0.text)) }
    }

    /// " put the kedi build " so that whole words can be looked up.
    static func row(_ text: String) -> String {
        " " + text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " "
    }

    /// Words Sotto had put in and the owner changed back to what was heard.
    /// `heard` is the original: a change to something else is no complaint.
    static func undone(before: String, after: String, heard: String, terms: [VocabularyTerm]) -> [(term: VocabularyTerm, form: String)] {
        let (was, now, said) = (row(before), row(after), row(heard))
        return terms.compactMap { term in
            let word = row(term.text)
            guard was.contains(word), !now.contains(word), !said.contains(word) else { return nil }
            // What stands in its place now, and stood in the original.
            for change in replacements(before, after) where row(change.old).contains(word) || word.contains(row(change.old)) {
                if said.contains(row(change.new)), VocabularyText.key(change.new).count >= 2 { return (term, change.new) }
            }
            return nil
        }
    }

    /// Stretches of up to four words that were exchanged for others.
    private static func replacements(_ before: String, _ after: String) -> [(old: String, new: String)] {
        func words(_ text: String) -> [String] { text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let (old, new) = (words(before), words(after))
        var gone = Set<Int>()
        var come = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): gone.insert(offset)
            case .insert(let offset, _, _): come.insert(offset)
            }
        }
        var result: [(String, String)] = []
        var (i, j) = (0, 0)
        while i < old.count || j < new.count {
            guard gone.contains(i) || come.contains(j) else {
                i += 1
                j += 1
                continue
            }
            var (from, to): ([String], [String]) = ([], [])
            while gone.contains(i) { from.append(old[i]); i += 1 }
            while come.contains(j) { to.append(new[j]); j += 1 }
            if (1...4).contains(from.count), (1...4).contains(to.count) {
                result.append((from.joined(separator: " "), to.joined(separator: " ")))
            }
        }
        return result
    }
}
