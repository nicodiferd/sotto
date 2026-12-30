import CryptoKit
import Foundation

/// What happened to one dictation, in numbers. Kept sealed on this Mac next to
/// the dictation and deleted with it. No words, titles or names in here.
///
/// Every field is optional: records are read by versions that know more or
/// fewer of them. A fixed choice is saved as a plain string, so that a value
/// from a later version does not make the whole record unreadable.
struct DictationRun: Codable, Equatable {
    /// Milliseconds per step, by `DictationChain.Name`. Also "tail", from the
    /// release to the end of the recording, "first", from the key to the first
    /// samples of the microphone, "queue", from there to the start of
    /// the work, and "total", from the release to the paste. "deliver" includes
    /// waiting for a trigger that is held down.
    var ms: [String: Int]?
    /// Seconds of sound.
    var seconds: Double?
    /// Words the dictionary changed by sound.
    var swaps: Int?
    /// How sure the speech model was of each word of the original, 0 to 100.
    var sure: [Int]?
    /// Questions about doubtful Directory words that went to the cleanup model.
    var asked: Int?
    /// See `Cleanup`.
    var cleanup: String?
    /// Pieces cleaned on their own, how many were done before the release, and
    /// how many places were put back as heard, with the kinds of reason.
    var cleanupPieces: Int?
    var cleanupEarly: Int?
    var cleanupPutBack: Int?
    var cleanupReasons: [String]?
    /// Pieces of a longer one that were delivered as heard, because the model failed on them.
    var cleanupFailed: Int?
    /// Ids of the features that were on.
    var features: [String]?
    /// What it was for, when it was not text for the cursor. See `PillJob`.
    var job: String?
    /// Which sides of the trials this was, drawn at key down.
    var variant: String?
    /// See `AppKind`.
    var appKind: String?
    /// The same of the website, when a browser said which one it shows: mail in Gmail is mail.
    var siteKind: String?
    /// The owner changed the text afterwards.
    var edited: Bool?
    /// See `Landing`. Nil when it was not looked at.
    var landing: String?
    /// Return was pressed after it. False when that was asked for and could not be done safely.
    var sent: Bool?
    /// It ended in "send it", which was a command.
    var sendWords: Bool?
    /// The field could be read again after the paste.
    var fieldReadable: Bool?
    /// It was watched until something was known: changed, or still there
    /// unchanged at the end. Not when the field was emptied: sent or thrown
    /// away look the same.
    var watched: Bool?
    /// Words the owner corrected in the field within a minute, and how many were pasted.
    var wordsFixed: Int?
    var wordsPasted: Int?
    /// The owner took the whole text out again.
    var undone: Bool?
    /// The owner swapped it for exactly what they said.
    var swappedToHeard: Bool?
    /// Nearly the same was dictated again within a minute.
    var again: Bool?
    /// Cleaned up or heard again afterwards, with another text than before.
    var redone: Bool?
    /// Names and unusual words that were on screen, and how many of them are in the text.
    var namesSeen: Int?
    var namesUsed: Int?

    /// How cleanup ended. A refusal is saved under its own name, see `CleanupRefusal`.
    enum Cleanup: String {
        case used, unchanged, off, notReady, tooShort
        /// Nothing to fix: the model was not asked.
        case clean
        /// The text of a snippet, which no model touches.
        case snippet
        /// It wrote something out that it was only told.
        case unsaid
    }

    /// Saved as the cleanup result when Escape pasted the text as heard.
    static let skippedCleanup = "skipped"
    /// Saved as the cleanup result of an edit by voice or a draft. One that
    /// failed has the reason behind it, see `VoiceEdit.Refusal`.
    static let editedCleanup = "edit"

    /// What was said is an instruction, and the text of the dictation is what
    /// came of it: there is nothing in the words to clean up or to hear again.
    var isCarriedOut: Bool {
        job == PillJob.edit.rawValue || job == PillJob.draft.rawValue || cleanup?.hasPrefix(Self.editedCleanup) == true
    }

    /// Whether the model worked on it, by what `cleanup` says.
    static func asksCleanup(_ cleanup: String?) -> Bool {
        guard let cleanup else { return false }
        if let refusal = CleanupRefusal(rawValue: cleanup) { return refusal != .notLoaded && refusal != .stopped }
        return [Cleanup.used, .unchanged, .unsaid].contains { $0.rawValue == cleanup }
    }

    /// What became of the dictation is never forgotten: these numbers may come
    /// from hearing it again, or were taken before something else was noticed.
    mutating func keepOutcome(of old: DictationRun?) {
        guard let old else { return }
        func either(_ a: Bool?, _ b: Bool?) -> Bool? { a == true || b == true ? true : a ?? b }
        edited = either(edited, old.edited)
        undone = either(undone, old.undone)
        swappedToHeard = either(swappedToHeard, old.swappedToHeard)
        again = either(again, old.again)
        redone = either(redone, old.redone)
        watched = either(watched, old.watched)
        fieldReadable = either(fieldReadable, old.fieldReadable)
        variant = variant ?? old.variant
        landing = landing ?? old.landing
        sent = sent ?? old.sent
        wordsPasted = wordsPasted ?? old.wordsPasted
        if let fixed = old.wordsFixed { wordsFixed = max(wordsFixed ?? 0, fixed) }
        for name in ["first", "tail", "deliver", "total"] where ms?[name] == nil { ms = old.ms?[name].map { (ms ?? [:]).merging([name: $0]) { $1 } } ?? ms }
    }

    mutating func time(_ name: String, since start: Date) { time(name, from: start, to: Date()) }

    mutating func time(_ name: String, from start: Date, to end: Date) {
        ms = (ms ?? [:]).merging([name: Int((end.timeIntervalSince(start) * 1_000).rounded())]) { $1 }
    }
}

// MARK: Storage

extension Store {
    /// A table of its own, which 0.3.0 does not know and leaves alone. The
    /// trigger takes a row away with its dictation, whichever version deletes
    /// it. (Saving a dictation again replaces its row, which does not fire it.)
    static let sideSchema = """
        CREATE TABLE IF NOT EXISTS dictation_side (
            id TEXT PRIMARY KEY,
            run_enc BLOB,
            swapped_enc BLOB
        );
        CREATE TRIGGER IF NOT EXISTS dictation_side_gone AFTER DELETE ON dictation
            BEGIN DELETE FROM dictation_side WHERE id = OLD.id; END;
        """

    struct Side {
        var runs: [String: DictationRun] = [:]
        /// Still sealed, see `openSwapped`.
        var swapped: [String: Data] = [:]
    }

    static func readSide(db: SQLiteDB, vault: Vault) -> Side {
        var side = Side()
        _ = try? db.query("SELECT id, run_enc, swapped_enc FROM dictation_side") { row in
            guard let id = row.text(0) else { return }
            if let blob = row.blob(1), let data = try? vault.open(blob, context: id + ":run") {
                side.runs[id] = try? JSONDecoder().decode(DictationRun.self, from: data)
            }
            side.swapped[id] = row.blob(2)
        }
        return side
    }

    /// Changes the numbers of a dictation that still exists.
    func updateRun(_ id: String, _ change: (inout DictationRun) -> Void) {
        guard item(id) != nil else { return }
        var run = runs[id] ?? DictationRun()
        change(&run)
        do {
            let sealed = try vault.seal(try JSONEncoder().encode(run), context: id + ":run")
            try db.run(
                "INSERT INTO dictation_side (id, run_enc) VALUES (?,?) ON CONFLICT(id) DO UPDATE SET run_enc = excluded.run_enc",
                [.text(id), .blob(sealed)])
            runs[id] = run
        } catch {
            NSLog("Sotto: could not save the numbers of a dictation (%@)", String(describing: type(of: error)))
        }
    }

    /// Sealed together with the original it was made from. When 0.3.0 heard
    /// the recording again it knows nothing of this row, and the text in it
    /// belongs to words that are not there any more: then it does not open.
    private static func swappedContext(_ item: Dictation) -> String {
        item.id + ":swapped:" + SHA256.hash(data: Data(item.rawText.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func openSwapped(_ blob: Data, of item: Dictation) -> String? {
        try? vault.openString(blob, context: Self.swappedContext(item))
    }

    func persistSwapped(_ item: Dictation) throws {
        let id = item.id
        let sealed: Data? = try item.swappedText.map { try vault.seal($0, context: Self.swappedContext(item)) }
        try db.run(
            "INSERT INTO dictation_side (id, swapped_enc) VALUES (?,?) ON CONFLICT(id) DO UPDATE SET swapped_enc = excluded.swapped_enc",
            [.text(id), .optional(sealed)])
    }
}
