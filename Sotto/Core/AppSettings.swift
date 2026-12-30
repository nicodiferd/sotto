import Foundation

/// User preferences. Nothing secret is stored here: the encryption key lives
/// in the Keychain and transcripts live in the encrypted database.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    enum AudioRetention: String, CaseIterable, Identifiable {
        case untilTranscribed, thirtyDays, forever
        var id: String { rawValue }
        var title: String {
            switch self {
            case .untilTranscribed: return "Delete once the text is saved"
            case .thirtyDays: return "Keep for 30 days"
            case .forever: return "Keep forever"
            }
        }
    }

    /// How long meeting audio is kept. Follows the dictation setting unless chosen here.
    enum MeetingAudioRetention: String, CaseIterable, Identifiable {
        case sameAsDictations, untilTranscribed, thirtyDays, forever
        var id: String { rawValue }
        var title: String {
            switch self {
            case .sameAsDictations: return "Same as dictations"
            case .untilTranscribed: return AudioRetention.untilTranscribed.title
            case .thirtyDays: return AudioRetention.thirtyDays.title
            case .forever: return AudioRetention.forever.title
            }
        }
    }

    /// How much the cleanup model may change.
    enum CleanupStyle: String, CaseIterable, Identifiable, Sendable {
        case tidy, rewrite
        var id: String { rawValue }
        var title: String {
            switch self {
            case .tidy: return "Tidy"
            case .rewrite: return "Rewrite"
            }
        }
        var summary: String {
            switch self {
            case .tidy: return "Fixes punctuation, grammar and filler words. Your wording stays."
            case .rewrite: return "Also untangles sentences you tripped over. Same meaning, your tone."
            }
        }
    }

    struct PolishModel: Identifiable, Hashable {
        let id: String
        let title: String
        /// 3 out of "(about 3 GB)".
        var gigabytes: Double? { title.range(of: #"[0-9.]+(?= GB)"#, options: .regularExpression).flatMap { Double(title[$0]) } }
    }

    static let polishModels = [
        PolishModel(id: "mlx-community/Qwen3.5-4B-MLX-4bit", title: "Qwen3.5 4B, best quality (about 3 GB)"),
        PolishModel(id: "mlx-community/Qwen3.5-2B-MLX-4bit", title: "Qwen3.5 2B, faster (about 1.6 GB)"),
        // Clearly better at rewrites and word packs, a little slower, and it
        // holds about 20 GB of memory while loaded.
        PolishModel(
            id: "mlx-community/Qwen3.6-35B-A3B-4bit",
            title: "Qwen3.6 35B, sharpest (about 20 GB, for Macs with 48 GB of memory or more)"),
    ]

    /// The self test keeps its own settings, so a test run never changes the
    /// user's. Each process has its own, so that several can run at once.
    static let selfTestSuite = "app.sotto.selftest.\(ProcessInfo.processInfo.processIdentifier)"

    /// What `settings[key]` has read or written so far (see `SettingKey.swift`).
    var values: [String: Any] = [:]
    /// Told after a `SettingKey` was written, with the name it is stored under.
    var onChange: ((String) -> Void)?

    let defaults: UserDefaults = {
        if Practice.isOn {
            // The copy's own preferences, new on every launch.
            UserDefaults.standard.removePersistentDomain(forName: Practice.bundleID)
            return .standard
        }
        guard CommandLine.arguments.contains("--selftest"), let scratch = UserDefaults(suiteName: selfTestSuite)
        else { return .standard }
        scratch.removePersistentDomain(forName: selfTestSuite)
        removeOldSuites()
        return scratch
    }()

    /// The microphone to record from, by Core Audio device uid. Empty means the system default.
    @Published var microphoneUID: String { didSet { defaults.set(microphoneUID, forKey: "microphoneUID") } }
    /// Left Control + Left Option as a dictation trigger, alongside any custom shortcut.
    @Published var modifierChordEnabled: Bool {
        didSet { defaults.set(modifierChordEnabled, forKey: "modifierChordEnabled") }
    }
    @Published var playSounds: Bool { didSet { defaults.set(playSounds, forKey: "playSounds") } }
    @Published var autoPaste: Bool { didSet { defaults.set(autoPaste, forKey: "autoPaste") } }
    @Published var cleanupEnabled: Bool { didSet { defaults.set(cleanupEnabled, forKey: "cleanupEnabled") } }
    @Published var cleanupStyle: CleanupStyle {
        didSet { defaults.set(cleanupStyle.rawValue, forKey: "cleanupStyle") }
    }
    @Published var polishModelID: String { didSet { defaults.set(polishModelID, forKey: "polishModelID") } }
    @Published var audioRetention: AudioRetention {
        didSet { defaults.set(audioRetention.rawValue, forKey: "audioRetention") }
    }
    @Published var meetingAudioRetention: MeetingAudioRetention {
        didSet { defaults.set(meetingAudioRetention.rawValue, forKey: "meetingAudioRetention") }
    }
    /// Learn what the owner sounds like from their dictations, so meetings know which voice is theirs.
    @Published var learnOwnVoice: Bool { didSet { defaults.set(learnOwnVoice, forKey: "learnOwnVoice") } }
    /// Name voices while a meeting is still running, not only after it.
    @Published var liveNames: Bool { didSet { defaults.set(liveNames, forKey: "liveNames") } }
    @Published var backupsEnabled: Bool { didSet { defaults.set(backupsEnabled, forKey: "backupsEnabled") } }
    @Published var backupFolderPath: String { didSet { defaults.set(backupFolderPath, forKey: "backupFolderPath") } }
    @Published var backupKeepCount: Int { didSet { defaults.set(backupKeepCount, forKey: "backupKeepCount") } }
    /// Where the copy of the history from before 0.3.0 is. Empty when there was
    /// nothing to keep or it was deleted, nil until that was looked at.
    @Published var olderSnapshotPath: String? { didSet { defaults.set(olderSnapshotPath, forKey: "olderSnapshotPath") } }
    /// The same for the copy from before 0.4.0.
    @Published var before4SnapshotPath: String? { didSet { defaults.set(before4SnapshotPath, forKey: "before4SnapshotPath") } }
    @Published var hasLaunchedBefore: Bool { didSet { defaults.set(hasLaunchedBefore, forKey: "hasLaunchedBefore") } }
    /// Pause Spotify and Apple Music while the microphone is open.
    @Published var pauseMediaWhileDictating: Bool {
        didSet { defaults.set(pauseMediaWhileDictating, forKey: "pauseMediaWhileDictating") }
    }
    /// Listen for dictionary words during transcription (needs the 100 MB helper model).
    @Published var vocabularyBoost: Bool { didSet { defaults.set(vocabularyBoost, forKey: "vocabularyBoost") } }
    /// Folder whose project names "Learn from my data" reads. Empty means ~/Developer.
    @Published var projectsFolderPath: String {
        didSet { defaults.set(projectsFolderPath, forKey: "projectsFolderPath") }
    }

    /// Folder that every finished meeting is also saved to as Markdown. Empty means off.
    @Published var meetingExportFolderPath: String {
        didSet { defaults.set(meetingExportFolderPath, forKey: "meetingExportFolderPath") }
    }

    /// Offer to record when a call app starts using the microphone.
    @Published var meetingPromptEnabled: Bool {
        didSet { defaults.set(meetingPromptEnabled, forKey: "meetingPromptEnabled") }
    }
    /// Call apps the user said never to offer for.
    @Published var meetingPromptMutedApps: [String] {
        didSet { defaults.set(meetingPromptMutedApps, forKey: "meetingPromptMutedApps") }
    }
    /// Read the calendar for a meeting's title and attendees, and offer a minute before it starts.
    @Published var meetingCalendarEnabled: Bool {
        didSet { defaults.set(meetingCalendarEnabled, forKey: "meetingCalendarEnabled") }
    }

    /// Remove the call's sound from the microphone during a meeting, for calls on speakers.
    @Published var meetingEchoCancellation: Bool {
        didSet { defaults.set(meetingEchoCancellation, forKey: "meetingEchoCancellation") }
    }

    /// What meeting notes call the user. The transcript itself says "Me".
    @Published var meetingName: String { didSet { defaults.set(meetingName, forKey: "meetingName") } }

    private init() {
        defaults.register(defaults: [
            "modifierChordEnabled": true,
            "playSounds": true,
            "autoPaste": true,
            "cleanupEnabled": true,
            "backupsEnabled": true,
            "backupKeepCount": 30,
            "pauseMediaWhileDictating": true,
            "vocabularyBoost": true,
            "meetingEchoCancellation": true,
            "meetingPromptEnabled": true,
            "learnOwnVoice": true,
            "liveNames": true,
        ])
        microphoneUID = defaults.string(forKey: "microphoneUID") ?? ""
        modifierChordEnabled = defaults.bool(forKey: "modifierChordEnabled")
        playSounds = defaults.bool(forKey: "playSounds")
        autoPaste = defaults.bool(forKey: "autoPaste")
        cleanupEnabled = defaults.bool(forKey: "cleanupEnabled")
        cleanupStyle = CleanupStyle(rawValue: defaults.string(forKey: "cleanupStyle") ?? "") ?? .tidy
        polishModelID = defaults.string(forKey: "polishModelID") ?? AppSettings.polishModels[0].id
        audioRetention = AudioRetention(rawValue: defaults.string(forKey: "audioRetention") ?? "") ?? .untilTranscribed
        meetingAudioRetention =
            MeetingAudioRetention(rawValue: defaults.string(forKey: "meetingAudioRetention") ?? "") ?? .sameAsDictations
        learnOwnVoice = defaults.bool(forKey: "learnOwnVoice")
        liveNames = defaults.bool(forKey: "liveNames")
        backupsEnabled = defaults.bool(forKey: "backupsEnabled")
        backupFolderPath = defaults.string(forKey: "backupFolderPath") ?? ""
        backupKeepCount = max(1, defaults.integer(forKey: "backupKeepCount"))
        olderSnapshotPath = defaults.string(forKey: "olderSnapshotPath")
        before4SnapshotPath = defaults.string(forKey: "before4SnapshotPath")
        hasLaunchedBefore = defaults.bool(forKey: "hasLaunchedBefore")
        pauseMediaWhileDictating = defaults.bool(forKey: "pauseMediaWhileDictating")
        vocabularyBoost = defaults.bool(forKey: "vocabularyBoost")
        projectsFolderPath = defaults.string(forKey: "projectsFolderPath") ?? ""
        meetingExportFolderPath = defaults.string(forKey: "meetingExportFolderPath") ?? ""
        meetingEchoCancellation = defaults.bool(forKey: "meetingEchoCancellation")
        meetingPromptEnabled = defaults.bool(forKey: "meetingPromptEnabled")
        meetingPromptMutedApps = defaults.stringArray(forKey: "meetingPromptMutedApps") ?? []
        meetingCalendarEnabled = defaults.bool(forKey: "meetingCalendarEnabled")
        meetingName = defaults.string(forKey: "meetingName")
            ?? NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
    }

    /// Forgets every preference, names and folders included. Only for Delete
    /// Everything, which quits right after: what is in memory stays as it is.
    func deleteAll() {
        let domain: String? = Practice.isOn ? Practice.bundleID : AppModel.isSelfTest ? Self.selfTestSuite : Bundle.main.bundleIdentifier
        if let domain { defaults.removePersistentDomain(forName: domain) }
    }

    func removeSelfTestSuite() {
        guard AppModel.isSelfTest else { return }
        defaults.removePersistentDomain(forName: Self.selfTestSuite)
        CFPreferencesAppSynchronize(Self.selfTestSuite as CFString)
    }

    /// macOS leaves an empty file behind for each suite, some time after the
    /// process ended. The next self test clears away those of processes that are gone.
    private static func removeOldSuites() {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let parts = name.split(separator: ".")
            guard name.hasPrefix("app.sotto.selftest."), parts.count == 5, let pid = pid_t(parts[3]), kill(pid, 0) != 0, errno == ESRCH
            else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// The retention that applies to meeting audio.
    var meetingAudio: AudioRetention {
        switch meetingAudioRetention {
        case .sameAsDictations: return audioRetention
        case .untilTranscribed: return .untilTranscribed
        case .thirtyDays: return .thirtyDays
        case .forever: return .forever
        }
    }

    var projectsFolder: URL {
        if Practice.isOn { return Paths.root.appendingPathComponent("projects", isDirectory: true) }
        if !projectsFolderPath.isEmpty { return URL(fileURLWithPath: projectsFolderPath, isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Developer", isDirectory: true)
    }

    var backupFolder: URL {
        // The copy's backups never land among, or replace, the user's.
        Practice.isOn || backupFolderPath.isEmpty ? Paths.defaultBackupDir : URL(fileURLWithPath: backupFolderPath, isDirectory: true)
    }

    /// Remembers that a polish model finished downloading, so later launches
    /// can load it without asking.
    func isPolishModelDownloaded(_ id: String) -> Bool {
        (defaults.stringArray(forKey: "downloadedPolishModels") ?? []).contains(id)
    }

    func markPolishModelDownloaded(_ id: String) {
        var list = defaults.stringArray(forKey: "downloadedPolishModels") ?? []
        if !list.contains(id) {
            list.append(id)
            defaults.set(list, forKey: "downloadedPolishModels")
        }
    }
}
