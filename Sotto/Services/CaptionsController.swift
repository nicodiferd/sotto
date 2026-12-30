import AVFoundation
import Combine
import Foundation

/// The captions: of the meeting that is being recorded, or on their own.
///
/// During a meeting they take a copy of the sound from the recording and give
/// nothing back: the saved transcript is made without them. On their own they
/// keep half a minute of sound and all words in memory, and nothing else.
///
/// Captions the owner started stay on until the owner stops them. They rest
/// while nobody is at the Mac, and before, during and after a meeting it is one
/// window, one clock and one list of words: only who hands over the sound changes.
@MainActor
final class CaptionsController: ObservableObject {
    enum Kind: Equatable { case meeting(String), alone }

    /// Who said a line, as the window shows it.
    struct Speaker: Equatable {
        var name: String
        /// 0 is the owner, the others in the order they were first heard. -1: only the side is known.
        var color: Int
    }

    /// A line as it is drawn.
    struct Row: Equatable, Identifiable {
        var line: CaptionLine
        var speaker: Speaker?
        /// The name stands above it.
        var showsName: Bool
        var id: Int { line.id }
    }

    /// "What did I miss?": the last lines, held still.
    struct Review: Equatable {
        var seconds: Double
        /// Everything there was when the key was pressed.
        var rows: [Row]
        var end: Double
        /// Nobody spoke for so long before the key was pressed, when that is why it goes back further.
        var quiet: Double?

        var shown: [Row] { rows.filter { $0.line.end >= end - seconds } }

        /// Back to at least `seconds`, and always to a line that does not show yet.
        mutating func reach(_ wanted: Double) {
            let before = seconds == 0 ? 0 : shown.count
            seconds = max(seconds, wanted)
            guard shown.count == before || shown.isEmpty, let older = rows.last(where: { $0.line.end < end - seconds }) else { return }
            if shown.isEmpty { quiet = end - older.line.end }
            seconds = end - older.line.end + CaptionsController.missed
        }
    }

    /// What the captions are of. Nil: nothing was started since the window opened.
    @Published private(set) var kind: Kind?
    @Published private(set) var isListening = false
    @Published private(set) var rows: [Row] = []
    @Published private(set) var pace = CaptionPace(every: CaptionPace.usual)
    @Published private(set) var review: Review?
    /// Why there are no captions, in one sentence.
    @Published private(set) var problem: String?
    @Published private(set) var isMicrophoneDown = false
    /// How the sound of the call, or of the Mac, is doing.
    @Published private(set) var sound = SoundState()
    /// The words are in a quick note, and new ones go there too.
    @Published private(set) var isKept = false
    /// The owner started them without a meeting, and has not stopped them.
    @Published private(set) var isWanted = false
    /// Closing would delete words that are nowhere else: the window asks.
    @Published private(set) var isAsking = false
    /// Said once: how to keep them from opening by themselves.
    @Published private(set) var isFirstTime = false
    /// A key asked for the window or for less of it.
    var onShow: () -> Void = {}
    var onHide: () -> Void = {}
    /// The meeting is over. Its words stay for a moment.
    var onEnded: () -> Void = {}
    var isShown: () -> Bool = { false }
    /// New captions begin: the window goes back to the newest words.
    var onBegin: () -> Void = {}

    let settings: AppSettings
    private let store: Store
    let meetings: MeetingController
    private let transcriber: Transcriber
    private let isModelReady: () -> Bool
    /// A dictation is being turned into text right now: it goes first.
    var isHearingDictation: () -> Bool = { false }
    var isHot: () -> Bool = LiveWords.isMacHot
    /// The self test puts its own in.
    var hear: (([Float]) async -> CaptionHearer.Heard?)?
    var open: ((SoundTaker?, SoundTaker) throws -> SoundCapture?)?
    var sources: MeetingCapture.Sources

    private(set) var hearer: CaptionHearer?
    private var loop: Task<Void, Never>?
    private var capture: SoundCapture?
    private var dictationBegan: Date?
    private var colors: [String: Int] = [:]
    private var watches = Set<AnyCancellable>()
    private var finder: (made: Date, names: NameFinder?)?
    private var told: Set<Int> = []
    /// The meeting that is recorded, whether it has captions or not. No tracks: a made-up one.
    private var running: (id: String, tracks: Tracks?, began: Date)?
    /// The note the words are in, as it was last written, and when.
    private var note: (note: QuickNote, lines: Int, saved: Date)?
    /// What happens once the question was answered.
    private var afterAnswer: (() -> Void)?
    /// The owner chose to let the words go.
    private var isLetGo = false
    private var given: [Int: Int] = [:]

    /// Why nobody can read them right now.
    enum Absence: Hashable { case locked, otherUser, asleep, dark, aside }
    private var absent: Set<Absence> = []
    private var waiting: Task<Void, Never>?
    /// They begin by themselves when the speech model is there.
    @Published private(set) var isWaitingForModel = false
    /// Why the speech model will not come without the owner, in one sentence.
    var modelTrouble: () -> String? = { nil }
    private static let loading = "The speech model is still loading. Captions begin when it is ready."
    /// It is on its way: nothing is wrong.
    var isStarting: Bool { isWaitingForModel && problem == Self.loading }

    /// One stretch of the words: a meeting, or captions on their own.
    private struct Part {
        var kind: Kind
        /// On the clock of the captions.
        var from: Double
        /// The microphone is heard too, so a line says which side it was.
        var hasBoth: Bool
        /// Where the clock of the meeting begins on the clock of the captions, by side.
        var offsets: [Int: Double] = [:]
    }
    private var parts: [Part] = []
    /// Both sides, for as long as there are words.
    private var tracks: Tracks?
    /// The window was only opened for the meeting.
    private var wasHidden = false
    /// It is still up for a moment after a meeting, and goes by itself.
    private var isLeaving = false

    init(
        store: Store, settings: AppSettings, meetings: MeetingController, transcriber: Transcriber, sources: MeetingCapture.Sources? = nil,
        isModelReady: @escaping () -> Bool
    ) {
        (self.store, self.settings, self.meetings, self.transcriber, self.isModelReady) = (store, settings, meetings, transcriber, isModelReady)
        self.sources = sources ?? .real(settings)
        meetings.$liveView.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.lookAtNames() }.store(in: &watches)
        settings.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.settingsChanged() }.store(in: &watches)
        meetings.$isMicrophoneDown.removeDuplicates().sink { [weak self] isDown in
            if case .meeting = self?.kind { self?.isMicrophoneDown = isDown }
        }.store(in: &watches)
        meetings.$sound.removeDuplicates().sink { [weak self] sound in
            if case .meeting = self?.kind { self?.sound = sound }
        }.store(in: &watches)
    }

    /// On their own they go on after every lock, and an app may hold the device
    /// and play nothing. Once sound was heard, macOS lets Sotto listen. A
    /// meeting says it all the same: there the other side would be missing.
    static func maySaySilent(_ sound: SoundState) -> Bool {
        sound.trouble == .silent && !SoundKeeper.hasHeardMac.withLock { $0 }
    }

    var isAlone: Bool { kind == .alone }
    /// The microphone or the Mac is being listened to without a meeting: this has to be seen all the time.
    var isListeningAlone: Bool { isAlone && isListening }

    /// They rest until somebody is back, or until the meeting is over.
    var isPaused: Bool { isAlone && isWanted && !isListening && problem == nil }

    // MARK: A meeting

    /// Both sides of the sound, on the clock of the captions.
    struct Tracks {
        let mic: CaptionTrack
        let system: CaptionTrack
        let began: Date

        init(began: Date) { (self.began, mic, system) = (began, CaptionTrack(began: began), CaptionTrack(began: began)) }
        var both: [CaptionTrack] { [mic, system] }
    }

    /// There are words, or somebody who wants them, for longer than the meeting.
    private var goesOn: Bool { isWanted || !own.isEmpty }

    /// A meeting begins. What listens to the Mac already is for the meeting now;
    /// until that takes it, the captions still get every sample. The microphone is let go.
    func makeRoom() -> SoundKeeper? {
        stopWaiting()
        guard let capture else { return nil }
        let running = capture.release()
        capture.stop()
        self.capture = nil
        return running
    }

    /// Where the recording puts a copy of its sound. Switched off, it copies nothing.
    func tracks(from began: Date) -> Tracks {
        let tracks = goesOn ? self.tracks ?? Tracks(began: began) : Tracks(began: began)
        for track in tracks.both { track.followMeeting(isOn: settings.isOn(.captions)) }
        return tracks
    }

    /// The meeting could not begin.
    func meetingFailed(_ mac: SoundKeeper?) {
        guard isListeningAlone else { return mac?.stop() ?? () }
        tracks?.both.forEach { $0.begin() }
        listenAlone(mac)
    }

    func follow(_ id: String, _ tracks: Tracks) {
        running = (id, tracks, tracks.began)
        noteWhetherHidden()
        guard settings.isOn(.captions) else {
            // Never two that listen, whatever the switches say.
            if isListening { stopListening() }
            return
        }
        begin(id, tracks)
        openWithMeeting()
    }

    private func noteWhetherHidden() {
        wasHidden = goesOn && (!isShown() || isLeaving)
        isLeaving = false
    }

    /// A window that was hidden before the meeting goes again, whether they listen on, rest or have stopped.
    private func leaveIfHidden() {
        guard wasHidden else { return }
        isLeaving = true
        onEnded()
    }

    private func begin(_ id: String, _ tracks: Tracks) {
        if !goesOn { close() }
        self.tracks = tracks
        listen(.meeting(id), hasBoth: true)
        (isMicrophoneDown, sound) = (meetings.isMicrophoneDown, meetings.sound)
        if let running = meetings.dictationBegan { dictation(.began(running)) }
    }

    private func openWithMeeting() {
        guard settings.isOn(.captionsOpen) else { return }
        if !settings[.captionsExplained] {
            settings[.captionsExplained] = true
            isFirstTime = true
        }
        onShow()
    }

    func understood() { isFirstTime = false }

    /// A meeting is recorded and shows no captions.
    var isOffInMeeting: Bool {
        if case .meeting = kind { return false }
        return running != nil && meetings.isRecording
    }

    private func settingsChanged() {
        switch kind {
        case .meeting where isListening && !settings.isOn(.captions):
            // Decided first: the window that hides lets go of what only a meeting left behind.
            let stays = goesOn
            stopListening()
            if stays { kind = .alone }
            onHide()
            if !stays { close() }
        case .alone where isWanted && !settings.isOn(.captionsAlone):
            stopAlone()
        case .alone where isListening && !Practice.isOn && parts.last?.hasBoth != settings[.captionMicrophone]:
            // The microphone comes or goes, the sound of the Mac runs on.
            let mac = capture?.release()
            capture?.stop()
            listenAlone(mac)
        default:
            break
        }
        resume()
    }

    /// Switched on during a call that began without them, or lost them.
    private func resume() {
        guard let running, isOffInMeeting, settings.isOn(.captions), meetings.activeID == running.id else { return }
        guard let tracks = running.tracks else { return pretend(running.id, since: running.began) }
        tracks.both.forEach { $0.followMeeting(isOn: true) }
        begin(running.id, tracks)
    }

    func turnOn() {
        settings.setOn(.captions, true)
        resume()
    }

    /// The meeting is over, its capture still runs. Captions the owner had
    /// before go on with the sound of the Mac right where the meeting ends.
    func meetingEnded(_ id: String, _ capture: MeetingCapture? = nil) {
        guard running?.id == id else { return }
        let wasMadeUp = running?.tracks == nil, hadCaptions = kind == .meeting(id)
        running = nil
        guard hadCaptions || isWanted else { return }
        keepOffsets()
        if isWanted, absent.isEmpty, settings.isOn(.captionsAlone) {
            if wasMadeUp {
                pretend(nil, since: SoundClock.now())
                return leaveIfHidden()
            }
            let tracks = self.tracks ?? Tracks(began: SoundClock.now())
            self.tracks = tracks
            // With captions the last words of the meeting still come through the recording.
            if !hadCaptions { tracks.system.begin() }
            let mac = capture?.handOver(to: tracks.system)
            tracks.mic.finish()
            listenAlone(mac)
            return leaveIfHidden()
        }
        // Switched off during the meeting: then nothing waits to go on.
        if !settings.isOn(.captionsAlone) { isWanted = false }
        stopListening()
        if goesOn {
            kind = .alone
            leaveIfHidden()
        } else {
            onEnded()
        }
    }

    // MARK: On their own

    /// The owner asks for them: the key, the menu, a button. They listen to the
    /// Mac, and to the microphone when that is wanted, below the words that are there.
    func startAlone() {
        guard settings.isOn(.captionsAlone), !isListening else { return }
        guard !meetings.isRecording else { return onShow() }
        problem = nil
        isLeaving = false
        onShow()
        guard !OnlyOne.isAside else { return problem = "Another Sotto is open. Quit one of them first." }
        // Whoever presses is here, whatever macOS said last.
        absent = []
        isWanted = true
        goOn()
    }

    /// At launch, when that is switched on in Settings.
    func startWithSotto() {
        guard settings[.captionsAtStart], settings.isOn(.captionsAlone), !isWanted, !meetings.isRecording else { return }
        if OnlyOne.isAside { absent.insert(.aside) }
        (isWanted, kind) = (true, kind ?? .alone)
        onShow()
        goOn()
    }

    /// Begins, or begins again, unless something is in the way. Nothing here needs the owner.
    private func goOn() {
        stopWaiting()
        guard isWanted, absent.isEmpty, !isListening, !meetings.isRecording, settings.isOn(.captionsAlone) else { return }
        kind = .alone
        if Practice.isOn { return pretend(nil, since: SoundClock.now()) }
        guard isModelReady() else {
            isWaitingForModel = true
            problem = modelTrouble() ?? Self.loading
            waiting = Task { [weak self] in
                while let self, !Task.isCancelled {
                    if self.isModelReady() { return self.goOn() }
                    let why = self.modelTrouble() ?? Self.loading
                    if self.problem != why { self.problem = why }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            }
            return
        }
        if settings[.captionMicrophone], open == nil, AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
            Task {
                if await AVCaptureDevice.requestAccess(for: .audio) { goOn() } else { problem = "Microphone access is off in System Settings." }
            }
            return
        }
        if tracks == nil { tracks = Tracks(began: SoundClock.now()) }
        tracks?.system.begin()
        listenAlone(nil)
    }

    private func stopWaiting() {
        waiting?.cancel()
        waiting = nil
        if isWaitingForModel { (isWaitingForModel, problem) = (false, nil) }
    }

    /// `mac` listens to the Mac already.
    private func listenAlone(_ mac: SoundKeeper?) {
        guard let tracks else { return }
        let wantsMicrophone = settings[.captionMicrophone]
        if wantsMicrophone { tracks.mic.begin() }
        problem = nil
        do {
            if let open, mac == nil {
                capture = try open(wantsMicrophone ? tracks.mic : nil, tracks.system)
            } else {
                let capture = MeetingCapture(
                    mic: wantsMicrophone ? tracks.mic : nil, system: tracks.system, sources: sources, running: mac, previous: tracks.system)
                capture.onMicrophone = { [weak self] in self?.isMicrophoneDown = $0.stoppedAt != nil }
                capture.onMac = { [weak self] in self?.sound = $0 }
                // Whatever does not work yet is tried until it does.
                try capture.start(needsMicrophone: false)
                self.capture = capture
            }
        } catch {
            stopListening()
            return problem = error.localizedDescription
        }
        listen(.alone, hasBoth: wantsMicrophone)
        if let running = meetings.dictationRunning() { dictation(.began(running)) }
    }

    /// The owner stops them. The words stay.
    func stopAlone() {
        stopWaiting()
        isWanted = false
        guard isAlone else { return }
        stopListening()
        saveNote()
    }

    /// Nobody can read them now: they rest, and go on by themselves.
    func pause(for why: Absence) {
        absent.insert(why)
        guard isListeningAlone else { return }
        stopListening()
        saveNote()
    }

    func isBack(from why: Absence) {
        absent.remove(why)
        goOn()
    }

    /// The words from outside of meetings, which are nowhere else.
    private var own: [Row] {
        if parts.allSatisfy({ $0.kind == .alone }) { return rows }
        return rows.filter { part(at: $0.line.start)?.kind == .alone }
    }

    private func part(at time: Double) -> Part? { parts.last { $0.from <= time } ?? parts.first }

    /// Words that closing would delete.
    var hasUnkept: Bool { !isKept && !isLetGo && !own.isEmpty }

    /// The cross. A meeting's captions are only hidden. On their own they end,
    /// and the window asks first when there are words that are nowhere else.
    /// Quitting asks too, also during a meeting: then there is something to do afterwards.
    func closeAsked(then act: (() -> Void)? = nil) {
        if case .meeting = kind, act == nil { return onHide() }
        if !hasUnkept, isAlone { stopAlone() }
        // The last words could not be added: then it asks after all.
        guard hasUnkept else {
            if case .meeting = kind { return act?() ?? () }
            close()
            onHide()
            return act?() ?? ()
        }
        afterAnswer = act
        isAsking = true
        onShow()
    }

    enum Answer { case delete, keep, cancel }

    func answer(_ answer: Answer) {
        guard isAsking else { return }
        isAsking = false
        let act = afterAnswer
        afterAnswer = nil
        switch answer {
        case .cancel: return
        case .keep: guard keep() else { return }
        case .delete: isLetGo = true
        }
        if isAlone {
            stopAlone()
            close()
            onHide()
        }
        act?()
    }

    /// The window is hidden, which ends nothing: a word that was just missed is
    /// there when it opens again. Only what a meeting left behind goes: it is in the transcript.
    func windowClosed() {
        isLeaving = false
        review = nil
        isAsking = false
        afterAnswer = nil
        if isListening || isAlone { return }
        close()
    }

    /// Nothing is left of what was said.
    func close() {
        stopWaiting()
        stopListening()
        loop?.cancel()
        loop = nil
        tracks?.both.forEach { $0.forget() }
        (tracks, parts, hearer, isWanted) = (nil, [], nil, false)
        (kind, rows, review, problem, isKept, note) = (nil, [], nil, nil, false, nil)
        (colors, told, given) = ([:], [], [:])
        (isAsking, isFirstTime, isLetGo, afterAnswer) = (false, false, false, nil)
    }

    /// The shortcut, and the menu bar: shows and hides, and starts when there is nothing yet.
    func toggle(isShown: Bool) {
        if isShown { return onHide() }
        if kind != nil || meetings.isRecording { return onShow() }
        startAlone()
    }

    // MARK: Listening

    private var now: Double { SoundClock.now().timeIntervalSince(tracks?.began ?? SoundClock.now()) }

    /// The words go on in the same list. What is being said right now is one
    /// line, whoever hands over its sound.
    private func listen(_ kind: Kind, hasBoth: Bool) {
        guard let tracks else { return }
        let isNew = !isListening && rows.isEmpty
        // Captions that come back during a meeting find its clock anew.
        if parts.last?.kind != kind || parts.last?.hasBoth != hasBoth || (kind != .alone && !isListening) { parts.append(Part(kind: kind, from: isNew ? 0 : now, hasBoth: hasBoth)) }
        if !isListening || self.kind != kind { (review, finder) = (nil, nil) }
        (self.kind, problem) = (kind, nil)
        (isAsking, afterAnswer) = (false, nil)
        if isLetGo { isLetGo = false }
        if !isListening { isListening = true }
        if isNew { onBegin() }
        if hearer == nil {
            let hear = self.hear ?? { [weak self, transcriber] samples in await transcriber.caption(samples, names: self?.names()) }
            hearer = CaptionHearer(sides: [.init(.mic, tracks.mic.sound), .init(.system, tracks.system.sound)], hear: hear)
        }
        if loop == nil, let hearer { loop = Task { [weak self] in await self?.run(hearer) } }
    }

    private func run(_ hearer: CaptionHearer) async {
        while !Task.isCancelled, self.hearer === hearer {
            let pace = CaptionPace.now(isHot: isHot(), took: hearer.took, sides: parts.last?.hasBoth == true ? 2 : 1)
            hearer.pace = pace
            if self.pace.reason != pace.reason { self.pace = pace }
            // Only while the text of a dictation is heard, a fraction of a second.
            if !isHearingDictation() || !isListening, await hearer.step() {
                guard !Task.isCancelled else { return }
                show()
            } else if isListening {
                try? await Task.sleep(nanoseconds: 100_000_000)
            } else {
                // What was said last is heard too. Then no sound is left.
                tracks?.both.forEach { $0.forget() }
                hearer.settle()
                loop = nil
                show()
                if note != nil { saveNote() }
                return
            }
        }
    }

    /// The sound ends here. `run` hears what there is still to hear.
    private func stopListening() {
        capture?.stop()
        capture = nil
        keepOffsets()
        tracks?.both.forEach { $0.finish() }
        if dictationBegan != nil {
            // Nobody asked for captions of a dictation.
            dictationBegan = nil
            tracks?.mic.forget()
            hearer?.hold(.mic, false)
        }
        if isListening { isListening = false }
        if isMicrophoneDown { isMicrophoneDown = false }
        if sound != SoundState() { sound = SoundState() }
    }

    /// Looked up once in a while: the Directory hardly changes during a call.
    private func names() -> NameFinder? {
        if let finder, Date().timeIntervalSince(finder.made) < 60 { return finder.names }
        var names: NameFinder?
        if case .meeting(let id) = kind {
            names = meetings.names(for: id)
        } else if settings.isOn(.names) {
            names = NameFinder(terms: settings.vocabularyBoost ? Listening.heard(store, settings) : [])
        }
        finder = (Date(), names)
        return names
    }

    /// What is dictated during a call is for another window. It stays out here as it does in the transcript.
    func dictation(_ recorded: DictationController.Recorded, now: Date = Date()) {
        guard isListening, let hearer, let tracks, settings.isOn(.dictationApart) else { return }
        switch recorded {
        case .began(let date):
            dictationBegan = date
            hearer.hold(.mic, true)
        case .nothing:
            dictationBegan = nil
            hearer.hold(.mic, false)
        case .dictated:
            guard let from = dictationBegan else { return }
            dictationBegan = nil
            Task {
                await hearer.leaveOut(.mic, from: from.timeIntervalSince(tracks.began) - 0.4, to: now.timeIntervalSince(tracks.began) + 0.4)
                if self.hearer === hearer { show() }
            }
        }
    }

    // MARK: What is shown

    private func lookAtNames() {
        guard case .meeting = kind, isListening else { return }
        show()
    }

    /// Where the meeting's clock begins on the captions' one. Known once its first sound came.
    private func offset(_ track: MeetingSegment.Track, in part: Part) -> Double? {
        if let known = part.offsets[track.rawValue] { return known }
        guard part.kind == parts.last?.kind else { return nil }
        return track == .mic ? tracks?.mic.offset : tracks?.system.offset
    }

    /// The next meeting has another.
    private func keepOffsets() {
        guard let tracks, let last = parts.indices.last, case .meeting = parts[last].kind else { return }
        for (track, side) in [(tracks.mic, MeetingSegment.Track.mic), (tracks.system, .system)] where parts[last].offsets[side.rawValue] == nil {
            parts[last].offsets[side.rawValue] = track.offset
        }
    }

    func show() {
        guard let hearer else { return }
        if isListening, let part = parts.last, case .meeting(let id) = part.kind, let session = meetings.liveSession, session.meetingID == id {
            hearer.name { line in
                guard let offset = offset(line.track, in: part), line.start >= part.from, line.start >= offset else { return nil }
                return session.voices(for: line.words.map { WordTime(start: $0.start - offset, end: $0.end - offset) }, on: line.track)
            }
        }
        let new = rows(hearer.book.lines)
        if new != rows { rows = new }
        // The whole note is written again, so a long one more rarely.
        if let note, Date().timeIntervalSince(note.saved) >= max(10, Double(note.lines) / 50), note.lines != own.filter({ !$0.line.isOpen }).count { saveNote() }
    }

    private func rows(_ lines: [CaptionLine]) -> [Row] {
        var out: [Row] = []
        out.reserveCapacity(lines.count)
        // Nearly all of a long day is as it was. Only the names of the meeting that runs can still change.
        let from: Double
        if isListening, let part = parts.last, part.kind != .alone { from = part.from } else { from = .infinity }
        while out.count < min(lines.count, rows.count) {
            let row = rows[out.count]
            guard row.line == lines[out.count], row.line.start < from else { break }
            out.append(row)
        }
        guard out.count < lines.count else { return out }
        let who = names(lines)
        let known = Dictionary(rows[min(out.count, rows.count)...].compactMap { row in row.speaker.map { (row.id, $0) } }, uniquingKeysWith: { $1 })
        for line in lines[out.count...] {
            // Once the meeting is over the live names are gone: what stood there stays.
            let speaker = line.start >= from ? who(line) : known[line.id] ?? who(line)
            let before = out.last
            // A name that was shown stays, so that nothing below it moves.
            let shows = speaker != nil && (told.contains(line.id) || before?.speaker != speaker)
            if shows { told.insert(line.id) }
            out.append(Row(line: line, speaker: speaker, showsName: shows))
        }
        return out
    }

    /// Who said a line: by the live names once they know, and until then only which side it was.
    private func names(_ lines: [CaptionLine]) -> (CaptionLine) -> Speaker? {
        func speaker(_ name: String, isMe: Bool = false) -> Speaker {
            if isMe { return Speaker(name: name, color: 0) }
            if colors[name] == nil { colors[name] = colors.count + 1 }
            return Speaker(name: name, color: colors[name]!)
        }
        let hadNames = parts.contains { $0.kind != .alone || $0.hasBoth }
        func alone(_ line: CaptionLine) -> Speaker? {
            if line.track == .mic { return speaker("Me", isMe: true) }
            if part(at: line.start)?.hasBoth == true { return speaker("Them") }
            // Below the names of a meeting a line without one would look like its last speaker.
            return hadNames ? Speaker(name: "This Mac", color: -1) : nil
        }
        guard case .meeting(let id) = kind, let meeting = store.meeting(id) else { return alone }
        let from = parts.last?.from ?? 0
        let view = meetings.liveID == id ? meetings.liveView : nil
        var keys: [LiveNamer.Voice: String] = [:]
        for (key, voices) in view?.voices ?? [:] { for voice in voices { keys[voice] = key } }
        // Two or more people at the microphone: a line without a voice yet is anybody's.
        let isShared = (view?.voices.values.filter { $0.contains { $0.track == MeetingSegment.Track.mic.rawValue } && !$0.contains { $0.track == MeetingSegment.Track.system.rawValue } }.count ?? 0) > 1
        let isUnclear = view?.askMe.isEmpty == false || isShared
        return { line in
            if line.start < from { return alone(line) }
            guard let key = line.voice.flatMap({ keys[$0] }) else {
                if line.track == .system { return Speaker(name: meeting.name(for: MeetingSegment.them), color: -1) }
                // Several people at the microphone, and nobody said which one is the owner.
                return isUnclear ? Speaker(name: "Your side", color: -1) : speaker("Me", isMe: true)
            }
            if key == MeetingSegment.me { return speaker("Me", isMe: true) }
            return speaker(view?.names[key] ?? meeting.name(for: key))
        }
    }

    // MARK: Looking back

    static let missed = 30.0

    /// The last half minute, held still. Once more: half a minute further back.
    func whatDidIMiss() {
        isLeaving = false
        // Nothing was started: the window says what it is for.
        guard kind != nil else { return onShow() }
        if var old = review {
            old.reach(old.seconds + Self.missed)
            if old != review { review = old }
        } else {
            let end = isListening ? max(now, rows.last?.line.end ?? 0) : rows.last?.line.end ?? 0
            var new = Review(seconds: 0, rows: rows, end: end)
            new.reach(Self.missed)
            review = new
        }
        onShow()
    }

    func backToNow() { review = nil }

    /// Marks a line, or takes the mark away. In a meeting it shows on the meeting's page.
    func mark(_ id: Int) {
        guard let hearer, let line = hearer.book.lines.first(where: { $0.id == id }), !line.words.isEmpty else { return }
        let isMarked = !line.isMarked
        if let part = part(at: line.start), case .meeting(let meeting) = part.kind, store.meeting(meeting) != nil {
            let offset = offset(line.track, in: part) ?? 0
            let spot = Meeting.Spot(track: line.track.rawValue, start: line.start - offset, end: line.end - offset)
            guard store.updateSide(meeting, { side in
                var marks = (side.marks ?? []).filter { !($0.track == spot.track && $0.start < spot.end && $0.end > spot.start) }
                if isMarked { marks.append(spot) }
                side.marks = marks.isEmpty ? nil : marks.sorted { $0.start < $1.start }
            }) else { return }
        }
        hearer.mark(id, isMarked)
        defer { if note != nil { saveNote() } }
        if let index = review?.rows.firstIndex(where: { $0.id == id }) { review?.rows[index].line.isMarked = isMarked }
        show()
    }

    /// The words as plain text, a marked line with a star.
    static func text(_ rows: [Row]) -> String {
        rows.map { row in
            (row.showsName ? (row.speaker.map { "\($0.name): " } ?? "") : "") + (row.line.isMarked ? "\u{2605} " : "") + row.line.text
        }.joined(separator: "\n")
    }

    /// Only when asked: what is here goes into a quick note, which is saved and
    /// encrypted like any other. What is said afterwards is added to it.
    @discardableResult
    func keep() -> Bool {
        guard let first = own.first, let began = tracks?.began else { return false }
        if note == nil {
            let date = Date()
            let title = "Captions, " + began.addingTimeInterval(first.line.start).formatted(.dateTime.month(.abbreviated).day().hour().minute())
            note = (QuickNote(id: UUID().uuidString, createdAt: date, updatedAt: date, text: title), 0, .distantPast)
        }
        return saveNote(isNew: !isKept)
    }

    /// Before Sotto quits: the words since the note was last written. One the
    /// owner changed stays as it is, and then the words count as not kept.
    func saveKept() { if note != nil { saveNote() } }

    /// Writes the words to their note. One that was changed or deleted since is
    /// the owner's: it stays as it is, and the button comes back.
    @discardableResult
    private func saveNote(isNew: Bool = false) -> Bool {
        guard var (kept, _, _) = note.map({ ($0.note, $0.lines, $0.saved) }) else { return false }
        if !isNew, store.quickNotes().first(where: { $0.id == kept.id })?.text != kept.text {
            (note, isKept) = (nil, false)
            return false
        }
        let title = kept.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        kept.text = title + "\n\n" + Self.text(own)
        kept.updatedAt = Date()
        isKept = store.saveQuickNote(kept)
        if isKept {
            note = (kept, own.filter { !$0.line.isOpen }.count, Date())
        } else {
            note = nil
            problem = "The text could not be saved."
        }
        return isKept
    }

    // MARK: Practice

    /// The practice copy: made-up words on a clock, no sound and no model.
    func pretend(_ id: String?, since: Date) {
        if let id {
            running = (id, nil, since)
            noteWhetherHidden()
        } else {
            isWanted = true
        }
        guard id == nil || settings.isOn(.captions) else {
            if isListening { stopListening() }
            return
        }
        if id != nil, !goesOn { close() }
        loop?.cancel()
        if tracks == nil { tracks = Tracks(began: since) }
        // The made-up talk goes on after a stop, and begins anew with a meeting.
        let isNew = id != nil || kind != .alone || given.isEmpty
        if isNew { given = [:] }
        hearer?.settle(keepsOpenWords: isNew)
        let shift = isNew ? since.timeIntervalSince(tracks!.began) : pretended.shift + SoundClock.now().timeIntervalSince(pretended.at)
        let wasEmpty = rows.isEmpty
        parts.append(Part(kind: id.map(Kind.meeting) ?? .alone, from: rows.isEmpty ? 0 : now, hasBoth: true, offsets: [0: shift, 1: shift]))
        (kind, problem, isListening) = (parts[parts.count - 1].kind, nil, true)
        if wasEmpty { onBegin() }
        // No side is ever due without sound: the words come from the clock.
        let hearer = self.hearer ?? CaptionHearer(sides: []) { _ in nil }
        self.hearer = hearer
        loop = Task { [weak self] in
            while !Task.isCancelled, let self, self.hearer === hearer, self.isListening {
                self.pretended = (shift, SoundClock.now())
                hearer.pretend(PracticeMeeting.lines, at: self.now - shift, shift: shift, given: &self.given)
                self.show()
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        if id != nil { openWithMeeting() }
    }
    private var pretended = (shift: 0.0, at: Date.distantPast)
}

/// The sound of one side for the captions: into memory, on their clock, and nowhere else.
final class CaptionTrack: SoundTaker {
    let sound = CaptionSound()
    private let began: Date
    private let lock = NSLock()
    private var written = 0
    private var isOpen = false
    /// Where the meeting's first sample stands. Nil until its sound comes.
    private var first: Int?
    private var isInMeeting = false

    init(began: Date) { self.began = began }

    func begin() {
        lock.lock()
        (isOpen, isInMeeting) = (true, false)
        lock.unlock()
        sound.end(false)
    }

    /// The sound comes from a recording from now on, which has a clock of its own.
    func followMeeting(isOn: Bool) {
        lock.lock()
        // What listens on its own still gives its last sound until the recording takes over.
        (isInMeeting, first) = (true, nil)
        if isOn { isOpen = true }
        lock.unlock()
        if isOn { sound.end(false) } else { finish() }
    }

    /// Where the clock of the meeting begins on the one of the captions, in seconds.
    var offset: Double? {
        lock.lock()
        defer { lock.unlock() }
        return first.map { Double($0) / Double(AudioJournal.sampleRate) }
    }

    /// Sound that comes straight from the Mac or the microphone.
    func append(_ samples: [Float]) {
        lock.lock()
        defer { lock.unlock() }
        guard isOpen, !samples.isEmpty else { return }
        // A device that changed leaves a hole, as in `MeetingTrack`.
        fill(less: samples.count)
        put(samples)
    }

    func passed() {
        lock.lock()
        defer { lock.unlock() }
        if isOpen { fill(less: AudioJournal.sampleRate / 2) }
    }

    /// Sound of a recording. `end` is how many samples it has with these.
    func take(_ samples: [Float], end: Int, isHole: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard isOpen, isInMeeting else { return }
        guard let first else {
            // The hole before its first sound is no hole here: there was other sound in it.
            guard !isHole else { return }
            fill(less: samples.count)
            first = written - (end - samples.count)
            return put(samples)
        }
        let missing = first + end - samples.count - written
        if missing > 0 { pass(missing) }
        put(samples)
    }

    private func fill(less: Int) {
        let gap = Int(SoundClock.now().timeIntervalSince(began) * Double(AudioJournal.sampleRate)) - less - written
        if gap > AudioJournal.sampleRate / 2 { pass(gap) }
    }

    private func pass(_ count: Int) {
        sound.pass(count)
        written += count
    }

    private func put(_ samples: [Float]) {
        sound.append(samples)
        written += samples.count
    }

    /// Nothing more comes. What is there can still be heard, until `forget`.
    func finish() {
        lock.lock()
        isOpen = false
        lock.unlock()
        sound.end(true)
    }

    func forget() { sound.forget(before: .infinity) }
}

extension CaptionHearer {
    /// Puts in what would have been heard by then. `given` counts the settled words of each line.
    func pretend(_ lines: [[PracticeMeeting.Turn]], at time: Double, shift: Double = 0, given: inout [Int: Int]) {
        for (index, line) in lines.enumerated() {
            guard let first = line.first, let last = line.last, first.start < time, given[index] ?? 0 >= 0 else { continue }
            let (segment, times) = PracticeMeeting.said(line, meeting: "")
            let words = zip(WordTime.split(segment.text), times).map { text, time in
                CaptionWord(text: text, start: segment.start + time.start, end: segment.start + time.end)
            }
            let isOver = time > last.end + 0.7
            let settled = isOver ? words.count : words.prefix { $0.end < time - 1.5 }.count
            let before = given[index] ?? 0
            func placed(_ word: CaptionWord, isSure: Bool) -> CaptionWord { CaptionWord(text: word.text, start: word.start + shift, end: word.end + shift, isSure: isSure) }
            let sure = words[before..<max(before, settled)].map { placed($0, isSure: true) }
            add(sure, open: words[max(before, settled)...].filter { $0.end < time - 0.4 }.map { placed($0, isSure: false) }, on: first.track, isOver: isOver)
            given[index] = isOver ? -1 : settled
        }
    }
}
