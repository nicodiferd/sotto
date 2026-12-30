import Foundation

/// A quick note. Sealed on disk like a dictation.
struct QuickNote: Identifiable, Equatable {
    let id: String
    var createdAt: Date
    var updatedAt: Date
    var text: String

    /// The first line, for a list.
    var title: String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "Empty note" : trimmed
    }

    /// Its lines that hold something, as the search index has them.
    var paragraphs: [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

/// What the pill lane keeps: quick notes, and the text an edit by voice
/// replaced. Tables of their own, which 0.3.0 does not know and leaves alone.
extension Store {
    static let pillSchema = """
        CREATE TABLE IF NOT EXISTS quick_note (
            id TEXT PRIMARY KEY,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            text_enc BLOB
        );
        CREATE TABLE IF NOT EXISTS dictation_edit (
            id TEXT PRIMARY KEY,
            original_enc BLOB
        );
        CREATE TRIGGER IF NOT EXISTS dictation_edit_gone AFTER DELETE ON dictation
            BEGIN DELETE FROM dictation_edit WHERE id = OLD.id; END;
        """

    private func preparePill() { try? addTables(Self.pillSchema) }

    /// For Delete Everything.
    func deletePillData() {
        preparePill()
        removedNote = nil
        try? db.exec("DELETE FROM quick_note; DELETE FROM dictation_edit;")
    }

    // MARK: Quick notes

    /// Newest first. They are read once, in `reload`, and kept in `quickNoteList`.
    func quickNotes() -> [QuickNote] { quickNoteList }

    func readQuickNotes() -> [QuickNote] {
        preparePill()
        let rows = try? db.query("SELECT id, created_at, updated_at, text_enc FROM quick_note ORDER BY updated_at DESC") {
            row -> QuickNote? in
            // One that this key does not open is left alone on disk. Shown as an empty note it would be deleted as one.
            guard let id = row.text(0), let blob = row.blob(3), let text = try? self.vault.openString(blob, context: id + ":note") else { return nil }
            return QuickNote(
                id: id, createdAt: Date(timeIntervalSince1970: row.real(1)), updatedAt: Date(timeIntervalSince1970: row.real(2)), text: text)
        }
        return (rows ?? []).compactMap { $0 }
    }

    @discardableResult
    func saveQuickNote(_ note: QuickNote) -> Bool {
        preparePill()
        do {
            let sealed = try vault.seal(note.text, context: note.id + ":note")
            try db.run(
                """
                INSERT INTO quick_note (id, created_at, updated_at, text_enc) VALUES (?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET updated_at = excluded.updated_at, text_enc = excluded.text_enc
                """,
                [.text(note.id), .real(note.createdAt.timeIntervalSince1970), .real(note.updatedAt.timeIntervalSince1970), .blob(sealed)])
        } catch {
            NSLog("Sotto: could not save a note (%@)", String(describing: type(of: error)))
            return false
        }
        guard quickNoteList.first != note else { return true }
        quickNoteList = [note] + quickNoteList.filter { $0.id != note.id }
        return true
    }

    func deleteQuickNote(_ id: String) {
        preparePill()
        try? db.run("DELETE FROM quick_note WHERE id = ?", [.text(id)])
        if quickNoteList.contains(where: { $0.id == id }) { quickNoteList.removeAll { $0.id == id } }
    }

    // MARK: Edit by voice

    /// The text every edit by voice replaced, by dictation.
    func readReplaced() -> [String: String] {
        preparePill()
        var found: [String: String] = [:]
        _ = try? db.query("SELECT id, original_enc FROM dictation_edit") { row in
            guard let id = row.text(0), let blob = row.blob(1), let text = try? self.vault.openString(blob, context: id + ":edit") else { return }
            found[id] = text
        }
        return found
    }

    /// Called by `update` when `replacedText` changed, before the row itself is written.
    func persistReplaced(_ text: String?, of id: String) throws {
        preparePill()
        guard let text else { return try db.run("DELETE FROM dictation_edit WHERE id = ?", [.text(id)]) }
        try db.run(
            "INSERT INTO dictation_edit (id, original_enc) VALUES (?,?) ON CONFLICT(id) DO UPDATE SET original_enc = excluded.original_enc",
            [.text(id), .blob(try vault.seal(text, context: id + ":edit"))])
    }

    /// Keeps the text an edit by voice is about to replace. The dictation
    /// itself holds what was said (the original) and the result (the corrected
    /// text). False when it could not be saved: then nothing may be replaced.
    @discardableResult
    func saveEditOriginal(_ text: String, of id: String) -> Bool {
        update(id) { $0.replacedText = text }
    }

    func editOriginal(of id: String) -> String? { item(id)?.replacedText }
}
