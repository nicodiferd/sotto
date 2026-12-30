import Foundation

/// Rolling snapshots of the history database, plus a mirror of any audio the
/// retention setting keeps. Snapshots hold ciphertext only: they are readable
/// with the Keychain key or its exported recovery key, and nothing else.
@MainActor
final class BackupService: ObservableObject {
    struct Snapshot: Identifiable, Hashable {
        let url: URL
        let date: Date
        let bytes: Int
        /// The history as it was before a restore replaced it.
        var isBeforeRestore = false
        /// The version whose first start came after it, as the screens write it.
        var before: String?
        /// Nil until it was read through.
        var state: CopyState?
        var id: URL { url }

        var asCopy: BackupLadder.Copy { .init(date: date, isWhole: state != .broken) }

        /// What the list in Settings calls it.
        var title: String {
            let date = date.formatted(date: .abbreviated, time: .standard)
            return isBeforeRestore ? "Before the restore, \(date)" : before.map { "Before \($0), \(date)" } ?? date
        }
    }

    @Published private(set) var snapshots: [Snapshot] = []
    /// What restores replaced. Not counted among the backups that are kept or pruned.
    @Published private(set) var replaced: [Snapshot] = []
    /// From before the first start of each new version.
    @Published private(set) var versions: [Snapshot] = []
    /// Everything that can be restored, newest first: what the list in Settings shows.
    var restorable: [Snapshot] {
        let kept = BackupLadder().kept(snapshots.map(\.asCopy))
        return (snapshots.indices.filter(kept.contains).map { snapshots[$0] } + replaced + versions)
            .filter { $0.state != .broken }.sorted { $0.date > $1.date }
    }
    /// How far back one can go, for the line in Settings.
    var goesBack: String? {
        if snapshots.first?.state == .broken {
            return "New backups cannot be restored: part of the history needs another key."
        }
        guard let oldest = restorable.last(where: { $0.state != .otherKey })?.date else { return nil }
        return "You can go back to \(oldest.formatted(date: .abbreviated, time: .shortened))."
    }
    /// What a restore replaced stays at least this long, however many backups are made since.
    nonisolated static let replacedStays: TimeInterval = 30 * 86_400
    @Published private(set) var lastError: String?
    /// A copy is being written in the background.
    @Published private(set) var isRunning = false

    private let store: Store
    private let settings: AppSettings
    private var pending: Task<Void, Never>?
    /// A backup is waiting for its moment.
    var isScheduled: Bool { pending.map { !$0.isCancelled } ?? false }
    func cancelScheduled() {
        pending?.cancel()
        pending = nil
    }
    private var timer: Timer?

    nonisolated static let prefix = "sotto-"
    nonisolated static let restorePrefix = "pre-restore-"
    nonisolated static let versionPrefix = "version-"
    /// What stays for its day or its week. A name of its own, because 4.1 and
    /// 4.0 delete everything beyond the newest 30 that begins with `sotto-`.
    nonisolated static let dayPrefix = "day-"
    /// The one snapshot from before 0.3.0 changed anything. It never rotates out.
    nonisolated static let olderPrefix = "before-3-"
    /// True while a restore would cut off a recording or a transcript.
    var isBusy: () -> Bool = { false }
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter
    }()

    init(store: Store, settings: AppSettings) {
        self.store = store
        self.settings = settings
        refresh()
    }

    var lastBackup: Date? { snapshots.first?.date }

    /// Starts the hourly check that guarantees at least one snapshot a day.
    func start() {
        ensureFresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                if let self, !self.isBusy() { self.store.finishUpgrade() }
                self?.ensureFresh()
            }
        }
    }

    private func ensureFresh() {
        guard settings.backupsEnabled, !store.items.isEmpty else { return }
        if let last = lastBackup, Date().timeIntervalSince(last) < 24 * 3600 { return }
        Task { await backUp() }
    }

    /// A history as an older version left it, kept once and never pruned.
    struct Older: Identifiable {
        var prefix: String
        /// The version that made the copy, and the one it is for.
        var version: String
        var back: String
        var path: ReferenceWritableKeyPath<AppSettings, String?>
        var id: String { version }
        /// As the screens write them: 4.0, 3.0.
        var shown: String { Review.plain(version) }
        var shownBack: String { Review.plain(back) }
    }
    static let before3 = Older(prefix: olderPrefix, version: "0.3.0", back: "0.2.0", path: \.olderSnapshotPath)
    static let before4 = Older(prefix: "before-4-", version: "0.4.0", back: "0.3.0", path: \.before4SnapshotPath)
    static var olderVersions: [Older] { [before4, before3] }

    /// The first launch of 0.3.0 keeps the history as the version before left it.
    /// Anything that version saves again loses what only 0.3.0 knows, and the
    /// rolling snapshots of its time are gone after a while. Call this before
    /// anything is changed. A copy that could not be written is tried again
    /// at the next launch.
    func keepOlderHistory() {
        guard settings.olderSnapshotPath == nil else { return }
        guard !(store.items.isEmpty && store.meetings.isEmpty && store.terms.isEmpty) else {
            settings.olderSnapshotPath = ""
            return
        }
        do { try Self.keep(Self.before3, of: store.databasePath, settings) } catch { lastError = error.localizedDescription }
    }

    /// Called by the Store before 0.4.0 adds anything to an older history. A
    /// copy that is there already, or that the user deleted, is not made again.
    static func keepBefore4(_ path: String, _ settings: AppSettings) throws {
        if let known = settings.before4SnapshotPath, known.isEmpty || FileManager.default.fileExists(atPath: known) { return }
        try keep(before4, of: path, settings)
    }

    /// Before a new version opens the history for the first time, it is kept
    /// the way the version before left it. A copy that could not be made is tried
    /// again at the next start.
    static func keepBeforeUpdate(_ path: String, _ settings: AppSettings, version: String? = nil) {
        let version = version ?? Review.version
        guard settings[.backedUpFor] != version else { return }
        guard settings.backupsEnabled, FileManager.default.fileExists(atPath: path) else { return settings[.backedUpFor] = version }
        for folder in [settings.backupFolder, Paths.defaultBackupDir] {
            let url = nextURL(versionPrefix + version + "-", in: folder)
            do {
                try Paths.ensureDirectory(folder)
                try Store.copy(of: path, to: url)
                return settings[.backedUpFor] = version
            } catch { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// In the backup folder, or else next to the history. Only a copy that was
    /// opened again and holds as much as the history counts.
    private static func keep(_ older: Older, of path: String, _ settings: AppSettings) throws {
        var problem: Error = SottoError.message("There is no folder for it.")
        for folder in [settings.backupFolder, Paths.defaultBackupDir] {
            let url = nextURL(older.prefix, in: folder)
            do {
                try Paths.ensureDirectory(folder)
                try Store.snapshot(of: path, to: url)
                try Store.checkCopy(url, of: path)
                settings[keyPath: older.path] = url.path
                return
            } catch {
                try? FileManager.default.removeItem(at: url)
                problem = error
            }
        }
        throw problem
    }

    /// An early build of 0.4 wrote to this history first, so there never was a copy.
    var hasNoCopyFromBefore4: Bool { settings.before4SnapshotPath == nil && store.copyProblem == nil && store.wasUsedBy4 }

    func snapshot(_ older: Older) -> URL? {
        guard let path = settings[keyPath: older.path], !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// The snapshot from before 0.3.0, while it is there.
    var olderSnapshot: URL? { snapshot(Self.before3) }

    static let voiceStays = "Forgets the voice here and in past meetings. Older backups still hold it, and so does a copy from before 3.0 or 4.0 until you delete it."

    /// What a dialog says about the copies of something being deleted.
    /// `date` is when it was made: the copies from before a new version may have it too.
    func staysInBackups(_ it: String, since date: Date) -> String {
        var text = "Older backups still hold \(it)."
        let having = Self.olderVersions.filter { older in
            let made = snapshot(older).flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
            return made.map { date < $0 } ?? false
        }.map(\.shown).sorted()
        if !having.isEmpty {
            text += " The \(having.count == 1 ? "copy" : "copies") from before \(having.joined(separator: " and ")) \(having.count == 1 ? "keeps" : "keep") \(it) until you delete \(having.count == 1 ? "that" : "them") under Settings, Privacy."
        }
        return text
    }

    func deleteOlderSnapshot() { deleteOlderSnapshot(Self.before3) }

    func deleteOlderSnapshot(_ older: Older) {
        if let url = snapshot(older) { try? FileManager.default.removeItem(at: url) }
        if snapshot(older) == nil { settings[keyPath: older.path] = "" }
    }

    /// Debounced: several dictations in a row produce one snapshot.
    func scheduleSoon() {
        guard settings.backupsEnabled, !AppModel.readsOnly else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.backUp()
        }
    }

    /// A name nothing has yet, so a failed copy never takes another one with it.
    private static func nextURL(_ prefix: String, in folder: URL) -> URL {
        var name = prefix + formatter.string(from: Date())
        var url = folder.appendingPathComponent(name + ".sqlite")
        var attempt = 1
        while FileManager.default.fileExists(atPath: url.path) {
            attempt += 1
            name = prefix + formatter.string(from: Date()) + "-\(attempt)"
            url = folder.appendingPathComponent(name + ".sqlite")
        }
        return url
    }

    /// A snapshot written off the main thread, from a connection of its own:
    /// the window and a dictation never wait for it. With the switch off, as in 3.0.
    @discardableResult
    func backUp() async -> URL? {
        guard settings.isOn(.quietBackups) else { return backupNow() }
        guard !isRunning else { return nil }
        isRunning = true
        defer { isRunning = false }
        let folder = settings.backupFolder
        let url = Self.nextURL(Self.prefix, in: folder)
        let (database, audio, wanted) = (store.databasePath, Paths.audioDir, finishedAudio())
        nonisolated(unsafe) let vault = store.vault
        let problem: String? = await Task.detached(priority: .utility) {
            do {
                try Paths.ensureDirectory(folder)
                Self.clearUnfinished(in: folder)
                try Store.copy(of: database, to: url)
                // Those from before this was noted down are read once too.
                Self.readThrough(folder, vault)
                Self.mirror(wanted, from: audio, to: folder.appendingPathComponent("audio", isDirectory: true))
                return nil
            } catch {
                try? FileManager.default.removeItem(at: url)
                return error.localizedDescription
            }
        }.value
        if problem == nil { prune(in: folder) }
        lastError = problem
        refresh()
        return problem == nil ? url : nil
    }

    @discardableResult
    func backupNow(prefix: String = BackupService.prefix) -> URL? {
        let folder = settings.backupFolder
        do {
            try Paths.ensureDirectory(folder)
            let url = Self.nextURL(prefix, in: folder)
            try Store.copy(of: store.databasePath, to: url)
            CopyState.find(url, store.vault).note(on: url)
            Self.mirror(finishedAudio(), from: Paths.audioDir, to: folder.appendingPathComponent("audio", isDirectory: true))
            // Not in the middle of a restore: the copy that was chosen could go, or get its other name.
            if prefix != Self.restorePrefix { prune(in: folder) }
            lastError = nil
            refresh()
            return url
        } catch {
            lastError = error.localizedDescription
            refresh()
            return nil
        }
    }

    nonisolated private static func clearUnfinished(in folder: URL) {
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where file.lastPathComponent.hasPrefix(Store.unfinished) && file.lastPathComponent.contains(".sqlite") {
            try? FileManager.default.removeItem(at: file)
        }
    }

    nonisolated private static func readThrough(_ folder: URL, _ vault: Vault) {
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "sqlite" && [prefix, dayPrefix].contains(where: file.lastPathComponent.hasPrefix) && CopyState.known(file) == nil {
            CopyState.find(file, vault).note(on: file)
        }
    }

    static let afterSnapshot = "Recorded after the backup you restored. Transcribe it again."

    /// Restores a snapshot after first saving the current state beside it.
    /// Returns how many recordings from after the snapshot were kept: the
    /// restored history does not know them, and the sweep would delete their
    /// sound. They come back as rows without text, to be transcribed again.
    @discardableResult
    func restore(_ snapshot: URL) throws -> Int {
        // It may have got its other name since it was chosen from the list.
        let snapshot = FileManager.default.fileExists(atPath: snapshot.path) ? snapshot : Self.dayURL(snapshot)
        guard !isBusy() else { throw SottoError.message("Something is still being recorded or written. Restore when it is done.") }
        _ = try store.validateSnapshot(snapshot)
        // What is about to be replaced is saved first, or nothing is replaced.
        guard backupNow(prefix: Self.restorePrefix) != nil else {
            throw SottoError.message("Nothing was restored, because the present history could not be saved first. \(lastError ?? "")".trimmingCharacters(in: .whitespaces))
        }
        let recorded = store.items.filter { item in
            item.audioFile.map { FileManager.default.fileExists(atPath: Paths.audioFile($0).path) } == true
        }
        try store.restore(from: snapshot)
        var kept = 0
        for item in recorded where store.item(item.id) == nil {
            store.adopt(item, error: Self.afterSnapshot)
            guard store.item(item.id) != nil, let file = item.audioFile else { continue }
            kept += 1
            // Kept for a while, counted from now: the sweep goes by this date, however old the recording is.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: Paths.audioFile(file).path)
        }
        // Recordings the restored history does not know are kept for a while, counted from now.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: Paths.meetingAudioDir.path)) ?? [] {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: Paths.meetingAudioFile(name).path)
        }
        refresh()
        return kept
    }

    func refresh() {
        let folder = settings.backupFolder
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        func listed(_ prefix: String) -> [Snapshot] {
            files
                .filter { $0.pathExtension == "sqlite" && $0.lastPathComponent.hasPrefix(prefix) }
                .compactMap { url in
                    let values = try? url.resourceValues(forKeys: Set(keys))
                    guard let date = values?.contentModificationDate else { return nil }
                    var before: String?
                    if prefix == Self.versionPrefix {
                        before = String(url.lastPathComponent.dropFirst(prefix.count).prefix { $0 != "-" })
                    }
                    return Snapshot(
                        url: url, date: date, bytes: values?.fileSize ?? 0, isBeforeRestore: prefix == Self.restorePrefix, before: before,
                        state: CopyState.known(url))
                }
                .sorted { $0.date > $1.date }
        }
        snapshots = (listed(Self.prefix) + listed(Self.dayPrefix)).sorted { $0.date > $1.date }
        replaced = listed(Self.restorePrefix)
        versions = listed(Self.versionPrefix)
    }

    nonisolated private static func dayURL(_ url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(dayPrefix + url.lastPathComponent.dropFirst(prefix.count))
    }

    private func prune(in folder: URL) {
        refresh()
        let ladder = BackupLadder(newest: settings.backupKeepCount)
        let (kept, byAge) = (ladder.kept(snapshots.map(\.asCopy)), ladder.byAge(snapshots.map(\.asCopy)))
        for index in snapshots.indices {
            let one = snapshots[index]
            guard kept.contains(index) else {
                try? FileManager.default.removeItem(at: one.url)
                continue
            }
            // Today's last one is not known before the day is over.
            guard byAge.contains(index), index >= ladder.newest || !Calendar.current.isDateInToday(one.date), one.url.lastPathComponent.hasPrefix(Self.prefix) else { continue }
            try? FileManager.default.moveItem(at: one.url, to: Self.dayURL(one.url))
        }
        for old in versions.dropFirst(BackupLadder.versions) { try? FileManager.default.removeItem(at: old.url) }
        // What a restore replaced goes when a snapshot of the same age would, and not in its first 30 days:
        // a backup is made after every dictation, and that is the one way back from a wrong restore.
        guard snapshots.count >= settings.backupKeepCount, var oldest = snapshots.prefix(settings.backupKeepCount).last?.date else { return }
        oldest = min(oldest, Date().addingTimeInterval(-Self.replacedStays))
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where url.pathExtension == "sqlite" && url.lastPathComponent.hasPrefix(Self.restorePrefix) {
            guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date < oldest else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Keeps the backup's audio folder identical to the live one, so retention
    /// deletions also remove the backed up copy.
    private func finishedAudio() -> Set<String> {
        Set(store.items.filter { $0.status.isFinished }.compactMap(\.audioFile))
    }

    nonisolated private static func mirror(_ finished: Set<String>, from source: URL, to destination: URL) {
        let fm = FileManager.default
        let live = Set((try? fm.contentsOfDirectory(atPath: source.path)) ?? [])
        let wanted = live.intersection(finished)
        if wanted.isEmpty && !fm.fileExists(atPath: destination.path) { return }
        try? Paths.ensureDirectory(destination)
        let existing = Set((try? fm.contentsOfDirectory(atPath: destination.path)) ?? [])
        for name in wanted.subtracting(existing) {
            try? fm.copyItem(at: source.appendingPathComponent(name), to: destination.appendingPathComponent(name))
        }
        for name in existing.subtracting(wanted) {
            try? fm.removeItem(at: destination.appendingPathComponent(name))
        }
    }

    /// Removes every snapshot and mirrored audio file Sotto wrote to the backup folder.
    func deleteAll() {
        let fm = FileManager.default
        let folder = settings.backupFolder
        Self.olderVersions.forEach { deleteOlderSnapshot($0) }
        for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let name = file.lastPathComponent
            if file.pathExtension == "sqlite", ([Self.prefix, Self.dayPrefix, Self.restorePrefix, Self.versionPrefix] + Self.olderVersions.map(\.prefix)).contains(where: name.hasPrefix) {
                try? fm.removeItem(at: file)
            }
        }
        try? fm.removeItem(at: folder.appendingPathComponent("audio", isDirectory: true))
        refresh()
    }
}

extension SettingKey where Value == String {
    /// The version whose first start had its copy made.
    static let backedUpFor = SettingKey("backups.version", "")
}

extension SettingKey where Value == Bool {
    /// The line about it on Home was read.
    static let knowsOfNoCopy = SettingKey("screens.knowsOfNoCopy", false)
}
