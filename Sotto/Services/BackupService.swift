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
        var id: URL { url }
    }

    @Published private(set) var snapshots: [Snapshot] = []
    @Published private(set) var lastError: String?

    private let store: Store
    private let settings: AppSettings
    private var pending: Task<Void, Never>?
    private var timer: Timer?

    nonisolated static let prefix = "sotto-"
    nonisolated static let restorePrefix = "pre-restore-"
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
            Task { @MainActor in self?.ensureFresh() }
        }
    }

    private func ensureFresh() {
        guard settings.backupsEnabled, !store.items.isEmpty else { return }
        if let last = lastBackup, Date().timeIntervalSince(last) < 24 * 3600 { return }
        backupNow()
    }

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
        for folder in [settings.backupFolder, Paths.defaultBackupDir] {
            let url = folder.appendingPathComponent(Self.olderPrefix + Self.formatter.string(from: Date()) + ".sqlite")
            do {
                try Paths.ensureDirectory(folder)
                try store.snapshot(to: url)
                settings.olderSnapshotPath = url.path
                return
            } catch {
                try? FileManager.default.removeItem(at: url)
                lastError = error.localizedDescription
            }
        }
    }

    /// The snapshot from before 0.3.0, while it is there.
    var olderSnapshot: URL? {
        guard let path = settings.olderSnapshotPath, !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    static let voiceStays = "Forgets the voice here and in past meetings. Existing backups keep it until they rotate out, and a copy from before 0.3.0 until you delete it."

    /// What a dialog says about the copies of something being deleted.
    /// `date` is when it was made: the copy from before 0.3.0 may have it too.
    func staysInBackups(_ it: String, since date: Date) -> String {
        var text = "Existing backups still contain \(it) until they rotate out."
        let made = olderSnapshot.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        if let made, date < made { text += " The copy from before 0.3.0 keeps \(it) until you delete that under Settings, Backups." }
        return text
    }

    func deleteOlderSnapshot() {
        if let url = olderSnapshot { try? FileManager.default.removeItem(at: url) }
        if olderSnapshot == nil { settings.olderSnapshotPath = "" }
    }

    /// Debounced: several dictations in a row produce one snapshot.
    func scheduleSoon() {
        guard settings.backupsEnabled else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled else { return }
            self?.backupNow()
        }
    }

    @discardableResult
    func backupNow(prefix: String = BackupService.prefix) -> URL? {
        let folder = settings.backupFolder
        do {
            try Paths.ensureDirectory(folder)
            var name = prefix + Self.formatter.string(from: Date())
            var url = folder.appendingPathComponent(name + ".sqlite")
            var attempt = 1
            while FileManager.default.fileExists(atPath: url.path) {
                attempt += 1
                name = prefix + Self.formatter.string(from: Date()) + "-\(attempt)"
                url = folder.appendingPathComponent(name + ".sqlite")
            }
            try store.snapshot(to: url)
            mirrorAudio(to: folder.appendingPathComponent("audio", isDirectory: true))
            prune(in: folder)
            lastError = nil
            refresh()
            return url
        } catch {
            lastError = error.localizedDescription
            refresh()
            return nil
        }
    }

    /// Restores a snapshot after first saving the current state beside it.
    func restore(_ snapshot: URL) throws {
        guard !isBusy() else { throw SottoError.message("Something is still being recorded or written. Restore when it is done.") }
        _ = try store.validateSnapshot(snapshot)
        backupNow(prefix: Self.restorePrefix)
        try store.restore(from: snapshot)
        // Recordings the restored history does not know are kept for a while, counted from now.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: Paths.meetingAudioDir.path)) ?? [] {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: Paths.meetingAudioFile(name).path)
        }
        refresh()
    }

    func refresh() {
        let folder = settings.backupFolder
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        snapshots = files
            .filter { $0.pathExtension == "sqlite" && $0.lastPathComponent.hasPrefix(Self.prefix) }
            .compactMap { url in
                let values = try? url.resourceValues(forKeys: Set(keys))
                guard let date = values?.contentModificationDate else { return nil }
                return Snapshot(url: url, date: date, bytes: values?.fileSize ?? 0)
            }
            .sorted { $0.date > $1.date }
    }

    private func prune(in folder: URL) {
        refresh()
        for old in snapshots.dropFirst(settings.backupKeepCount) {
            try? FileManager.default.removeItem(at: old.url)
        }
        // What a restore replaced goes when a snapshot of the same age would.
        guard snapshots.count >= settings.backupKeepCount, let oldest = snapshots.prefix(settings.backupKeepCount).last?.date else { return }
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where url.pathExtension == "sqlite" && url.lastPathComponent.hasPrefix(Self.restorePrefix) {
            guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date < oldest else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Keeps the backup's audio folder identical to the live one, so retention
    /// deletions also remove the backed up copy.
    private func mirrorAudio(to destination: URL) {
        let fm = FileManager.default
        let live = Set((try? fm.contentsOfDirectory(atPath: Paths.audioDir.path)) ?? [])
        let finished = Set(store.items.filter { $0.status.isFinished }.compactMap(\.audioFile))
        let wanted = live.intersection(finished)
        if wanted.isEmpty && !fm.fileExists(atPath: destination.path) { return }
        try? Paths.ensureDirectory(destination)
        let existing = Set((try? fm.contentsOfDirectory(atPath: destination.path)) ?? [])
        for name in wanted.subtracting(existing) {
            try? fm.copyItem(at: Paths.audioFile(name), to: destination.appendingPathComponent(name))
        }
        for name in existing.subtracting(wanted) {
            try? fm.removeItem(at: destination.appendingPathComponent(name))
        }
    }

    /// Removes every snapshot and mirrored audio file Sotto wrote to the backup folder.
    func deleteAll() {
        let fm = FileManager.default
        let folder = settings.backupFolder
        deleteOlderSnapshot()
        for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let name = file.lastPathComponent
            if file.pathExtension == "sqlite", [Self.prefix, Self.restorePrefix, Self.olderPrefix].contains(where: name.hasPrefix) {
                try? fm.removeItem(at: file)
            }
        }
        try? fm.removeItem(at: folder.appendingPathComponent("audio", isDirectory: true))
        refresh()
    }
}
