import Foundation
import NaturalLanguage

/// What was taken from the owner's sent mail: how they set a mail, and which
/// Directory entries came from it, so that all of it can be taken out again.
/// Nothing of a mail itself. One sealed row in `PersonalStore`.
struct MailLearned: Codable, Equatable {
    var at = Date()
    var mails = 0
    var people = 0
    var words = 0
    var style = MailHabits()
    /// The owner's own names, to know a sign-off. In small letters.
    var own: [String] = []
    /// As they sign most often.
    var signs: String?
    /// Directory entries by id, as they were added.
    var terms: [String: Added] = [:]
    struct Added: Codable, Equatable {
        var text: String
        var kind: VocabularyTerm.Kind
        var note: String
    }
    /// What the habits were counted in: nothing is known of how the owner writes in another language.
    var language: String?

    var isEmpty: Bool { terms.isEmpty && style.isEmpty }
}

extension MailMiner {
    /// Directory entries for what was taken. A person comes with the name they
    /// are called by, which the whole name does not stand for when it is said.
    @MainActor
    static func terms(people: [Person], words: [Word]) -> [VocabularyTerm] {
        var seen = Set<String>()
        var result: [VocabularyTerm] = []
        func add(_ text: String, _ kind: VocabularyTerm.Kind, note: String = "") {
            guard seen.insert(VocabularyText.key(text)).inserted else { return }
            result.append(VocabularyTerm(text: text, source: .mail, fixCase: !English.isEveryday(text), kind: kind, note: note))
        }
        for person in people { for spelling in person.spellings where spelling == person.name { add(spelling, .person) } }
        // Not a person of its own: "Kasia" is Katarzyna Nowak.
        for person in people { for spelling in person.spellings where spelling != person.name { add(spelling, .term, note: person.name) } }
        for word in words { add(word.text, word.kind) }
        return result
    }
}

extension PersonalStore {
    /// Whether a word may be offered from mail: a No of the owner holds here too.
    func isDeclinedForMail(_ word: String) -> Bool { declined.contains("word:" + VocabularyText.key(word)) }

    /// Yes, to these and no others.
    func take(_ found: MailMiner.Findings, people: [MailMiner.Person], words: [MailMiner.Word], habits: Set<MailHabits.Kind>) {
        let known = Set(store.terms.map(\.key))
        let terms = MailMiner.terms(people: people, words: words).filter { !known.contains($0.key) }
        var new = mail
        (new.at, new.mails) = (Date(), found.mails)
        new.people += people.count
        new.words += words.count
        // Written first: an entry nobody can take out again would be worse than one less.
        for term in terms { new.terms[term.id] = .init(text: term.text, kind: term.kind, note: term.note) }
        // A second, smaller file says nothing about most habits: those of the first stay.
        new.style = mail.style.replaced(by: found.style, taking: habits)
        (new.own, new.signs) = (Set(mail.own + found.own).sorted(), found.signs ?? mail.signs)
        new.language = found.style.only(habits).isEmpty ? mail.language : found.language
        mailUndo = nil
        setMail(new)
        store.saveTerms(terms)
    }

    func dropMailHabit(_ kind: MailHabits.Kind) {
        mailUndo = MailUndo(learned: mail)
        var new = mail
        new.style = mail.style.only(Set(mail.style.kinds).subtracting([kind]))
        setMail(new)
    }

    /// Entries from mail that are as they were added. Those the owner worked on are theirs.
    var untouchedFromMail: [VocabularyTerm] {
        store.terms.filter { term in
            mail.terms[term.id] == .init(text: term.text, kind: term.kind, note: term.note) && term.enabled && term.aliases.isEmpty && !term.knowsVoice && !term.isPinned && term.formerNames == nil
        }
    }

    /// Everything from mail goes again, in one step, and nothing of it stays on
    /// the disk: not in the list of what was declined either, since nobody said
    /// Never to anybody. What it was is kept in memory for `undoMail`, until the
    /// window is closed. How many entries stay because the owner changed them.
    @discardableResult
    func takeMailOut() -> Int {
        let gone = untouchedFromMail
        let ids = Set(gone.map(\.id))
        let kept = store.terms.filter { mail.terms[$0.id] != nil }.count - gone.count
        let undo = MailUndo(learned: mail, terms: gone, uses: uses.filter { ids.contains($0.key) })
        setMail(MailLearned())
        store.deleteTerms(ids, forgettingVoices: false)
        mailUndo = undo
        store.sweep()
        return kept
    }

    /// Takes the last Remove or Remove All back.
    func undoMail() {
        guard let undo = mailUndo else { return }
        mailUndo = nil
        setMail(undo.learned)
        // One the owner typed in meanwhile is theirs.
        let known = Set(store.terms.map(\.key))
        let back = undo.terms.filter { !known.contains($0.key) }
        store.saveTerms(back)
        for term in back { if let use = undo.uses[term.id] { setUse(use, of: term.id) } }
    }
}

/// What `undoMail` brings back. In memory only.
struct MailUndo {
    var learned: MailLearned
    var terms: [VocabularyTerm] = []
    var uses: [String: WordUse] = [:]
}

/// The owner's way to set a mail, after cleanup and in mail only.
@MainActor
enum MailStep {
    static func isMail(_ context: DictationContext) -> Bool { context.appKind == .mail || context.siteKind == .mail || AppPlace(context)?.kind == .mail }

    /// Habits counted in English say nothing about a mail in Spanish. In doubt it is another language.
    static func speaks(_ language: String?, _ text: String) -> Bool {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.languageHypotheses(withMaximum: 5)[NLLanguage(rawValue: language ?? "en")] ?? 0 >= 0.4
    }

    static func run(_ text: String, _ draft: Draft, _ tools: DictationTools) -> String {
        guard tools.settings.isOn(.mailStyle), tools.settings.cleanupEnabled, draft.context.profile?.cleanup != .off, !draft.isEdit, !draft.isExact, isMail(draft.context) else { return text }
        let mail = tools.store.personal.mail
        guard !mail.style.isEmpty, speaks(mail.language, text) else { return text }
        // In the middle of a line nothing gets lines of its own.
        let line = draft.context.before?.components(separatedBy: "\n").last ?? ""
        // Whoever says "new paragraph" wants that one and no others.
        let style = draft.heard.lowercased().contains("new paragraph") || draft.heard.lowercased().contains("new line") ? mail.style.only(Set(mail.style.kinds).subtracting([.paragraph])) : mail.style
        let set = style.apply(to: text, own: Set(mail.own), isInside: line.contains { !$0.isWhitespace })
        // What was dictated in symbols stays letter by letter.
        return draft.kept.allSatisfy { !text.contains($0) || set.contains($0) } ? set : text
    }
}
