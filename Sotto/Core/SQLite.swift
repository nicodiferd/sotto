import Foundation
import SQLite3

enum SQLValue {
    case text(String)
    case int(Int64)
    case real(Double)
    case blob(Data)
    case null

    static func optional(_ value: String?) -> SQLValue { value.map { .text($0) } ?? .null }
    static func optional(_ value: Data?) -> SQLValue { value.map { .blob($0) } ?? .null }
    static func bool(_ value: Bool) -> SQLValue { .int(value ? 1 : 0) }
}

struct SQLiteError: LocalizedError {
    let message: String
    var errorDescription: String? { "Database error: \(message)" }
}

/// A thin wrapper over the system SQLite. One connection, used from one thread.
final class SQLiteDB {
    private var handle: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    struct Row {
        fileprivate let stmt: OpaquePointer?

        func text(_ index: Int32) -> String? {
            guard let pointer = sqlite3_column_text(stmt, index) else { return nil }
            return String(cString: pointer)
        }

        func int(_ index: Int32) -> Int64 { sqlite3_column_int64(stmt, index) }
        func real(_ index: Int32) -> Double { sqlite3_column_double(stmt, index) }

        func blob(_ index: Int32) -> Data? {
            guard let bytes = sqlite3_column_blob(stmt, index) else { return nil }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, index)))
        }
    }

    /// `immutable` opens another app's database without taking locks or
    /// needing its `-shm` file, which a read-only open of a WAL database that
    /// is not in use cannot create. Only for best-effort reads.
    init(path: String, readOnly: Bool = false, immutable: Bool = false) throws {
        var flags = readOnly
            ? SQLITE_OPEN_READONLY
            : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        var target = path
        if immutable {
            flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
            target = URL(fileURLWithPath: path).absoluteString + "?mode=ro&immutable=1"
        }
        guard sqlite3_open_v2(target, &handle, flags, nil) == SQLITE_OK else {
            let message = lastMessage
            sqlite3_close(handle)
            handle = nil
            throw SQLiteError(message: message)
        }
        sqlite3_busy_timeout(handle, 3000)
    }

    deinit { close() }

    func close() {
        if handle != nil {
            sqlite3_close(handle)
            handle = nil
        }
    }

    private var lastMessage: String {
        handle.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "unknown"
    }

    func exec(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw SQLiteError(message: lastMessage)
        }
    }

    private func prepare(_ sql: String, _ binds: [SQLValue]) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteError(message: lastMessage)
        }
        for (offset, value) in binds.enumerated() {
            let index = Int32(offset + 1)
            let code: Int32
            switch value {
            case .text(let text): code = sqlite3_bind_text(stmt, index, text, -1, Self.transient)
            case .int(let number): code = sqlite3_bind_int64(stmt, index, number)
            case .real(let number): code = sqlite3_bind_double(stmt, index, number)
            case .blob(let data):
                code = data.withUnsafeBytes {
                    sqlite3_bind_blob(stmt, index, $0.baseAddress, Int32(data.count), Self.transient)
                }
            case .null: code = sqlite3_bind_null(stmt, index)
            }
            guard code == SQLITE_OK else {
                sqlite3_finalize(stmt)
                throw SQLiteError(message: lastMessage)
            }
        }
        return stmt
    }

    func run(_ sql: String, _ binds: [SQLValue] = []) throws {
        let stmt = try prepare(sql, binds)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw SQLiteError(message: lastMessage) }
    }

    func query<T>(_ sql: String, _ binds: [SQLValue] = [], map: (Row) -> T) throws -> [T] {
        let stmt = try prepare(sql, binds)
        defer { sqlite3_finalize(stmt) }
        var rows: [T] = []
        while true {
            let code = sqlite3_step(stmt)
            if code == SQLITE_ROW {
                rows.append(map(Row(stmt: stmt)))
            } else if code == SQLITE_DONE {
                return rows
            } else {
                throw SQLiteError(message: lastMessage)
            }
        }
    }

    func scalarInt(_ sql: String) throws -> Int64 {
        try query(sql) { $0.int(0) }.first ?? 0
    }
}
