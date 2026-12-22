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
    /// Verbatim speech model output. Never overwritten by cleanup.
    var rawText: String = ""
    /// Corrected text, when cleanup ran and passed its checks.
    var cleanText: String?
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
    /// Recorded meetings, newest first, and what was said in each (see `Meeting.swift`).
    @Published var meetings: [Meeting] = [] { didSet { refreshIndex() } }
    @Published var meetingSegments: [String: [MeetingSegment]] = [:] { didSet { refreshIndex() } }
    /// Every word of the above, in memory only (see `SearchIndex.swift`).
    let index = SearchIndex()
    /// What the owner's own voice sounds like (see `VoiceStore.swift`).
    @Published var ownerVoice = OwnerVoice()
    /// Called when a voice is forgotten, so nothing in memory can bring it back.
    var onForget: (() -> Void)?
    /// Goes up each time, so work that started before does not learn the voice again.
    var forgets = 0
    /// Whose voice was forgotten since the app started, by name key, until
    /// the user names them again: a meeting that began before must not teach it.
    var forgotten: [String: Date] = [:]
    var ownerForgotten: Date?

    private(set) var db: SQLiteDB
    let vault: Vault
    private let path: String

    init(vault: Vault, url: URL) throws {
        self.vault = vault
        self.path = url.path
        self.db = try Store.open(path: url.path)
        Paths.restrictToOwner(url)
        try reload()
    }

    private static func open(path: String) throws -> SQLiteDB {
        let db = try SQLiteDB(path: path)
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
        try db.exec(meetingSchema)
        try db.exec(voiceSchema)
        for suffix in ["", "-wal", "-shm"] {
            Paths.restrictToOwner(URL(fileURLWithPath: path + suffix))
        }
        return db
    }

    private static let columns = """
        id, created_at, duration, status, raw_enc, clean_enc, word_count, target_app,
        stt_model, llm_model, audio_file, recovered, pasted, error
        """

    // MARK: Read

    func reload() throws {
        let loaded = try Store.read(db: db, vault: vault)
        items = loaded
        unreadableCount = loaded.filter(\.unreadable).count
        terms = try Store.readTerms(db: db, vault: vault)
        ownerVoice = Store.readOwnerVoice(db: db, vault: vault)
        try reloadMeetings()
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

    /// Applies a change and commits it to disk before returning.
    func update(_ id: String, _ mutate: (inout Dictation) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[index]
        guard !item.unreadable else { return }
        mutate(&item)
        do {
            try persist(item)
            items[index] = item
        } catch {
            NSLog("Sotto: could not save a dictation update (%@)", String(describing: type(of: error)))
        }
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
        unreadableCount = items.filter(\.unreadable).count
    }

    func deleteAll() {
        try? db.exec(
            """
            DELETE FROM dictation; DELETE FROM vocabulary; DELETE FROM meeting; DELETE FROM meeting_segment;
            DELETE FROM segment_words; DELETE FROM owner_voice; VACUUM;
            """)
        ownerVoice = OwnerVoice()
        try? FileManager.default.removeItem(at: Paths.meetingAudioDir)
        meetings = []
        meetingSegments = [:]
        items = []
        unreadableCount = 0
        terms = []
    }

    // MARK: Dictionary

    /// Inserts or replaces terms in one transaction. The whole term, aliases
    /// included, is sealed as one blob.
    func saveTerms(_ changed: [VocabularyTerm]) {
        guard !changed.isEmpty else { return }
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
    }

    // MARK: Backup and restore

    /// Writes a consistent copy of the database. Text inside stays encrypted.
    func snapshot(to url: URL) throws {
        let escaped = url.path.replacingOccurrences(of: "'", with: "''")
        try db.exec("VACUUM INTO '\(escaped)'")
        Paths.restrictToOwner(url)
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
            db = try Store.open(path: path)
            try reload()
            throw error
        }
        for leftover in [live, path + "-wal", path + "-shm"] {
            try? fm.removeItem(atPath: leftover)
        }
        Paths.restrictToOwner(URL(fileURLWithPath: path))
        db = try Store.open(path: path)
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
