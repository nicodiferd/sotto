import Foundation

/// The first start on a history that an older Sotto left. Before a table is
/// added, a copy of it is written. When that is not possible, on a full disk,
/// Sotto goes on without touching the tables: the new ones are made in memory,
/// under the same names, and move into the history once there is a copy.
extension Store {
    /// What Home says while there is no copy.
    static let noCopy = "The copy of your history from before 4.0 could not be written, probably because the disk is full. Dictation works as usual. What only this version knows, such as edited notes, is kept in memory and lost when you quit, until there is a copy."

    /// The same when there never was one, because an early build came first.
    static let neverCopied = "There is no copy of your history from before 4.0: an early build of it was opened first. Everything is still here."

    static func isUsedBy4(path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path), let db = try? SQLiteDB(path: path) else { return false }
        defer { db.close() }
        return tables(db).contains("dictation_side")
    }

    /// Gets the path of the history. Throws when no checked copy could be written.
    typealias CopyFirst = @MainActor (String) throws -> Void

    /// Everything 0.4 added.
    static var newSchemas: [String] { [sideSchema, meetingSideSchema, fixSchema, PersonalStore.schema, correctionSchema, sentSchema, keptSchema, todoSchema] }

    private static func tables(_ db: SQLiteDB, _ schema: String = "main") -> Set<String> {
        Set(((try? db.query("SELECT name FROM \(schema == "temp" ? "sqlite_temp_master" : "sqlite_master") WHERE type = 'table'") { $0.text(0) }) ?? []).compactMap { $0 })
    }

    /// A history with something in it that 0.4 has not written to yet.
    static func isOlder(_ db: SQLiteDB) -> Bool {
        let names = tables(db)
        guard names.contains("dictation"), !names.contains("dictation_side") else { return false }
        return ["dictation", "vocabulary", "meeting", "owner_voice"].filter(names.contains).contains { name in
            // What cannot be read is not empty.
            (try? db.query("SELECT 1 FROM \(name) LIMIT 1") { $0.int(0) })?.isEmpty != true
        }
    }

    /// Nil when the history may be changed, otherwise why there is no copy.
    static func keepOlder(_ db: SQLiteDB, path: String, copyFirst: CopyFirst?) -> String? {
        guard let copyFirst, isOlder(db) else { return nil }
        do {
            try copyFirst(path)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// `inMemory` makes what the history does not have yet as temporary
    /// tables. SQLite finds those by the same names, so nothing else notices.
    static func addTables(_ schema: String, to db: SQLiteDB, inMemory: Bool) throws {
        guard inMemory else { return try db.exec(schema) }
        try db.exec("PRAGMA temp_store=MEMORY")
        let there = tables(db)
        var sql = schema
        let find = try NSRegularExpression(pattern: #"CREATE (TABLE|TRIGGER|INDEX) IF NOT EXISTS (\w+)"#)
        for match in find.matches(in: schema, range: NSRange(schema.startIndex..., in: schema)).reversed() {
            guard let whole = Range(match.range, in: schema), let kind = Range(match.range(at: 1), in: schema), let name = Range(match.range(at: 2), in: schema) else { continue }
            switch schema[kind] {
            case "TABLE" where !there.contains(String(schema[name])), "TRIGGER": sql.replaceSubrange(whole, with: "CREATE TEMP \(schema[kind]) IF NOT EXISTS \(schema[name])")
            // Only makes things faster, and may be about a table that is in memory.
            case "INDEX":
                let end = schema[whole.upperBound...].firstIndex(of: ";") ?? schema.endIndex
                sql.removeSubrange(whole.lowerBound..<end)
            default: break
            }
        }
        try db.exec(sql)
    }

    func addTables(_ schema: String) throws { try Self.addTables(schema, to: db, inMemory: copyProblem != nil) }

    /// Tries the copy again, and then moves what was kept in memory into the history.
    @discardableResult
    func finishUpgrade() -> Bool {
        guard copyProblem != nil else { return true }
        do {
            try copyFirst?(databasePath)
        } catch {
            copyProblem = error.localizedDescription
            return false
        }
        do {
            let waiting = Self.tables(db, "temp")
            let triggers = try db.query("SELECT name FROM sqlite_temp_master WHERE type = 'trigger'") { $0.text(0) }.compactMap { $0 }
            try db.exec("BEGIN IMMEDIATE")
            for name in triggers { try db.exec("DROP TRIGGER temp.\(name)") }
            for schema in [Self.meetingSchema, Self.voiceSchema] + Self.newSchemas + [Self.pillSchema] { try db.exec(schema) }
            for name in waiting {
                try db.exec("INSERT OR REPLACE INTO main.\(name) SELECT * FROM temp.\(name)")
                try db.exec("DROP TABLE temp.\(name)")
            }
            try db.exec("COMMIT")
            copyProblem = nil
            return true
        } catch {
            try? db.exec("ROLLBACK")
            copyProblem = error.localizedDescription
            return false
        }
    }

    /// Opens a copy and compares it with the history it was made from.
    static func checkCopy(_ url: URL, of path: String) throws {
        let copy = try SQLiteDB(path: url.path, readOnly: true)
        defer { copy.close() }
        let live = try SQLiteDB(path: path, readOnly: true)
        defer { live.close() }
        guard try copy.query("PRAGMA integrity_check", map: { $0.text(0) }) == ["ok"], tables(copy) == tables(live) else {
            throw SottoError.message("The copy of your history could not be read back.")
        }
        for name in tables(live) where !name.hasPrefix("sqlite_") {
            let count = { (db: SQLiteDB) in try db.query("SELECT count(*) FROM \(name)") { $0.int(0) } }
            guard try count(copy) == count(live) else { throw SottoError.message("The copy of your history is not complete.") }
        }
    }
}
