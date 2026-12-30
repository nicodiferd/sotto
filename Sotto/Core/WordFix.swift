import Foundation

/// A word the owner corrected in the app they dictated into. Only the pair of
/// words is kept, sealed: never the field, the sentence or the app.
struct WordFix: Codable, Identifiable, Equatable {
    enum State: String, Codable {
        /// Shown as a proposal.
        case waiting
        /// In the Directory. Can be taken back.
        case learned
        /// Not proposed again.
        case declined
    }

    var id = UUID().uuidString
    /// What Sotto wrote, and what the owner made of it.
    var heard: String
    var wanted: String
    /// In how many dictations.
    var count = 1
    var lastSeen = Date()
    var state = State.waiting
    /// What learning it changed, so that it can be undone.
    var termID: String?
    var addedTerm: Bool?
    var addedAlias: String?
    /// The dictations it was made in, by id.
    var seenIn: [String]?

    var key: String { heard.lowercased() + "\u{1F}" + wanted }
}

/// What to do with a corrected word.
enum FixRule {
    /// The same fix in this many dictations teaches by itself. A single one never does.
    static let enough = 2
    /// With more of the text changed than this, it was reworded.
    static let mostChanged = 0.4

    /// A different number, address or path is a change of mind, not a word that was misheard.
    static func isTeachable(_ change: Corrections.Change) -> Bool {
        let both = change.heard + change.wanted
        guard change.wanted.count <= 40, change.wanted.filter(\.isLetter).count >= 3, change.heard.contains(where: \.isLetter),
            !both.contains(where: { "/\\@:#$%&=<>{}|".contains($0) })
        else { return false }
        guard change.heard.filter(\.isNumber) == change.wanted.filter(\.isNumber) else { return false }
        // Another day, month or number is a change of plan.
        guard !isDateOrNumber(change) else { return false }
        return !isEnding(change)
    }

    /// A day, a month or a number word stands on one side. "Quen3" and "Qwen3" are none:
    /// digits have to be the same on both sides, which `isTeachable` looks at.
    static func isDateOrNumber(_ change: Corrections.Change) -> Bool {
        (words(change.heard) + words(change.wanted)).contains(where: isDateOrNumber)
    }

    /// Two ordinary words, whatever their capitals: grammar or a change of mind.
    static func isPlain(_ change: Corrections.Change, isEveryday: (String) -> Bool) -> Bool {
        (words(change.heard) + words(change.wanted)).allSatisfy { isEveryday($0) || English.isPlainAnywhere($0) }
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && $0 != "'" && $0 != "\u{2019}" }.map(String.init)
    }

    private static let datesAndNumbers = Set("""
        monday tuesday wednesday thursday friday saturday sunday mon tue tues wed thu thur thurs fri sat sun
        january february march april may june july august september october november december jan feb mar apr jun jul aug sep sept oct nov dec
        zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen
        twenty thirty forty fifty sixty seventy eighty ninety hundred thousand million billion half quarter dozen
        first second third fourth fifth sixth seventh eighth ninth tenth eleventh twelfth twentieth thirtieth
        today tomorrow yesterday tonight noon midnight am pm
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static func isDateOrNumber(_ word: String) -> Bool {
        datesAndNumbers.contains(word) || word.hasSuffix("s") && datesAndNumbers.contains(String(word.dropLast()))
    }

    /// "Marek" and "Marek's", "Quillon" and "Quillons": the same word.
    private static func isEnding(_ change: Corrections.Change) -> Bool {
        let (a, b) = (VocabularyText.key(change.heard), VocabularyText.key(change.wanted))
        let (short, long) = a.count < b.count ? (a, b) : (b, a)
        return long.hasPrefix(short) && ["s", "es", "d", "ed", "ing", "er", "ers", "ly"].contains(String(long.dropFirst(short.count)))
    }

    /// How much alike two spellings have to be before Sotto takes one for the
    /// other by itself. "Harborline" and "Harborview" are not, "keti" and "Kedi" are.
    static let alike = 0.74

    static func isAlike(_ change: Corrections.Change) -> Bool {
        let (a, b) = (VocabularyText.key(change.heard), VocabularyText.key(change.wanted))
        // One word behind another, or a longer name: "Priya" and "Priyanka".
        if a != b, a.hasPrefix(b) || b.hasPrefix(a), abs(a.count - b.count) > 1 { return false }
        return VocabularyText.similarity(a, b) >= alike
    }

    /// Whether `heard` may be replaced every time from now on. An ordinary
    /// word may not, and neither may another word the owner uses.
    static func isRule(_ heard: String, for wanted: String, terms: [VocabularyTerm], isEveryday: (String) -> Bool) -> Bool {
        let key = VocabularyText.key(heard)
        guard key.count >= 3, key != VocabularyText.key(wanted) || heard.contains(" ") else { return false }
        let words = heard.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init)
        guard !words.isEmpty, !words.allSatisfy(isEveryday) else { return false }
        return !isAnother(heard, than: wanted, terms: terms)
    }

    /// `heard` is a word of the Directory itself, of another entry than `wanted`.
    static func isAnother(_ heard: String, than wanted: String, terms: [VocabularyTerm]) -> Bool {
        let key = VocabularyText.key(heard)
        return terms.contains { term in
            term.key != VocabularyText.key(wanted) && ([term.text] + term.aliases + (term.formerNames ?? [])).contains { spelling in
                VocabularyText.key(spelling) == key || (term.kind == .person && spelling.split(separator: " ").contains { VocabularyText.key(String($0)) == key })
            }
        }
    }
}

extension Store {
    /// A table of its own, which 0.3.0 does not know and leaves alone.
    static let fixSchema = "CREATE TABLE IF NOT EXISTS word_fix (id TEXT PRIMARY KEY, data_enc BLOB NOT NULL);"

    static func readFixes(db: SQLiteDB, vault: Vault) -> [WordFix] {
        let rows = try? db.query("SELECT id, data_enc FROM word_fix") { row -> WordFix? in
            guard let id = row.text(0), let blob = row.blob(1), let data = try? vault.open(blob, context: id + ":fix") else { return nil }
            return try? JSONDecoder().decode(WordFix.self, from: data)
        }
        return (rows ?? []).compactMap { $0 }.sorted { $0.lastSeen > $1.lastSeen }
    }

    /// Proposals for the Directory, newest first.
    var waitingFixes: [WordFix] { fixes.filter { $0.state == .waiting } }
    var learnedFixes: [WordFix] { fixes.filter { $0.state == .learned } }

    private func save(_ fix: WordFix) {
        do {
            let sealed = try vault.seal(try JSONEncoder().encode(fix), context: fix.id + ":fix")
            try db.run("INSERT OR REPLACE INTO word_fix (id, data_enc) VALUES (?,?)", [.text(fix.id), .blob(sealed)])
            fixes.removeAll { $0.id == fix.id }
            fixes.insert(fix, at: 0)
        } catch {
            NSLog("Sotto: could not save a corrected word (%@)", String(describing: type(of: error)))
        }
    }

    /// Takes in what was corrected in one dictation. Returns the words that
    /// were learned by themselves; the rest waits for a yes.
    ///
    /// Nothing is learned from a single dictation. `known` are words that were
    /// on screen or belong to the project: they were heard right.
    func note(_ changes: [Corrections.Change], in id: String = UUID().uuidString, known: Set<String> = [], isEveryday: (String) -> Bool) -> [String] {
        var learned: [String] = []
        for change in changes where FixRule.isTeachable(change) && !FixRule.isPlain(change, isEveryday: isEveryday) {
            var fix = fixes.first { $0.key == WordFix(heard: change.heard, wanted: change.wanted).key }
                ?? WordFix(heard: change.heard, wanted: change.wanted, count: 0)
            guard fix.state == .waiting, fix.seenIn?.contains(id) != true else { continue }
            fix.count += 1
            fix.seenIn = Array(((fix.seenIn ?? []) + [id]).suffix(10))
            fix.lastSeen = Date()
            let term = terms.first { $0.enabled && $0.key == VocabularyText.key(change.wanted) }
            let isRule = FixRule.isRule(change.heard, for: change.wanted, terms: terms, isEveryday: isEveryday)
            if term != nil, !isRule { continue }
            // A word the owner uses was heard right, and they changed their mind.
            let isUsed = known.contains(VocabularyText.key(change.heard)) || isInHistory(change.heard, except: fix.seenIn ?? [])
            if fix.count >= FixRule.enough, FixRule.isAlike(change), !isUsed {
                if learn(&fix, isEveryday: isEveryday) { learned.append(fix.wanted) }
            }
            save(fix)
        }
        return learned
    }

    /// The word stands in another dictation, where Sotto could see that the
    /// owner left it alone. Most texts go where nobody can look, into a
    /// terminal or a message that is gone: they say nothing about the word.
    func isInHistory(_ word: String, except ids: [String]) -> Bool {
        let wanted = " " + word.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") + " "
        return items.contains { item in
            guard !ids.contains(item.id), item.status == .done, wasLeftAlone(item), item.deliveredText.range(of: word, options: .caseInsensitive) != nil else { return false }
            let words = EditWatcher.Fixes.words(item.deliveredText.lowercased()).joined(separator: " ")
            return (" " + words + " ").contains(wanted)
        }
    }

    private func wasLeftAlone(_ item: Dictation) -> Bool {
        // Corrected in Sotto: what stands there now is what the owner wants.
        if item.sentText != nil { return true }
        guard let run = runs[item.id] else { return false }
        return run.watched == true && run.edited != true && run.undone != true
    }

    /// Puts the word into the Directory, and what was heard as a misheard form only when that is no ordinary word.
    private func learn(_ fix: inout WordFix, isEveryday: (String) -> Bool) -> Bool {
        let isRule = FixRule.isRule(fix.heard, for: fix.wanted, terms: terms, isEveryday: isEveryday)
        let known = terms.first { $0.key == VocabularyText.key(fix.wanted) }
        var term = known ?? VocabularyTerm(
            text: fix.wanted, source: .corrections,
            fixCase: !fix.wanted.lowercased().split(separator: " ").allSatisfy { isEveryday(String($0)) })
        if isRule {
            let aliases = mergeAliases(term.aliases, [fix.heard], excluding: term.text)
            if aliases.count > term.aliases.count { fix.addedAlias = fix.heard }
            term.aliases = aliases
        }
        term.enabled = true
        saveTerms([term])
        guard terms.contains(where: { $0.id == term.id }) else { return false }
        fix.addedTerm = known == nil
        fix.termID = term.id
        fix.state = .learned
        return true
    }

    /// The owner said yes to a proposal.
    @MainActor
    func accept(_ id: String) {
        guard var fix = fixes.first(where: { $0.id == id }), fix.state != .learned else { return }
        if learn(&fix, isEveryday: English.isEverydayWord) { save(fix) }
    }

    /// Never propose it again.
    func decline(_ id: String) {
        guard var fix = fixes.first(where: { $0.id == id }), fix.state == .waiting else { return }
        fix.state = .declined
        save(fix)
    }

    /// Takes back what a learned word changed in the Directory, and nothing
    /// else: an entry the owner has worked on since stays.
    func undo(_ id: String) {
        guard var fix = fixes.first(where: { $0.id == id }), fix.state == .learned else { return }
        if var term = terms.first(where: { $0.id == fix.termID }) {
            if let alias = fix.addedAlias { term.aliases.removeAll { $0 == alias } }
            let isUntouched = term.aliases.isEmpty && term.note.isEmpty && term.kind == .term && term.profile == nil && term.text == fix.wanted
            if fix.addedTerm == true, isUntouched {
                personal.remember(deleted: [term])
                deleteTerms([term.id], forgettingVoices: false)
            } else { saveTerms([term]) }
        }
        (fix.state, fix.termID, fix.addedTerm, fix.addedAlias) = (.declined, nil, nil, nil)
        save(fix)
    }
}
