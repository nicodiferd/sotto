import AVFoundation
import AppKit
import ApplicationServices
import Foundation

/// Owns the microphone and the line of dictations being worked on. The two are
/// apart: a recording starts at once, however much is still being worked on,
/// and finished recordings go through `DictationChain` one after the other, so
/// texts arrive in the order they were spoken.
///
/// The order of writes here is what makes "nothing is ever lost" true:
/// 1. the database row is committed before the microphone starts,
/// 2. audio is flushed to the encrypted journal while recording,
/// 3. the raw transcript is committed before cleanup begins,
/// 4. a text is saved before it is pasted,
/// 5. audio is only deleted after the row is marked done.
@MainActor
final class DictationController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case recording
        case transcribing
        case polishing
        case done(String)
        case notice(String)
    }

    /// What the pill and the menu bar show. Recording comes before work, and
    /// work before a message. To know whether anything is going on, ask `isBusy`.
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var levels: [Float] = Array(repeating: 0, count: DictationController.levelCount)
    @Published private(set) var recordingStarted: Date?
    /// Recording continues with no key held (started by a double tap or from
    /// the menu). One more press of the shortcut stops it.
    @Published private(set) var handsFree = false

    static let levelCount = 26

    /// What the pill shows beyond the phase, and what it remembers for its
    /// buttons. See the end of this file.
    @Published private(set) var pill = PillSignals()
    private var kept = PillKeepsake()
    /// The words shown while talking.
    let liveWords = LiveWords()
    /// What is in front at key down. The self test puts a made-up one in.
    var contextSource: (@MainActor () -> ContextReading)?
    /// The model behind edit by voice. Nil: the cleanup model.
    var editModel: VoiceEdit.Model?
    /// Takes a dictation that was spoken into a quick note. Nil: it is saved as a new note.
    var onNote: ((String) -> Void)?
    /// Shows the result of an edit by voice before it replaces anything.
    var onEditPreview: ((VoiceEditOffer) -> Void)?

    let store: Store
    private let vault: Vault
    let settings: AppSettings
    private let models: ModelStatus
    private let transcriber: Transcriber
    private let cleaner: Cleaner
    private let backups: BackupService
    private let permissions: Permissions
    let voices: SpeakerSeparator

    private let recorder: DictationMicrophone
    /// The steps a dictation goes through.
    var chain = DictationChain()
    /// Hands out the sides of the trials that run (see `Trial.swift`).
    var trials: Trials?
    private let media = MediaPauser()
    private var mediaPause: Task<Void, Never>?
    private var currentID: String?
    private var flashToken = 0

    /// One dictation being worked on.
    private final class Work {
        var draft: Draft
        let context: ContextReading?
        /// Copied and pasted at the end, not only saved.
        private(set) var delivers: Bool
        /// Nobody is there any more: it is saved, and goes nowhere.
        private(set) var isUnattended = false
        /// Every sample is on the disk too.
        var isAudioWhole = true
        /// Shown in the pill. Recovery after a crash is not.
        let isShown: Bool
        var recovered = false
        var usedDefaultMicrophone = false
        /// No samples came any more when the key was let go.
        var wasCutOff = false
        /// There was a voice, however quiet.
        var hadVoice = false
        /// The dictation as it was, when it had a text already. It stays that
        /// way until there is a new version of the whole.
        var earlier: Dictation?
        /// Escape during cleanup: the text is pasted as it was heard.
        var skipsCleanup = false
        /// When the cleanup model began on it.
        var cleaningSince: Date?
        /// The worker has taken it up. Until then it waits in line.
        var hasBegun = false
        /// What the dictation is for. Read from its row when the work begins.
        var job = PillJob.dictation
        /// What was said is being carried out as an instruction, not pasted.
        var isEdit = false
        /// The selection an edit or a draft goes over, as it was at key down.
        var original: String?
        /// When the recording ended, and when the key came up before that.
        let since = Date()
        var released = Date()
        /// Its sides in the trials count: it is spoken now, for the cursor.
        var isTried = false
        private(set) var isStopped = false
        /// Return is pressed once it has arrived.
        var sends = false
        /// The only step that is cut short: speech is always turned into text.
        var cleanup: Task<Draft, Never>?

        init(_ draft: Draft, context: ContextReading? = nil, delivers: Bool = false, isShown: Bool = true) {
            self.draft = draft
            self.context = context
            self.delivers = delivers
            self.isShown = isShown
        }

        func leaveAlone() { (delivers, isUnattended) = (false, true) }

        func stop() {
            isStopped = true
            cleanup?.cancel()
        }
    }

    /// In the order they were spoken. The first one is being worked on.
    @Published private var line: [(work: Work, job: (Work) async -> Void)] = []
    private var worker: Task<Void, Never>?
    /// What is being done for the first in line, and a message that goes away by itself.
    private var stage: Phase?
    private var message: Phase?
    /// What the owner has to be told about a dictation that did not arrive.
    /// Waits until nothing else is shown, and is then on screen for its whole time.
    private var notices: [String] = []
    /// The one of them on screen, and since when.
    private var notice: (text: String, since: Date)?

    /// What was in front when the recording in progress began.
    private var context: ContextReading?

    /// The shortcut is held down. Texts that are ready wait for the release.
    var isTriggerDown: Bool { !triggersDown.isEmpty }
    /// Two sets of keys can start a dictation, and both can be down at once.
    enum Trigger { case shortcut, modifiers }
    private var triggersDown: Set<Trigger> = []
    /// When the shortcut went down for the recording in progress.
    private var pressedAt: Date?
    /// A quick tap is waiting to see whether a second one follows.
    private var secondTap: Task<Void, Never>?
    /// The key that is down has already done its job; its release means nothing.
    private var ignoreRelease = false
    /// The shortcut was released and the last word is being let in.
    private var stopping = false

    /// A press shorter than this is a tap, not a hold.
    private static let tapLength = 0.3
    /// A microphone that has delivered nothing by then is said to give no sound.
    private static let opensWithin = 1.5
    /// How long a tap waits for a second one.
    private static let doubleTapWindow = 0.4
    /// Recording runs on this long after the key lifts, so a word finished
    /// right at the release is not clipped.
    private var tail: Double { Tail.seconds }
    /// When the key came up, for the recording that is letting its last word in.
    private var releasedAt: Date?

    /// Hears the recording in progress while it goes on.
    private var early: EarlyHearing?
    private var following: Task<Void, Never>?
    /// Sentences of the recording in progress that will probably not change any
    /// more, as they would reach cleanup: with Directory words, spoken forms and
    /// spellings. Called again with more of them as the dictation goes on. The
    /// final text may still differ: use work done ahead only when `draft.text`
    /// begins with exactly the text it was done for.
    var onFinishedSentences: ((_ id: String, _ text: String, _ context: DictationContext) -> Void)?

    /// "Finish and send": Return for the dictation that ends now, or that just ended.
    private var sendsNext = false
    /// Weak: it holds the sound, and the line lets go of it when it is done.
    private weak var lastFinished: Work?
    /// Fired when a recording begins and ends: some shortcuts are only taken meanwhile.
    var onRecording: ((Bool) -> Void)?

    /// Fired when Escape begins or stops meaning something: while recording,
    /// and while something is being worked on.
    var onCancellable: ((Bool) -> Void)?
    /// Key down, with what is being read about the app in front.
    var onStart: ((ContextReading) -> Void)?
    /// Adds what belongs to the place a text goes to: its project and its profile.
    var completeContext: ((DictationContext) -> DictationContext)?
    private var isCancellable = false

    init(
        store: Store, vault: Vault, settings: AppSettings, models: ModelStatus, transcriber: Transcriber,
        cleaner: Cleaner, backups: BackupService, permissions: Permissions, voices: SpeakerSeparator,
        recorder: DictationMicrophone = AudioRecorder()
    ) {
        self.store = store
        self.voices = voices
        self.vault = vault
        self.settings = settings
        self.models = models
        self.transcriber = transcriber
        self.cleaner = cleaner
        self.backups = backups
        self.permissions = permissions
        self.recorder = recorder
        recorder.onLevel = { [weak self] sound in
            guard let self, self.isRecording else { return }
            self.levels.removeFirst()
            self.levels.append(sound.level)
            self.heard(sound)
        }
        followMicrophone()
    }

    /// The microphone is open.
    var isRecording: Bool { currentID != nil }
    /// Which dictation is being recorded.
    var recordingID: String? { currentID }
    /// Recording, or working on something that was recorded.
    var isBusy: Bool { isRecording || !line.isEmpty }

    /// Brings what is shown in line with what is going on.
    private func refresh() {
        if !isRecording, line.isEmpty, message == nil, !notices.isEmpty, !isUnattended {
            let text = notices.removeFirst()
            flash(.notice(text), tone: .problem, actions: kept.noticeActions.removeValue(forKey: text) ?? [])
            notice = (text, Date())
            return
        }
        // Work that waits for its turn already counts as transcribing: between the
        // release and the first step the pill would otherwise be taken down and put up again.
        let isWaiting = line.contains { $0.work.isShown && !$0.work.isStopped && !$0.work.hasBegun }
        let next: Phase = isRecording ? .recording : stage ?? (isWaiting ? .transcribing : nil) ?? message ?? .idle
        if phase != next { phase = next }
        let waiting = line.filter { $0.work.isShown && !$0.work.isStopped }.count
        let finishing = isRecording ? waiting : max(0, waiting - 1)
        if pill.finishing != finishing { pill.finishing = finishing }
        let cancellable = isRecording || (settings.isOn(.pillEscapeStops) && line.contains { $0.work.isShown && !$0.work.isStopped })
        noteAsHeard()
        if cancellable != isCancellable {
            isCancellable = cancellable
            onCancellable?(cancellable)
        }
    }

    // MARK: Shortcut entry points

    /// Hold the shortcut to talk and release to finish. Tap it twice to keep
    /// recording hands-free, then tap once more to finish. A single tap does
    /// nothing. The microphone opens on the first press either way, so nothing
    ///
    /// `pressed` is when the key went down. Opening a microphone can take most
    /// of a second, and a hold counts from the key.
    func hotkeyDown(_ trigger: Trigger = .shortcut, at pressed: Date = Date()) {
        // Control and Option alone are no key press, a shortcut with a letter is.
        if trigger == .shortcut { OwnPaste.ownKeyDown() }
        // The other trigger has just ended a hands-free dictation with the same press.
        if isTriggerDown, ignoreRelease {
            triggersDown.insert(trigger)
            return
        }
        triggersDown.insert(trigger)
        endTail()
        if handsFree {
            ignoreRelease = true
            stop()
            return
        }
        if let waiting = secondTap {
            waiting.cancel()
            secondTap = nil
            if isRecording {
                handsFree = true
                ignoreRelease = true
                return
            }
        }
        guard !isRecording else { return }
        ignoreRelease = false
        start(at: pressed)
        pressedAt = isRecording ? pressed : nil
    }

    /// The keys came up without `hotkeyUp`, because they turned out to mean something else.
    func triggerReleased(_ trigger: Trigger = .shortcut) { triggersDown.remove(trigger) }

    func hotkeyUp(_ trigger: Trigger = .shortcut, at released: Date = Date()) {
        if trigger == .shortcut { OwnPaste.ownKeyUp() }
        triggersDown.remove(trigger)
        if ignoreRelease {
            ignoreRelease = false
            return
        }
        guard isRecording, !handsFree, !stopping, let pressed = pressedAt else { return }
        pressedAt = nil
        if released.timeIntervalSince(pressed) >= Self.tapLength {
            stop(at: released)
            return
        }
        let id = currentID
        secondTap = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.doubleTapWindow * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.secondTap = nil
            if self.isRecording, !self.handsFree, self.currentID == id {
                self.discard()
                self.singleTap()
            }
        }
    }

    /// The menu bar item: starts hands-free, or stops.
    func toggle() {
        endTail()
        if isRecording {
            stop()
        } else {
            start()
            handsFree = isRecording
        }
    }

    // MARK: Recording

    func start(for job: PillJob = .dictation, at pressed: Date = Date()) {
        endTail()
        guard !isRecording else { return }
        guard !OnlyOne.isAside else { return flash(.notice("Another Sotto is open")) }
        guard !isUnattended else { return }
        guard !Practice.isOn else { return flash(.notice("The practice copy does not record")) }
        // Two at one microphone, and the sentences of the check would be pasted.
        guard !MicCheck.isRunning else { return flash(.notice("Finish the microphone check first")) }
        guard models.speech == .ready || recordsBeforeTheModel else {
            flash(.notice(models.speech.isBusy ? "Speech model is still loading" : "Speech model is not ready"))
            return
        }
        switch recorder.access {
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

        sendsNext = false
        let id = UUID().uuidString
        let file = id + ".sjournal"
        let reading = contextSource?() ?? ContextReader.start(settings)
        do {
            try Paths.ensure()
            try store.beginRecording(id: id, targetApp: reading.current.appName, audioFile: file)
            // For whoever takes it up later: a recovery after a crash, Undo, Try
            // Again, Transcribe. The sides in the trials before anything depends on them.
            let variant = trials?.draw()
            store.updateRun(id) {
                $0.appKind = reading.current.appKind?.rawValue
                $0.job = job == .dictation ? nil : job.rawValue
                $0.variant = variant
            }
            let writer = try AudioJournalWriter(url: Paths.audioFile(file), vault: vault)
            prepareMicrophone()
            try recorder.start(writer: writer, microphone: Microphones.wanted(settings))
        } catch {
            recorder.stop()
            store.delete(id)
            flash(.notice(error.localizedDescription), tone: .problem)
            return
        }

        currentID = id
        context = reading
        levels = Array(repeating: 0, count: Self.levelCount)
        let began = Date()
        recordingStarted = pressed
        onRecorded?(.began(began))
        // Covered before it could be read: it comes again afterwards.
        if let notice, message != nil, Date().timeIntervalSince(notice.since) < 1.2 { notices.insert(notice.text, at: 0) }
        message = nil
        notice = nil
        refresh()
        settleIn(id, pressed)
        CleanupStep.getReady(settings, models, cleaner, tried(completeContext?(reading.current) ?? reading.current, id))
        onStart?(reading)
        if settings.isOn(.earlyHearing) { follow(id, reading) }
        onRecording?(true)
        if !recorder.usedChosenMicrophone { missingMicrophone = true }
        beganRecording(id, reading, pressed)
    }

    /// The microphone chosen in Settings was not plugged in for this recording.
    private var missingMicrophone = false

    /// The start sound and pausing music wait until the press is clearly a
    /// dictation, so a stray tap or another shortcut that begins with the
    /// same keys is silent and never stutters playback. The sound means
    /// "talk now", so it also waits for the first samples: a headset may need
    /// a second until it delivers, and what is said before that is lost.
    private func settleIn(_ id: String, _ pressed: Date) {
        mediaPause = Task { [weak self] in
            // At least a moment: a release that waited while the microphone opened comes first.
            let left = max(0.05, Self.tapLength - Date().timeIntervalSince(pressed))
            try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000))
            while let self, !Task.isCancelled, self.secondTap != nil {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard let self, !Task.isCancelled, self.isRecording, self.currentID == id, !self.stopping else { return }
            let isQuick = self.hasSound
            if isQuick { self.playStart(id) }
            if self.settings.pauseMediaWhileDictating { self.media.pause() }
            guard !isQuick else { return }
            while !Task.isCancelled, self.currentID == id, !self.stopping {
                if self.hasSound { return self.playStart(id) }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
    }

    /// The microphone has delivered something in this recording.
    private var hasSound: Bool { pill.sound.startedAt != nil || lastSampleAt != nil }

    private func playStart(_ id: String) {
        if Trial.startSound.side(settings, sides(of: id)) == .a { PillSounds.play(.start, settings) }
    }

    private func sides(of id: String) -> Trial.Sides { trials?.sides(of: id) ?? [:] }

    /// With the sides this dictation has in the trials that run now.
    private func tried(_ context: DictationContext, _ id: String) -> DictationContext {
        var context = context
        context.sides = sides(of: id)
        return context
    }

    /// Nothing in the recording path waits for this. If it fails, the whole
    /// recording is heard at the end, as always.
    private func follow(_ id: String, _ reading: ContextReading) {
        let early = EarlyHearing(transcriber)
        self.early = early
        // Asked for on the listener's thread: the recorder may be writing to the disk just then.
        nonisolated(unsafe) let recorder = recorder
        following = Task { [weak self] in
            var sent = ""
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.followEvery * 1_000_000_000))
                guard let self, !Task.isCancelled, self.currentID == id else { return }
                let isNew = await early.follow { recorder.soFar() }
                if await early.isOver { return }
                guard isNew, self.onFinishedSentences != nil, !Task.isCancelled, self.currentID == id else { continue }
                var context = self.completeContext?(reading.current) ?? reading.current
                let (text, kept) = await early.finished(self.look(context))
                guard !text.isEmpty, text != sent, self.currentID == id else { continue }
                sent = text
                context.notMeant = await early.notMeant
                if !kept.isEmpty { context.names = kept + (context.names ?? []) }
                self.onFinishedSentences?(id, text, self.tried(context, id))
            }
        }
    }

    /// Seconds between two looks at the recording. The benchmark goes through a long one faster.
    static var followEvery = 1.0

    /// What the steps before cleanup would do now.
    private func look(_ context: DictationContext) -> EarlyHearing.Look {
        let work = Work(Draft(id: ""))
        let tools = tools(for: work)
        let findsNames = settings.isOn(.names) && settings.vocabularyBoost
        let near = Set((context.projectWords?.listen ?? []).map(VocabularyText.key))
        let (cleaner, expected) = (cleaner, HearStep.expectedChance)
        var ask: (@Sendable (NameChooser.Spot, [String]) async -> Double?)?
        if HearStep.canAsk(tools) {
            ask = { spot, words in await NameJudge.lean(spot, words: words, cleaner: cleaner, within: 3) }
        }
        let needed: @Sendable (NameChooser.Spot) -> Double = { spot in near.contains(spot.term.key) ? expected : 0.5 }
        return EarlyHearing.Look(
            names: findsNames ? Listening.heard(store, settings) : nil, extra: context.names ?? [],
            often: Listening.often(store, settings, in: context.appKind),
            place: settings.isOn(.spokenForms) ? SpokenFormsStep.place(context.appKind) : nil,
            spellings: DirectoryStep.terms(tools), project: DirectoryStep.project(context, tools), sparesAddresses: settings.isOn(.names),
            ask: ask,
            needed: needed)
    }

    /// Asks macOS once for permission to control the music players that are open.
    func requestMediaPermission(completion: @escaping @MainActor ([String: MediaPauser.Permission]) -> Void) {
        media.requestPermission(completion: completion)
    }

    func stop(at released: Date = Date()) {
        guard isRecording, !stopping, let id = currentID else { return }
        stopping = true
        releasedAt = released
        let tail = tail
        Task { [weak self] in
            if let self, self.settings.isOn(.lastWord) {
                let deadline = Date().addingTimeInterval(LastWord.most)
                while Date() < deadline, self.currentID == id, !LastWord.isOver(self.levels) { try? await Task.sleep(nanoseconds: 20_000_000) }
            } else {
                try? await Task.sleep(nanoseconds: UInt64(tail * 1_000_000_000))
            }
            guard let self, self.stopping, self.currentID == id else { return }
            self.finishStop(id)
        }
    }

    /// Another Sotto was opened: the microphone closes now, and the keys that
    /// are down are not heard of again. What was said is saved, but not pasted.
    func letGo() {
        triggersDown.removeAll()
        ignoreRelease = false
        if let id = currentID { finishStop(id) }
    }

    /// Why nobody can see the pill or press a key.
    enum Absence: Hashable { case locked, otherUser, asleep }
    private var absent: Set<Absence> = []
    var isUnattended: Bool { !absent.isEmpty }

    /// The screen was locked, the Mac goes to sleep, or somebody else uses it.
    /// The microphone never stays open then. What was said is written out and
    /// saved, and pasted nowhere. A meeting goes on: its call does too.
    func leftAlone(_ why: Absence) {
        absent.insert(why)
        let working = line.map(\.work).filter { $0.delivers && !$0.isStopped }
        if isRecording || !working.isEmpty {
            let text = "Saved to History when the Mac was \(why == .asleep ? "put to sleep" : "locked")"
            if !notices.contains(text) { notices.append(text) }
        }
        working.forEach { $0.leaveAlone() }
        letGo()
    }

    /// Now somebody reads what there is to say.
    func isBack(from why: Absence) {
        absent.remove(why)
        refresh()
    }

    /// The next recording begins while the last word of this one was being let
    /// in. What is said from here on is in the next one.
    private func endTail() {
        if stopping, let id = currentID { finishStop(id) }
    }

    private func finishStop(_ id: String) {
        let usedDefault = missingMicrophone
        let reading = context
        let early = early
        let (sound, microphone) = (soundNow, pill.microphone)
        let pressed = pill.pressedAt
        let held = Date().timeIntervalSince(pressed ?? Date())
        let wasCutOff = sound.trouble != nil || (settings.isOn(.pillNotHearing) && sound.firstAt != nil && sound.isMissing(Date()))
        let released = releasedAt ?? Date()
        let samples = endRecording()
        let duration = Double(samples.count) / Double(AudioJournal.sampleRate)

        // An accidental tap is not a dictation.
        guard duration >= 0.35 else {
            onRecorded?(.nothing)
            forgetEarly(id)
            store.delete(id)
            refresh()
            // The key was held, and most of that time there was no microphone yet.
            var wasOpening = false
            if let pressed, case let hold = released.timeIntervalSince(pressed), hold >= Self.tapLength {
                // Without a single sample a short hold says nothing about the microphone. A long one names it.
                wasOpening = sound.startedAt.map { $0.timeIntervalSince(pressed) > Self.tapLength } ?? (hold < Self.opensWithin)
            }
            tooShort(held: held, sound, microphone, wasOpening: wasOpening)
            return
        }
        onRecorded?(.dictated)
        PillSounds.play(.finished, settings)
        store.update(id) {
            $0.duration = duration
            $0.status = .transcribing
        }
        var draft = Draft(id: id, samples: samples)
        draft.early = early
        let work = Work(draft, context: reading, delivers: !OnlyOne.isAside && !isUnattended)
        work.usedDefaultMicrophone = usedDefault
        work.isAudioWhole = recorder.isWhole
        work.wasCutOff = wasCutOff
        work.hadVoice = sound.lastVoiceAt != nil
        work.released = released
        if let pressed, let first = sound.startedAt, first > pressed { work.draft.run.time("first", from: pressed, to: first) }
        work.isTried = true
        work.sends = sendsNext
        sendsNext = false
        lastFinished = work
        enqueue(work) { [weak self] in await self?.process($0) }
    }

    /// Stops without transcribing. The audio stays recoverable from History
    /// for a week (see `sweepAudio`), in case the cancel was a mistake.
    ///
    /// When nothing records, it stops what is being worked on instead: speech
    /// still becomes text in History, but it is not cleaned up or pasted.
    func cancel() {
        guard let id = currentID else {
            // Once the pill has offered it, Escape pastes as heard. Before that it stops the work.
            if !skipCleanup(offered: true) { stopWork() }
            return
        }
        guard !asksBeforeCancelling() else { return }
        let reading = context
        let samples = endRecording()
        forgetEarly(id)
        let duration = Double(samples.count) / Double(AudioJournal.sampleRate)
        guard duration >= 0.35 else {
            onRecorded?(.nothing)
            store.delete(id)
            refresh()
            return
        }
        onRecorded?(.dictated)
        store.update(id) {
            $0.duration = duration
            $0.status = .failed
            $0.error = "Cancelled"
        }
        cancelled(id, samples, reading)
    }

    /// Drops a recording that was started by mistake (the modifier trigger
    /// turned out to be the start of another shortcut). Only used within the
    /// first second, before any real speech could have been captured.
    func discard() {
        guard isRecording, let id = currentID else { return }
        _ = endRecording()
        onRecorded?(.nothing)
        sendsNext = false
        forgetEarly(id)
        store.delete(id)
        refresh()
    }

    /// What became of a recording, for whoever has to know whether something was dictated.
    enum Recorded { case began(Date), dictated, nothing }
    /// Called when a recording begins and once it is known what it was: a stray
    /// tap and the start of another shortcut are nothing.
    var onRecorded: ((Recorded) -> Void)?

    /// Sentences that were cleaned ahead go with their dictation.
    private func forgetEarly(_ id: String) { Task { [cleaner] in await cleaner.forgetEarly(id) } }

    private func endRecording() -> [Float] {
        defer { if !isRecording { onRecording?(false) } }
        let samples = recorder.stop()
        if let currentID { Task { [cleaner] in await cleaner.closeEarly(currentID) } }
        mediaPause?.cancel()
        mediaPause = nil
        media.resume()
        currentID = nil
        context = nil
        following?.cancel()
        following = nil
        CleanupStep.stopAhead()
        early = nil
        recordingStarted = nil
        handsFree = false
        stopping = false
        releasedAt = nil
        pressedAt = nil
        missingMicrophone = false
        secondTap?.cancel()
        secondTap = nil
        endedRecording()
        return samples
    }

    // MARK: Pipeline

    private func enqueue(_ work: Work, _ job: @escaping (Work) async -> Void) {
        line.append((work, job))
        refresh()
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, let next = self.line.first {
                next.work.hasBegun = true
                await next.job(next.work)
                // Also when it never came to the cleanup. A recording in progress keeps its own.
                if self.currentID == nil { self.forgetEarly(next.work.draft.id) }
                self.stage = nil
                self.line.removeFirst()
                self.refresh()
            }
            self?.worker = nil
        }
    }

    func stopWork() {
        guard settings.isOn(.pillEscapeStops) else { return }
        let running = line.map(\.work).filter { !$0.isStopped }
        guard !running.isEmpty else { return }
        running.forEach { $0.stop() }
        stage = nil
        flash(.notice("Stopped. Kept in History"))
    }

    private func show(_ phase: Phase, for work: Work) {
        guard work.isShown, !work.isStopped else { return }
        stage = phase
        refresh()
    }

    /// A message about finished work. The next in line, or a recording, is shown before it.
    private func tell(_ message: Phase, about work: Work, tone: PillSignals.Tone = .plain, actions: [PillAction] = []) {
        guard work.isShown, !work.isStopped else { return }
        stage = nil
        flash(message, tone: tone, actions: actions)
    }

    /// The same for something that went wrong. While another dictation is
    /// recorded or waits, it says that it is about an earlier one.
    private func warn(_ text: String, about work: Work, later: String) {
        guard work.isShown, !work.isStopped else { return }
        stage = nil
        let text = isRecording || line.count > 1 ? later : text
        if !notices.contains(text) { notices.append(text) }
    }

    private func tools(for work: Work) -> DictationTools {
        DictationTools(
            store: store, settings: settings, models: models, transcriber: transcriber, cleaner: cleaner,
            isTriggerDown: isAnyKeyHeld(),
            isStopped: { work.isStopped || work.isUnattended },
            onPolishing: { [weak self] in self?.show(.polishing, for: work) },
            wantsSend: { work.sends },
            isNextWaiting: { [weak self] in
                guard let self else { return false }
                return self.isRecording || self.line.contains { $0.work !== work && $0.work.delivers }
            },
            onLate: { [weak self] landing in self?.flash(landing.isPasted ? .done(landing.message) : .notice(landing.message)) },
            onLearned: { [weak self] in self?.flash(.done("Learned \($0)")) })
    }

    /// What a website is for, when that is another kind than the app's.
    static func siteKind(_ context: DictationContext) -> AppKind? {
        context.siteKind ?? AppPlace(context).flatMap { $0.kind == context.appKind ? nil : $0.kind }
    }

    /// From sound to text at the cursor. Saves after every step that matters.
    private func process(_ work: Work) async {
        let id = work.draft.id
        let tools = tools(for: work)
        takeJob(work)
        show(.transcribing, for: work)
        work.draft.run.time("queue", since: work.since)
        work.draft.run.seconds = Double(work.draft.samples.count) / Double(AudioJournal.sampleRate)
        if work.isTried { work.draft.run.time("tail", from: work.released, to: work.since) }
        work.draft.run.variant = store.runs[id]?.variant
        work.draft.run.features = settings.featuresOn(work.isTried ? sides(of: id) : [:])
        if let context = work.context { work.draft.context = await context.value() }
        if let completeContext { work.draft.context = completeContext(work.draft.context) }
        work.draft.run.appKind = work.draft.context.appKind?.rawValue
        work.draft.run.siteKind = Self.siteKind(work.draft.context)?.rawValue

        await speechModelLoaded()
        work.draft = await chain.run(.hear, work.draft, tools)
        if work.earlier != nil, work.isStopped { return keepEarlier(work) }
        if let problem = work.draft.problem {
            // Without a model nothing was tried: the model once it is there, or the next launch, gets to it.
            if work.draft.isModelMissing, work.recovered || work.earlier == nil && work.isAudioWhole {
                guard !work.recovered else { return }
                waitForModel.insert(id)
                return warn(PillWords.waitsForModel, about: work, later: PillWords.waitsForModel)
            }
            if work.earlier != nil {
                keepEarlier(work)
                return warn("Transcription failed. The text stays as it was", about: work, later: "Transcription failed. The text stays as it was")
            }
            store.update(id) {
                $0.status = .failed
                $0.error = problem
            }
            restartGrace(id)
            if work.isShown { PillSounds.play(.failed, settings) }
            return warn(
                "Transcription failed. Audio is kept in History.", about: work,
                later: "An earlier dictation failed. Its audio is in History")
        }
        guard !work.draft.heard.isEmpty else {
            if work.earlier != nil {
                keepEarlier(work)
                return warn("Nothing was heard. The text stays as it was", about: work, later: "Nothing was heard. The text stays as it was")
            }
            store.update(id) {
                $0.status = .failed
                $0.error = Self.noSpeech
                if work.recovered { $0.recovered = true }
            }
            restartGrace(id)
            nothingHeard(work)
            sweepAudio()
            return
        }

        // Commit what was actually said before anything tries to improve it.
        // One that has a text already keeps it until the new one is complete.
        let modelInUse = await transcriber.modelName
        let speechModel = work.draft.speechModel ?? modelInUse
        func takeOriginal(_ item: inout Dictation) {
            item.rawText = work.draft.heard
            item.swappedText = work.draft.swapped
            item.cleanText = nil
            item.wordCount = work.draft.heard.wordCount
            item.sttModel = speechModel
            item.llmModel = nil
            item.error = nil
        }
        if work.earlier == nil {
            store.update(id) {
                takeOriginal(&$0)
                $0.status = .cleaning
            }
        }

        await correct(work)
        if work.earlier != nil, work.isStopped { return keepEarlier(work) }
        // Everything at once, the original too: saving it before may have failed.
        // Only this makes it done, and only what is done loses its audio.
        var offer: String?
        let saved: (inout Dictation) -> Void = {
            // What the owner corrected stays, whatever is heard now.
            let own = $0.ownText
            takeOriginal(&$0)
            if let own {
                $0.keep(own: own)
                offer = work.draft.text
            } else {
                Self.takeCorrected(work.draft, &$0)
            }
            $0.status = .done
            if work.recovered { $0.recovered = true }
        }
        if store.item(id)?.ownText == nil { store.keepPlaces(work.draft.places, of: id) }
        let isSaved = store.update(id, saved) || store.item(id) == nil // Deleted by the owner in the meantime.
        if isSaved { self.offer(offer, for: id) }

        if work.delivers, !work.isStopped {
            if !tookElsewhere(work), !heldBack(work, isSaved: isSaved) {
                work.draft = await chain.run(.fit, work.draft, tools)
                let keepsReplaced = keepReplaced(work)
                work.draft = await chain.run(.deliver, work.draft, tools)
                if keepsReplaced, !work.draft.pasted { store.update(id) { $0.replacedText = nil } }
            }
            work.draft.run.time("total", since: work.released)
        } else if work.delivers, work.draft.run.cleanup != CleanupRefusal.stopped.rawValue {
            // Escape after the text was done and before it was pasted.
            work.draft.run.landing = Landing.stopped.rawValue
        } else if work.earlier == nil, !work.isStopped {
            fileNote(work)
        }
        let draft = work.draft
        store.updateRun(id) {
            let before = $0
            $0 = draft.run
            $0.keepOutcome(of: before)
            if let earlier = work.earlier, earlier.deliveredText != draft.text { $0.redone = true }
        }
        if work.delivers { Outcomes.noteSaidAgain(store, id) }
        if !isSaved {
            let words = Self.notSaved(isAudioWhole: work.isAudioWhole, isPasted: draft.pasted, isCopied: work.delivers && !work.isStopped)
            warn(words.now, about: work, later: words.later)
            saveLater(id, saved)
        }
        if work.delivers, !work.isStopped {
            store.update(id) { $0.pasted = draft.pasted }
            tellEnding(work, draft, isSaved: isSaved)
            learnOwnVoice(from: draft.samples)
            watch(draft, tools)
        } else if work.delivers, draft.landed?.landing.isPasted == true {
            // Escape came after the paste: it cannot be taken back, but Return was not pressed.
            store.update(id) { $0.pasted = true }
            flash(.notice(draft.sends || work.sends ? "Pasted, not sent" : "Already pasted"))
        } else if isSaved {
            tell(.done("Saved to History"), about: work)
        }
        sweepAudio()
        backups.scheduleSoon()
        trials?.review()
    }

    /// What is true about a text that is not in History: only what is on the
    /// disk is promised.
    static func notSaved(isAudioWhole: Bool, isPasted: Bool, isCopied: Bool) -> (now: String, later: String) {
        if isAudioWhole { return ("Could not be saved. Its audio is kept", "An earlier dictation could not be saved. Its audio is kept") }
        let place = isPasted ? "only where it was pasted" : isCopied ? "only on the clipboard" : "not saved yet"
        return ("The disk is full. This text is \(place)", "The disk is full. An earlier text is \(place)")
    }

    /// Tries again for ten minutes: the text is only in memory.
    private func saveLater(_ id: String, _ change: @escaping (inout Dictation) -> Void) {
        Task { [weak self] in
            for _ in 0..<120 {
                try? await Task.sleep(nanoseconds: UInt64(Self.saveAgainAfter * 1e9))
                guard let self, self.store.item(id) != nil, self.store.item(id)?.status != .done else { return }
                guard self.store.update(id, change) else { continue }
                self.notices.append("There is room again. Your text is in History")
                self.refresh()
                return
            }
        }
    }
    static var saveAgainAfter = 5.0

    /// What the pill says about a delivery.
    private func ending(of draft: Draft, wantsSend: Bool) -> Phase {
        guard let landing = draft.landed?.landing else { return .done(draft.pasted ? "Pasted" : "Copied") }
        if draft.landed?.hasEarlier == true { return .notice("Copied, with the text before it") }
        if landing.needsPaste || landing == .waiting { return .notice(landing.message) }
        if draft.run.sent == true { return .done("Pasted and sent") }
        if draft.sends || wantsSend {
            return .notice(draft.landed?.field == .other && landing.isPasted ? PillWords.pastedElsewhere : "\(landing.message), not sent")
        }
        return .done(landing.message)
    }

    /// There is no better text than the one it had: everything stays as it was.
    private func keepEarlier(_ work: Work) {
        guard let earlier = work.earlier, store.item(earlier.id)?.status.isFinished == false else { return }
        // Cut short by a crash in the middle of Transcribe Again.
        store.update(earlier.id) { $0.status = .done }
    }

    /// Spoken forms and the Directory, then cleanup, which Escape cuts short.
    private func correct(_ work: Work) async {
        let tools = tools(for: work)
        work.draft = await chain.run(.sendWords, work.draft, tools)
        work.draft = await chain.run(.spokenForms, work.draft, tools)
        work.draft = await chain.run(.directory, work.draft, tools)
        guard !work.isStopped else {
            work.draft.run.cleanup = CleanupRefusal.stopped.rawValue
            return
        }
        if await carriedOut(work) { return }
        if work.isTried { work.draft.context = tried(work.draft.context, work.draft.id) }
        let task = Task { [chain, draft = work.draft] in await chain.run(.cleanup, draft, tools) }
        work.cleanup = task
        work.cleaningSince = Date()
        noteAsHeard()
        let cleaned = await task.value
        work.cleanup = nil
        noteAsHeard()
        // Escape may come after the model was done, and before anything was saved.
        if work.skipsCleanup {
            work.draft.run.cleanup = DictationRun.skippedCleanup
        } else if !work.isStopped {
            work.draft = cleaned
        } else {
            work.draft.run.cleanup = CleanupRefusal.stopped.rawValue
        }
    }

    /// Stores the text as the corrected one when it differs from what was
    /// heard. The original is never changed.
    private static func takeCorrected(_ draft: Draft, _ item: inout Dictation) {
        // "New line." pastes a line break. History keeps showing what was said.
        guard draft.text != draft.heard, draft.text.contains(where: { !$0.isWhitespace }) else { return }
        item.cleanText = draft.text
        item.wordCount = draft.text.wordCount
        item.llmModel = draft.model
    }

    /// Looks at what becomes of the text, without holding up the next dictation.
    private func watch(_ draft: Draft, _ tools: DictationTools) {
        Task { [chain, store] in
            // The sound is not needed any more.
            var seen = draft
            seen.samples = []
            let before = seen.run
            seen = await chain.run(.watch, seen, tools)
            seen.run.ms = before.ms
            guard seen.run != before else { return }
            store.updateRun(draft.id) {
                let now = $0
                $0 = seen.run
                $0.keepOutcome(of: now)
            }
        }
    }

    /// A message from outside a dictation.
    func say(_ text: String) { flash(.notice(text)) }

    /// Shows a message for a moment, unless something more important is going on.
    private func flash(_ value: Phase, tone: PillSignals.Tone = .plain, actions: [PillAction] = [], seconds: Double? = nil) {
        flashToken += 1
        let token = flashToken
        message = value
        notice = nil
        if !pill.live.isEmpty { pill.live = [] }
        if pill.tone != tone { pill.tone = tone }
        if pill.actions != actions { pill.actions = actions }
        refresh()
        var length = 1.3
        if case .notice = value { length = 2.4 }
        Task {
            try? await Task.sleep(nanoseconds: UInt64((seconds ?? length) * 1_000_000_000))
            // A pill that is pointed at stays until the mouse leaves.
            while flashToken == token, isPointedAt { try? await Task.sleep(nanoseconds: 200_000_000) }
            guard flashToken == token else { return }
            message = nil
            notice = nil
            refresh()
        }
    }

    /// The mouse is over the pill, so what it says does not go away.
    var isPointedAt = false

    // MARK: History actions

    func copy(_ item: Dictation) {
        OutputService.copy(item.deliveredText)
        if !isBusy { flash(.done("Copied")) }
    }

    /// Puts the most recent finished dictation back on the clipboard and pastes it.
    func pasteLast(at pressed: Date = Date()) {
        if settings.isOn(.cursorShortcuts) { dropMistake(at: pressed) }
        guard !isBusy else { return }
        guard let last = store.items.first(where: { $0.status == .done && !$0.deliveredText.isEmpty }) else {
            flash(.notice("No dictations yet"))
            return
        }
        Task {
            let ended = await pasteAgain(last)
            flash(ended.needsPaste ? .notice(ended.message) : .done(ended.message))
        }
    }

    /// How pasting an earlier dictation ended.
    struct PastedAgain {
        var pasted: Bool
        var message: String
        /// It waits on the clipboard although it was meant to be pasted.
        var needsPaste = false
    }

    /// Pastes an earlier dictation where the owner is now, the way a new one
    /// is delivered: not into a password field or where no text goes, the
    /// clipboard is given back, and it says what became of it. Paste Last,
    /// the menu bar's list and Return in History all come through here.
    func pasteAgain(_ item: Dictation) async -> PastedAgain {
        guard settings.isOn(.cursorLanding), let place = OutputService.outlet.landing else {
            let pasted = await OutputService.deliver(item.deliveredText, autoPaste: true)
            return PastedAgain(pasted: pasted, message: pasted ? "Pasted" : "Copied")
        }
        // Wherever the owner is now, not where it was dictated.
        var draft = Draft(item, store.runs[item.id])
        draft.context = ContextReader.front(place)
        let context = draft.context
        let landed = await OutputService.land(
            in: .init(processID: context.processID, bundleID: context.bundleID,
                mayRead: settings.isOn(.cursorContext) && ContextReader.mayRead(context.bundleID, settings)),
            on: place, after: settings[.afterPaste], isHeld: isHeld(),
            text: { [draft, tools = tools(for: Work(draft))] in FitStep.fit(item.deliveredText, $0, draft, tools) })
        return PastedAgain(pasted: landed.landing.isPasted, message: landed.landing.message, needsPaste: landed.landing.needsPaste)
    }

    // MARK: Shortcuts that begin like the trigger

    /// A recording younger than this, that the keys of another shortcut began, holds no speech.
    static let mistake = 1.0

    /// Whether the keys that began this recording may turn out to mean something else.
    /// `now` is when the key was pressed: opening a microphone may have held it up.
    func isMaybeMistake(at now: Date) -> Bool {
        guard isRecording, !handsFree, let started = recordingStarted else { return false }
        return now.timeIntervalSince(started) < Self.mistake
    }

    /// Runs once nothing is recorded and no text is on its way. A window that
    /// takes the keyboard would get that text instead of the app. Asked for
    /// again meanwhile, only the last one counts.
    func whenFree(_ then: @escaping @MainActor () -> Void) {
        waiting?.cancel()
        waiting = nil
        guard isBusy else { return then() }
        waiting = Task { [weak self] in
            while !Task.isCancelled, let self, self.isBusy { try? await Task.sleep(nanoseconds: 50_000_000) }
            if !Task.isCancelled { then() }
        }
    }

    /// Drops the recording that Control and Option of another shortcut just began.
    func dropMistake(at pressed: Date = Date()) {
        if isMaybeMistake(at: pressed), isTriggerDown { discard() }
    }

    /// The keys of a shortcut are let go before anything is pressed for the
    /// owner, but nobody waits forever for that.
    var keysHeld: () -> Bool = { AppModel.isSelfTest ? false : Keys.isModifierHeld }
    /// What the keyboard says about the key of the dictation shortcut.
    var isShortcutKeyDown: () -> Bool = { AppModel.isSelfTest ? true : Hotkeys.isDictateKeyDown }

    /// A trigger is down, or a key of it still is after the rest came up. That
    /// second wait has an end: a release that was missed must not hold up the line.
    private func isAnyKeyHeld() -> () -> Bool {
        var end: Date?
        return { [weak self] in
            guard let self else { return false }
            // Its release was missed: a text must not wait for that forever.
            if self.triggersDown.contains(.shortcut), !self.isShortcutKeyDown() { self.triggersDown.remove(.shortcut) }
            if self.isTriggerDown {
                end = nil
                return true
            }
            guard self.keysHeld() else { return false }
            let limit = end ?? Date().addingTimeInterval(1.5)
            end = limit
            return Date() < limit
        }
    }

    private func isHeld() -> () -> Bool {
        let end = Date().addingTimeInterval(1.5)
        return { [keysHeld] in Date() < end && keysHeld() }
    }

    /// Control-Option-Return: ends the dictation, pastes it and presses
    /// Return. While hands-free, Control and Option alone have already ended
    /// it, so it also counts for the one that just ended.
    func finishAndSend() {
        guard settings.isOn(.cursorFinish) else { return }
        // This Return went to Sotto and not to the app.
        OwnPaste.ownKeyPressed()
        if isRecording {
            sendsNext = true
            ignoreRelease = isTriggerDown
            if stopping { return }
            return stop()
        }
        if let work = lastFinished, Date().timeIntervalSince(work.since) < 1.5, line.contains(where: { $0.work === work }) { work.sends = true }
    }

    /// Control-Option-Z: exactly what was said, and back.
    func swapLast(at pressed: Date = Date()) {
        dropMistake(at: pressed)
        guard settings.isOn(.cursorSwap), settings.isOn(.cursorLanding) else { return }
        swapForHeard()
    }

    private func swapForHeard() {
        changePasted { [self] place in
            let result = await LastPaste.swap(settings: settings, isHeld: isHeld(), on: place)
            if case .swapped(let toHeard) = result, let id = LastPaste.now?.id { store.updateRun(id) { $0.swappedToHeard = toHeard } }
            switch result {
            case .swapped: flash(.done(result.message))
            default: flash(.notice(result.message))
            }
        }
    }
    private var isSwapping = false
    private var waiting: Task<Void, Never>?

    /// One change of a pasted text at a time, and the text that is on its way comes first.
    private func changePasted(_ change: @escaping (OutputService.LandingOutlet) async -> Void) {
        guard !isBusy, !isSwapping, let place = OutputService.outlet.landing else { return }
        isSwapping = true
        Task {
            await change(place)
            isSwapping = false
        }
    }

    /// Runs the dictionary and cleanup again on the stored original, for
    /// example after adding a word Sotto kept getting wrong.
    func repolish(_ id: String) {
        guard !isBusy, let item = store.item(id), !item.rawText.isEmpty else { return }
        guard canRedo(item) else { return flash(.notice(Self.nothingToRedo)) }
        guard recovering != id else { return flash(.notice("Still being recovered")) }
        guard models.polish == .ready || !store.terms.isEmpty else {
            flash(.notice("Cleanup model is not loaded"))
            return
        }
        enqueue(Work(Draft(item, store.runs[id]))) { [weak self] in await self?.polishAgain($0, item) }
    }

    /// False for an edit by voice and a draft: what was said there is an
    /// instruction, and hearing it or cleaning it up again would put it in
    /// place of the result. One that has no text yet can still be heard.
    func canRedo(_ item: Dictation) -> Bool { item.rawText.isEmpty || store.runs[item.id]?.isCarriedOut != true }
    static let nothingToRedo = "That was an instruction, there is nothing to run again"

    private func polishAgain(_ work: Work, _ item: Dictation) async {
        show(.polishing, for: work)
        // Without the cleanup model, only the dictionary runs, and it runs on
        // the current corrected text so an earlier cleanup is not thrown away.
        guard settings.cleanupEnabled, models.polish == .ready else {
            let base = item.cleanText ?? item.rawText
            let fixed = VocabularyText.apply(store.terms.filter(\.enabled), to: base)
            if fixed != base { machineWrote(fixed, model: item.llmModel, for: item.id) }
            return tell(.done(fixed == base ? "Nothing to change" : item.sentText != nil ? "Shown beside your correction" : "Directory applied"), about: work)
        }
        if let completeContext { work.draft.context = completeContext(work.draft.context) }
        await correct(work)
        // Stopped by Escape: the text stays as it was.
        guard !work.isStopped else { return }
        let draft = work.draft
        if draft.refusal != nil { return tell(.notice("Cleanup was rejected. Original kept."), about: work) }
        if store.item(item.id)?.sentText == nil {
            store.keepPlaces(draft.places, of: item.id)
            store.updateRun(item.id) { ($0.cleanupFailed, $0.cleanupPutBack, $0.cleanupReasons) = (draft.run.cleanupFailed, draft.run.cleanupPutBack, draft.run.cleanupReasons) }
        }
        let wasCorrected = machineWrote(draft.text, model: draft.model, for: item.id)
        tell(.done(wasCorrected ? "Shown beside your correction" : draft.model == nil ? "Directory applied" : "Cleaned up"), about: work)
    }

    /// Texts a machine made of dictations the owner had corrected, waiting
    /// beside the correction for a yes. In memory only.
    @Published var offers: [String: String] = [:]

    private func offer(_ text: String?, for id: String) {
        guard let text, let item = store.item(id), item.sentText != nil, text != item.deliveredText, !text.isEmpty else { return }
        offers[id] = text
    }

    /// The one way a text from cleanup or the Directory gets into a finished
    /// dictation. What the owner corrected is never written over: the new
    /// text is offered beside it. True when that is what happened.
    @discardableResult private func machineWrote(_ text: String, model: String?, for id: String) -> Bool {
        guard let item = store.item(id) else { return false }
        if item.sentText != nil {
            offer(text, for: id)
            return true
        }
        noteRedone(item, text)
        store.update(id) {
            $0.cleanText = text == $0.rawText ? nil : text
            $0.wordCount = text.wordCount
            $0.llmModel = model
        }
        return false
    }

    /// The owner takes the offered text instead of their correction.
    func useOffer(_ id: String) {
        guard let text = offers.removeValue(forKey: id) else { return }
        replaceCleaned(id, with: text)
    }

    /// Saves the user's own edit of a delivered dictation as its corrected
    /// text. What the speech model heard is kept as it was.
    func saveEdit(_ id: String, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let item = store.item(id) else { return }
        guard trimmed != item.deliveredText else { return }
        // Said here, so the watcher in the other app does not count it a second time.
        LastPaste.settle(id)
        if settings.isOn(.listening) { store.personal.edited(from: item.deliveredText, to: trimmed, heard: item.rawText) }
        if settings.isOn(.aboutMe) { store.personal.learnWriting(from: item.deliveredText, to: trimmed) }
        if settings.isOn(.cleanupHabits) { store.rememberCorrection(id, to: trimmed) }
        // What Sotto wrote is kept once, next to what the owner made of it.
        if settings.isOn(.threeTexts), item.sentText == nil { store.keepSent(item.deliveredText, of: id) }
        store.update(id) {
            $0.cleanText = trimmed == item.rawText ? nil : trimmed
            $0.wordCount = trimmed.wordCount
        }
        store.updateRun(id) { $0.edited = true }
        sweepAudio()
        backups.scheduleSoon()
    }

    /// The same dictation cleaned up another way: in another style, or with the
    /// sides of a trial. It goes through the very steps a dictation goes
    /// through between hearing and pasting, so nothing that was taken back
    /// comes in again. Nothing is saved, the owner looks at it first. It gives
    /// way to a dictation and goes on once that is done.
    func cleanAnother(_ id: String, style: AppSettings.CleanupStyle? = nil, sides: Trial.Sides = [:]) async -> Result<String, CleanupRefusal> {
        // What was said in an edit by voice is an instruction, not the text.
        guard let item = store.item(id), models.polish == .ready else { return .failure(.notLoaded) }
        guard canRedo(item) else { return .failure(.stopped) }
        var tools = DictationTools(store: store, settings: settings, models: models, transcriber: transcriber, cleaner: cleaner)
        tools.clean = { [cleaner] request, parts, plan in
            for _ in 0..<30 {
                do {
                    return try await cleaner.cleanAgain(request, parts, plan)
                } catch is Cleaner.GaveWay {
                    // A dictation came first.
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    return CleanupOutcome(text: request.text, refusal: .stopped)
                }
            }
            return CleanupOutcome(text: request.text, refusal: .timeout)
        }
        var draft = Draft(item, store.runs[id])
        if let completeContext { draft.context = completeContext(draft.context) }
        (draft.context.style, draft.context.sides) = (style, sides)
        // Asked for by hand, also in an app that usually gets no cleanup.
        if style != nil, draft.context.profile?.cleanup == .off { draft.context.profile?.cleanup = .usual }
        for step in DictationChain.correcting { draft = await chain.run(step, draft, tools) }
        return draft.refusal.map { .failure($0) } ?? .success(draft.text)
    }

    /// The owner was not content with the text, and has another one now.
    private func noteRedone(_ item: Dictation, _ text: String) {
        if text != item.deliveredText { store.updateRun(item.id) { $0.redone = true } }
    }

    /// Puts a text the owner chose, after seeing it beside the present one, in
    /// its place. It is Sotto's text, so the dictation no longer counts as
    /// corrected by the owner: not in History, Quality or a replay.
    /// `isWhole` is false when only one place of it is another.
    func replaceCleaned(_ id: String, with text: String, isWhole: Bool = true) {
        guard let item = store.item(id), !text.isEmpty else { return }
        if isWhole {
            // What was said about the text before it is about another one now.
            store.keepPlaces([], of: id)
            store.updateRun(id) { $0.cleanupFailed = nil }
        }
        noteRedone(item, text)
        store.update(id) {
            $0.cleanText = text == item.rawText ? nil : text
            $0.wordCount = text.wordCount
            $0.sentText = nil
        }
        if item.sentText != nil { store.updateRun(id) { $0.edited = nil } }
        offers[id] = nil
        backups.scheduleSoon()
    }

    /// The owner takes what cleanup made of a place that was kept as said. Here
    /// in History only: the text in the other app is theirs by now.
    func useCleaned(_ place: KeptPlace, of id: String) {
        guard let item = store.item(id), item.sentText == nil, let text = place.taken(in: item.deliveredText) else { return }
        store.keepPlaces(store.keptPlaces(id).filter { $0 != place }, of: id)
        replaceCleaned(id, with: text, isWhole: false)
    }

    private static let noSpeech = "No speech detected"

    /// Transcribes a dictation again from its saved audio.
    func retranscribe(_ id: String, delivers: Bool = false, context: ContextReading? = nil, isAnotherTry: Bool = false) {
        guard !isBusy, let item = store.item(id), let file = item.audioFile else { return }
        guard canRedo(item) else { return flash(.notice(Self.nothingToRedo)) }
        guard recovering != id else { return flash(.notice("Still being recovered")) }
        guard models.speech == .ready else {
            flash(.notice("Speech model is not ready"))
            return
        }
        guard let samples = try? AudioJournal.read(url: Paths.audioFile(file), vault: vault), !samples.isEmpty else {
            flash(.notice("The audio could not be read"))
            return
        }
        let work = Work(Draft(id: id, samples: samples), context: context, delivers: delivers)
        work.draft.context = DictationContext(item, store.runs[id])
        // Asked for in History, where nothing had been heard: the same pass would hear nothing again.
        work.draft.isAnotherTry = isAnotherTry || item.error == Self.noSpeech && HearStep.hasVoice(samples)
        if item.rawText.isEmpty { store.update(id) { $0.status = .transcribing } } else { work.earlier = item }
        enqueue(work) { [weak self] in await self?.process($0) }
    }

    // MARK: Crash recovery

    /// Being recorded or worked on right now, so there is nothing to recover.
    private func isUnderway(_ id: String) -> Bool {
        id == currentID || id == recovering || line.contains { $0.work.draft.id == id }
    }

    /// Which dictation is being recovered. It is not in `line`: a new
    /// dictation does not wait for old ones.
    @Published private var recovering: String?
    /// Said while there was no speech model yet. Written out when it is there.
    private var waitForModel: Set<String> = []
    /// Something from before the last quit is still being finished.
    @Published private(set) var isRecovering = false

    /// Finishes anything a crash or force quit left half done. Recovered text
    /// goes to History, not the clipboard. What still has to be heard waits
    /// for a later call while there is no speech model.
    func recoverUnfinished() async {
        guard !isRecovering else { return }
        isRecovering = true
        defer {
            recovering = nil
            isRecovering = false
        }
        let unfinished = store.items.filter { !$0.status.isFinished && !isUnderway($0.id) && !$0.unreadable }.map(\.id)
        var recoveredCount = 0
        var failedCount = 0
        for id in unfinished {
            recovering = nil
            // The owner may have finished or deleted it while an earlier one was being worked on.
            guard !isUnderway(id), let item = store.item(id), !item.status.isFinished else { continue }
            recovering = id
            if item.status == .cleaning, !item.rawText.isEmpty {
                let work = Work(Draft(item, store.runs[id]), isShown: false)
                if let completeContext { work.draft.context = completeContext(work.draft.context) }
                work.recovered = true
                takeJob(work)
                await correct(work)
                let isSaved = store.update(item.id) {
                    Self.takeCorrected(work.draft, &$0)
                    $0.status = .done
                    $0.recovered = true
                }
                fileNote(work)
                if isSaved { recoveredCount += 1 }
                continue
            }
            guard models.speech == .ready else { continue }
            let samples = item.audioFile.flatMap { try? AudioJournal.read(url: Paths.audioFile($0), vault: vault) } ?? []
            let duration = Double(samples.count) / Double(AudioJournal.sampleRate)
            guard duration >= 0.35 else {
                // Killed while it was transcribed again: the text from before is still there.
                if !item.deliveredText.isEmpty {
                    store.update(item.id) { $0.status = .done }
                    continue
                }
                // Empty audio means there was nothing to lose. Audio that exists
                // but cannot be read (for example after a key change) is kept.
                let path = item.audioFile.map { Paths.audioFile($0).path } ?? ""
                let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
                if size > 4096 {
                    store.update(item.id) {
                        $0.status = .failed
                        $0.error = "The saved audio could not be read with the current key"
                    }
                    restartGrace(item.id)
                    failedCount += 1
                } else {
                    store.delete(item.id)
                }
                continue
            }
            store.update(item.id) {
                $0.duration = duration
                $0.status = .transcribing
            }
            let work = Work(Draft(id: item.id, samples: samples), isShown: false)
            work.draft.context = DictationContext(item, store.runs[id])
            work.recovered = !waitForModel.contains(id)
            if !item.rawText.isEmpty { work.earlier = item }
            await process(work)
            if store.item(item.id)?.status == .done { recoveredCount += 1 }
            if work.draft.problem != nil, store.item(item.id)?.status == .failed { failedCount += 1 }
        }
        sweepAudio()
        // Not after a crash: they only had to wait, and the owner was told so.
        let waited = waitForModel.filter { store.item($0)?.status == .done }.count
        let empty = waitForModel.filter { store.item($0)?.error == Self.noSpeech }.count
        waitForModel = waitForModel.filter { store.item($0)?.status.isFinished == false }
        if empty > 0 { notices.append(empty == 1 ? "Nothing was heard in an earlier dictation. Its audio is in History" : "Nothing was heard in \(empty) earlier dictations. Their audio is in History") }
        recoveredCount -= waited
        if waited > 0 { notices.append(waited == 1 ? "Your earlier dictation is in History now" : "\(waited) earlier dictations are in History now") }
        if recoveredCount > 0 { notices.append(recoveredCount == 1 ? "Recovered 1 dictation" : "Recovered \(recoveredCount) dictations") }
        if failedCount > 0 {
            notices.append(failedCount == 1 ? "1 dictation could not be recovered. See History" : "\(failedCount) dictations could not be recovered. See History")
        }
        refresh()
    }

    // MARK: Retention

    /// Another week for the audio of one that just failed.
    private func restartGrace(_ id: String) {
        guard let file = store.item(id)?.audioFile else { return }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: Paths.audioFile(file).path)
    }

    /// Applies the audio retention setting. Audio for anything unfinished is
    /// never touched; failed or cancelled audio gets a one week grace period,
    /// counted from the last time somebody tried to make text of it.
    func sweepAudio() {
        // Another Sotto may still want to hear it: an older one recovers from the list of its own start.
        guard !OnlyOne.isAside else { return }
        let now = Date()
        func tried(_ item: Dictation, _ file: String) -> Date {
            let changed = try? FileManager.default.attributesOfItem(atPath: Paths.audioFile(file).path)[.modificationDate] as? Date
            return max(item.createdAt, min(changed ?? item.createdAt, now))
        }
        let policy = settings.audioRetention
        var referenced = Set<String>()
        for item in store.items {
            guard let file = item.audioFile else { continue }
            let age = now.timeIntervalSince(item.createdAt)
            let remove: Bool
            switch (item.status, policy) {
            case (_, .forever): remove = false
            // Done without a text: the sound is all there is.
            case (.done, _) where item.deliveredText.isEmpty: remove = false
            case (.done, .untilTranscribed):
                // Kept a while longer when the owner asked for that (off as in 3.0).
                let keep = KeepRecordings(rawValue: settings[.keepRecordings]) ?? .no
                let corrected = item.sentText != nil || store.runs[item.id]?.edited == true
                remove = age > keep.days(corrected: corrected) * 86_400
            case (.done, .thirtyDays): remove = age > 30 * 86_400
            case (.failed, _): remove = age > 7 * 86_400 && now.timeIntervalSince(tried(item, file)) > 7 * 86_400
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

// MARK: - The pill

/// What the pill's buttons need from a dictation that is over. In memory only.
private struct PillKeepsake {
    struct Cancelled {
        let id: String
        let samples: [Float]
        let context: ContextReading?
        let at = Date()
    }

    var cancelled: Cancelled?
    /// The dictation that was delivered last.
    var delivery: String?
    /// The dictation that came back empty, for Try Again, and where it was spoken.
    var failed: (id: String, context: ContextReading?)?
    var taps = 0
    var lastTap = Date.distantPast
    var saidHowToStart = false
    var askToken = 0
    /// Buttons for a notice that waits to be shown, by its text.
    var noticeActions: [String: [PillAction]] = [:]
    /// The recording that the key of a note or a draft began, until that key is up.
    var held: String?
}

extension DictationController {
    /// How long a cancelled recording can be brought back with Undo.
    static let undoWindow = 60.0

    /// The model is still loading right after launch: record anyway, and
    /// write it out when the model is there.
    private var recordsBeforeTheModel: Bool { settings.isOn(.pillEarlySpeech) && models.speech.isBusy }

    /// Loading takes seconds, a download as long as it takes: then the text
    /// comes later, and nobody wants it pasted wherever they are by that time.
    private func speechModelLoaded() async {
        let began = Date()
        while models.speech.isBusy {
            var limit = 180.0
            if case .downloading = models.speech { limit = waitForModel.isEmpty ? Self.waitsForDownload : 0 }
            guard Date().timeIntervalSince(began) < limit else { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    static var waitsForDownload = 20.0

    /// Dictations are saved that nobody could write out yet.
    var isWaitingForModel: Bool { !waitForModel.isEmpty }

    // MARK: While recording

    private func followMicrophone() {
        guard let reporting = recorder as? MicrophoneReporting else { return }
        reporting.nextMicrophone = { [weak self] failed in self.flatMap { Microphones.next($0.settings, leavingOut: &failed) } }
        reporting.onChange = { [weak self] change in
            guard let self, self.isRecording else { return }
            switch change {
            case .lost:
                self.pill.sound.lost()
                PillSounds.play(.failed, self.settings)
            case .gone:
                self.pill.sound.gone()
                PillSounds.play(.failed, self.settings)
            case .switched(let name):
                self.pill.sound.switched(at: Date())
                self.pill.microphone = name
                self.pill.note = name.map { "Now on \($0)" } ?? "Microphone is back"
            }
        }
    }

    /// When the microphone in use last delivered, also when the main thread has not got to it yet.
    var lastSampleAt: Date? { (recorder as? MicrophoneReporting)?.lastSampleAt }

    private var soundNow: SoundWatch {
        var sound = pill.sound
        sound.arrived(lastSampleAt)
        return sound
    }

    private func beganRecording(_ id: String, _ reading: ContextReading, _ pressed: Date) {
        var signals = PillSignals()
        signals.pressedAt = pressed
        signals.sound = SoundWatch(openedAt: Date())
        signals.finishing = pill.finishing
        signals.asHeardSince = pill.asHeardSince
        let reporting = recorder as? MicrophoneReporting
        signals.microphone = reporting?.microphoneName
        if models.speech != .ready {
            signals.note = PillWords.stillLoading
        } else if missingMicrophone, settings.isOn(.pillEndings) {
            signals.note = signals.microphone.map { "Chosen microphone not found. Using \($0)" } ?? "Chosen microphone not found"
        } else if settings.isOn(.pillNotHearing), Microphones.isCallQuality(uid: missingMicrophone ? "" : Microphones.wanted(settings)) {
            signals.note = "Headset in call quality"
        }
        pill = signals
        kept.cancelled = nil
        followWords(id, reading)
        watchSelection(id, reading)
        // Also when nothing arrives at all.
        Task { [weak self] in
            while let self, self.currentID == id {
                self.checkHandsFree(Date())
                if self.pill.note == PillWords.stillLoading, self.models.speech == .ready { self.pill.note = nil }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    // MARK: Edit by voice, drafts and notes

    /// Starts a recording that is not text for the cursor: a draft, or a
    /// note. For a shortcut of its own, which is held like the usual one.
    func startHeld(for job: PillJob, at pressed: Date = Date()) {
        // The usual trigger may have begun a recording when its keys went down. Nothing was said into it.
        if isRecording, !handsFree, let started = recordingStarted, pressed.timeIntervalSince(started) < 1 { discard() }
        guard !isRecording else { return }
        start(for: job, at: pressed)
        kept.held = currentID
    }

    /// The key of `startHeld` came up. False when it was only a tap: the
    /// recording is dropped, and the caller does what a tap does. A recording
    /// that another key began goes on, and one that was cancelled was no tap.
    @discardableResult
    func finishHeld(at released: Date = Date()) -> Bool {
        guard let id = kept.held else { return false }
        kept.held = nil
        guard currentID == id, let started = recordingStarted else { return true }
        guard released.timeIntervalSince(started) >= Self.tapLength else {
            discard()
            return false
        }
        stop(at: released)
        return true
    }

    /// From its row, so that it is the same after Undo, Try Again and a crash.
    private func takeJob(_ work: Work) {
        work.draft.run.job = store.runs[work.draft.id]?.job
        work.job = work.draft.run.job.flatMap(PillJob.init) ?? .dictation
    }

    /// Says in the pill how much is selected, once that is known.
    private func watchSelection(_ id: String, _ reading: ContextReading) {
        guard settings.isOn(.editByVoice), store.runs[id]?.job == nil else { return }
        Task { [weak self] in
            let context = await reading.value()
            guard let self, self.currentID == id else { return }
            switch VoiceEdit.target(in: context) {
            case .nothing: break
            case .text(let text): self.pill.selectedWords = text.wordCount
            case .tooLong: self.pill.note = PillWords.tooMuchSelected
            }
        }
    }

    /// With text selected, an instruction is carried out on it. The result
    /// takes the place of the cleaned text; when there is none, nothing is
    /// pasted, because the spoken instruction would replace the selection.
    private func carriedOut(_ work: Work) async -> Bool {
        let said = work.draft.text
        let target = settings.isOn(.editByVoice) ? VoiceEdit.target(in: work.draft.context) : .nothing
        switch work.job {
        case .note:
            return false
        case .edit:
            // Cut short by a crash. What was selected is somebody else's text by now.
            work.draft.run.cleanup = DictationRun.editedCleanup + "." + VoiceEdit.Refusal.stopped.rawValue
            return true
        case .draft:
            break
        case .dictation:
            guard work.delivers, !work.recovered, target != .nothing, VoiceEdit.kind(of: said) == .instruction else { return false }
            work.job = .edit
            // Known on disk before anything else happens.
            work.draft.run.job = PillJob.edit.rawValue
            store.updateRun(work.draft.id) { $0.job = PillJob.edit.rawValue }
        }
        work.isEdit = true
        work.draft.isEdit = true
        guard target != .tooLong else {
            giveUp(work, .tooLong, PillWords.tooMuchSelected)
            return true
        }
        // The white space at its ends is not the model's business, and comes back around the result.
        var selection: String?
        if case .text(let text) = target { selection = text }
        let edges = VoiceEdit.edges(of: selection ?? "")
        let job: VoiceEdit.Job = work.job == .draft ? .draft : .edit(edges.core)
        show(.polishing, for: work)
        let model = editModel ?? { [cleaner] in
            try await cleaner.respond(instructions: $0, prompt: $1, maxTokens: $2, timeout: $3, urgent: true)
        }
        let task = Task { [draft = work.draft] () -> Draft in
            var draft = draft
            switch await VoiceEdit.run(job, said: said, model: model) {
            case .success(let text):
                draft.cleaned = text
                draft.run.cleanup = DictationRun.editedCleanup
            case .failure(let refusal):
                draft.run.cleanup = DictationRun.editedCleanup + "." + refusal.rawValue
            }
            return draft
        }
        work.cleanup = task
        let result = await task.value
        work.cleanup = nil
        guard !work.isStopped else {
            work.draft.run.cleanup = DictationRun.editedCleanup + "." + VoiceEdit.Refusal.stopped.rawValue
            return true
        }
        work.draft.run.cleanup = result.run.cleanup
        guard let text = result.cleaned else {
            let unchanged = result.run.cleanup == DictationRun.editedCleanup + "." + VoiceEdit.Refusal.unchanged.rawValue
            giveUp(work, nil, job == .draft ? "Could not write that. Kept in History" : unchanged ? "Nothing came out different" : "Could not make that edit. Nothing was changed")
            return true
        }
        // What is about to be written over has to be safely in History first.
        if let selection, !store.saveEditOriginal(selection, of: work.draft.id) {
            work.draft.run.cleanup = DictationRun.editedCleanup + ".unsaved"
            giveUp(work, nil, Self.couldNotKeep)
            return true
        }
        work.draft.cleaned = edges.lead + text + edges.trail
        work.draft.model = await cleaner.loadedModelID
        // It takes the place of a text that fitted. With nothing selected a draft is fitted like a dictation.
        work.draft.isExact = selection != nil
        work.original = selection
        // It goes over exactly this selection, or it is only copied.
        if let selection {
            let place = work.draft.context.selected
            work.draft.over = .init(node: place?.node, start: place?.start ?? 0, length: place?.length ?? 0, text: selection)
        }
        return true
    }

    private static let couldNotKeep = "Could not keep the old text, so nothing was changed"

    /// Nothing comes of an instruction, and nothing is pasted.
    private func giveUp(_ work: Work, _ refusal: VoiceEdit.Refusal?, _ text: String) {
        if let refusal { work.draft.run.cleanup = DictationRun.editedCleanup + "." + refusal.rawValue }
        if work.isShown { PillSounds.play(.failed, settings) }
        tell(.notice(text), about: work, tone: .problem)
        work.stop()
    }

    /// Whether an edit does not go over the selection now: because it is not
    /// saved, or because the owner looks at it first.
    private func heldBack(_ work: Work, isSaved: Bool) -> Bool {
        guard let original = work.original else { return false }
        guard isSaved else {
            giveUp(work, nil, Self.couldNotKeep)
            return true
        }
        guard settings[.editPreview], let onEditPreview else { return false }
        tell(.notice("Have a look before it is pasted"), about: work)
        work.stop()
        var draft = work.draft
        draft.samples = []
        onEditPreview(VoiceEditOffer(id: draft.id, original: original, said: draft.heard, result: draft.text, draft: draft))
        return true
    }

    /// A plain sentence over a selection, as in 3.0. While edits by voice are
    /// on it could have been meant as one, so History keeps what it covers.
    private func keepReplaced(_ work: Work) -> Bool {
        guard settings.isOn(.editByVoice), !work.isEdit, let selection = work.draft.focus?.around.selection, !VoiceEdit.edges(of: selection).core.isEmpty
        else { return false }
        return store.saveEditOriginal(selection, of: work.draft.id)
    }

    /// Another try at an edit that was shown and not wanted.
    func retryEdit(_ offer: VoiceEditOffer) async -> VoiceEditOffer? {
        let model = editModel ?? { [cleaner] in
            try await cleaner.respond(instructions: $0, prompt: $1, maxTokens: $2, timeout: $3, urgent: true)
        }
        let edges = VoiceEdit.edges(of: offer.original)
        guard case .success(let new) = await VoiceEdit.run(.edit(edges.core), said: offer.said, avoid: VoiceEdit.edges(of: offer.result).core, model: model)
        else { return nil }
        let text = edges.lead + new + edges.trail
        guard store.update(offer.id, {
            $0.cleanText = text
            $0.wordCount = text.wordCount
        }) else { return nil }
        return VoiceEditOffer(id: offer.id, original: offer.original, said: offer.said, result: text, draft: offer.draft)
    }

    /// Pastes an edit that was shown first, the same way as one that was not:
    /// over the selection it was made for, or only onto the clipboard.
    func acceptEdit(_ offer: VoiceEditOffer) {
        guard var draft = offer.draft, store.item(offer.id)?.replacedText == offer.original else {
            // Deleted in the meantime: the old text would be nowhere.
            OutputService.copy(offer.result)
            return flash(.done(PillWords.copiedPress))
        }
        draft.cleaned = offer.result
        let work = Work(draft, delivers: true)
        work.isEdit = true
        enqueue(work) { [weak self] work in
            guard let self else { return }
            work.draft = await self.chain.run(.deliver, work.draft, self.tools(for: work))
            let draft = work.draft
            self.store.update(draft.id) { $0.pasted = draft.pasted }
            self.store.updateRun(draft.id) {
                let before = $0
                $0 = draft.run
                $0.keepOutcome(of: before)
            }
            self.tellEnding(work, draft, isSaved: true)
        }
    }

    /// A note that was not delivered, because it was recovered or written out from History, is a note all the same.
    private func fileNote(_ work: Work) {
        guard work.job == .note, !work.draft.text.isEmpty else { return }
        store.saveQuickNote(QuickNote(id: UUID().uuidString, createdAt: Date(), updatedAt: Date(), text: work.draft.text))
    }

    /// A dictation that goes somewhere other than the cursor. True when it was taken.
    private func tookElsewhere(_ work: Work) -> Bool {
        guard work.job == .note else { return false }
        let text = work.draft.text
        if let onNote {
            onNote(text)
        } else {
            fileNote(work)
        }
        return true
    }

    /// A pass a second over what is not sure yet, while the key is down.
    private func followWords(_ id: String, _ reading: ContextReading) {
        guard Trial.liveWords.side(settings, sides(of: id)) == .b, let reporting = recorder as? MicrophoneReporting else { return }
        if liveWords.hear == nil {
            let transcriber = transcriber
            liveWords.hear = { [weak self] samples in
                // Names are put in for the whole text at once (`LiveSpelling`). Without them it is 3.0's way.
                let names = self?.settings.isOn(.names) == true ? NameFinder(terms: []) : nil
                guard let heard = try? await transcriber.hear(samples, names: names) else { return [] }
                let words = WordTime.split(heard.text)
                let sure = heard.sure.count == words.count ? heard.sure : Array(repeating: 1, count: words.count)
                return zip(zip(words, heard.words), sure).map { ($0.0, $0.1.end, $1) }
            }
        }
        liveWords.spelling = { [weak self] in self?.liveSpelling(reading.current) }
        liveWords.follow(
            samples: { [weak reporting] in reporting?.soFar(from: $0) ?? ([], 0) },
            goesOn: { [weak self] in self.map { $0.currentID == id && !$0.stopping } ?? false },
            show: { [weak self] words in
                guard let self, self.currentID == id, self.pill.live != words else { return }
                let sure = words.filter(\.isSure)
                if !words.isEmpty { self.heardWords(areSure: !sure.isEmpty && sure != self.pill.live.filter(\.isSure)) }
                self.pill.live = words
            })
    }

    /// How the finished text will be written, as far as rules know.
    private func liveSpelling(_ context: DictationContext) -> LiveSpelling {
        let look = look(completeContext?(context) ?? context)
        return LiveSpelling(
            names: look.names.map { NameFinder(terms: $0, extra: look.extra) }, place: look.place,
            spellings: look.spellings, project: look.project, sparesAddresses: look.sparesAddresses)
    }

    /// Before the microphone opens: whether it may go on when it changes.
    private func prepareMicrophone() {
        (recorder as? MicrophoneReporting)?.followsChanges = settings.isOn(.pillMicFollows)
    }

    private func endedRecording() {
        liveWords.stop()
        // The words stay still while the recording is finished.
        let (finishing, live) = (pill.finishing, pill.live)
        pill = PillSignals()
        (pill.finishing, pill.live) = (finishing, live)
        noteAsHeard()
    }

    private func heard(_ sound: MicSound) {
        let isVoice = pill.sound.take(sound, isOwn: PillSounds.isSounding(at: sound.at))
        if isVoice { someoneIsThere() }
        checkHandsFree(Date())
    }

    /// Words that were just written down are a voice, however quiet it was.
    private func heardWords(areSure: Bool) {
        pill.sound.heardWords(areSure: areSure, at: Date())
        if areSure { someoneIsThere() }
    }

    private func someoneIsThere() {
        if pill.asking == .stillThere { pill.asking = nil }
    }

    /// A hands-free recording that hears nothing for a minute asks, and stops after three.
    private func checkHandsFree(_ now: Date) {
        guard handsFree, !stopping, settings.isOn(.pillHandsFreeAsks), let began = pill.pressedAt else { return }
        let quiet = now.timeIntervalSince(pill.sound.lastVoiceAt ?? began)
        if quiet >= Self.handsFreeStops {
            stop()
        } else if quiet >= Self.handsFreeAsks, pill.asking == nil, pill.sound.trouble == nil {
            pill.asking = .stillThere
            PillSounds.play(.cancelled, settings)
        }
    }

    static var handsFreeAsks = 60.0
    static var handsFreeStops = 180.0

    /// The owner wants to go on.
    func keepGoing() {
        if pill.asking == .stillThere { pill.sound.keptGoing(at: Date()) }
        pill.asking = nil
    }

    // MARK: Endings

    /// Too little sound for a dictation. Only a short press is the owner's doing.
    private func tooShort(held: Double, _ sound: SoundWatch, _ microphone: String?, wasOpening: Bool) {
        guard settings.isOn(.pillShortSays) else { return }
        PillSounds.play(.failed, settings)
        guard !wasOpening else { return flash(.notice(PillWords.wasOpening), tone: .problem, seconds: 4) }
        guard sound.startedAt != nil, held < 1 else {
            return flash(.notice(PillWords.nothingArrived(microphone)), tone: .problem, seconds: 4)
        }
        flash(.notice(PillWords.tooShort))
    }

    /// Two single taps in a row: say once how it is done.
    private func singleTap() {
        guard settings.isOn(.pillShortSays), !kept.saidHowToStart else { return }
        let now = Date()
        kept.taps = now.timeIntervalSince(kept.lastTap) < 10 ? kept.taps + 1 : 1
        kept.lastTap = now
        guard kept.taps >= 2 else { return }
        kept.saidHowToStart = true
        flash(.notice(PillWords.holdOrTapTwice))
    }

    private func nothingHeard(_ work: Work) {
        let later = "Nothing was heard in an earlier dictation"
        guard settings.isOn(.pillShortSays) else { return warn(PillWords.didNotCatch, about: work, later: later) }
        if work.isShown { PillSounds.play(.failed, settings) }
        let hadSound = work.hadVoice || HearStep.hasVoice(work.draft.samples)
        kept.failed = hadSound && work.delivers ? (work.draft.id, work.context) : nil
        let text = hadSound ? PillWords.didNotCatch : PillWords.tooQuiet
        kept.noticeActions[text] = kept.failed == nil || !settings.isOn(.pillControls) ? nil : [.tryAgain]
        warn(text, about: work, later: later)
    }

    /// Listens once more to the dictation that came back empty, and pastes it.
    func tryAgain() {
        guard let (id, context) = kept.failed else { return }
        kept.failed = nil
        retranscribe(id, delivers: true, context: context, isAnotherTry: true)
    }

    private func tellEnding(_ work: Work, _ draft: Draft, isSaved: Bool) {
        // Said last, after how the rest ended.
        defer { if work.wasCutOff { warn(PillWords.cutOff, about: work, later: PillWords.cutOffEarlier) } }
        // When it could not be saved, that was said already.
        guard isSaved else { return }
        if work.job == .note { return tell(.done("Added to a note"), about: work) }
        kept.delivery = draft.id
        // What the cursor lane found out about the landing comes first.
        let landed = ending(of: draft, wantsSend: work.sends)
        guard settings.isOn(.pillEndings) else {
            if work.usedDefaultMicrophone {
                let text = "Chosen microphone not found. Used the default."
                return warn(text, about: work, later: text)
            }
            if case .notice(let text) = landed {
                return warn(text, about: work, later: draft.pasted ? text : "An earlier text was not pasted. It is in History")
            }
            return tell(landed, about: work)
        }
        var phase = landed
        if draft.landed?.landing == nil || landed == .done(PillWords.pasted) {
            phase = .done(PillWords.ending(
                pasted: draft.pasted, wantedPaste: settings.autoPaste, cleanup: draft.run.cleanup, cleanupWanted: settings.cleanupEnabled))
        }
        var actions: [PillAction] = []
        if settings.isOn(.pillControls) {
            // Only what can be done: not in a terminal, and not once the message was sent.
            if LastPaste.canTakeOut(draft.id) { actions.append(.undoPaste) }
            if draft.pasted, !work.isEdit, draft.run.sent != true, draft.text != draft.heard { actions.append(.whatISaid) }
            actions.append(.fix)
        }
        if case .notice(let text) = phase {
            kept.noticeActions[text] = actions.isEmpty ? nil : actions
            warn(text, about: work, later: draft.pasted ? text : "An earlier text was not pasted. It is in History")
        } else {
            tell(phase, about: work, actions: actions)
        }
    }

    /// A quick tap is waiting to see whether a second one follows.
    var isWaitingForSecondTap: Bool { secondTap != nil }

    /// Pastes an earlier dictation into the app in front. From the menu bar:
    /// the menu has to close first, or the keys go to it.
    func paste(_ item: Dictation) {
        guard !isBusy else { return copy(item) }
        Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            let ended = await pasteAgain(item)
            if ended.needsPaste { return flash(.notice(ended.message)) }
            flash(.done(ended.pasted ? PillWords.pasted : PillWords.copiedPress))
        }
    }

    /// Says something in the pill for a moment, such as a word that was learned.
    func say(_ text: String, isProblem: Bool = false) {
        flash(isProblem ? .notice(text) : .done(text), tone: isProblem ? .problem : .plain)
    }

    // MARK: Escape

    /// The dictation whose cleanup runs, when its text can be pasted as heard instead.
    private var canPasteAsHeard: Work? {
        guard let work = line.first?.work, work.delivers, !work.isStopped, !work.isEdit, !work.skipsCleanup, work.cleanup != nil else { return nil }
        return work
    }

    /// Keeps the pill's offer in line with what the button and Escape can do.
    private func noteAsHeard() {
        let since = canPasteAsHeard?.cleaningSince
        if pill.asHeardSince != since { pill.asHeardSince = since }
    }

    /// Stops the cleanup model and pastes the text as it was heard. With
    /// `offered` only when cleanup has run long enough for the pill to say
    /// "Esc: paste as heard": a quick Escape still means stop.
    @discardableResult
    func skipCleanup(offered: Bool = false) -> Bool {
        guard settings.isOn(.pillSkipCleanup), let work = canPasteAsHeard, let cleanup = work.cleanup else { return false }
        if offered, Date().timeIntervalSince(work.cleaningSince ?? Date()) < PillFace.offerAfter { return false }
        work.skipsCleanup = true
        cleanup.cancel()
        return true
    }

    /// A recording of more than half a minute is not thrown away by one key:
    /// the first Escape asks, the second one cancels.
    private func asksBeforeCancelling() -> Bool {
        guard settings.isOn(.pillCancelCare), let started = recordingStarted else { return false }
        if case .cancel = pill.asking {
            pill.asking = nil
            return false
        }
        let seconds = Int(Date().timeIntervalSince(started))
        guard seconds > Self.asksAfter else { return false }
        pill.asking = .cancel(seconds)
        kept.askToken += 1
        let token = kept.askToken
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard let self, self.kept.askToken == token, case .cancel = self.pill.asking else { return }
            self.pill.asking = nil
        }
        return true
    }

    static var asksAfter = 30

    private func cancelled(_ id: String, _ samples: [Float], _ reading: ContextReading?) {
        PillSounds.play(.cancelled, settings)
        guard settings.isOn(.pillCancelCare) else { return flash(.notice(PillWords.cancelled)) }
        let cancelled = PillKeepsake.Cancelled(id: id, samples: samples, context: reading)
        kept.cancelled = cancelled
        flash(.notice(PillWords.cancelled), actions: [.undoCancel], seconds: 6)
        // The sound itself is only held for a while. After that the saved recording is read.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.undoWindow * 1_000_000_000))
            guard let self, self.kept.cancelled?.id == id else { return }
            self.kept.cancelled = nil
        }
    }

    /// Whether a cancel can still be taken back.
    var canUndoCancel: Bool { kept.cancelled.map { store.item($0.id)?.status == .failed } ?? false }

    /// Brings the cancelled recording back: it is written out and pasted as if
    /// Escape had not been pressed.
    func undoCancel() {
        guard let cancelled = kept.cancelled, store.item(cancelled.id)?.status == .failed else { return }
        kept.cancelled = nil
        message = nil
        store.update(cancelled.id) {
            $0.status = .transcribing
            $0.error = nil
        }
        let work = Work(Draft(id: cancelled.id, samples: cancelled.samples), context: cancelled.context, delivers: true)
        work.isTried = true
        enqueue(work) { [weak self] in await self?.process($0) }
    }

    // MARK: After a paste

    /// The last dictation that was delivered, while it is still in History.
    var lastDelivered: Dictation? {
        if let id = kept.delivery, let item = store.item(id) { return item }
        return store.items.first { $0.status == .done && !$0.deliveredText.isEmpty }
    }

    /// Takes the pasted text out again, and puts back what it had replaced.
    /// Whatever the owner did since stays. Command-Z is never pressed: nobody
    /// knows what it would take out.
    func undoPaste() {
        guard let id = kept.delivery else { return }
        // Asked for, so it was not what the owner wanted, whether or not Sotto can do it here.
        store.updateRun(id) { $0.undone = true }
        changePasted { [self] place in
            guard await LastPaste.takeOut(id, settings: settings, isHeld: isHeld(), on: place) else { return say("Undo it in the app", isProblem: true) }
            say("Taken out")
        }
    }

    /// Swaps the pasted text for exactly what was heard. Where that is not
    /// surely possible (a terminal, another app in front) it is only copied.
    func pasteWhatISaid() {
        guard let item = lastDelivered, !item.rawText.isEmpty else { return }
        store.updateRun(item.id) { $0.swappedToHeard = true }
        if LastPaste.isOffered(item.id) { return swapForHeard() }
        OutputService.copy(item.rawText)
        say("Copied what you said. Press \u{2318}V")
    }

    /// Puts a text the owner corrected where the old one was pasted, made to
    /// fit there like the first one. Returns what the pill says. The window it
    /// was corrected in has to be closed: it has the keyboard.
    func putFixed(_ text: String, for id: String) async -> String {
        let end = Date().addingTimeInterval(20)
        while isBusy || isSwapping, Date() < end { try? await Task.sleep(nanoseconds: 100_000_000) }
        guard let item = store.item(id), let place = OutputService.outlet.landing, !isBusy, !isSwapping else {
            OutputService.copy(text)
            return "Copied the fix. Press \u{2318}V"
        }
        isSwapping = true
        defer { isSwapping = false }
        let run = store.runs[id]
        let last = LastPaste.now?.id == id ? LastPaste.now : nil
        var draft = Draft(item, run)
        draft.context.bundleID = last?.target.bundleID
        draft.isExact = run?.isCarriedOut == true || run?.cleanup == DictationRun.Cleanup.snippet.rawValue
        // White space and a full stop that belong to the place stay as they were.
        let edges = VoiceEdit.edges(of: last?.text ?? "")
        let change = await LastPaste.replace(id, settings: settings, isHeld: isHeld(), on: place, called: "the fix") { [draft, tools = tools(for: Work(draft))] focus in
            if draft.isExact { return edges.lead + text + edges.trail }
            var fitted = FitStep.fit(text, focus, draft, tools)
            // What the owner has typed behind it since does not make it the middle of a sentence.
            let end = VoiceEdit.edges(of: fitted)
            if text.hasSuffix("."), edges.core.hasSuffix("."), !end.core.hasSuffix(".") { fitted = end.lead + end.core + "." + end.trail }
            return edges.core.hasPrefix(". ") && fitted.hasPrefix(" ") ? "." + fitted : fitted
        }
        switch change {
        case .replaced: return "Pasted the fix"
        case .copied(let message): return message
        }
    }
}

/// What a recording is for. Saved with the dictation by its name.
enum PillJob: String {
    /// Text for the cursor, or an instruction for the selection.
    case dictation
    /// A request to write something, at the cursor.
    case draft
    /// A fresh quick note.
    case note
    /// An instruction that is being carried out on the selection.
    case edit
}

/// The result of an edit by voice, shown before it replaces the selection.
struct VoiceEditOffer {
    let id: String
    let original: String
    let said: String
    let result: String
    /// With the selection it goes over. In memory only, until it was accepted or closed.
    var draft: Draft?
}
