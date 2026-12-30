import CryptoKit
import Foundation
import SQLite3

/// Which backups stay: the newest ones, then the last one of each day, then
/// the last one of each week. Days and weeks are counted by the backups that
/// are there, so nothing goes away while Sotto is not used.
struct BackupLadder {
    /// How many of the newest ones stay, whatever their age.
    var newest = 30
    static let days = 15
    static let weeks = 10
    /// Copies from before the first start of a new version.
    static let versions = 6

    struct Copy: Equatable {
        var date: Date
        /// False when it could not be restored whichever key is there.
        var isWhole = true
    }

    /// The places of those that stay. Those that cannot be restored are counted
    /// by themselves: as many of the newest stay, because most of what is in
    /// them can be read, and they take no place from one that can.
    func kept(_ copies: [Copy], calendar: Calendar = .current) -> Set<Int> {
        let sorted = copies.indices.sorted { copies[$0].date > copies[$1].date }
        return byAge(copies, calendar: calendar)
            .union(sorted.filter { copies[$0].isWhole }.prefix(newest)).union(sorted.filter { !copies[$0].isWhole }.prefix(newest))
    }

    /// Those that stay for their day or their week.
    func byAge(_ copies: [Copy], calendar: Calendar = .current) -> Set<Int> {
        let sorted = copies.indices.sorted { copies[$0].date > copies[$1].date }
        let whole = sorted.filter { copies[$0].isWhole }
        var kept = Set<Int>()
        func lastOfEach(_ unit: Calendar.Component, _ most: Int) {
            var seen = Set<Date>()
            for index in whole {
                let start = calendar.dateInterval(of: unit, for: copies[index].date)?.start ?? copies[index].date
                guard seen.count < most || seen.contains(start) else { break }
                if seen.insert(start).inserted { kept.insert(index) }
            }
        }
        lastOfEach(.day, Self.days)
        lastOfEach(.weekOfYear, Self.weeks)
        return kept
    }
}

/// What is known about a copy after it was opened and read once.
enum CopyState: String {
    /// Every text in it can be read with the present key.
    case whole
    /// None can: it belongs to another key, and can be restored with that one.
    case otherKey
    /// Damaged, or written with two keys. No key restores it.
    case broken

    static let attribute = "app.sotto.copy"

    /// Kept with the file, so that each copy is read through only once.
    static func known(_ url: URL) -> CopyState? {
        var bytes = [UInt8](repeating: 0, count: 32)
        let length = getxattr(url.path, attribute, &bytes, bytes.count, 0, 0)
        return length > 0 ? CopyState(rawValue: String(decoding: bytes[..<length], as: UTF8.self)) : nil
    }

    func note(on url: URL) {
        let bytes = Array(rawValue.utf8)
        setxattr(url.path, Self.attribute, bytes, bytes.count, 0, 0)
    }

    /// Reads the copy through, the same way a restore would.
    static func find(_ url: URL, _ vault: Vault) -> CopyState {
        guard let db = try? SQLiteDB(path: url.path, readOnly: true) else { return .broken }
        defer { db.close() }
        guard (try? db.query("PRAGMA quick_check", map: { $0.text(0) })) == ["ok"] else { return .broken }
        var (read, unread) = (0, 0)
        let rows: [Void]? = try? db.query("SELECT id, raw_enc, clean_enc FROM dictation") { row in
            let id = row.text(0) ?? ""
            for (blob, part) in [(row.blob(1), ":raw"), (row.blob(2), ":clean")] {
                guard let blob else { continue }
                if (try? vault.open(blob, context: id + part)) != nil { read += 1 } else { unread += 1 }
            }
        }
        guard rows != nil else { return .broken }
        return unread == 0 ? .whole : read == 0 ? .otherKey : .broken
    }
}

extension Store {
    /// A consistent copy that shares its pages with the history: on the same
    /// disk it takes almost no room, however large the history is, and only
    /// what changes afterwards is stored twice. Where that is not possible, on
    /// another disk, it is written out in full. From a connection of its own.
    nonisolated static func copy(of path: String, to url: URL) throws {
        do { try clone(of: path, to: url) } catch { try snapshot(of: path, to: url) }
    }

    /// What a copy is called until it is whole. A crash leaves one behind, which the next backup clears away.
    nonisolated static let unfinished = "writing-"

    nonisolated static func clone(of path: String, to url: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { throw SottoError.message("There is no history to copy.") }
        let staged = url.deletingLastPathComponent().appendingPathComponent(unfinished + UUID().uuidString + ".sqlite")
        defer { ["", "-wal", "-shm", "-journal"].forEach { try? fm.removeItem(atPath: staged.path + $0) } }

        let live = try SQLiteDB(path: path)
        defer { live.close() }
        // What is still in the log goes into the file first, or it would be stored once
        // more in every copy. The first pass lets writes go on, the second finds little to do.
        _ = try? live.query("PRAGMA wal_checkpoint(PASSIVE)") { $0.int(0) }
        _ = try? live.query("PRAGMA wal_checkpoint(TRUNCATE)") { $0.int(0) }
        // Nobody writes for the moment the clone takes. Only `clonefile`, which opens
        // nothing: closing a file of the history here would drop SQLite's locks on it.
        try live.exec("BEGIN IMMEDIATE")
        let log = (try? fm.attributesOfItem(atPath: path + "-wal")[.size] as? Int) ?? 0
        let isCloned = clonefile(path, staged.path, 0) == 0 && (log == 0 || clonefile(path + "-wal", staged.path + "-wal", 0) == 0)
        try? live.exec("ROLLBACK")
        guard isCloned else { throw SottoError.message("The copy could not be made.") }
        // A history that came from a backup still carries what was known about that one.
        removexattr(staged.path, CopyState.attribute, 0)

        // One file that needs nothing beside it, like the copies of earlier versions.
        let copy = try SQLiteDB(path: staged.path)
        defer { copy.close() }
        guard try copy.query("PRAGMA journal_mode=DELETE", map: { $0.text(0) }) == ["delete"],
            try copy.query("PRAGMA quick_check", map: { $0.text(0) }) == ["ok"]
        else { throw SottoError.message("The copy could not be read back.") }
        copy.close()
        Paths.restrictToOwner(staged)
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: staged.path)
        guard rename(staged.path, url.path) == 0 else { throw SottoError.message("The copy could not be named.") }
    }
}
