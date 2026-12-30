import Foundation

/// A stretch of a dictation where cleanup was not followed: the check put back
/// what was said, or the model failed on it. Sealed next to the dictation and
/// gone with it, for the one place in History that shows it.
struct KeptPlace: Codable, Equatable {
    /// As it was delivered.
    var kept: String
    /// What the model made of it. Nil when it made nothing.
    var offered: String?
    /// `CleanupGuard.Reason`, or a `CleanupRefusal`. As plain strings: a later version may know more.
    var reasons: [String]

    /// The whole text with the model's version in this place. Nil when the
    /// place is not in it any more, or is there twice.
    func taken(in text: String) -> String? {
        guard let offered else { return nil }
        func swapped(_ old: String, _ new: String) -> String? {
            guard !old.isEmpty, let range = text.range(of: old), text.range(of: old, range: range.upperBound..<text.endIndex) == nil else { return nil }
            return text.replacingCharacters(in: range, with: new)
        }
        // A chat message loses its last full stop on the way.
        func open(_ text: String) -> String { text.last == "." ? String(text.dropLast()) : text }
        return swapped(kept, offered) ?? (text.hasSuffix(open(kept)) ? swapped(open(kept), open(offered)) : nil)
    }

    /// Whether the text still has this place. A part that was not cleaned is looked for by
    /// its letters: a period or a space may have changed on the way.
    func stands(in text: String) -> Bool {
        guard offered == nil else { return taken(in: text) != nil }
        let part = VocabularyText.key(kept)
        return !part.isEmpty && VocabularyText.key(text).contains(part)
    }

    /// Why, in a sentence.
    @MainActor var why: String {
        if offered == nil, let refusal = reasons.compactMap(CleanupRefusal.init).first { return "Not cleaned up. " + Outcomes.reason(refusal) + "." }
        return reasons.compactMap(CleanupGuard.Reason.init).first.map(Self.why) ?? "Cleanup would have changed what you said."
    }

    private static func why(_ reason: CleanupGuard.Reason) -> String {
        switch reason {
        case .number: return "Cleanup would have changed a number."
        case .name: return "Cleanup would have changed a name."
        case .negation: return "Cleanup would have changed a \u{201C}not\u{201D}."
        case .question: return "Cleanup would have changed whether it is a question."
        case .added: return "Cleanup would have added words."
        case .lost: return "Cleanup would have dropped words."
        case .passage: return "Cleanup would have dropped a whole part."
        case .swearing: return "Cleanup would have softened your swearing."
        case .protected: return "Cleanup would have changed an address, a file name or a command."
        case .limit: return "Cleanup would have changed a word like \u{201C}about\u{201D}, \u{201C}only\u{201D} or \u{201C}before\u{201D}."
        case .person: return "Cleanup would have changed who is meant."
        case .correction: return "Cleanup would have kept the version you took back."
        case .joined: return "Cleanup would have made one statement of two."
        case .order: return "Cleanup would have changed the order of your words."
        case .force: return "Cleanup would have changed a word like \u{201C}should\u{201D}, \u{201C}can\u{201D} or \u{201C}was\u{201D}."
        }
    }
}

extension Store {
    /// A table of its own, which earlier versions do not know and leave alone.
    static let keptSchema = """
        CREATE TABLE IF NOT EXISTS dictation_kept (
            id TEXT PRIMARY KEY,
            data_enc BLOB NOT NULL
        );
        CREATE TRIGGER IF NOT EXISTS dictation_kept_gone AFTER DELETE ON dictation
            BEGIN DELETE FROM dictation_kept WHERE id = OLD.id; END;
        """

    func keepPlaces(_ places: [KeptPlace], of id: String) {
        do {
            guard !places.isEmpty, item(id) != nil else { return try db.run("DELETE FROM dictation_kept WHERE id = ?", [.text(id)]) }
            let sealed = try vault.seal(try JSONEncoder().encode(places), context: id + ":kept")
            try db.run("INSERT OR REPLACE INTO dictation_kept (id, data_enc) VALUES (?,?)", [.text(id), .blob(sealed)])
        } catch {
            NSLog("Sotto: could not keep what cleanup left alone (%@)", String(describing: type(of: error)))
        }
    }

    /// Those that are still about the text as it is. Up to 4.1 a text heard or cleaned
    /// again left the places of the one before it, and so does going back there.
    func placesShown(_ item: Dictation) -> [KeptPlace] {
        guard item.sentText == nil else { return [] }
        return keptPlaces(item.id).filter { $0.stands(in: item.deliveredText) }
    }

    /// Read when a dictation is looked at, one row.
    func keptPlaces(_ id: String) -> [KeptPlace] {
        let rows = try? db.query("SELECT data_enc FROM dictation_kept WHERE id = ?", [.text(id)]) { $0.blob(0) }
        guard let blob = rows?.first ?? nil, let data = try? vault.open(blob, context: id + ":kept") else { return [] }
        return (try? JSONDecoder().decode([KeptPlace].self, from: data)) ?? []
    }
}
