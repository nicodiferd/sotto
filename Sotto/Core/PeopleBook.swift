import Foundation

/// Someone who has a page.
struct PersonRef: Hashable, Identifiable {
    /// "me", "term:" and the id of a Directory entry, or "name:" and the name
    /// for someone who is only in meetings.
    var id: String
    var name: String

    var isMe: Bool { id == "me" }
    var termID: String? { id.hasPrefix("term:") ? String(id.dropFirst(5)) : nil }
}

/// Knows which names are the same person: the Directory's spellings, what
/// someone was called before, and the user's own name.
///
/// Two people never share a name here. When two Directory entries lay claim to
/// "Dana", neither gets it, and "Dana" is a page of its own.
struct PeopleBook {
    private var exact: [String: Set<String>] = [:]
    private var claimed: [String: Set<String>] = [:]
    private var terms: [String: VocabularyTerm] = [:]
    private let own: Set<String>
    let owner: PersonRef

    init(terms all: [VocabularyTerm], ownName: String) {
        let trimmed = ownName.trimmingCharacters(in: .whitespaces)
        owner = PersonRef(id: "me", name: trimmed.isEmpty ? SearchItem.me : trimmed)
        var own: Set<String> = [SearchText.nameKey(SearchItem.me)]
        if !trimmed.isEmpty { own.insert(SearchText.nameKey(trimmed)) }
        // The user may be in the Directory too, with other spellings.
        for term in all where term.kind == .person && own.contains(SearchText.nameKey(term.text)) {
            own.formUnion((term.aliases + (term.formerNames ?? [])).map(SearchText.nameKey))
        }
        self.own = own
        for term in all where term.kind == .person && !own.contains(SearchText.nameKey(term.text)) {
            terms[term.id] = term
            exact[SearchText.nameKey(term.text), default: []].insert(term.id)
            for name in term.aliases + (term.formerNames ?? []) { claimed[SearchText.nameKey(name), default: []].insert(term.id) }
        }
    }

    /// nil for names that stand for nobody: "Speaker 2", "Them".
    func person(named name: String) -> PersonRef? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = SearchText.nameKey(trimmed)
        guard !key.isEmpty, !SearchIndex.Person(id: key, name: trimmed).isPlaceholder else { return nil }
        if own.contains(key) { return owner }
        // A name of one's own counts for more than a spelling somebody else claims.
        for found in [exact[key], claimed[key]] {
            guard let found else { continue }
            if found.count == 1, let id = found.first, let term = terms[id] { return PersonRef(id: "term:" + id, name: term.text) }
            break
        }
        return PersonRef(id: "name:" + key, name: trimmed)
    }

    /// Every name that means this person, as keys.
    func keys(of person: PersonRef) -> Set<String> {
        if person.isMe { return own }
        guard let id = person.termID, let term = terms[id] else { return [SearchText.nameKey(person.name)] }
        return Set(([term.text] + term.aliases + (term.formerNames ?? [])).filter { self.person(named: $0)?.id == person.id }.map(SearchText.nameKey))
    }

    /// The names themselves, to look for them in what others said.
    func names(of person: PersonRef) -> [String] {
        guard let id = person.termID, let term = terms[id] else { return [person.name] }
        return ([term.text] + term.aliases + (term.formerNames ?? [])).filter { self.person(named: $0)?.id == person.id }
    }

    var people: [PersonRef] { [owner] + terms.values.map { PersonRef(id: "term:" + $0.id, name: $0.text) } }
}

/// Something the user ticked off. Saved with the meeting, sealed like its
/// notes. It keeps its own words, because notes can be written again and then
/// say the same thing differently.
struct DoneTask: Codable, Hashable {
    var text: String
    /// The name it was listed under.
    var who: String
    var at: Date

    /// Whether a task in rewritten notes is this one: most of the same words,
    /// and no other number. When in doubt it is not, and shows as open again.
    func matches(_ other: String) -> Bool {
        if text == other { return true }
        guard AskNumbers.values(in: text) == AskNumbers.values(in: other) else { return false }
        func words(_ text: String) -> [String] {
            Array(Set(SearchText.tokens(text).filter { !$0.joined }.map(\.text).filter { $0.count >= 3 && !MeetingQuestion.idle.contains($0) }))
        }
        let (mine, theirs) = (words(text), words(other))
        guard !mine.isEmpty, !theirs.isEmpty else { return false }
        let shared = mine.filter { word in theirs.contains { AskCheck.alike(word, $0) } }.count
        return Double(shared) >= 0.6 * Double(max(mine.count, theirs.count))
    }
}

extension VocabularyTerm {
    /// A person keeps the name they had, so earlier meetings stay theirs.
    /// Unlike a misheard spelling, it is never replaced in new text.
    mutating func rename(to name: String) {
        let old = text
        text = name
        guard kind == .person, !old.isEmpty, SearchText.nameKey(old) != SearchText.nameKey(name) else { return }
        var former = formerNames ?? []
        if !former.contains(where: { SearchText.nameKey($0) == SearchText.nameKey(old) }) { former.append(old) }
        former.removeAll { SearchText.nameKey($0) == SearchText.nameKey(name) }
        formerNames = former.isEmpty ? nil : former
    }
}
