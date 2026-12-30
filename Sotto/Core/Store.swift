import Foundation

struct Dictation: Identifiable, Hashable {
    enum Status: String {
        case recording, transcribing, cleaning, done, failed

        var isFinished: Bool { self == .done || self == .failed }
    }

    let id: String
    var createdAt: Date
    var duration: Double = 0
    var status: Status = .recording
    /// Verbatim speech model output. Never overwritten by anything later.
    var rawText: String = ""
    /// The same with the dictionary words that won on the sound, when any did.
    /// Everything that corrects the text starts from here.
    var swappedText: String?
    /// Corrected text, when cleanup ran and passed its checks.
    var cleanText: String?
    /// What Sotto delivered, kept once the owner corrects it. The corrected
    /// text is then `cleanText`. Nil for a dictation nobody corrected.
    var sentText: String?
    /// The text an edit by voice replaced, when this dictation was one (see `PillStore.swift`).
    var replacedText: String?
    var wordCount: Int = 0
    var targetApp: String?
    var sttModel: String?
    var llmModel: String?
    var audioFile: String?
    var recovered = false
    var pasted = false
    var error: String?
    /// True when the row exists but could not be decrypted with the current key.
    var unreadable = false

    /// What was (or would be) put on the clipboard.
    var deliveredText: String { cleanText ?? rawText }
}

/// Encrypted, crash-safe history. Text is sealed before it reaches SQLite and
/// held decrypted in memory only, where `SearchIndex` reads it.
@MainActor
final class Store: ObservableObject {
    @Published private(set) var items: [Dictation] = [] { didSet { refreshIndex() } }
    @Published private(set) var unreadableCount = 0
    /// The personal dictionary, in the order the words were added.
    @Published private(set) var terms: [VocabularyTerm] = [] { didSet { refreshIndex() } }
    /// What happened to each dictation, by its id (see `DictationRun.swift`).
    var runs: [String: DictationRun] = [:]
    /// Words the owner corrected where they dictated (see `WordFix.swift`).
    @Published var fixes: [WordFix] = []
    /// See `CorrectionStore.swift`, newest first.
    var corrections: [(id: String, correction: SavedCorrection)] = []
    /// Recorded meetings, newest first, and what was said in each (see `Meeting.swift`).
    @Published var meetings: [Meeting] = [] { didSet { refreshIndex() } }
    @Published var meetingSegments: [String: [MeetingSegment]] = [:] { didSet { refreshIndex() } }
    /// What the user typed in each meeting, and its notes line by line (see `MeetingSide.swift`).
    @Published var meetingSides: [String: MeetingSide] = [:]
    /// Quick notes, newest first (see `PillStore.swift`).
    @Published var quickNoteList: [QuickNote] = [] { didSet { refreshIndex() } }
    /// Things to do, in no order (see `TodoStore.swift`). The list on screen is `TodoList`.
    @Published var todos: [Todo] = [] { didSet { refreshIndex() } }
    /// The last quick note that was deleted, while that can be undone.
    var removedNote: QuickNote?
    /// Every word of the above, in memory only (see `SearchIndex.swift`).
    let index = SearchIndex()
    /// What the owner's own voice sounds like (see `VoiceStore.swift`).
    @Published var ownerVoice = OwnerVoice()
    /// Uses of words, proposals, snippets and the like (see `PersonalStore.swift`).
    private(set) lazy var personal = PersonalStore(self)
    /// Called when a voice is forgotten, so nothing in memory can bring it back.
    var onForget: (() -> Void)?
    /// Called with the meeting when a task of it was ticked off or opened again.
    var onTick: (String) -> Void = { _ in }
    /// Goes up each time, so work that started before does not learn the voice again.
    var forgets = 0
    /// Whose voice was forgotten since the app started, by name key, until
    /// the user names them again: a meeting that began before must not teach it.
    var forgotten: [String: Date] = [:]
    var ownerForgotten: Date?

    private(set) var db: SQLiteDB
    let vault: Vault
    private let path: String

    /// Writes the copy of a history that an older Sotto left, before anything
    /// is added to it (see `StoreUpgrade.swift`).
    let copyFirst: CopyFirst?
    /// Why that copy could not be written. Until it is, the tables of the
    /// history stay as they are, and what only this version knows is kept in memory.
    @Published var copyProblem: String?
    /// Some 0.4 had written to this history before it was opened now.
    private(set) var wasUsedBy4 = false

    init(vault: Vault, url: URL, copyFirst: CopyFirst? = nil) throws {
        self.vault = vault
        self.path = url.path
        self.copyFirst = copyFirst
        wasUsedBy4 = Store.isUsedBy4(path: url.path)
        (db, copyProblem) = try Store.open(path: url.path, copyFirst: copyFirst)
        Paths.restrictToOwner(url)
        try reload()
    }

    private static func open(path: String, copyFirst: CopyFirst?) throws -> (SQLiteDB, String?) {
        let db = try SQLiteDB(path: path)
        // Before the first write of any kind.
        let problem = keepOlder(db, path: path, copyFirst: copyFirst)
        // WAL plus FULL means a committed write survives a crash or power loss.
        try db.exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA secure_delete=ON;")
        try db.exec("""
            CREATE TABLE IF NOT EXISTS dictation (
                id TEXT PRIMARY KEY,
                created_at REAL NOT NULL,
                duration REAL NOT NULL DEFAULT 0,
                status TEXT NOT NULL,
                raw_enc BLOB,
                clean_enc BLOB,
                word_count INTEGER NOT NULL DEFAULT 0,
                target_app TEXT,
                stt_model TEXT,
                llm_model TEXT,
                audio_file TEXT,
                recovered INTEGER NOT NULL DEFAULT 0,
                pasted INTEGER NOT NULL DEFAULT 0,
                error TEXT
            );
            CREATE INDEX IF NOT EXISTS idx_dictation_created ON dictation(created_at DESC);
            CREATE TABLE IF NOT EXISTS vocabulary (
                id TEXT PRIMARY KEY,
                created_at REAL NOT NULL,
                data_enc BLOB NOT NULL
            );
            """)
        for schema in [meetingSchema, voiceSchema] + newSchemas { try addTables(schema, to: db, inMemory: problem != nil) }
        for suffix in ["", "-wal", "-shm"] {
            Paths.restrictToOwner(URL(fileURLWithPath: path + suffix))
        }
        return (db, problem)
    }

    private static let columns = """
        id, created_at, duration, status, raw_enc, clean_enc, word_count, target_app,
        stt_model, llm_model, audio_file, recovered, pasted, error
        """

    // MARK: Read

    /// After another Sotto was open on the same history. An older one works
    /// from the list of its own start: it may have deleted what was finished
    /// here since, or closed the meeting that is being recorded.
    func reload(keeping active: String?, since: Date) {
        let before = items
        let meeting = active.flatMap { self.meeting($0) }
        guard (try? reload()) != nil else { return }
        let there = Set(items.map(\.id))
        // Only what was in the works then: anything else was deleted on purpose.
        for item in before where !there.contains(item.id) && item.createdAt > since.addingTimeInterval(-900) && item.status == .done && !item.unreadable && !item.deliveredText.isEmpty {
            guard (try? persist(item)) != nil else { continue }
            if item.swappedText != nil { try? persistSwapped(item) }
            items = (items + [item]).sorted { $0.createdAt > $1.createdAt }
        }
        guard let meeting else { return }
        updateMeeting(meeting.id) {
            ($0.status, $0.error, $0.recovered) = (meeting.status, meeting.error, meeting.recovered)
            ($0.micFile, $0.systemFile, $0.details) = (meeting.micFile, meeting.systemFile, meeting.details)
        }
    }

    func reload() throws {
        var loaded = try Store.read(db: db, vault: vault)
        let side = Store.readSide(db: db, vault: vault)
        let sent = Store.readSent(db: db, vault: vault)
        for index in loaded.indices {
            loaded[index].swappedText = side.swapped[loaded[index].id].flatMap { openSwapped($0, of: loaded[index]) }
            loaded[index].sentText = sent[loaded[index].id]
        }
        quickNoteList = readQuickNotes()
        todos = Store.readTodos(db: db, vault: vault)
        let replaced = readReplaced()
        if !replaced.isEmpty {
            for index in loaded.indices { loaded[index].replacedText = replaced[loaded[index].id] }
        }
        runs = side.runs
        fixes = Store.readFixes(db: db, vault: vault)
        corrections = Store.readCorrections(db: db, vault: vault)
        items = loaded
        unreadableCount = loaded.filter(\.unreadable).count
        terms = try Store.readTerms(db: db, vault: vault).filter { !removed.ids.contains($0.id) }
        personal.reload()
        ownerVoice = Store.readOwnerVoice(db: db, vault: vault)
        try reloadMeetings()
        try reloadMeetingSides()
    }

    /// Dictionary rows that cannot be decrypted with the current key are
    /// skipped here and left untouched on disk.
    private static func readTerms(db: SQLiteDB, vault: Vault) throws -> [VocabularyTerm] {
        try db.query("SELECT id, data_enc FROM vocabulary ORDER BY created_at") { row -> VocabularyTerm? in
            guard let id = row.text(0), let blob = row.blob(1),
                let data = try? vault.open(blob, context: id + ":term")
            else { return nil }
            return try? JSONDecoder().decode(VocabularyTerm.self, from: data)
        }
        .compactMap { $0 }
    }

    private static func read(db: SQLiteDB, vault: Vault) throws -> [Dictation] {
        try db.query("SELECT \(columns) FROM dictation ORDER BY created_at DESC") { row in
            let id = row.text(0) ?? ""
            var item = Dictation(id: id, createdAt: Date(timeIntervalSince1970: row.real(1)))
            item.duration = row.real(2)
            item.status = Dictation.Status(rawValue: row.text(3) ?? "") ?? .failed
            if let blob = row.blob(4) {
                if let text = try? vault.openString(blob, context: id + ":raw") {
                    item.rawText = text
                } else {
                    item.unreadable = true
                }
            }
            if let blob = row.blob(5) {
                if let text = try? vault.openString(blob, context: id + ":clean") {
                    item.cleanText = text
                } else {
                    item.unreadable = true
                }
            }
            item.wordCount = Int(row.int(6))
            item.targetApp = row.text(7)
            item.sttModel = row.text(8)
            item.llmModel = row.text(9)
            item.audioFile = row.text(10)
            item.recovered = row.int(11) != 0
            item.pasted = row.int(12) != 0
            item.error = row.text(13)
            return item
        }
    }

    func item(_ id: String) -> Dictation? {
        items.first { $0.id == id }
    }

    /// Dictations that have every word of the query, best first. Everything
    /// when the query is empty. Screens use `index.search`, which never waits.
    func search(_ query: String) -> [Dictation] {
        guard !SearchQuery(query).isEmpty else { return items }
        let found = index.searchNow(query, filter: SearchFilter(kind: .dictations), limit: .max).hits
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        return found.compactMap { byID[$0.itemID] }
    }

    // MARK: Write

    /// Called before the first audio sample is captured, so a row always exists.
    @discardableResult
    func beginRecording(id: String, targetApp: String?, audioFile: String) throws -> Dictation {
        var item = Dictation(id: id, createdAt: Date())
        item.targetApp = targetApp
        item.audioFile = audioFile
        try persist(item)
        items.insert(item, at: 0)
        return item
    }

    /// Applies a change and commits it to disk before returning. False when it
    /// could not be saved: then the dictation is as it was, here and on disk.
    @discardableResult
    func update(_ id: String, _ mutate: (inout Dictation) -> Void) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        let before = items[index]
        var item = before
        guard !item.unreadable else { return false }
        mutate(&item)
        do {
            if item.sentText != before.sentText { try persistSent(item.sentText, of: id) }
            if item.replacedText != before.replacedText { try persistReplaced(item.replacedText, of: id) }
            try persist(item)
        } catch {
            NSLog("Sotto: could not save a dictation update (%@)", String(describing: type(of: error)))
            return false
        }
        // After the original, which matters more. One without the other is told apart when it is read.
        if item.swappedText != before.swappedText || (item.swappedText != nil && item.rawText != before.rawText) {
            do {
                try persistSwapped(item)
            } catch {
                NSLog("Sotto: could not save swapped words (%@)", String(describing: type(of: error)))
            }
        }
        items[index] = item
        return true
    }

    private func persist(_ item: Dictation) throws {
        let raw: Data? = item.rawText.isEmpty ? nil : try vault.seal(item.rawText, context: item.id + ":raw")
        let clean: Data? = try item.cleanText.map { try vault.seal($0, context: item.id + ":clean") }
        try db.run(
            "INSERT OR REPLACE INTO dictation (\(Store.columns)) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            [
                .text(item.id), .real(item.createdAt.timeIntervalSince1970), .real(item.duration),
                .text(item.status.rawValue), .optional(raw), .optional(clean),
                .int(Int64(item.wordCount)), .optional(item.targetApp), .optional(item.sttModel),
                .optional(item.llmModel), .optional(item.audioFile), .bool(item.recovered),
                .bool(item.pasted), .optional(item.error),
            ])
    }

    func delete(_ id: String) {
        guard let item = item(id) else { return }
        if let file = item.audioFile {
            try? FileManager.default.removeItem(at: Paths.audioFile(file))
        }
        try? db.run("DELETE FROM dictation WHERE id = ?", [.text(id)])
        items.removeAll { $0.id == id }
        runs[id] = nil
        unreadableCount = items.filter(\.unreadable).count
    }

    func deleteAll() {
        try? db.exec(
            """
            DELETE FROM dictation; DELETE FROM vocabulary; DELETE FROM meeting; DELETE FROM meeting_segment;
            DELETE FROM segment_words; DELETE FROM owner_voice; DELETE FROM dictation_side; DELETE FROM meeting_side;
            DELETE FROM word_fix; DELETE FROM dictation_sent; DELETE FROM todo; DELETE FROM todo_start;
            DELETE FROM personal; DELETE FROM dictation_correction; DELETE FROM dictation_kept; VACUUM;
            """)
        deletePillData()
        quickNoteList = []
        ownerVoice = OwnerVoice()
        personal.clear()
        removed = Removed()
        try? FileManager.default.removeItem(at: Paths.meetingAudioDir)
        meetings = []
        meetingSegments = [:]
        meetingSides = [:]
        todos = []
        items = []
        runs = [:]
        fixes = []
        corrections = []
        unreadableCount = 0
        terms = []
    }

    // MARK: Dictionary

    /// Inserts or replaces terms in one transaction. The whole term, aliases
    /// included, is sealed as one blob.
    func saveTerms(_ changed: [VocabularyTerm]) {
        guard !changed.isEmpty else { return }
        // Somebody deleted a moment ago comes back as a new entry: the old one is really gone first.
        if removed.terms.contains(where: { old in changed.contains { $0.key == old.key && $0.id != old.id } }) { finishRemoving() }
        do {
            try db.exec("BEGIN IMMEDIATE")
            for term in changed {
                let data = try JSONEncoder().encode(term)
                let sealed = try vault.seal(data, context: term.id + ":term")
                try db.run(
                    "INSERT OR REPLACE INTO vocabulary (id, created_at, data_enc) VALUES (?,?,?)",
                    [.text(term.id), .real(term.createdAt.timeIntervalSince1970), .blob(sealed)])
            }
            try db.exec("COMMIT")
        } catch {
            try? db.exec("ROLLBACK")
            NSLog("Sotto: could not save dictionary words (%@)", String(describing: type(of: error)))
            return
        }
        let known = Set(terms.map(\.id))
        personal.remember(added: changed.filter { !known.contains($0.id) })
        var updated = terms
        for term in changed {
            if let index = updated.firstIndex(where: { $0.id == term.id }) {
                updated[index] = term
            } else {
                updated.append(term)
            }
        }
        terms = updated
    }

    func deleteTerms(_ ids: Set<String>, forgettingVoices: Bool = true) {
        guard !ids.isEmpty else { return }
        // A person's voice goes with them, also where a meeting still holds it.
        if forgettingVoices { forgetVoices(of: ids) }
        do {
            try db.exec("BEGIN IMMEDIATE")
            for id in ids { try db.run("DELETE FROM vocabulary WHERE id = ?", [.text(id)]) }
            try db.exec("COMMIT")
        } catch {
            try? db.exec("ROLLBACK")
            return
        }
        terms.removeAll { ids.contains($0.id) }
        personal.forgetUses(of: ids)
    }

    /// Writes what was deleted over in the file too, not only in the log beside it.
    func sweep() { _ = try? db.query("PRAGMA wal_checkpoint(TRUNCATE)") { $0.int(0) } }

    /// Only out of sight: the rows stay on disk.
    func dropTerms(_ ids: Set<String>) { terms.removeAll { ids.contains($0.id) } }

    func bringBack(_ gone: [VocabularyTerm]) {
        let here = Set(terms.map(\.id))
        terms = (terms + gone.filter { !here.contains($0.id) }).sorted { $0.createdAt < $1.createdAt }
    }

    /// Entries that were deleted and can still be brought back (see `StoreUndo.swift`).
    @Published var removed = Removed()

    // MARK: Backup and restore

    /// Writes a consistent copy of the database. Text inside stays encrypted.
    func snapshot(to url: URL) throws {
        let escaped = url.path.replacingOccurrences(of: "'", with: "''")
        try db.exec("VACUUM INTO '\(escaped)'")
        Paths.restrictToOwner(url)
    }

    /// The same from a connection of its own, for a copy made off the main
    /// thread: the window never waits for it, and writes go on meanwhile.
    nonisolated static func snapshot(of path: String, to url: URL) throws {
        let reader = try SQLiteDB(path: path, readOnly: true)
        defer { reader.close() }
        let escaped = url.path.replacingOccurrences(of: "'", with: "''")
        try reader.exec("VACUUM INTO '\(escaped)'")
        Paths.restrictToOwner(url)
    }

    var databasePath: String { path }

    /// Puts back the row of a recording that a restored history does not
    /// know, without its text, so that the sweep does not take the sound away.
    func adopt(_ old: Dictation, error: String) {
        guard item(old.id) == nil, let file = old.audioFile else { return }
        var item = Dictation(id: old.id, createdAt: old.createdAt)
        item.duration = old.duration
        item.status = .failed
        item.error = error
        item.targetApp = old.targetApp
        item.audioFile = file
        guard (try? persist(item)) != nil else { return }
        items = (items + [item]).sorted { $0.createdAt > $1.createdAt }
    }

    /// Checks that a snapshot is a Sotto database this key can read.
    func validateSnapshot(_ url: URL) throws -> Int {
        let candidate = try SQLiteDB(path: url.path, readOnly: true)
        let rows = try Store.read(db: candidate, vault: vault)
        if rows.contains(where: \.unreadable) {
            throw SottoError.message(
                "This backup was encrypted with a different key. Import its recovery key first.")
        }
        return rows.count
    }

    /// Replaces the live database with a snapshot. The caller snapshots the
    /// current state first so a restore can itself be undone.
    func restore(from url: URL) throws {
        _ = try validateSnapshot(url)
        finishRemoving()
        let fm = FileManager.default
        // Stage the copy first, so a failed copy leaves the live database untouched.
        let staged = path + ".restore"
        try? fm.removeItem(atPath: staged)
        try fm.copyItem(atPath: url.path, toPath: staged)

        try? db.exec("PRAGMA wal_checkpoint(TRUNCATE)")
        db.close()
        let live = path + ".replaced"
        try? fm.removeItem(atPath: live)
        do {
            try fm.moveItem(atPath: path, toPath: live)
            try fm.moveItem(atPath: staged, toPath: path)
        } catch {
            // Put the original back and keep running on it.
            if !fm.fileExists(atPath: path) { try? fm.moveItem(atPath: live, toPath: path) }
            try? fm.removeItem(atPath: staged)
            (db, copyProblem) = try Store.open(path: path, copyFirst: copyFirst)
            try reload()
            throw error
        }
        for leftover in [live, path + "-wal", path + "-shm"] {
            try? fm.removeItem(atPath: leftover)
        }
        Paths.restrictToOwner(URL(fileURLWithPath: path))
        (db, copyProblem) = try Store.open(path: path, copyFirst: copyFirst)
        try reload()
    }

    // MARK: Stats

    struct Stats {
        var dictations = 0
        var words = 0
        var speakingSeconds = 0.0
        /// Minutes saved against typing the same words at 40 words per minute.
        var minutesSaved: Double { max(0, Double(words) / 40.0 - speakingSeconds / 60.0) }
    }

    var stats: Stats {
        var stats = Stats()
        for item in items where item.status == .done {
            stats.dictations += 1
            stats.words += item.wordCount
            stats.speakingSeconds += item.duration
        }
        return stats
    }

    /// Words per day for the last `days` days, oldest first.
    func dailyWords(days: Int = 14) -> [(day: Date, words: Int)] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var totals: [Date: Int] = [:]
        for item in items where item.status == .done {
            totals[calendar.startOfDay(for: item.createdAt), default: 0] += item.wordCount
        }
        return (0..<days).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return (day, totals[day] ?? 0)
        }
    }
}
