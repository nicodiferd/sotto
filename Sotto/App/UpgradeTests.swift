import AppKit
import SwiftUI

/// `--selftest --only upgrade`: the first start on a history that an older
/// Sotto left, and what happens when no copy of it can be written.
@MainActor
enum UpgradeTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        let fm = FileManager.default
        let (settings, vault) = (model.settings, model.vault)
        let folder = Paths.root.appendingPathComponent("upgrade", isDirectory: true)
        let (path, known, known3) = (settings.backupFolderPath, settings.before4SnapshotPath, settings.olderSnapshotPath)
        defer {
            settings.backupFolderPath = path
            (settings.before4SnapshotPath, settings.olderSnapshotPath) = (known, known3)
            try? fm.removeItem(at: folder)
            model.backups.refresh()
        }
        settings.backupFolderPath = folder.appendingPathComponent("backups").path
        settings.before4SnapshotPath = nil
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let copyFirst: Store.CopyFirst = { try BackupService.keepBefore4($0, settings) }
        func copies(_ prefix: String = "before-4-") -> [URL] {
            ((try? fm.contentsOfDirectory(at: settings.backupFolder, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix(prefix) }
        }
        func tables(_ url: URL) -> Set<String> {
            guard let db = try? SQLiteDB(path: url.path, readOnly: true) else { return [] }
            defer { db.close() }
            return Set(((try? db.query("SELECT name FROM sqlite_master WHERE type = 'table'") { $0.text(0) }) ?? []).compactMap { $0 })
        }
        let newer = ["dictation_side", "meeting_side", "word_fix", "personal", "dictation_correction", "dictation_sent", "dictation_kept", "quick_note", "dictation_edit", "todo", "todo_start"]

        /// A history the way 0.3.0 leaves it: its tables, and rows under this key.
        func older(_ name: String, isEmpty: Bool = false) -> URL? {
            let url = folder.appendingPathComponent(name)
            guard let store = try? Store(vault: vault, url: url) else { return nil }
            if !isEmpty {
                _ = try? store.beginRecording(id: "\(name)-d", targetApp: "Mail", audioFile: "none")
                store.update("\(name)-d") { $0.rawText = "the tide tables are on the wall"; $0.status = .done }
                _ = try? store.beginMeeting(id: "\(name)-m", micFile: "none", systemFile: "none")
                store.addSegment(MeetingSegment(id: "\(name)-1", meetingID: "\(name)-m", track: .mic, speaker: "me", start: 0, end: 3, text: "we take the blue boat"))
                store.updateMeeting("\(name)-m") { $0.status = .done; $0.details.notes = "## Summary\nThe blue boat." }
            }
            for trigger in (try? store.db.query("SELECT name FROM sqlite_master WHERE type = 'trigger'") { $0.text(0) })?.compactMap({ $0 }) ?? [] { try? store.db.exec("DROP TRIGGER \(trigger)") }
            for table in newer { try? store.db.exec("DROP TABLE IF EXISTS \(table)") }
            try? store.db.exec("PRAGMA wal_checkpoint(TRUNCATE)")
            store.db.close()
            return url
        }

        // The first start.
        guard let first = older("first.sqlite") else { return check("a history from 0.3.0", false, "") }
        let before = tables(first)
        check("a history from 0.3.0 has none of the new tables", before.contains("meeting") && before.isDisjoint(with: newer), "\(before.sorted())")
        settings.olderSnapshotPath = folder.appendingPathComponent("before-3-old.sqlite").path
        try? Data("old copy".utf8).write(to: folder.appendingPathComponent("before-3-old.sqlite"))
        do {
            let store = try? Store(vault: vault, url: first, copyFirst: copyFirst)
            check("the first start writes one copy", copies().count == 1 && settings.before4SnapshotPath.map { ($0 as NSString).lastPathComponent } == copies().first?.lastPathComponent && store?.copyProblem == nil, "\(copies().map(\.lastPathComponent))")
            check("the copy is the history as 0.3.0 left it", copies().first.map(tables) == before, "")
            check("and the new tables are there afterwards", tables(first).isSuperset(of: ["dictation_side", "meeting_side", "personal"]), "")
            store?.updateSide("first.sqlite-m") { $0.own = "typed in 0.4" }
            store?.db.close()
        }
        if let copy = copies().first {
            let again = folder.appendingPathComponent("opened.sqlite")
            try? fm.copyItem(at: copy, to: again)
            let store = try? Store(vault: vault, url: again)
            check("the copy can be read with everything in it",
                store?.item("first.sqlite-d")?.rawText == "the tide tables are on the wall" && store?.segments(of: "first.sqlite-m").first?.text == "we take the blue boat" && store?.side("first.sqlite-m").own == nil, "")
            store?.db.close()
            let mode = (try? fm.attributesOfItem(atPath: copy.path)[.posixPermissions]) as? Int
            check("only the user can open the copy", mode == 0o600, String(mode ?? 0, radix: 8))
        }

        // Within the same second, and with one that fails: no copy takes another one's name or place.
        if let twin = older("twin.sqlite") {
            settings.before4SnapshotPath = nil
            try? BackupService.keepBefore4(twin.path, settings)
            settings.before4SnapshotPath = nil
            try? BackupService.keepBefore4(folder.appendingPathComponent("not-there.sqlite").path, settings)
            check("copies never replace or remove each other", copies().count == 2, "\(copies().map(\.lastPathComponent))")
            if let url = copies().first(where: { tables($0) == before && $0.lastPathComponent == settings.before4SnapshotPath.map { ($0 as NSString).lastPathComponent } }) { try? fm.removeItem(at: url) }
            let sorted = copies().sorted { $0.lastPathComponent < $1.lastPathComponent }
            sorted.dropFirst().forEach { try? fm.removeItem(at: $0) }
            settings.before4SnapshotPath = sorted.first?.path
        }

        // The second one.
        do {
            let store = try? Store(vault: vault, url: first, copyFirst: copyFirst)
            check("the second start writes no other copy", copies().count == 1 && store?.side("first.sqlite-m").own == "typed in 0.4", "")
            store?.db.close()
        }
        // Old, among many snapshots: never pruned.
        if let copy = copies().first {
            try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-400 * 86_400)], ofItemAtPath: copy.path)
            let keep = settings.backupKeepCount
            settings.backupKeepCount = 3
            for _ in 0..<5 { model.backups.backupNow() }
            settings.backupKeepCount = keep
            check("it is never pruned, and neither is the one from before 0.3.0", copies().count == 1 && model.backups.snapshot(BackupService.before4) != nil && model.backups.olderSnapshot != nil && copies("sotto-").count == 3, "\(copies("sotto-").count)")
            check("a dialog about deleting says where it still is", !model.backups.staysInBackups("it", since: Date()).contains("4.0") && model.backups.staysInBackups("it", since: Date().addingTimeInterval(-500 * 86_400)).contains(" 4.0 "), "")
        }

        // Nothing in it: nothing to keep.
        settings.before4SnapshotPath = nil
        let had = copies().count
        if let empty = older("empty.sqlite", isEmpty: true) {
            let store = try? Store(vault: vault, url: empty, copyFirst: copyFirst)
            check("an empty history needs no copy", copies().count == had && store?.copyProblem == nil && tables(empty).contains("meeting_side"), "")
            store?.db.close()
        }
        let new = try? Store(vault: vault, url: folder.appendingPathComponent("new.sqlite"), copyFirst: copyFirst)
        check("and neither does a new one", copies().count == had && new?.copyProblem == nil && new?.wasUsedBy4 == false, "")
        new?.db.close()

        // Used by 0.4 before there was such a copy: none is made that says "before" and is not.
        if let used = older("used.sqlite") {
            let first = try? Store(vault: vault, url: used)
            first?.updateSide("used.sqlite-m") { $0.own = "typed before" }
            first?.db.close()
            let store = try? Store(vault: vault, url: used, copyFirst: copyFirst)
            check("a history 0.4 already used gets no copy, and works", copies().count == had && settings.before4SnapshotPath == nil && store?.copyProblem == nil && store?.side("used.sqlite-m").own == "typed before", "")
            if let store {
                let backups = BackupService(store: store, settings: settings)
                let isSaid = backups.hasNoCopyFromBefore4
                settings.before4SnapshotPath = ""
                check("and it is said that there is none", isSaid && !backups.hasNoCopyFromBefore4, "")
                settings.before4SnapshotPath = nil
            }
            store?.db.close()
        }

        // A write that really stops half way, as on a full disk: no file may
        // grow past this for a moment (with the signal for it ignored).
        if let short = older("short.sqlite") {
            var limit = rlimit()
            getrlimit(RLIMIT_FSIZE, &limit)
            let handler = signal(SIGXFSZ, SIG_IGN)
            var small = rlimit(rlim_cur: 16_384, rlim_max: limit.rlim_max)
            setrlimit(RLIMIT_FSIZE, &small)
            var said = ""
            do { try BackupService.keepBefore4(short.path, settings) } catch { said = error.localizedDescription }
            setrlimit(RLIMIT_FSIZE, &limit)
            signal(SIGXFSZ, handler)
            check("a copy cut off half way is taken away again and says why", !said.isEmpty && copies().count == had && settings.before4SnapshotPath == nil, said)
        }

        // A full disk.
        guard let full = older("full.sqlite") else { return }
        struct Full: LocalizedError { var errorDescription: String? { "database or disk is full" } }
        var isFull = true
        let there = tables(full)
        do {
            guard let store = try? Store(vault: vault, url: full, copyFirst: { if isFull { throw Full() }; try copyFirst($0) }) else { return check("Sotto starts on a full disk", false, "") }
            let id = "full.sqlite-m"
            check("without a copy Sotto starts and says so", store.copyProblem == "database or disk is full" && store.items.count == 1 && store.meetings.count == 1, store.copyProblem ?? "nothing said")
            check("no table was added", tables(full) == there, "\(tables(full).subtracting(there))")
            store.updateSide(id) { $0.own = "typed on a full disk" }
            store.updateMeeting(id) { $0.details.title = "Boats"; $0.details.dictated = ["x"] }
            store.updateRun("full.sqlite-d") { $0.seconds = 4 }
            store.saveQuickNote(QuickNote(id: "note", createdAt: Date(), updatedAt: Date(), text: "life vests"))
            try? store.reload()
            check("everything works meanwhile, from memory", store.side(id).own == "typed on a full disk" && store.meeting(id)?.details.dictated == ["x"] && store.runs["full.sqlite-d"]?.seconds == 4 && store.quickNotes().first?.text == "life vests", "")
            check("and still no table was added", tables(full) == there, "\(tables(full).subtracting(there))")
            _ = try? store.beginRecording(id: "gone", targetApp: "Mail", audioFile: "none")
            store.updateRun("gone") { $0.seconds = 1 }
            store.delete("gone")
            check("what belongs to a deleted dictation goes from memory too", (try? store.db.query("SELECT id FROM dictation_side WHERE id = 'gone'") { $0.text(0) })?.isEmpty == true, "")
            check("trying again on a full disk changes nothing", !store.finishUpgrade() && store.copyProblem != nil && tables(full) == there, "")
            isFull = false
            check("with room again there is a copy, and the tables come", store.finishUpgrade() && store.copyProblem == nil && copies().count == had + 1 && tables(full).isSuperset(of: newer), store.copyProblem ?? "")
            let copied = settings.before4SnapshotPath.map { tables(URL(fileURLWithPath: $0)) }
            check("the copy has none of the new tables", copied == there, "")
            store.db.close()
        }
        do {
            let store = try? Store(vault: vault, url: full, copyFirst: copyFirst)
            check("what was kept in memory is in the history now", store?.side("full.sqlite-m").own == "typed on a full disk" && store?.runs["full.sqlite-d"]?.seconds == 4 && store?.quickNotes().first?.text == "life vests", "")
            store?.updateRun("full.sqlite-d") { $0.seconds = 5 }
            store?.delete("full.sqlite-d")
            check("and goes with its dictation", (try? store?.db.query("SELECT id FROM dictation_side") { $0.text(0) })?.isEmpty == true, "")
            store?.db.close()
        }

        // No folder can be written to: the reason is named, and no half copy stays.
        settings.before4SnapshotPath = nil
        if let locked = older("locked.sqlite") {
            var refused = ""
            let broken = Paths.root.appendingPathComponent("upgrade/no-folder")
            try? Data().write(to: broken)
            settings.backupFolderPath = broken.path
            do { try BackupService.keepBefore4(locked.path, settings) } catch { refused = error.localizedDescription }
            // The second choice is the folder next to the history.
            check("a folder that cannot be used is no reason to go without", refused.isEmpty && settings.before4SnapshotPath?.hasPrefix(Paths.defaultBackupDir.path) == true, refused)
            model.backups.deleteOlderSnapshot(BackupService.before4)
            check("deleted once it is not made again", settings.before4SnapshotPath == "" && (try? BackupService.keepBefore4(locked.path, settings)) != nil && settings.before4SnapshotPath == "", "")
            settings.backupFolderPath = folder.appendingPathComponent("backups").path
            var isBad = false
            let half = folder.appendingPathComponent("half.sqlite")
            if let one = older("half-source.sqlite") {
                try? fm.copyItem(at: one, to: half)
                let db = try? SQLiteDB(path: half.path)
                try? db?.exec("DELETE FROM meeting_segment")
                db?.close()
                do { try Store.checkCopy(half, of: one.path) } catch { isBad = true }
            }
            check("a copy with something missing is not taken", isBad, "")
        }
    }

    /// `--only upgrade --snapshot <dir>`: Home and Privacy without the copy, and with it.
    static func snapshots(_ model: AppModel, to folder: URL) async {
        let (store, settings, navigation) = (model.store, model.settings, DashboardWindow.shared.navigation)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let known = settings.before4SnapshotPath
        defer {
            store.copyProblem = nil
            settings.before4SnapshotPath = known
            navigation.settingsTarget = nil
        }
        func shot(_ name: String, _ tab: DashboardTab) async {
            if tab == .settings { navigation.settingsTarget = SettingsGroup.privacy.rawValue }
            let window = SelfTest.stage(AnyView(DashboardWindow.shared.makeRootView(tab: tab)), size: NSSize(width: 780, height: 1_000))
            try? await Task.sleep(nanoseconds: 900_000_000)
            SelfTest.capture(window, to: folder.appendingPathComponent("upgrade-\(name).png"))
            window.orderOut(nil)
        }
        store.copyProblem = "Database error: database or disk is full"
        await shot("no-copy-home", .home)
        await shot("no-copy-settings", .settings)
        store.copyProblem = nil
        settings.before4SnapshotPath = nil
        try? BackupService.keepBefore4(store.databasePath, settings)
        await shot("copy-settings", .settings)
    }
}
