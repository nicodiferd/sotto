import Foundation

/// A change Sotto would like to make, waiting for a yes. Whatever finds words
/// (the quiet learner, a fix in another app) puts them in the same list.
struct Proposal: Codable, Identifiable, Equatable {
    /// What a yes does. Saved by name: never change these.
    enum Kind: String, Codable {
        /// A new Directory word.
        case word
        /// One more misheard spelling for a word that is there.
        case spelling
        case snippet
        /// A line for "How I write" or "What I am working on".
        case writing, working
    }

    var id = UUID().uuidString
    var kind: Kind
    /// The word, the snippet's text or the line.
    var text: String
    var aliases: [String] = []
    /// For a snippet, the phrase to say.
    var phrase: String?
    /// Where it comes from, in plain words: "said in 4 dictations".
    var from: String
    var source: VocabularyTerm.Source?
    var at = Date()
    /// Added without asking, and by which entry it can be undone.
    var addedID: String?
    /// How much there is to say for it. Highest first.
    var score = 0.0

    /// What makes two proposals the same one.
    var key: String { kind.rawValue + ":" + VocabularyText.key(text) }
    /// What a Never is remembered by. Each misheard form by itself, so that it
    /// does not come back in the company of another.
    var refusals: [String] { kind == .spelling ? aliases.map { Self.refusal(text, form: $0) } : [key] }

    static func refusal(_ word: String, form: String) -> String { "spelling:" + VocabularyText.key(word) + ":" + VocabularyText.key(form) }
}

/// A text that a phrase stands for.
struct Snippet: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var phrase: String
    /// May hold line breaks and the fields in `Snippets.Field`.
    var text: String
    var createdAt = Date()
    var used: Int?
    var lastUsed: Date?
}

/// Everything Sotto knows about the owner beyond the Directory. Each part is
/// one sealed row in a table 0.3.0 does not know. In backups, and gone with
/// Delete Everything.
@MainActor
final class PersonalStore: ObservableObject {
    /// Names of the rows. Never change them.
    enum Part: String, CaseIterable {
        case uses, proposals, declined, learner, about, snippets, habits, project, names, mail, brought
    }

    static let schema = "CREATE TABLE IF NOT EXISTS personal (id TEXT PRIMARY KEY, data_enc BLOB NOT NULL);"

    unowned let store: Store
    /// Rows that are there but cannot be read, for example with another key. They are left alone.
    private var locked = Set<Part>()

    @Published private(set) var uses: [String: WordUse] = [:]
    @Published private(set) var proposals: [Proposal] = []
    /// What the owner said Never to, by `Proposal.key`.
    @Published private(set) var declined: Set<String> = []
    @Published private(set) var about = AboutMe()
    @Published private(set) var snippets: [Snippet] = []
    @Published private(set) var habits = AppHabits()
    @Published private(set) var learner = LearnerMemory()
    /// A word Sotto stopped listening for since the app started, to say so once.
    @Published var justStopped: VocabularyTerm?
    /// A misheard form that proved wrong and was taken out, to say so once.
    @Published private(set) var justRefused: String?
    /// What was learned from the owner's sent mail (`MailLearned.swift`).
    @Published private(set) var mail = MailLearned()
    /// What a file from another Mac added last (`WordsMove.swift`).
    @Published private(set) var brought: BroughtWords?
    /// What was removed last in the window about mail, while it is open. In memory only.
    @Published var mailUndo: MailUndo?
    /// The project chosen in the menu bar: see `ProjectContext.Choice`.
    @Published private(set) var projectChoice = ""
    /// By project: names the owner wrote themselves, and names they changed back.
    private(set) var projectNames: [String: ProjectNames] = [:]
    /// The names of the project of the last dictation, to understand an edit. In memory only.
    var projectWords: ProjectWords?

    struct ProjectNames: Codable, Equatable {
        var allowed: Set<String> = []
        var refused: Set<String> = []
    }

    init(_ store: Store) { self.store = store }

    func reload() {
        locked = []
        var isSeeded = true
        if let known: [String: WordUse] = read(.uses) { uses = known } else { (uses, isSeeded) = ([:], locked.contains(.uses)) }
        proposals = read(.proposals) ?? []
        declined = read(.declined) ?? []
        about = read(.about) ?? AboutMe()
        snippets = read(.snippets) ?? []
        habits = read(.habits) ?? AppHabits()
        learner = read(.learner) ?? LearnerMemory()
        mail = read(.mail) ?? MailLearned()
        brought = read(.brought)
        projectChoice = read(.project) ?? ""
        projectNames = read(.names) ?? [:]
        needsSeed = !isSeeded
        // What was still to be written belongs to what was there before.
        waiting = []
        loads += 1
        for part in Part.allCases { versions[part, default: 0] += 1 }
    }

    /// Nothing was counted yet: the history says how much each word was used so far.
    private(set) var needsSeed = false

    /// Once after launch, away from the main thread: a long history takes seconds.
    func seedUses() async {
        guard needsSeed, !store.terms.isEmpty else { return }
        needsSeed = false
        isSeeding = true
        let store = store
        let load = loads
        let terms = store.terms
        let texts = store.items.filter { $0.status == .done && !$0.unreadable }.map { (text: $0.deliveredText, date: $0.createdAt) }
        let counted = await Task.detached(priority: .utility) { () -> [String: WordUse] in
            let rows = terms.map { (id: $0.id, row: Listening.row($0.text)) }
            var counted: [String: WordUse] = [:]
            for one in texts.reversed() {
                let text = Listening.row(one.text)
                for term in rows where text.contains(term.row) { counted[term.id, default: WordUse()].add(at: one.date) }
            }
            return counted
        }.value
        isSeeding = false
        // Another history was opened in the meantime.
        guard loads == load else { return }
        for (id, use) in counted { uses[id, default: WordUse()].join(use) }
        saveSoon(.uses)
    }
    private var isSeeding = false
    /// Goes up when another history is opened, or this one is emptied.
    private var loads = 0

    private func read<Value: Decodable>(_ part: Part) -> Value? {
        let rows = try? store.db.query("SELECT data_enc FROM personal WHERE id = ?", [.text(part.rawValue)]) { $0.blob(0) }
        guard let blob = rows?.first ?? nil else { return nil }
        guard let data = try? store.vault.open(blob, context: "personal:" + part.rawValue),
            let value = try? JSONDecoder().decode(Value.self, from: data)
        else {
            locked.insert(part)
            return nil
        }
        return value
    }

    // MARK: Writing

    /// Goes up when a part is written or read, so that an older version that
    /// was still being sealed is not written over it.
    private var versions: [Part: Int] = [:]
    private var waiting: Set<Part> = []
    private var saver: Task<Void, Never>?

    /// For what changes with every dictation or is large: sealed away from the
    /// main thread. Counts only. What the owner typed is saved at once.
    private func saveSoon(_ part: Part) {
        guard !locked.contains(part), !isSeeding || part != .uses else { return }
        waiting.insert(part)
        guard saver == nil else { return }
        let store = store
        saver = Task { [weak self] in
            while let self, let part = self.waiting.popFirst() {
                let version = self.versions[part, default: 0]
                let (uses, learner, vault) = (self.uses, self.learner, store.vault)
                let sealed = await Task.detached(priority: .utility) { () -> Data? in
                    let data = part == .uses ? try? JSONEncoder().encode(uses) : try? JSONEncoder().encode(learner)
                    return data.flatMap { try? vault.seal($0, context: "personal:" + part.rawValue) }
                }.value
                guard let sealed, self.versions[part, default: 0] == version, !self.waiting.contains(part) else { continue }
                self.write(sealed, part)
            }
            self?.saver = nil
        }
    }

    /// Writes what still waits, before the app quits. Also for the self test.
    func flush() {
        guard saver != nil || !waiting.isEmpty else { return }
        waiting = []
        save(uses, .uses)
        save(learner, .learner)
    }

    private func write(_ sealed: Data, _ part: Part) {
        do {
            try store.db.run("INSERT OR REPLACE INTO personal (id, data_enc) VALUES (?,?)", [.text(part.rawValue), .blob(sealed)])
        } catch {
            NSLog("Sotto: could not save personal data (%@)", String(describing: type(of: error)))
        }
    }

    private func save(_ value: some Encodable, _ part: Part) {
        guard !locked.contains(part) else { return }
        versions[part, default: 0] += 1
        waiting.remove(part)
        do {
            let sealed = try store.vault.seal(try JSONEncoder().encode(value), context: "personal:" + part.rawValue)
            write(sealed, part)
        } catch {
            NSLog("Sotto: could not save personal data (%@)", String(describing: type(of: error)))
        }
    }

    /// After the table was emptied.
    func clear() {
        (uses, proposals, declined, about, snippets) = ([:], [], [], AboutMe(), [])
        (habits, learner, justStopped, needsSeed, locked) = (AppHabits(), LearnerMemory(), nil, false, [])
        (justRefused, projectChoice, projectNames, projectWords, waiting, takenOut) = (nil, "", [:], nil, [], [:])
        (mail, mailUndo, brought) = (MailLearned(), nil, nil)
        loads += 1
        for part in Part.allCases { versions[part, default: 0] += 1 }
    }

    // MARK: Words in use

    /// Counts the words of a dictation that was delivered.
    func count(_ text: String, swaps: [Transcriber.Swap] = [], at date: Date = Date()) async {
        let store = store
        let terms = store.terms
        let put = Set(swaps.map { VocabularyText.key($0.wanted) })
        let said = await Task.detached(priority: .utility) { Listening.said(terms, in: text).map { (id: $0.id, isSwap: put.contains($0.key)) } }.value
        let still = Set(store.terms.map(\.id))
        guard !said.isEmpty else { return }
        for one in said where still.contains(one.id) { uses[one.id, default: WordUse()].add(at: date, swapped: one.isSwap) }
        saveSoon(.uses)
    }

    /// The owner edited a text. Words that Sotto had put in and that were
    /// changed back to what was heard count against it. Called by whoever sees
    /// the edit: History, or the watcher in another app.
    func edited(from before: String, to after: String, heard: String) {
        for (term, form) in Listening.undone(before: before, after: after, heard: heard, terms: store.terms.filter(\.enabled)) {
            takeBack(term, form: form)
        }
        learnNames(from: before, to: after)
    }

    /// Names of the project that the owner changed back to plain words, or the
    /// other way round. Once is enough: they typed it.
    private func learnNames(from before: String, to after: String) {
        guard let project = projectWords else { return }
        func tokens(_ text: String) -> Set<Substring> { Set(text.split { !$0.isLetter && !$0.isNumber && $0 != "_" }) }
        let (was, now) = (tokens(before), tokens(after))
        let (wasRow, nowRow) = (Listening.row(before), Listening.row(after))
        var known = projectNames[project.project] ?? ProjectNames()
        for name in project.names.values where name.ending == nil {
            let words = " " + name.parts.joined(separator: " ") + " "
            let token = Substring(name.text)
            if was.contains(token), !now.contains(token), nowRow.contains(words) || nowRow.contains(" " + name.parts.joined() + " ") {
                known.refused.insert(name.text)
                known.allowed.remove(name.text)
            } else if now.contains(token), !was.contains(token), wasRow.contains(words) {
                known.allowed.insert(name.text)
                known.refused.remove(name.text)
            }
        }
        guard known != projectNames[project.project] ?? ProjectNames() else { return }
        projectNames[project.project] = known
        save(projectNames, .names)
    }

    func setProjectChoice(_ choice: String) {
        projectChoice = choice
        save(choice, .project)
    }

    /// The same edit, for how the owner writes.
    func learnWriting(from before: String, to after: String) {
        let seen = WritingHabit.seen(from: before, to: after)
        guard !seen.isEmpty else { return }
        var memory = learner
        for habit in seen {
            let times = (memory.writing?[habit.rawValue] ?? 0) + 1
            memory.writing = (memory.writing ?? [:]).merging([habit.rawValue: times]) { $1 }
            if times >= WritingHabit.enough {
                propose([Proposal(kind: .writing, text: habit.line, from: "You changed this \(times) times", score: Double(times))])
            }
        }
        setLearner(memory)
    }

    func takeBack(_ term: VocabularyTerm, form: String) {
        var use = uses[term.id] ?? WordUse()
        let key = VocabularyText.key(form)
        if term.aliases.contains(where: { VocabularyText.key($0) == key }) {
            // The rule was wrong, not the word: the form goes for good, and nothing offers it again.
            if use.undo(form: form), var now = store.terms.first(where: { $0.id == term.id }) {
                now.aliases.removeAll { VocabularyText.key($0) == key }
                store.saveTerms([now])
                refuse(form, for: term.text)
                justRefused = form
            }
        } else if use.undoSwap() {
            justStopped = term
        }
        uses[term.id] = use
        save(uses, .uses)
    }

    /// Whether the owner turned this misheard form of a word down, here or as a fix.
    func isRefused(_ form: String, for word: String) -> Bool {
        let (form, word) = (VocabularyText.key(form), VocabularyText.key(word))
        return declined.contains("spelling:" + word + ":" + form)
            || store.fixes.contains { $0.state == .declined && VocabularyText.key($0.wanted) == word && VocabularyText.key($0.heard) == form }
    }

    func refuse(_ form: String, for word: String) {
        guard declined.insert(Proposal.refusal(word, form: form)).inserted else { return }
        save(declined, .declined)
    }

    /// The owner taught it by hand after all.
    func allow(_ form: String, for word: String) {
        guard declined.remove(Proposal.refusal(word, form: form)) != nil else { return }
        save(declined, .declined)
    }

    /// Words the owner deleted are not offered or added again by anything that finds words.
    func remember(deleted terms: [VocabularyTerm]) {
        let keys = Set(terms.map { "word:" + $0.key })
        let ids = Set(terms.map(\.id))
        let left = proposals.filter { !keys.contains($0.key) && !($0.addedID.map(ids.contains) ?? false) }
        if left != proposals {
            proposals = left
            save(proposals, .proposals)
        }
        guard !keys.isSubset(of: declined) else { return }
        declined.formUnion(keys)
        save(declined, .declined)
    }

    /// A new entry was saved: a word deleted earlier is wanted again.
    func remember(added terms: [VocabularyTerm]) {
        let keys = Set(terms.map { "word:" + $0.key }).intersection(declined)
        guard !keys.isEmpty else { return }
        declined.subtract(keys)
        save(declined, .declined)
    }

    func startAgain(_ id: String) {
        uses[id]?.startAgain()
        if justStopped?.id == id { justStopped = nil }
        save(uses, .uses)
    }

    func forgetUses(of ids: Set<String>) {
        guard ids.contains(where: { uses[$0] != nil }) else { return }
        for id in ids { uses[id] = nil }
        save(uses, .uses)
    }

    func setUse(_ use: WordUse?, of id: String) {
        uses[id] = use
        save(uses, .uses)
    }

    /// Many at once, written once.
    func setUses(_ new: [String: WordUse]) {
        guard !new.isEmpty else { return }
        uses.merge(new) { $1 }
        save(uses, .uses)
    }

    // MARK: Proposals

    enum Standing { case new, waiting, answered }

    /// Whether the owner has seen this one: it waits in the list, or it was refused or is known.
    func standing(_ one: Proposal) -> Standing {
        var one = one
        if one.kind == .word || one.kind == .spelling { one.aliases.removeAll { isRefused($0, for: one.text) } }
        if one.kind == .spelling && one.aliases.isEmpty || declined.contains(one.key) || isKnown(one) { return .answered }
        return proposals.contains { $0.key == one.key } ? .waiting : .new
    }

    /// The other answer to "Harborvew should be Harborline": it is a word of its own.
    func acceptAsWord(_ form: String, of one: Proposal) {
        guard one.kind == .spelling, one.aliases.contains(form) else { return }
        let key = VocabularyText.key(form)
        if !store.terms.contains(where: { $0.key == key }) {
            store.saveTerms([VocabularyTerm(text: form, source: one.source ?? .sotto, fixCase: !English.isEveryday(form))])
        }
        declined.insert(Proposal.refusal(one.text, form: form))
        save(declined, .declined)
        guard one.aliases.count > 1, let index = proposals.firstIndex(where: { $0.id == one.id }) else { return remove(one) }
        proposals[index].aliases.removeAll { $0 == form }
        save(proposals, .proposals)
    }

    /// Whether Add All may take it: a new word that no entry looks like. "Harborview" next to
    /// Harborline may be a name or a mistake, and one yes to everything answers neither.
    static func isClear(_ one: Proposal, terms: [VocabularyTerm]) -> Bool {
        guard one.kind == .word, one.addedID == nil, one.aliases.isEmpty else { return false }
        let key = VocabularyText.key(one.text)
        return !terms.contains { $0.key != key && VocabularyText.similarity($0.key, key) >= 0.6 }
    }

    /// Adds to the list what was not declined, is not there and is not known already.
    func propose(_ new: [Proposal]) {
        var list = proposals
        for var one in new {
            if one.kind == .word || one.kind == .spelling { one.aliases.removeAll { isRefused($0, for: one.text) } }
            guard !(one.kind == .spelling && one.aliases.isEmpty), !declined.contains(one.key), !isKnown(one) else { continue }
            if let index = list.firstIndex(where: { $0.key == one.key }) {
                list[index].from = one.from
                list[index].score = one.score
                if one.kind == .spelling { list[index].aliases = one.aliases }
            } else {
                list.append(one)
            }
        }
        list.sort { ($0.score, $0.at) > ($1.score, $1.at) }
        guard list != proposals else { return }
        proposals = Array(list.prefix(60))
        save(proposals, .proposals)
    }

    private func isKnown(_ one: Proposal) -> Bool {
        switch one.kind {
        case .word:
            let key = VocabularyText.key(one.text)
            return one.addedID == nil && store.terms.contains { $0.key == key || $0.aliases.contains { VocabularyText.key($0) == key } }
        case .spelling:
            guard let term = store.terms.first(where: { $0.key == VocabularyText.key(one.text) }) else { return false }
            let known = Set(term.aliases.map(VocabularyText.key))
            return one.aliases.allSatisfy { known.contains(VocabularyText.key($0)) }
        case .snippet:
            return snippets.contains { Snippets.isNearlySame($0.text, one.text) }
        case .writing: return about.lines(.writing).contains { VocabularyText.key($0) == VocabularyText.key(one.text) }
        case .working: return about.lines(.working).contains { VocabularyText.key($0) == VocabularyText.key(one.text) }
        }
    }

    /// Yes. `text`, `phrase` and `aliases` are as the owner left them.
    func accept(_ one: Proposal) {
        switch one.kind {
        case .word, .spelling:
            guard one.addedID == nil else { break }
            let key = VocabularyText.key(one.text)
            var term = store.terms.first { $0.key == key }
                ?? VocabularyTerm(text: one.text, source: one.source ?? .sotto, fixCase: !English.isEveryday(one.text))
            term.aliases = mergeAliases(term.aliases, one.aliases, excluding: term.text)
            store.saveTerms([term])
        case .snippet:
            save(Snippet(phrase: one.phrase ?? "", text: one.text))
        case .writing: setAbout(.writing, about.adding(one.text, to: .writing))
        case .working: setAbout(.working, about.adding(one.text, to: .working))
        }
        remove(one)
    }

    /// Entries that were taken out with a proposal, to put them back. In memory only.
    private var takenOut: [String: VocabularyTerm] = [:]

    /// Never: also not when it is found again. What was added without asking
    /// goes, with the usual time to undo it, unless the owner has worked on it since.
    func decline(_ one: Proposal) {
        if let id = one.addedID, let term = store.terms.first(where: { $0.id == id }) {
            let isUntouched = term.text == one.text && term.aliases.isEmpty && term.note.isEmpty && term.kind == .term && !term.knowsVoice
                && !term.isPinned && term.formerNames == nil
            guard isUntouched else { return remove(one) }
            takenOut[one.id] = term
            store.removeTerms([id])
        }
        declined.formUnion(one.refusals)
        save(declined, .declined)
        remove(one)
    }

    /// Takes a Never back.
    func allowAgain(_ one: Proposal) {
        declined.subtract(one.refusals)
        save(declined, .declined)
        if let term = takenOut.removeValue(forKey: one.id), !store.terms.contains(where: { $0.key == term.key }) {
            if store.removed.ids.contains(term.id) { store.undoRemoving() } else { store.saveTerms([term]) }
        }
        if !proposals.contains(where: { $0.id == one.id }) {
            proposals.insert(one, at: 0)
            save(proposals, .proposals)
        }
    }

    private func remove(_ one: Proposal) {
        proposals.removeAll { $0.id == one.id }
        save(proposals, .proposals)
    }

    /// Adds a word without asking, and says so in the list.
    func addQuietly(_ one: Proposal) {
        guard one.kind == .word, !declined.contains(one.key), !isKnown(one) else { return }
        let term = VocabularyTerm(text: one.text, source: one.source ?? .sotto, fixCase: !English.isEveryday(one.text))
        store.saveTerms([term])
        var one = one
        one.addedID = term.id
        proposals.removeAll { $0.key == one.key }
        proposals.insert(one, at: 0)
        save(proposals, .proposals)
    }

    // MARK: The other parts

    func setAbout(_ part: AboutMe.Part, _ text: String) {
        about.set(part, text)
        save(about, .about)
    }

    func save(_ snippet: Snippet) {
        if let index = snippets.firstIndex(where: { $0.id == snippet.id }) { snippets[index] = snippet } else { snippets.append(snippet) }
        save(snippets, .snippets)
    }

    func save(_ list: [Snippet]) {
        snippets = list
        save(snippets, .snippets)
    }

    func deleteSnippet(_ id: String) {
        snippets.removeAll { $0.id == id }
        save(snippets, .snippets)
    }

    func usedSnippet(_ id: String) {
        guard var snippet = snippets.first(where: { $0.id == id }) else { return }
        snippet.used = (snippet.used ?? 0) + 1
        snippet.lastUsed = Date()
        save(snippet)
    }

    func setHabits(_ new: AppHabits) {
        habits = new
        save(new, .habits)
    }

    func setMail(_ new: MailLearned) {
        mail = new
        guard new.isEmpty, !locked.contains(.mail) else { return save(new, .mail) }
        // Nothing learned is no row at all.
        versions[.mail, default: 0] += 1
        try? store.db.run("DELETE FROM personal WHERE id = ?", [.text(Part.mail.rawValue)])
    }

    func setBrought(_ new: BroughtWords?) {
        brought = new
        guard new == nil, !locked.contains(.brought) else { return save(new, .brought) }
        versions[.brought, default: 0] += 1
        try? store.db.run("DELETE FROM personal WHERE id = ?", [.text(Part.brought.rawValue)])
    }

    func setLearner(_ new: LearnerMemory) {
        learner = new
        saveSoon(.learner)
    }
}
