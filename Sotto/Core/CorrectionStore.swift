import Foundation

/// What a dictation said before its owner corrected it in History. Sealed next
/// to the dictation, gone with it, and used only as an example for later
/// cleanups (`CleanupHabits`).
struct SavedCorrection: Codable, Equatable {
    var delivered: String
    var wanted: String
    /// The owner was asked whether a word of it is always written that way, and
    /// did not say yes: then nothing is taken from it. Optional, 4.1 has none.
    var isNotNow: Bool?
}

extension Store {
    static let correctionSchema = """
        CREATE TABLE IF NOT EXISTS dictation_correction (
            id TEXT PRIMARY KEY,
            created_at REAL NOT NULL,
            data_enc BLOB NOT NULL
        );
        CREATE TRIGGER IF NOT EXISTS dictation_correction_gone AFTER DELETE ON dictation
            BEGIN DELETE FROM dictation_correction WHERE id = OLD.id; END;
        """

    /// Older ones say little about how the owner writes today.
    static let correctionLimit = 200

    static func readCorrections(db: SQLiteDB, vault: Vault) -> [(id: String, correction: SavedCorrection)] {
        let rows = try? db.query("SELECT id, data_enc FROM dictation_correction ORDER BY created_at DESC") { row -> (id: String, correction: SavedCorrection)? in
            guard let id = row.text(0), let blob = row.blob(1), let data = try? vault.open(blob, context: id + ":correction"),
                let correction = try? JSONDecoder().decode(SavedCorrection.self, from: data)
            else { return nil }
            return (id, correction)
        }
        return (rows ?? []).compactMap { $0 }
    }

    /// Call it before the new text is saved. A second correction keeps the
    /// text that was delivered first.
    func rememberCorrection(_ id: String, to wanted: String) {
        guard let item = item(id) else { return }
        let earlier = corrections.first { $0.id == id }?.correction
        // Cleaned again in between: that text is what was corrected.
        let delivered = earlier.flatMap { $0.wanted == item.deliveredText ? $0.delivered : nil } ?? item.deliveredText
        corrections.removeAll { $0.id == id }
        do {
            guard delivered != wanted else { return try db.run("DELETE FROM dictation_correction WHERE id = ?", [.text(id)]) }
            let correction = SavedCorrection(delivered: delivered, wanted: wanted)
            let sealed = try vault.seal(try JSONEncoder().encode(correction), context: id + ":correction")
            try db.run(
                "INSERT OR REPLACE INTO dictation_correction (id, created_at, data_enc) VALUES (?,?,?)",
                [.text(id), .real(Date().timeIntervalSince1970), .blob(sealed)])
            corrections.insert((id, correction), at: 0)
            for old in corrections.dropFirst(Store.correctionLimit) { try db.run("DELETE FROM dictation_correction WHERE id = ?", [.text(old.id)]) }
            corrections = Array(corrections.prefix(Store.correctionLimit))
        } catch {
            NSLog("Sotto: could not keep a correction (%@)", String(describing: type(of: error)))
        }
    }

    /// Whether the owner said yes to every word they were asked about after a
    /// fix. Called with false when the question comes up: closing it is no yes.
    func answerCorrection(_ id: String, isAlways: Bool) {
        guard let index = corrections.firstIndex(where: { $0.id == id }) else { return }
        var correction = corrections[index].correction
        correction.isNotNow = isAlways ? nil : true
        corrections[index].correction = correction
        guard let data = try? JSONEncoder().encode(correction), let sealed = try? vault.seal(data, context: id + ":correction") else { return }
        try? db.run("UPDATE dictation_correction SET data_enc = ? WHERE id = ?", [.blob(sealed), .text(id)])
    }

    /// Corrections that still stand: the dictation exists and says what the owner made of it.
    var standingCorrections: [SavedCorrection] {
        corrections.filter { item($0.id)?.deliveredText == $0.correction.wanted }.map(\.correction)
    }
}
