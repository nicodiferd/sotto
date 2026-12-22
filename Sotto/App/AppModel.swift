import AppKit
import Combine
import CryptoKit
import FluidAudio
import Foundation

/// Builds and holds the app's long-lived objects.
@MainActor
final class AppModel: ObservableObject {
    static let isSelfTest = !Practice.isOn && CommandLine.arguments.contains("--selftest")
    static let shared = AppModel()

    let settings = AppSettings.shared
    let models = ModelStatus()
    let permissions = Permissions()
    let transcriber = Transcriber()
    let cleaner = Cleaner()
    let voices = SpeakerSeparator()
    let vault: Vault
    let store: Store
    let backups: BackupService
    let controller: DictationController
    let meetings: MeetingController
    let watcher: MeetingWatcher
    let asker: AskController
    private var modifierHotkey: ModifierHotkey?
    private var vocabularyWatch: AnyCancellable?
    private var cleanupWatch: AnyCancellable?

    private init() {
        // FluidAudio logs transcripts and replacements at debug and info level.
        // Sotto never logs what was said, so only warnings and errors get through.
        AppLogger.minimumLevel = .warning
        do {
            if AppModel.isSelfTest {
                // The self test runs on a throwaway folder and key. It never
                // reads the Keychain or the real history.
                let root = FileManager.default.temporaryDirectory
                    .appendingPathComponent("sotto-selftest-\(UUID().uuidString)", isDirectory: true)
                Paths.overrideRoot = root
                vault = Vault(key: SymmetricKey(size: .bits256))
            } else if Practice.isOn {
                Paths.overrideRoot = Practice.makeRoot()
                vault = Vault(key: SymmetricKey(size: .bits256))
            } else {
                vault = try Vault.fromKeychain()
            }
            try Paths.ensure()
            store = try Store(vault: vault, url: Paths.database)
        } catch {
            AppModel.fail(error)
        }
        backups = BackupService(store: store, settings: settings)
        controller = DictationController(
            store: store, vault: vault, settings: settings, models: models, transcriber: transcriber,
            cleaner: cleaner, backups: backups, permissions: permissions, voices: voices)
        meetings = MeetingController(
            store: store, vault: vault, settings: settings, models: models, transcriber: transcriber,
            cleaner: cleaner, backups: backups, permissions: permissions, voices: voices)
        backups.isBusy = { [weak controller, weak meetings] in controller?.phase.isBusy == true || meetings?.isBusy == true }
        meetings.isDictating = { [weak controller] in controller?.phase.isBusy ?? false }
        watcher = MeetingWatcher(meetings: meetings, dictation: controller, settings: settings)
        asker = AskController(store: store, models: models, settings: settings, model: cleaner, dictation: controller)
    }

    private static func fail(_ error: Error) -> Never {
        if !isSelfTest {
            let alert = NSAlert()
            alert.messageText = "Sotto could not open its encrypted history"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        } else {
            print("SELFTEST FAIL startup: \(error.localizedDescription)")
        }
        exit(1)
    }

    /// Called once at launch in normal (not self test) mode.
    func boot() {
        // None of the below: it listens for keys, calls and the calendar.
        guard !Practice.isOn else { return Practice.start(self) }
        backups.keepOlderHistory()
        Hotkeys.register(controller: controller)
        modifierHotkey = ModifierHotkey(controller: controller, settings: settings, permissions: permissions)
        permissions.startWatching()
        watcher.start()
        backups.start()
        Task.detached(priority: .utility) { English.warmUp() }
        controller.sweepAudio()
        meetings.sweepAudio()
        // The polish model loads first when it is wanted, so a meeting
        // recovered after a crash still gets its notes.
        let polish = Task {
            if settings.cleanupEnabled, settings.isPolishModelDownloaded(settings.polishModelID) {
                await loadPolishModel()
            }
        }
        Task {
            await loadSpeechModel()
            await controller.recoverUnfinished()
            await syncVocabulary()
            await polish.value
            await recoverMeetings()
        }
        // Turning cleanup on or off, from Settings or the menu bar, loads or frees its model.
        cleanupWatch = settings.$cleanupEnabled.dropFirst().removeDuplicates()
            .sink { [weak self] enabled in
                Task {
                    guard let self else { return }
                    if !enabled {
                        await self.unloadPolishModel()
                    } else if self.settings.isPolishModelDownloaded(self.settings.polishModelID) {
                        await self.loadPolishModel()
                    }
                }
            }
        // Dictionary edits and the boost setting reach the speech model shortly after they happen.
        vocabularyWatch = store.$terms.map { _ in () }
            .merge(with: settings.$vocabularyBoost.map { _ in () })
            .dropFirst(2)
            .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
            .sink { [weak self] in
                Task { await self?.syncVocabulary() }
            }
    }

    /// A meeting to finish, and no speech model to do it with.
    private var isRecoveryWaiting = false

    /// Finishes meetings a crash cut short. Without the speech model every
    /// line would fail, so they wait until it is there.
    func recoverMeetings() async {
        isRecoveryWaiting = models.speech != .ready
        guard !isRecoveryWaiting else { return }
        await meetings.recoverUnfinished()
    }

    // MARK: Models

    func loadSpeechModel() async {
        guard !Practice.isOn, !models.speech.isBusy, models.speech != .ready else { return }
        models.speech = Transcriber.isDownloaded ? .loading : .downloading(0)
        let status = models
        do {
            try await transcriber.prepare { fraction in
                Task { @MainActor in
                    if case .downloading = status.speech, fraction < 1 { status.speech = .downloading(fraction) }
                }
            }
            models.speech = .ready
            if isRecoveryWaiting { Task { await recoverMeetings() } }
        } catch {
            models.speech = .failed(error.localizedDescription)
        }
    }

    /// Downloads (first time) and loads the cleanup model chosen in Settings.
    func loadPolishModel() async {
        guard !models.polish.isBusy else { return }
        let id = settings.polishModelID
        let known = settings.isPolishModelDownloaded(id)
        models.polish = known ? .loading : .downloading(0)
        let status = models
        do {
            try await cleaner.prepare(modelID: id) { fraction in
                Task { @MainActor in
                    if case .downloading = status.polish, fraction < 1 { status.polish = .downloading(fraction) }
                }
            }
            settings.markPolishModelDownloaded(id)
            models.polish = .ready
            Task { await meetings.refreshStaleNotes() }
        } catch {
            models.polish = .failed(error.localizedDescription)
        }
    }

    func unloadPolishModel() async {
        await cleaner.unload()
        models.polish = .notDownloaded
    }

    /// Downloads (first time, about 100 MB) and loads the model that listens
    /// for dictionary words, then hands it the dictionary.
    func loadBoostModel() async {
        guard !Practice.isOn, !models.boost.isBusy else { return }
        if models.boost != .ready {
            models.boost = Transcriber.isBoostModelDownloaded ? .loading : .downloading(0)
            let status = models
            do {
                try await transcriber.prepareBoosting { fraction in
                    Task { @MainActor in
                        if case .downloading = status.boost, fraction < 1 { status.boost = .downloading(fraction) }
                    }
                }
                models.boost = .ready
            } catch {
                models.boost = .failed(error.localizedDescription)
                return
            }
        }
        await applyVocabulary()
    }

    /// Brings the speech model in line with the dictionary and the boost
    /// setting. The helper model is fetched the first time there is something
    /// to listen for; a failed download waits for Retry instead of looping.
    func syncVocabulary() async {
        guard !Practice.isOn else { return }
        let wanted = settings.vocabularyBoost && store.terms.contains(where: \.enabled)
        guard wanted else {
            await transcriber.unloadBoosting()
            models.boostedTerms = 0
            if models.boost == .ready { models.boost = .notDownloaded }
            return
        }
        switch models.boost {
        case .ready: await applyVocabulary()
        case .notDownloaded: await loadBoostModel()
        default: break
        }
    }

    private func applyVocabulary() async {
        // The speech model listens for a limited number of words, so the ones
        // the user chose or corrected come first, and word pack entries last.
        func rank(_ term: VocabularyTerm) -> Int {
            if !term.pack.isEmpty { return 3 }
            switch term.source {
            case .manual, .corrections: return 0
            case .wisprFlow, .sotto: return 1
            default: return 2
            }
        }
        let enabled = store.terms.filter(\.enabled).enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        let terms = settings.vocabularyBoost ? enabled : []
        do {
            models.boostedTerms = try await transcriber.setVocabulary(terms)
        } catch {
            models.boostedTerms = 0
            models.boost = .failed(error.localizedDescription)
        }
    }

    // MARK: Destructive

    /// Removes the history, all audio, all backups, the settings and the Keychain key, then quits.
    /// Markdown copies stay: the dialog says where.
    func deleteEverything() {
        store.deleteAll()
        backups.deleteAll()
        try? FileManager.default.removeItem(at: Paths.root)
        Vault.deleteKeychainKey()
        settings.deleteAll()
        NSApp.terminate(nil)
    }
}
