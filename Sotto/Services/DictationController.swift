import AVFoundation
import AppKit
import Foundation

/// Owns the dictation pipeline:
/// idle -> recording -> transcribing -> polishing -> idle.
///
/// The order of writes here is what makes "nothing is ever lost" true:
/// 1. the database row is committed before the microphone starts,
/// 2. audio is flushed to the encrypted journal while recording,
/// 3. the raw transcript is committed before cleanup begins,
/// 4. audio is only deleted after the row is marked done.
@MainActor
final class DictationController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case recording
        case transcribing
        case polishing
        case done(String)
        case notice(String)

        var isBusy: Bool {
            switch self {
            case .recording, .transcribing, .polishing: return true
            default: return false
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var levels: [Float] = Array(repeating: 0, count: DictationController.levelCount)
    @Published private(set) var recordingStarted: Date?

    static let levelCount = 26

    private let store: Store
    private let vault: Vault
    private let settings: AppSettings
    private let models: ModelStatus
    private let transcriber: Transcriber
    private let cleaner: Cleaner
    private let backups: BackupService
    private let permissions: Permissions

    private let recorder = AudioRecorder()
    private let media = MediaPauser()
    private var mediaPause: Task<Void, Never>?
    private var currentID: String?
    private var flashToken = 0

    /// Fired when recording starts or stops, so the Escape shortcut is only
    /// claimed while it means something.
    var onRecordingChanged: ((Bool) -> Void)?

    init(
        store: Store, vault: Vault, settings: AppSettings, models: ModelStatus, transcriber: Transcriber,
        cleaner: Cleaner, backups: BackupService, permissions: Permissions
    ) {
        self.store = store
        self.vault = vault
        self.settings = settings
        self.models = models
        self.transcriber = transcriber
        self.cleaner = cleaner
        self.backups = backups
        self.permissions = permissions
        recorder.onLevel = { [weak self] level in
            guard let self, self.phase == .recording else { return }
            self.levels.removeFirst()
            self.levels.append(level)
        }
    }

    var isRecording: Bool { phase == .recording }

    // MARK: Shortcut entry points

    func hotkeyDown() {
        switch settings.hotkeyMode {
        case .hold: start()
        case .toggle: toggle()
        }
    }

    func hotkeyUp() {
        if settings.hotkeyMode == .hold { stop() }
    }

    func toggle() {
        if isRecording { stop() } else { start() }
    }

    // MARK: Recording

    func start() {
        guard !phase.isBusy else { return }
        guard models.speech == .ready else {
            flash(.notice(models.speech.isBusy ? "Speech model is still loading" : "Speech model is not ready"))
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            break
        case .notDetermined:
            Task {
                let granted = await permissions.requestMicrophone()
                flash(.notice(granted ? "Microphone ready. Press the shortcut again." : "Microphone access was denied"))
            }
            return
        default:
            flash(.notice("Microphone access is off in System Settings"))
            return
        }

        let id = UUID().uuidString
        let file = id + ".sjournal"
        let target = NSWorkspace.shared.frontmostApplication?.localizedName
        do {
            try Paths.ensure()
            try store.beginRecording(id: id, targetApp: target, audioFile: file)
            let writer = try AudioJournalWriter(url: Paths.audioFile(file), vault: vault)
            if settings.playSounds { NSSound(named: "Tink")?.play() }
            try recorder.start(writer: writer)
        } catch {
            recorder.stop()
            store.delete(id)
            flash(.notice(error.localizedDescription))
            return
        }

        currentID = id
        levels = Array(repeating: 0, count: Self.levelCount)
        recordingStarted = Date()
        flashToken += 1
        phase = .recording
        onRecordingChanged?(true)
        pauseMediaSoon()
    }

    /// Music is paused a moment after recording starts, so an accidental tap
    /// (dropped below 0.35 s) never stutters playback.
    private func pauseMediaSoon() {
        guard settings.pauseMediaWhileDictating else { return }
        mediaPause = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, !Task.isCancelled, self.isRecording else { return }
            self.media.pause()
        }
    }

    /// Asks macOS once for permission to control the music players that are open.
    func requestMediaPermission(completion: @escaping @MainActor ([String: MediaPauser.Permission]) -> Void) {
        media.requestPermission(completion: completion)
    }

    func stop() {
        guard isRecording, let id = currentID else { return }
        let samples = endRecording()
        let duration = Double(samples.count) / Double(AudioJournal.sampleRate)

        // An accidental tap is not a dictation.
        guard duration >= 0.35 else {
            store.delete(id)
            phase = .idle
            return
        }
        if settings.playSounds { NSSound(named: "Pop")?.play() }
        store.update(id) {
            $0.duration = duration
            $0.status = .transcribing
        }
        phase = .transcribing
        Task { await process(id: id, samples: samples, deliver: true, showProgress: true) }
    }

    /// Stops without transcribing. The audio stays recoverable from History
    /// for a week (see `sweepAudio`), in case the cancel was a mistake.
    func cancel() {
        guard isRecording, let id = currentID else { return }
        let samples = endRecording()
        let duration = Double(samples.count) / Double(AudioJournal.sampleRate)
        guard duration >= 0.35 else {
            store.delete(id)
            phase = .idle
            return
        }
        store.update(id) {
            $0.duration = duration
            $0.status = .failed
            $0.error = "Cancelled"
        }
        flash(.notice("Cancelled"))
    }

    /// Drops a recording that was started by mistake (the modifier trigger
    /// turned out to be the start of another shortcut). Only used within the
    /// first second, before any real speech could have been captured.
    func discard() {
        guard isRecording, let id = currentID else { return }
        _ = endRecording()
        store.delete(id)
        phase = .idle
    }

    private func endRecording() -> [Float] {
        let samples = recorder.stop()
        mediaPause?.cancel()
        mediaPause = nil
        media.resume()
        currentID = nil
        recordingStarted = nil
        onRecordingChanged?(false)
        return samples
    }

    // MARK: Pipeline

    private func process(
        id: String, samples: [Float], deliver: Bool, showProgress: Bool, recovered: Bool = false
    ) async {
        do {
            let raw = try await transcriber.transcribe(samples)
            guard !raw.isEmpty else {
                store.update(id) {
                    $0.status = .failed
                    $0.error = "No speech detected"
                    if recovered { $0.recovered = true }
                }
                if showProgress { flash(.notice("Didn't catch anything")) }
                sweepAudio()
                return
            }

            // Commit what was actually said before anything tries to improve it.
            store.update(id) {
                $0.rawText = raw
                $0.cleanText = nil
                $0.wordCount = raw.wordCount
                $0.sttModel = Transcriber.modelName
                $0.status = .cleaning
                $0.error = nil
            }

            let final = await polish(id: id, raw: raw, showProgress: showProgress)
            store.update(id) {
                $0.status = .done
                if recovered { $0.recovered = true }
            }

            if deliver {
                let pasted = await OutputService.deliver(final, autoPaste: settings.autoPaste)
                store.update(id) { $0.pasted = pasted }
                if showProgress { flash(.done(pasted ? "Pasted" : "Copied")) }
            } else if showProgress {
                flash(.done("Saved to History"))
            }
            sweepAudio()
            backups.scheduleSoon()
        } catch {
            store.update(id) {
                $0.status = .failed
                $0.error = error.localizedDescription
            }
            if showProgress { flash(.notice("Transcription failed. Audio is kept in History.")) }
        }
    }

    /// Applies the dictionary, then cleanup when it is on and the model is
    /// loaded, and stores the result as the corrected text when it differs
    /// from what was heard. Any cleanup failure falls back to the
    /// dictionary-corrected transcript. The raw transcript is never changed.
    private func polish(id: String, raw: String, showProgress: Bool) async -> String {
        let result = await correct(raw, showProgress: showProgress)
        if result.text != raw {
            store.update(id) {
                $0.cleanText = result.text
                $0.wordCount = result.text.wordCount
                $0.llmModel = result.model
            }
        }
        return result.text
    }

    /// Dictionary fixes first (misheard spellings, casing), then the cleanup
    /// model with the dictionary terms the text probably mentions.
    /// `model` is set only when the cleanup model produced the text.
    private func correct(_ raw: String, showProgress: Bool) async -> (text: String, model: String?, rejected: Bool) {
        let terms = store.terms.filter(\.enabled)
        let fixed = VocabularyText.apply(terms, to: raw)
        guard settings.cleanupEnabled, models.polish == .ready, fixed.wordCount >= 3 else {
            return (fixed, nil, false)
        }
        if showProgress { phase = .polishing }
        let glossary = VocabularyText.glossary(for: fixed, terms: terms, isEveryday: English.isEverydayWord)
        guard let cleaned = try? await cleaner.clean(fixed, glossary: glossary) else { return (fixed, nil, true) }
        return (cleaned, await cleaner.loadedModelID, false)
    }

    private func flash(_ value: Phase) {
        flashToken += 1
        let token = flashToken
        phase = value
        let seconds: Double
        if case .notice = value { seconds = 2.4 } else { seconds = 1.3 }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if flashToken == token { phase = .idle }
        }
    }

    // MARK: History actions

    func copy(_ item: Dictation) {
        OutputService.copy(item.deliveredText)
        if !phase.isBusy { flash(.done("Copied")) }
    }

    /// Puts the most recent finished dictation back on the clipboard and pastes it.
    func pasteLast() {
        guard !phase.isBusy else { return }
        guard let last = store.items.first(where: { $0.status == .done && !$0.deliveredText.isEmpty }) else {
            flash(.notice("No dictations yet"))
            return
        }
        Task {
            let pasted = await OutputService.deliver(last.deliveredText, autoPaste: true)
            flash(.done(pasted ? "Pasted" : "Copied"))
        }
    }

    /// Runs the dictionary and cleanup again on the stored original, for
    /// example after adding a word Sotto kept getting wrong.
    func repolish(_ id: String) {
        guard !phase.isBusy, let item = store.item(id), !item.rawText.isEmpty else { return }
        guard models.polish == .ready || !store.terms.isEmpty else {
            flash(.notice("Polish model is not loaded"))
            return
        }
        phase = .polishing
        Task {
            // Without the cleanup model, only the dictionary runs, and it runs on
            // the current corrected text so an earlier cleanup is not thrown away.
            guard settings.cleanupEnabled, models.polish == .ready else {
                let base = item.cleanText ?? item.rawText
                let fixed = VocabularyText.apply(store.terms.filter(\.enabled), to: base)
                store.update(id) {
                    $0.cleanText = fixed == item.rawText ? nil : fixed
                    $0.wordCount = fixed.wordCount
                }
                flash(.done(fixed == base ? "Nothing to change" : "Dictionary applied"))
                return
            }
            let result = await correct(item.rawText, showProgress: false)
            if result.rejected {
                flash(.notice("Cleanup was rejected. Original kept."))
                return
            }
            store.update(id) {
                $0.cleanText = result.text == item.rawText ? nil : result.text
                $0.wordCount = result.text.wordCount
                $0.llmModel = result.model
            }
            flash(.done(result.model == nil ? "Dictionary applied" : "Polished"))
        }
    }

    /// Transcribes a dictation again from its saved audio.
    func retranscribe(_ id: String) {
        guard !phase.isBusy, let item = store.item(id), let file = item.audioFile else { return }
        guard models.speech == .ready else {
            flash(.notice("Speech model is not ready"))
            return
        }
        guard let samples = try? AudioJournal.read(url: Paths.audioFile(file), vault: vault), !samples.isEmpty else {
            flash(.notice("The audio could not be read"))
            return
        }
        store.update(id) { $0.status = .transcribing }
        phase = .transcribing
        Task { await process(id: id, samples: samples, deliver: false, showProgress: true) }
    }

    // MARK: Crash recovery

    /// Finishes anything a crash or force quit left half done. Runs once the
    /// speech model is ready. Recovered text goes to History, not the clipboard.
    func recoverUnfinished() async {
        let unfinished = store.items.filter { !$0.status.isFinished && $0.id != currentID && !$0.unreadable }
        var recoveredCount = 0
        for item in unfinished {
            if item.status == .cleaning, !item.rawText.isEmpty {
                _ = await polish(id: item.id, raw: item.rawText, showProgress: false)
                store.update(item.id) {
                    $0.status = .done
                    $0.recovered = true
                }
                recoveredCount += 1
                continue
            }
            let samples = item.audioFile.flatMap { try? AudioJournal.read(url: Paths.audioFile($0), vault: vault) } ?? []
            let duration = Double(samples.count) / Double(AudioJournal.sampleRate)
            guard duration >= 0.35 else {
                // Empty audio means there was nothing to lose. Audio that exists
                // but cannot be read (for example after a key change) is kept.
                let path = item.audioFile.map { Paths.audioFile($0).path } ?? ""
                let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
                if size > 4096 {
                    store.update(item.id) {
                        $0.status = .failed
                        $0.error = "The saved audio could not be read with the current key"
                    }
                } else {
                    store.delete(item.id)
                }
                continue
            }
            store.update(item.id) {
                $0.duration = duration
                $0.status = .transcribing
            }
            await process(id: item.id, samples: samples, deliver: false, showProgress: false, recovered: true)
            if store.item(item.id)?.status == .done { recoveredCount += 1 }
        }
        sweepAudio()
        if recoveredCount > 0, !phase.isBusy {
            flash(.notice(recoveredCount == 1 ? "Recovered 1 dictation" : "Recovered \(recoveredCount) dictations"))
        }
    }

    // MARK: Retention

    /// Applies the audio retention setting. Audio for anything unfinished is
    /// never touched; failed or cancelled audio gets a one week grace period.
    func sweepAudio() {
        let now = Date()
        let policy = settings.audioRetention
        var referenced = Set<String>()
        for item in store.items {
            guard let file = item.audioFile else { continue }
            let age = now.timeIntervalSince(item.createdAt)
            let remove: Bool
            switch (item.status, policy) {
            case (_, .forever): remove = false
            case (.done, .untilTranscribed): remove = true
            case (.done, .thirtyDays): remove = age > 30 * 86_400
            case (.failed, _): remove = age > 7 * 86_400
            default: remove = false
            }
            if remove {
                try? FileManager.default.removeItem(at: Paths.audioFile(file))
                store.update(item.id) { $0.audioFile = nil }
            } else {
                referenced.insert(file)
            }
        }
        // Remove audio that no row points to any more.
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Paths.audioDir.path)) ?? []
        for name in files where !referenced.contains(name) && name != currentID.map({ $0 + ".sjournal" }) {
            try? FileManager.default.removeItem(at: Paths.audioFile(name))
        }
    }
}
