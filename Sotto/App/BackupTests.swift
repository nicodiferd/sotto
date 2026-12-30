import CryptoKit
import Foundation

/// How far back one can go, that no copy of use is pushed out by one of no
/// use, and what the copies take on the disk. On histories of its own.
@MainActor
enum BackupTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        ladder(check)
        await files(model, check)
        await keys(model, check)
        await afterRestore(model, check)
        await inTheMorning(model, check)
        updates(model, check)
    }

    // MARK: Which ones stay

    private static func ladder(_ check: SafetyTests.Check) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let start = Date(timeIntervalSince1970: 1_797_206_400)
        var copies: [BackupLadder.Copy] = []
        /// 200 dictations between eight in the morning and six in the evening, a backup after each.
        func work(days: Range<Int>, isWhole: Bool = true) {
            for day in days {
                for turn in 0..<200 {
                    copies.append(.init(date: start.addingTimeInterval(Double(day) * 86_400 + 8 * 3600 + Double(turn) * 180), isWhole: isWhole))
                    let kept = BackupLadder().kept(copies, calendar: calendar)
                    copies = copies.indices.filter(kept.contains).map { copies[$0] }
                }
            }
        }
        /// There is one from that long ago, or from up to `slack` days before.
        func has(_ days: Double, slack: Double, from now: Date) -> Bool {
            copies.contains { $0.isWhole && (days - 0.5...days + slack).contains(now.timeIntervalSince($0.date) / 86_400) }
        }
        work(days: 0..<60)
        let now = copies.last?.date ?? start
        check("60 days with 200 dictations each: there is a backup from yesterday, from last week and from last month",
            has(1, slack: 0.5, from: now) && has(7, slack: 0.5, from: now) && has(13, slack: 0.5, from: now) && has(30, slack: 7, from: now) && has(52, slack: 7, from: now),
            "the oldest is \(Int(now.timeIntervalSince(copies[0].date) / 86_400)) days old")
        check("the newest 30 are there, and not many more", copies.count <= 30 + BackupLadder.days + BackupLadder.weeks && copies.suffix(30).allSatisfy { now.timeIntervalSince($0.date) < 7200 }, "\(copies.count) copies")

        let good = copies
        work(days: 60..<100, isWhole: false)
        check("40 days of copies that cannot be restored push out none that can", copies.filter(\.isWhole) == good && copies.count == good.count + 30, "\(copies.count) copies")

        copies = good
        work(days: 160..<161)
        check("after 100 days without Sotto the old ones are still there", has(100, slack: 1, from: copies.last?.date ?? start), "")
    }

    // MARK: On the disk

    @MainActor private final class Place {
        let folder: URL
        let store: Store
        let service: BackupService
        init?(_ model: AppModel, _ vault: Vault, _ name: String) {
            folder = Paths.root.appendingPathComponent(name, isDirectory: true)
            try? Paths.ensureDirectory(folder)
            model.settings.backupFolderPath = folder.path
            guard let store = try? Store(vault: vault, url: Paths.root.appendingPathComponent(name + ".sqlite")) else { return nil }
            self.store = store
            service = BackupService(store: store, settings: model.settings)
        }
        func say(_ text: String) {
            let id = UUID().uuidString
            _ = try? store.beginRecording(id: id, targetApp: nil, audioFile: id + ".sjournal")
            store.update(id) { ($0.rawText, $0.status, $0.audioFile) = (text, .done, nil) }
        }
        func names(_ prefix: String = "") -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(prefix) }.sorted() }
    }

    private static func files(_ model: AppModel, _ check: SafetyTests.Check) async {
        let settings = model.settings
        let (path, keep) = (settings.backupFolderPath, settings.backupKeepCount)
        defer { (settings.backupFolderPath, settings.backupKeepCount) = (path, keep) }
        guard let place = Place(model, model.vault, "ladder") else { return check("a history to back up", false, "") }
        for index in 0..<400 { place.say("the ferry number \(index) leaves the harbour at nine and comes back in the evening") }
        // What a crash in the middle of a backup leaves.
        FileManager.default.createFile(atPath: place.folder.appendingPathComponent(Store.unfinished + "x.sqlite-wal").path, contents: Data([1]))
        guard let first = await place.service.backUp() else { return check("a backup", false, place.service.lastError ?? "") }
        check("a backup is one file, and what a crash left is cleared away", place.names() == [first.lastPathComponent], "\(place.names())")
        let whole = (try? FileManager.default.attributesOfItem(atPath: first.path)[.size] as? Int) ?? 0
        let own = ownBytes(first)
        check("it shares its pages with the history instead of storing them again", whole > 200_000 && own >= 0 && own < whole / 4, "\(own) of \(whole) bytes are its own")
        check("it was read through", CopyState.known(first) == .whole && place.service.snapshots.first?.state == .whole, "")

        place.say("said after the backup")
        let far = place.folder.appendingPathComponent("far.sqlite")
        try? Store.snapshot(of: place.store.databasePath, to: far)
        let rows = { (url: URL) in (try? SQLiteDB(path: url.path, readOnly: true).scalarInt("SELECT COUNT(*) FROM dictation")) ?? -1 }
        check("what is said afterwards is not in it, and the way for another disk still works", rows(first) == 400 && rows(far) == 401, "\(rows(first)), \(rows(far))")
        let count = try? place.service.restore(first)
        check("it can be restored", count == 0 && place.store.items.count == 400 && place.store.items.allSatisfy { !$0.unreadable }, "\(place.store.items.count)")

        // Yesterday's last one stays, however many come today.
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-86_400)], ofItemAtPath: first.path)
        settings.backupKeepCount = 3
        for index in 0..<5 {
            place.say("one more, \(index)")
            await place.service.backUp()
        }
        let old = place.service.snapshots.last?.url
        check("yesterday's stays when more than enough were made today", place.service.snapshots.count == 4 && old?.lastPathComponent == first.lastPathComponent.replacingOccurrences(of: "sotto-", with: "day-"), "\(place.names())")
        // 4.1 keeps the newest 30 files that begin with sotto- and deletes the others.
        check("no older version deletes it, whatever it counts", place.names("sotto-").count == 3 && place.names("day-").count == 1, "\(place.names())")
        var said = ""
        do { _ = try place.service.restore(first) } catch { said = error.localizedDescription }
        check("chosen before it got its other name, it is still found", said.isEmpty && place.store.items.count == 400, said)
        check("Settings says how far back one can go", place.service.goesBack?.contains((old ?? first).modified.formatted(date: .abbreviated, time: .shortened)) == true, place.service.goesBack ?? "nothing")
    }

    // MARK: Another key

    private static func keys(_ model: AppModel, _ check: SafetyTests.Check) async {
        let settings = model.settings
        let (path, keep) = (settings.backupFolderPath, settings.backupKeepCount)
        defer { (settings.backupFolderPath, settings.backupKeepCount) = (path, keep) }
        settings.backupKeepCount = 3
        guard let place = Place(model, model.vault, "two-keys") else { return check("a history to back up", false, "") }
        for index in 0..<4 {
            place.say("written with the first key, \(index)")
            await place.service.backUp()
        }
        let good = place.names("sotto-")
        // As made by a version that did not note it down.
        good.forEach { _ = removexattr(place.folder.appendingPathComponent($0).path, "app.sotto.copy", 0) }
        // The Keychain entry is gone, and Sotto goes on with another key in the same history.
        guard let after = Place(model, Vault(key: SymmetricKey(size: .bits256)), "two-keys") else { return check("the same history with another key", false, "") }
        for index in 0..<6 {
            after.say("written with the second key, \(index)")
            await after.service.backUp()
        }
        // Without the first part: the last one of the day may have got its other name.
        let left = after.service.snapshots.map { "sotto-" + $0.url.lastPathComponent.drop { $0 != "-" }.dropFirst() }
        check("after a change of key, backups that cannot be restored push out none that can", good.count == 3 && good.allSatisfy(left.contains), "\(left)")
        check("as many of them stay as of the others: most of what is in them can be read", left.count == good.count + 3, "\(after.service.snapshots.map { "\($0.url.lastPathComponent) \($0.state?.rawValue ?? "?")" })")
        check("they are not offered, and Settings says why", after.service.restorable.allSatisfy { $0.state == .otherKey } && after.service.goesBack?.contains("cannot be restored") == true, after.service.goesBack ?? "nothing")
        let back = Place(model, model.vault, "two-keys")
        back?.service.refresh()
        var said = ""
        do { _ = try back?.service.restore(place.folder.appendingPathComponent(good[0])) } catch { said = error.localizedDescription }
        check("with the first key back, the old ones can be restored", said.isEmpty && back?.store.items.count == 2 && back?.store.unreadableCount == 0, said)
    }

    /// The history that came from a backup must not be taken for that backup.
    private static func afterRestore(_ model: AppModel, _ check: SafetyTests.Check) async {
        let settings = model.settings
        let path = settings.backupFolderPath
        defer { settings.backupFolderPath = path }
        guard let place = Place(model, model.vault, "restored") else { return check("a history to back up", false, "") }
        place.say("written with the first key")
        if let made = await place.service.backUp() { _ = try? place.service.restore(made) }
        guard let after = Place(model, Vault(key: SymmetricKey(size: .bits256)), "restored") else { return check("the same history with another key", false, "") }
        after.say("written with the second key")
        let made = await after.service.backUp()
        check("a backup made after a restore is read like any other", made.flatMap(CopyState.known) == .broken, "\(made.flatMap(CopyState.known)?.rawValue ?? "not read")")
    }

    /// The first thing of the day is a restore, and the restore makes a backup itself.
    private static func inTheMorning(_ model: AppModel, _ check: SafetyTests.Check) async {
        let settings = model.settings
        let (path, keep) = (settings.backupFolderPath, settings.backupKeepCount)
        defer { (settings.backupFolderPath, settings.backupKeepCount) = (path, keep) }
        guard let place = Place(model, model.vault, "morning") else { return check("a history to back up", false, "") }
        func restore(_ url: URL?) -> String {
            guard let url else { return "nothing to restore" }
            do { _ = try place.service.restore(url) } catch { return error.localizedDescription }
            return ""
        }
        place.say("said yesterday")
        guard let made = await place.service.backUp() else { return check("a backup", false, "") }
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-86_400)], ofItemAtPath: made.path)
        place.service.refresh()
        place.say("said this morning")
        let first = restore(place.service.restorable.first?.url)
        check("yesterday's last backup can be restored before today's first one", first.isEmpty && place.store.items.map(\.rawText) == ["said yesterday"], first)

        place.say("one")
        let older = await place.service.backUp()
        place.say("two")
        await place.service.backUp()
        settings.backupKeepCount = 1
        let second = restore(older)
        check("and an older one of today after the number to keep was lowered", second.isEmpty && place.store.items.count == 2, second)
    }

    // MARK: A new version

    private static func updates(_ model: AppModel, _ check: SafetyTests.Check) {
        let settings = model.settings
        let path = settings.backupFolderPath
        defer {
            settings.backupFolderPath = path
            settings.reset(.backedUpFor)
        }
        guard let place = Place(model, model.vault, "versions") else { return check("a history to back up", false, "") }
        place.say("said before the update")
        func start(_ version: String) { BackupService.keepBeforeUpdate(place.store.databasePath, settings, version: version) }
        start("9.1")
        start("9.1")
        place.say("said after it")
        place.service.refresh()
        let first = place.service.versions
        check("the first start of a new version keeps one copy of the history",
            first.count == 1 && first.first?.title.hasPrefix("Before 9.1, ") == true && place.service.restorable.map(\.url) == first.map(\.url), "\(first.map(\.title))")
        for version in ["9.2", "9.3"] { start(version) }
        for _ in 0..<3 { place.service.backupNow() }
        check("each version has its own, and no backup pushes it out", place.service.versions.count == 3 && place.names("version-").count == 3, "\(place.names())")
        place.service.deleteAll()
        check("Delete Everything takes them along", place.names("version-").isEmpty, "")
    }

    // MARK: What it costs

    /// Bytes on the disk that only this file has.
    private static func ownBytes(_ url: URL) -> Int {
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        var reply = [UInt8](repeating: 0, count: 32)
        guard getattrlist(url.path, &wanted, &reply, reply.count, UInt32(FSOPT_ATTR_CMN_EXTENDED)) == 0 else { return -1 }
        return Int(reply.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) })
    }

    /// Where on the disk a file is, in blocks of 4 KB.
    private static func blocks(_ url: URL) -> Set<Int64> {
        let file = open(url.path, O_RDONLY)
        guard file >= 0 else { return [] }
        defer { close(file) }
        let size = lseek(file, 0, SEEK_END)
        var (found, at) = (Set<Int64>(), Int64(0))
        while at < size {
            var place = log2phys()
            (place.l2p_contigbytes, place.l2p_devoffset) = (size - at, at)
            guard fcntl(file, F_LOG2PHYS_EXT, &place) == 0, place.l2p_contigbytes > 0 else { break }
            for block in 0..<(place.l2p_contigbytes + 4_095) / 4_096 { found.insert(place.l2p_devoffset / 4_096 + block) }
            at += place.l2p_contigbytes
        }
        return found
    }

    /// A large made-up history, copied after each of 30 dictations and then at
    /// the end of days with 200: how long a backup takes, how long it keeps a
    /// dictation from being saved, and what all of them take on the disk.
    static func bench(_ model: AppModel, rows: Int) async -> Int32 {
        defer { try? FileManager.default.removeItem(at: Paths.root) }
        let folder = Paths.root.appendingPathComponent("cost", isDirectory: true)
        let url = Paths.root.appendingPathComponent("large.sqlite")
        do {
            try Paths.ensureDirectory(folder)
            _ = try Store(vault: model.vault, url: url)
            let db = try SQLiteDB(path: url.path)
            let text = String(repeating: "the tide table hangs next to the door of the boat house and nobody reads it ", count: 5)
            try db.exec("BEGIN")
            for index in 0..<rows {
                let id = UUID().uuidString
                try db.run("INSERT INTO dictation (id, created_at, status, raw_enc, clean_enc, word_count) VALUES (?,?,?,?,?,?)", [
                    .text(id), .real(1_700_000_000 + Double(index) * 400), .text("done"), .blob(try model.vault.seal(text, context: id + ":raw")),
                    .blob(try model.vault.seal(text, context: id + ":clean")), .int(75),
                ])
            }
            try db.exec("COMMIT")
            db.close()
            // The writes of a dictation as the Store makes them, without its lists in memory: those are not what is measured.
            let live = try SQLiteDB(path: url.path)
            try live.exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA secure_delete=ON;")
            let sealed = try model.vault.seal(text, context: "")
            func say(_ count: Int) {
                for _ in 0..<count {
                    let id = UUID().uuidString
                    for step in 0..<4 {
                        try? live.run("INSERT OR REPLACE INTO dictation (id, created_at, status, raw_enc, clean_enc) VALUES (?,?,?,?,?)", [
                            .text(id), .real(Date().timeIntervalSince1970), .text("done"), .optional(step > 1 ? sealed : nil), .optional(step > 2 ? sealed : nil),
                        ])
                        try? live.run("INSERT INTO dictation_side (id, run_enc) VALUES (?,?) ON CONFLICT(id) DO UPDATE SET run_enc = excluded.run_enc", [.text(id), .blob(sealed)])
                    }
                }
            }
            func backUp() async throws -> URL {
                let to = folder.appendingPathComponent(UUID().uuidString + ".sqlite")
                nonisolated(unsafe) let vault = model.vault
                try await Task.detached(priority: .utility) {
                    try Store.copy(of: url.path, to: to)
                    CopyState.find(to, vault).note(on: to)
                }.value
                return to
            }
            var copies: [URL] = []
            var (times, waits): ([Double], [Double]) = ([], [])
            var full = 0.0
            let began = Date()
            try Store.snapshot(of: url.path, to: Paths.root.appendingPathComponent("full.sqlite"))
            full = Date().timeIntervalSince(began)
            for turn in 0..<44 {
                say(turn < 30 ? 1 : 200)
                let began = Date()
                var isOver = false
                Task {
                    if let made = try? await backUp() { copies.append(made) }
                    isOver = true
                }
                while !isOver {
                    let one = Date()
                    say(1)
                    waits.append(Date().timeIntervalSince(one))
                    await DictationTests.pause(0.002)
                }
                times.append(Date().timeIntervalSince(began))
            }
            let size = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int) ?? 0
            live.close()
            // Blocks that two copies share are there once. Those of the history itself are no cost.
            let current = blocks(url)
            var all = Set<Int64>()
            var each: [Int] = []
            for copy in copies {
                let before = all.count
                all.formUnion(blocks(copy).subtracting(current))
                each.append((all.count - before) * 4_096 / 1_000_000)
            }
            print("history \(size / 1_000_000) MB, \(rows) dictations at the start")
            print(String(format: "a backup: median %.2f s, longest %.2f s; written out in full: %.2f s", times.sorted()[times.count / 2], times.max() ?? 0, full))
            print(String(format: "a dictation saved meanwhile: median %.1f ms, longest %.1f ms", waits.sorted()[waits.count / 2] * 1000, (waits.max() ?? 0) * 1000))
            print("\(copies.count) copies: \(all.count * 4_096 / 1_000_000) MB on the disk, \(copies.count * size / 1_000_000) MB in full; each of the days adds \(each.suffix(14)) MB")
            return 0
        } catch {
            print("FAIL  \(error.localizedDescription)")
            return 1
        }
    }
}

private extension URL {
    var modified: Date { (try? resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
}
