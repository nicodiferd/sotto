import Foundation

/// Where the list of things to do is kept: a table of its own, sealed, which
/// 4.0 does not know and leaves alone. A row goes with its meeting, also when
/// 4.0 deletes that.
extension Store {
    static let todoSchema = """
        CREATE TABLE IF NOT EXISTS todo (
            id TEXT PRIMARY KEY,
            meeting_id TEXT,
            data_enc BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS todo_start (
            id INTEGER PRIMARY KEY,
            at REAL NOT NULL
        );
        CREATE TRIGGER IF NOT EXISTS todo_gone AFTER DELETE ON meeting
        WHEN NOT EXISTS (SELECT 1 FROM meeting WHERE id = OLD.id)
        BEGIN DELETE FROM todo WHERE meeting_id = OLD.id; END;
        """

    static func readTodos(db: SQLiteDB, vault: Vault) -> [Todo] {
        let rows = try? db.query("SELECT id, data_enc FROM todo") { row -> Todo? in
            // One that cannot be read stays where it is.
            guard let id = row.text(0), let blob = row.blob(1), let data = try? vault.open(blob, context: id + ":todo") else { return nil }
            return try? JSONDecoder().decode(Todo.self, from: data)
        }
        return (rows ?? []).compactMap { $0 }
    }

    /// All of them or none. False when they could not be saved: then the list is as it was.
    @discardableResult
    func saveTodos(_ changed: [Todo]) -> Bool {
        let known = Dictionary(todos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let changed = changed.filter { known[$0.id] != $0 }
        guard !changed.isEmpty else { return true }
        do {
            try db.exec("BEGIN IMMEDIATE")
            for todo in changed {
                let sealed = try vault.seal(try JSONEncoder().encode(todo), context: todo.id + ":todo")
                try db.run("INSERT OR REPLACE INTO todo (id, meeting_id, data_enc) VALUES (?,?,?)", [.text(todo.id), .optional(todo.meetingID), .blob(sealed)])
            }
            try db.exec("COMMIT")
        } catch {
            try? db.exec("ROLLBACK")
            NSLog("Sotto: could not save things to do (%@)", String(describing: type(of: error)))
            return false
        }
        let now = Dictionary(changed.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        todos = todos.map { now[$0.id] ?? $0 } + changed.filter { known[$0.id] == nil }
        return true
    }

    /// What the owner loses from the list with a meeting, also what they put off. A maybe is no task.
    func openTodos(of meeting: String) -> Int {
        Todo.grouped(todos.filter { $0.meetingID == meeting && !$0.isDone && $0.answer == nil && $0.isHidden != true }).filter { $0.contains(where: \.isSure) }.count
    }

    func deleteTodos(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        do {
            try db.exec("BEGIN IMMEDIATE")
            for id in ids { try db.run("DELETE FROM todo WHERE id = ?", [.text(id)]) }
            try db.exec("COMMIT")
        } catch {
            try? db.exec("ROLLBACK")
            return
        }
        todos.removeAll { ids.contains($0.id) }
    }

    /// When the list was first made. What was only a maybe before then is not brought up again.
    var todoStart: Date? { (try? db.query("SELECT at FROM todo_start WHERE id = 1") { Date(timeIntervalSince1970: $0.real(0)) })?.first }

    func setTodoStart(_ date: Date) {
        try? db.run("INSERT OR REPLACE INTO todo_start (id, at) VALUES (1, ?)", [.real(date.timeIntervalSince1970)])
    }
}
