import AppKit
import Combine
import CryptoKit
import FluidAudio
import Foundation
import Network

/// Builds and holds the app's long-lived objects.
@MainActor
final class AppModel: ObservableObject {
    static let isSelfTest = !Practice.isOn && CommandLine.arguments.contains("--selftest")
    /// A command that only looks (`--verdicts`, `--trials`, `--replay`, `--meetings`). Nothing that writes
    /// by itself may start: notes, backups, a trial. Asked where such work begins.
    static var readsOnly = !Practice.isOn && !isSelfTest && (ScreensCommand.isRequested || MeetingCommand.isRequested)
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
    let captions: CaptionsController
    /// Made at launch. The self test makes its own.
    var captionsWindow: CaptionsWindow?
    let asker: AskController
    let personal: PersonalModel
    let todos: TodoList
    var personalSwitches: [Bool] = []
    let trials: Trials
    let choices: BlindChoices
    var modifierHotkey: ModifierHotkey?
    /// Since when another Sotto is open too.
    var asideSince = Date()
    private var attendance: Attendance?
    private var vocabularyWatch: AnyCancellable?
    private var hearingWatch: AnyCancellable?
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
            if !AppModel.isSelfTest, !Practice.isOn, !AppModel.readsOnly { BackupService.keepBeforeUpdate(Paths.database.path, settings) }
            store = try Store(vault: vault, url: Paths.database) { [settings] in try BackupService.keepBefore4($0, settings) }
        } catch {
            AppModel.fail(error)
        }
        // A history that began with 0.4 has nothing from before to keep a copy of.
        if settings.before4SnapshotPath == nil, store.copyProblem == nil, !store.wasUsedBy4 { settings.before4SnapshotPath = "" }
        backups = BackupService(store: store, settings: settings)
        controller = DictationController(
            store: store, vault: vault, settings: settings, models: models, transcriber: transcriber,
            cleaner: cleaner, backups: backups, permissions: permissions, voices: voices)
        controller.onFinishedSentences = { [settings, models, store, cleaner] id, text, context in
            CleanupStep.workAhead(id, text, context, settings, models, store, cleaner)
        }
        meetings = MeetingController(
            store: store, vault: vault, settings: settings, models: models, transcriber: transcriber,
            cleaner: cleaner, backups: backups, permissions: permissions, voices: voices)
        Theme.isStrong = settings.isOn(.strongColors)
        trials = Trials(store: store, settings: settings)
        controller.trials = trials
        choices = BlindChoices(store: store, settings: settings, controller: controller)
        backups.isBusy = { [weak controller, weak meetings] in controller?.isBusy == true || controller?.isRecovering == true || meetings?.isBusy == true }
        meetings.isDictating = { [weak controller] in controller?.isBusy ?? false }
        settings.reset(.oldMeetingKinds)
        captions = CaptionsController(store: store, settings: settings, meetings: meetings, transcriber: transcriber) { [models] in models.speech == .ready }
        meetings.captions = captions
        captions.modelTrouble = { [models] in
            if case .failed(let why) = models.speech { return ModelTrouble.onHome(why, .speech) } else { return nil }
        }
        captions.isHearingDictation = { [weak controller] in controller?.phase == .transcribing }
        controller.onRecorded = { [weak meetings, weak captions] in
            meetings?.dictation($0)
            captions?.dictation($0)
        }
        meetings.dictationRunning = { [weak controller] in controller?.recordingStarted }
        watcher = MeetingWatcher(meetings: meetings, dictation: controller, settings: settings)
        meetings.isOnCall = { [weak watcher] in watcher?.isCalling ?? false }
        asker = AskController(store: store, models: models, settings: settings, model: cleaner, dictation: controller)
        todos = TodoList(store: store, settings: settings)
        todos.onDecision = { [weak meetings] ids in ids.forEach { meetings?.refreshExport($0) } }
        store.onTick = { [weak meetings] in meetings?.refreshExport($0) }
        asker.doubts = { [weak todos] in await todos?.doubtsNow() ?? [:] }
        personal = PersonalModel(store: store, settings: settings, controller: controller) { [weak controller, weak meetings] in
            OnlyOne.isAside || controller?.isBusy == true || meetings?.isBusy == true
        }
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
        guard !Practice.isOn else {
            captionsWindow = CaptionsWindow(captions: captions, settings: settings)
            Practice.start(self)
            todos.start()
            return startPersonal()
        }
        startPersonal()
        settings.mendNotesModel()
        todos.start()
        backups.keepOlderHistory()
        Hotkeys.register(controller: controller)
        modifierHotkey = ModifierHotkey(controller: controller, settings: settings, permissions: permissions)
        permissions.startWatching()
        OwnPaste.start()
        attendance = Attendance(controller, captions)
        captionsWindow = CaptionsWindow(captions: captions, settings: settings)
        captions.startWithSotto()
        // Known before the window opens, so that Return in History works the first time.
        AppBefore.start()
        watcher.start()
        backups.start()
        trials.endUnasked()
        choices.forgetGone()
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
        triesSpeechModelAgain = true
        Task {
            await loadSpeechModel()
            await recoverDictations()
            await syncVocabulary()
            // Downloads the better model the first time, while the present one works.
            // One that just failed to start is not tried again right away.
            if speechModelFailedAt == nil { Task { await changeSpeechModel() } }
            watchForSpeechModel()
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
        // The hearing switches take effect without a restart.
        hearingWatch = settings.objectWillChange.debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .map { [settings] _ in [settings.isOn(.ultraModel), settings.isOn(.names)] }
            .prepend([settings.isOn(.ultraModel), settings.isOn(.names)])
            .removeDuplicates().dropFirst()
            .sink { [weak self] _ in
                Task {
                    await self?.changeSpeechModel()
                    await self?.syncVocabulary()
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

    /// The same for dictations, which wait for the speech model too.
    private var areDictationsWaiting = false

    func recoverDictations() async {
        areDictationsWaiting = models.speech != .ready
        await controller.recoverUnfinished()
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

    /// Which speech models are on this Mac, and how one is loaded. The self test has its own.
    var speechModels = (
        isThere: { (model: Transcriber.Model) in model.isDownloaded },
        use: nil as ((Transcriber.Model, @escaping @Sendable (Double) -> Void) async throws -> Void)?)

    private func use(_ speech: Transcriber.Model, _ progress: @escaping @Sendable (Double) -> Void) async throws {
        if let use = speechModels.use { return try await use(speech, progress) }
        try await transcriber.use(speech, progress: progress)
    }

    private var wantedSpeechModel: Transcriber.Model { settings.isOn(.ultraModel) ? .ultra : .v3 }

    func loadSpeechModel() async {
        guard !Practice.isOn, !models.speech.isBusy, models.speech != .ready else { return }
        let wanted = wantedSpeechModel
        // Start with whatever is there, so nobody waits for a download who does
        // not have to. When that one does not start, the other one has to do.
        let there = Transcriber.Model.allCases.filter(speechModels.isThere).sorted { $0 == wanted && $1 != wanted }
        let status = models
        var problem: (model: Transcriber.Model, text: String)?
        for next in there.isEmpty ? [wanted] : there {
            models.speech = speechModels.isThere(next) ? .loading : .downloading(0)
            do {
                if !speechModels.isThere(next) { try ModelTrouble.checkRoom(for: .speech, size: Transcriber.Model.size) }
                try await use(next) { fraction in
                    Task { @MainActor in
                        if case .downloading = status.speech, fraction < 1 { status.speech = .downloading(fraction) }
                    }
                }
            } catch {
                if problem == nil { problem = (next, ModelTrouble.sentence(error, .speech)) }
                continue
            }
            models.speech = .ready
            models.speechName = next.title
            if let problem, problem.model == wanted {
                speechModelFailed(problem.text)
            }
            speechTries = 0
            if areDictationsWaiting || isRecoveryWaiting || controller.isWaitingForModel {
                let meetings = isRecoveryWaiting
                Task {
                    if areDictationsWaiting || controller.isWaitingForModel { await recoverDictations() }
                    if meetings { await recoverMeetings() }
                }
            }
            return
        }
        models.speech = .failed(problem?.text ?? "The speech model could not be loaded.")
        trySpeechModelAgain()
    }

    /// Without any speech model Sotto can do nothing: a download that broke is
    /// tried again by itself, soon at first and then every quarter of an hour.
    private func trySpeechModelAgain() {
        guard triesSpeechModelAgain else { return }
        let wait = Self.speechWaits[min(speechTries, Self.speechWaits.count - 1)]
        speechTries += 1
        speechAgain?.cancel()
        speechAgain = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
            guard let self, !Task.isCancelled, case .failed = self.models.speech else { return }
            await self.loadSpeechModel()
        }
    }
    static var speechWaits: [Double] = [15, 60, 300, 900]
    /// Off for commands and in the self test, which says when.
    var triesSpeechModelAgain = false
    private var speechTries = 0
    private var speechAgain: Task<Void, Never>?

    /// When the wanted speech model last failed, so that it is not tried all the time.
    private var speechModelFailedAt: Date?

    private func speechModelFailed(_ text: String) {
        models.nextSpeech = .failed(text)
        speechModelFailedAt = Date()
    }

    /// Goes over to the speech model the switch asks for, while the one in use
    /// keeps working. When that fails, for example without a network, the
    /// present one stays. Settings says so, and it is tried again later.
    func changeSpeechModel() async {
        let wanted = wantedSpeechModel
        guard !Practice.isOn, models.speech == .ready, !models.nextSpeech.isBusy else { return }
        guard models.speechName != wanted.title else {
            // The one that failed is not wanted any more.
            models.nextSpeech = .notDownloaded
            return
        }
        models.nextSpeech = speechModels.isThere(wanted) ? .loading : .downloading(0)
        let status = models
        do {
            if !speechModels.isThere(wanted) { try ModelTrouble.checkRoom(for: .speech, size: Transcriber.Model.size) }
            try await use(wanted) { fraction in
                Task { @MainActor in
                    if case .downloading = status.nextSpeech, fraction < 1 { status.nextSpeech = .downloading(fraction) }
                }
            }
            models.speechName = wanted.title
            models.nextSpeech = .notDownloaded
            speechModelFailedAt = nil
        } catch {
            speechModelFailed(ModelTrouble.sentence(error, .speech))
        }
        // Switched back in the meantime.
        if wantedSpeechModel != wanted { await changeSpeechModel() }
    }

    /// Tries the better model again: once a day, and when the network is back
    /// (`isOnlineAgain`), but not more than every ten minutes.
    func retrySpeechModel(isOnlineAgain: Bool, now: Date = Date()) async {
        // There is none at all, and the network is back.
        if isOnlineAgain, triesSpeechModelAgain, case .failed = models.speech { return await loadSpeechModel() }
        guard case .failed = models.nextSpeech, let failed = speechModelFailedAt, !controller.isBusy, !meetings.isBusy,
            now.timeIntervalSince(failed) >= (isOnlineAgain ? 600 : 86_400)
        else { return }
        await changeSpeechModel()
    }

    private var speechRetry: (timer: Timer, network: NWPathMonitor)?

    /// Only listens to macOS: nothing is sent.
    private func watchForSpeechModel() {
        let timer = Timer.scheduledTimer(withTimeInterval: 1_800, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.retrySpeechModel(isOnlineAgain: false) }
        }
        let network = NWPathMonitor()
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in await self?.retrySpeechModel(isOnlineAgain: true) }
        }
        network.start(queue: .global(qos: .utility))
        speechRetry = (timer, network)
    }

    /// Downloads (first time) and loads the cleanup model chosen in Settings.
    func loadPolishModel() async {
        guard !models.polish.isBusy else { return }
        let id = settings.polishModelID
        let known = settings.isPolishModelDownloaded(id)
        models.polish = known ? .loading : .downloading(0)
        let status = models
        do {
            if !known, !NotesModel.isOnDisk(id) { try ModelTrouble.checkRoom(for: .cleanup, size: AppSettings.polishModels.first { $0.id == id }?.gigabytes ?? 3) }
            try await cleaner.prepare(modelID: id) { fraction in
                Task { @MainActor in
                    if case .downloading = status.polish, fraction < 1 { status.polish = .downloading(fraction) }
                }
            }
            settings.markPolishModelDownloaded(id)
            models.polish = .ready
            CleanupStep.getReady(settings, models, cleaner)
            if !AppModel.readsOnly { Task { await meetings.refreshStaleNotes() } }
        } catch {
            models.polish = .failed(ModelTrouble.sentence(error, .cleanup))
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
        let hasWords = store.terms.contains(where: \.enabled) || personal.projects.words?.listen.isEmpty == false
        let wanted = settings.vocabularyBoost && hasWords
        // 4.0 compares words by itself; the second model is only for 3.0's way.
        if wanted, settings.isOn(.names) {
            await transcriber.unloadBoosting()
            models.boostedTerms = listeningPlan().terms.count
            models.boost = .ready
            return
        }
        guard wanted else {
            await transcriber.unloadBoosting()
            models.boostedTerms = 0
            if models.boost == .ready { models.boost = .notDownloaded }
            return
        }
        // Back from 4.0's way: "ready" was true without the second model.
        if models.boost == .ready, !(await transcriber.hasBoostModel) { models.boost = .notDownloaded }
        switch models.boost {
        case .ready: await applyVocabulary()
        case .notDownloaded: await loadBoostModel()
        default: break
        }
    }

    private func applyVocabulary() async {
        // The speech model listens for a limited number of words: see `Listening`.
        let terms = settings.vocabularyBoost ? listeningPlan().terms : []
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
        store.finishRemoving()
        store.deleteAll()
        backups.deleteAll()
        try? FileManager.default.removeItem(at: Paths.root)
        Vault.deleteKeychainKey()
        settings.deleteAll()
        AppDelegate.isDecided = true
        NSApp.terminate(nil)
    }
}
