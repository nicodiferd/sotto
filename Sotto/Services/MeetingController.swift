import AVFoundation
import AppKit
import CryptoKit
import Foundation

/// How loud each side of a running meeting is, from 0 to 1.
@MainActor
final class MeetingLevels: ObservableObject {
    @Published var mic: Float = 0
    @Published var system: Float = 0
}

/// Owns a meeting recording from Start Meeting to finished notes.
///
/// The same order of writes as dictation keeps "nothing is ever lost" true:
/// 1. the meeting row is committed before any audio is captured,
/// 2. both sides of the call are flushed to encrypted journals every second,
/// 3. each stretch of speech is committed as soon as it is transcribed,
/// 4. audio is only deleted after the meeting is marked done.
/// Notes are written last, from the saved transcript, and never change it.
@MainActor
final class MeetingController: ObservableObject {
    /// The meeting being recorded right now.
    @Published private(set) var activeID: String?
    @Published private(set) var started: Date?
    /// Loudness of both sides, on its own because it changes many times a second.
    let levels = MeetingLevels()
    /// True once anything was heard from the call. Until then the screen
    /// explains the system audio permission, which macOS will not report on.
    @Published private(set) var heardCall = false
    /// Why the call audio is not being recorded, when it could not start.
    @Published private(set) var captureProblem: String?
    /// The microphone stopped during the meeting and did not start again yet.
    @Published private(set) var isMicrophoneDown = false
    /// What Sotto is doing to a meeting after it ended, by meeting id.
    @Published private(set) var working: [String: String] = [:]
    /// Why notes could not be written, by meeting id.
    @Published private(set) var notesProblem: [String: String] = [:]
    /// Why the Markdown copy could not be saved, by meeting id.
    @Published private(set) var exportProblem: [String: String] = [:]
    /// Shown once when a meeting could not start.
    @Published var startProblem: String?

    let store: Store
    let vault: Vault
    let settings: AppSettings
    private let models: ModelStatus
    private let transcriber: Transcriber
    private let cleaner: Cleaner
    let backups: BackupService
    private let permissions: Permissions
    let voices: SpeakerSeparator
    let sourceSeparator = SourceSeparator()

    /// How people are told apart. `source` is the method up to 0.2, only
    /// used to compare the two.
    enum Method { case voices, source }
    var method = Method.voices
    /// What takes part in deciding who a voice is.
    var evidence = VoiceDecider.Evidence.prints
    var tuning = VoiceDecider.Tuning()
    /// Lets the evaluation reuse a transcript instead of transcribing the same recording again.
    var savedTranscript: ((MeetingSegment.Track, Double) -> Transcriber.Heard?)?
    /// Lets the evaluation reuse what was heard in a recording, for the new and the old method.
    var savedSource: ((String, VoiceDecider.Source) async -> VoiceDecider.Source?)?
    var savedSourceVoices: ((String, Int?) async -> SourceSeparator.Voices?)?

    /// What the last correction in a meeting changed, newest last.
    @Published var corrections: [String: [VoiceCorrection]] = [:]
    /// Earlier meetings where a voice that was just named seems to talk too.
    @Published var earlierOffer: EarlierOffer?
    /// Names shown while the meeting runs, and until the pass after it is
    /// done. Never saved: what is saved stays as plain as it is without it.
    @Published var liveView: LiveNamer.View?
    /// The meeting `liveView` belongs to.
    @Published var liveID: String?
    var liveSession: LiveSession?
    /// Sessions of meetings that ended and are still being finished.
    var endedSessions: [String: LiveSession] = [:]
    /// True while a dictation is being recorded or written: it goes first.
    var isDictating: () -> Bool = { false }

    /// Meetings whose voices are being told apart again right now.
    @Published var separating = Set<String>()
    /// Meetings that changed while their notes were being written.
    private var staleNotes = Set<String>()

    private struct Job {
        let meetingID: String
        let track: MeetingSegment.Track
        let chunk: SpeechSegmenter.Chunk
    }

    private var capture: MeetingCapture?
    private var jobs: AsyncStream<Job>.Continuation?
    private var transcription: Task<Void, Never>?

    init(
        store: Store, vault: Vault, settings: AppSettings, models: ModelStatus, transcriber: Transcriber,
        cleaner: Cleaner, backups: BackupService, permissions: Permissions, voices: SpeakerSeparator
    ) {
        self.voices = voices
        self.store = store
        self.vault = vault
        self.settings = settings
        self.models = models
        self.transcriber = transcriber
        self.cleaner = cleaner
        self.backups = backups
        self.permissions = permissions
        store.onForget = { [weak self] in
            self?.corrections = [:]
            self?.earlierOffer = nil
        }
    }

    var isRecording: Bool { activeID != nil }
    /// Recording, or still busy with a meeting that ended.
    var isBusy: Bool { isRecording || !working.isEmpty }

    func toggle() {
        if isRecording { stop() } else { start() }
    }

    // MARK: Recording

    /// Starts a meeting whose title and people are known up front.
    /// `fromCalendar` when nobody saw the names before the recording started.
    func start(title: String, people: String, fromCalendar: Bool = false) {
        start()
        guard let id = activeID else { return }
        if !title.trimmingCharacters(in: .whitespaces).isEmpty { setTitle(id, title) }
        if !Meeting.parsePeople(people).isEmpty {
            setPeople(id, people)
            if fromCalendar { store.updateMeeting(id) { $0.details.peopleFromCalendar = true } }
        }
    }

    func start() {
        guard !isRecording else { return }
        startProblem = nil
        guard !Practice.isOn else { return startPretend() }
        guard models.speech == .ready else {
            startProblem = models.speech.isBusy ? "The speech model is still loading." : "The speech model is not ready."
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            break
        case .notDetermined:
            Task {
                if await permissions.requestMicrophone() {
                    start()
                } else {
                    startProblem = "Microphone access was denied."
                }
            }
            return
        default:
            startProblem = "Microphone access is off in System Settings."
            return
        }

        let id = UUID().uuidString
        let micFile = id + ".mic.sjournal"
        let systemFile = id + ".call.sjournal"
        let now = Date()
        let capture: MeetingCapture
        do {
            try Paths.ensure()
            try store.beginMeeting(id: id, micFile: micFile, systemFile: systemFile)
            let mic = MeetingTrack(
                track: .mic, writer: try AudioJournalWriter(url: Paths.meetingAudioFile(micFile), vault: vault),
                started: now)
            let system = MeetingTrack(
                track: .system, writer: try AudioJournalWriter(url: Paths.meetingAudioFile(systemFile), vault: vault),
                started: now)
            capture = MeetingCapture(
                mic: mic, system: system, microphone: settings.microphoneUID,
                cancelEcho: settings.meetingEchoCancellation)
        } catch {
            store.deleteMeeting(id)
            startProblem = error.localizedDescription
            return
        }

        let (stream, continuation) = AsyncStream<Job>.makeStream()
        for track in [capture.mic, capture.system] {
            let kind = track.track
            track.onChunk = { chunk in continuation.yield(Job(meetingID: id, track: kind, chunk: chunk)) }
        }
        capture.mic.onLevel = { [weak self] level in
            guard let self, !self.isMicrophoneDown else { return }
            self.levels.mic = level
        }
        capture.onMicrophone = { [weak self] works in self?.microphoneChanged(works) }
        capture.system.onLevel = { [weak self] level in
            guard let self else { return }
            self.levels.system = level
            if level > 0.08, !self.heardCall { self.heardCall = true }
        }
        do {
            if settings.playSounds { NSSound(named: "Tink")?.play() }
            try capture.start()
        } catch {
            capture.stop()
            continuation.finish()
            store.deleteMeeting(id)
            startProblem = error.localizedDescription
            return
        }

        self.capture = capture
        jobs = continuation
        transcription = Task { [weak self] in
            for await job in stream { _ = await self?.transcribe(job) }
        }
        captureProblem = capture.systemError
        isMicrophoneDown = false
        heardCall = false
        levels.mic = 0
        levels.system = 0
        started = now
        activeID = id
        startLiveNames(id)
    }

    func microphoneChanged(_ works: Bool) {
        isMicrophoneDown = !works
        if !works { levels.mic = 0 }
    }

    /// The practice copy's meeting: made-up lines on a clock instead of a
    /// recording. `at` begins that many seconds in, for the self test.
    func startPretend(at begin: Double = 0) {
        let id = UUID().uuidString
        do {
            try store.beginMeeting(id: id, micFile: id + ".mic.sjournal", systemFile: id + ".call.sjournal")
        } catch {
            startProblem = error.localizedDescription
            return
        }
        heardCall = false
        let now = Date().addingTimeInterval(-begin)
        started = now
        activeID = id
        startLiveNames(id, pretend: PracticeMeeting.heard)
        transcription = Task { [weak self] in
            var waiting = PracticeMeeting.lines[...]
            while let self, self.activeID == id {
                let time = Date().timeIntervalSince(now)
                let talking = PracticeMeeting.lines.joined().first { $0.start <= time && time < $0.end }?.track
                let isGone = PracticeMeeting.microphoneGone.contains(time)
                if self.isMicrophoneDown != isGone { self.microphoneChanged(!isGone) }
                self.levels.mic = isGone ? 0 : talking == .mic ? .random(in: 0.3...0.8) : 0.02
                self.levels.system = talking == .system ? .random(in: 0.3...0.8) : 0
                if talking == .system, !self.heardCall { self.heardCall = true }
                // A line shows up a moment after it was said.
                if let line = waiting.first, line[line.count - 1].end + 1 < time {
                    waiting.removeFirst()
                    let (segment, words) = PracticeMeeting.said(line, meeting: id)
                    self.store.addSegment(segment)
                    self.store.saveWords(words, for: segment)
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    func stop() {
        guard let id = activeID else { return }
        let duration = started.map { Date().timeIntervalSince($0) } ?? 0
        capture?.stop()
        jobs?.finish()
        self.capture = nil
        jobs = nil
        activeID = nil
        started = nil
        levels.mic = 0
        levels.system = 0
        captureProblem = nil
        isMicrophoneDown = false
        if settings.playSounds { NSSound(named: "Pop")?.play() }

        store.updateMeeting(id) {
            $0.duration = duration
            $0.status = .finishing
        }
        working[id] = "Finishing the transcript"
        stopLiveNames(id)
        let pending = transcription
        transcription = nil
        Task {
            await pending?.value
            await finish(id)
        }
    }

    /// False when the speech is still not saved as text. Then the meeting
    /// remembers where it is, and keeps its recording.
    private func transcribe(_ job: Job) async -> Bool {
        let heard: Transcriber.Heard
        if let saved = savedTranscript?(job.track, job.chunk.start) {
            heard = saved
        } else {
            var fresh = try? await transcriber.hear(job.chunk.samples)
            if fresh == nil { fresh = try? await transcriber.hear(job.chunk.samples) }
            guard let fresh else {
                miss(job)
                return false
            }
            heard = fresh
        }
        guard !heard.text.isEmpty, store.meeting(job.meetingID) != nil else { return true }
        let segment = MeetingSegment(
            id: UUID().uuidString, meetingID: job.meetingID, track: job.track,
            speaker: job.track == .mic ? MeetingSegment.me : MeetingSegment.them,
            start: job.chunk.start, end: job.chunk.end, text: heard.text)
        guard store.addSegment(segment) else {
            miss(job)
            return false
        }
        store.saveWords(heard.words, for: segment)
        saveMisses(job.meetingID)
        markRecentEchoes(segment)
        hintLive(segment, job.chunk.samples)
        return true
    }

    /// Speech that only became text after the call, by meeting: the live names never saw it.
    var lateSpots: [String: [Meeting.Spot]] = [:]

    /// Speech that failed and could not even be noted down, for example on a full disk.
    private var unsavedMisses: [String: [Meeting.Spot]] = [:]

    private func miss(_ job: Job) {
        unsavedMisses[job.meetingID, default: []].append(
            Meeting.Spot(track: job.track.rawValue, start: job.chunk.start, end: job.chunk.end))
        saveMisses(job.meetingID)
    }

    /// False while something that failed is only known in memory.
    @discardableResult
    private func saveMisses(_ id: String) -> Bool {
        guard let spots = unsavedMisses[id], store.meeting(id) != nil else {
            unsavedMisses[id] = nil
            return true
        }
        store.updateMeeting(id) {
            var missed = $0.details.missed ?? []
            // One end may differ when a crash cut the recording short.
            for spot in spots where !missed.contains(where: { Self.isSame($0, spot) }) { missed.append(spot) }
            $0.details.missed = missed
        }
        let saved = store.meeting(id)?.details.missed ?? []
        guard spots.allSatisfy({ spot in saved.contains { Self.isSame($0, spot) } }) else { return false }
        unsavedMisses[id] = nil
        return true
    }

    private static func isSame(_ one: Meeting.Spot, _ two: Meeting.Spot) -> Bool {
        one.track == two.track && abs(one.start - two.start) < 0.05
    }

    /// Tries the speech that could not be transcribed again, from the
    /// recording. `isGone` when some of it is not in the recording any more.
    /// With `keeping`, what worked stays noted down until the caller is done
    /// with it, and is returned.
    private func retryMissed(_ id: String, keeping: Bool = false) async -> (isGone: Bool, done: [Meeting.Spot]) {
        var isGone = false
        var done: [Meeting.Spot] = []
        for spot in store.meeting(id)?.details.missed ?? [] {
            guard let meeting = store.meeting(id), let track = MeetingSegment.Track(rawValue: spot.track) else { continue }
            let url = (track == .mic ? meeting.micFile : meeting.systemFile).map(Paths.meetingAudioFile)
            // Sotto may have been killed right after the line was saved.
            let isThere = store.segments(of: id).contains { $0.track == track && abs($0.start - spot.start) < 0.05 }
            if !isThere {
                if let url, FileManager.default.fileExists(atPath: url.path) {
                    let vault = self.vault
                    let samples = await Task.detached(priority: .userInitiated) {
                        try? AudioJournal.read(url: url, vault: vault, seconds: spot.start..<spot.end)
                    }.value
                    // Unreadable is not the same as nothing there: it may be the wrong key.
                    guard let samples else { continue }
                    if samples.isEmpty {
                        isGone = true
                    } else if !(await transcribe(Job(meetingID: id, track: track, chunk: .init(start: spot.start, samples: samples)))) {
                        continue
                    } else {
                        lateSpots[id, default: []].append(spot)
                    }
                } else {
                    isGone = true
                }
            }
            done.append(spot)
            if !keeping { forgetMissed(id, [spot]) }
        }
        return (isGone, done)
    }

    private func forgetMissed(_ id: String, _ spots: [Meeting.Spot]) {
        store.updateMeeting(id) {
            $0.details.missed?.removeAll { spot in spots.contains { Self.isSame($0, spot) } }
            if $0.details.missed?.isEmpty == true { $0.details.missed = nil }
        }
    }

    /// Transcribes what is missing from a finished meeting, when the user asks.
    func transcribeMissed(_ id: String) async {
        guard let meeting = store.meeting(id), meeting.status.isFinished, meeting.details.missed != nil,
            working[id] == nil, models.speech == .ready
        else { return }
        working[id] = "Transcribing the rest"
        // Nothing was done with a meeting that had no text at all, so it goes through everything.
        guard meeting.status == .done else { return await finish(id, recovered: meeting.recovered) }
        recognizeExport(id)
        separating.insert(id)
        defer { lateSpots[id] = nil }
        // A line that was saved right before Sotto was quit still has no voice,
        // unless the user gave it one since.
        let spots = meeting.details.missed ?? []
        let claimed = Set(meeting.details.markedMine ?? [])
        let before = Set(store.segments(of: id).filter { line in
            line.speaker != (line.track == .mic ? MeetingSegment.me : MeetingSegment.them) || claimed.contains(line.id) || !spots.contains { $0.track == line.track.rawValue && abs($0.start - line.start) < 0.05 }
        }.map(\.id))
        let (isGone, done) = await retryMissed(id, keeping: true)
        let hasMore = store.segments(of: id).contains { !before.contains($0.id) }
        if hasMore {
            // Older corrections know nothing of these lines.
            corrections[id] = nil
            markEchoes(id, among: store.segments(of: id))
            await placeLines(id, besides: before)
        }
        // Only now: until their voices are known, the recording is still needed.
        forgetMissed(id, done)
        separating.remove(id)
        working[id] = nil
        store.updateMeeting(id) { $0.error = Self.problem($0, hasText: true, isGone: isGone, again: true) }
        sweepAudio()
        // Also when somebody was renamed in the meantime.
        if hasMore || staleNotes.remove(id) != nil {
            if store.meeting(id)?.details.notes == nil { rewriteNotes(id) } else { renameInNotes(id) }
            exportMarkdown(id)
            backups.scheduleSoon()
        }
    }

    /// What to say about a meeting whose transcript is not complete.
    private static func problem(_ meeting: Meeting, hasText: Bool, isGone: Bool = false, again: Bool = false) -> String? {
        let what = hasText ? "Part of this meeting" : "This meeting"
        if meeting.details.missed != nil { return "\(what) \(again ? "still " : "")could not be transcribed. Its recording is kept so you can try again." }
        if isGone { return "\(what) could not be transcribed, and its recording is no longer there." }
        return hasText ? nil : "No speech was heard"
    }

    /// Only the last stretch of the call can have just come out of the speakers.
    func markRecentEchoes(_ segment: MeetingSegment) {
        markEchoes(segment.meetingID, among: store.segments(of: segment.meetingID).filter { $0.end > segment.start - 30 })
    }

    private func markEchoes(_ id: String, among segments: [MeetingSegment]) {
        var changes: [String: (speaker: String, echo: Bool)] = [:]
        let echoes = EchoDetector.echoes(in: segments)
        for segment in segments where echoes.contains(segment.id) && !segment.echo {
            changes[segment.id] = (segment.speaker, true)
        }
        store.relabelSegments(id, changes)
    }

    // MARK: After the call

    func finish(_ id: String, recovered: Bool = false) async {
        guard saveMisses(id) else {
            // Not finished: the recording stays, and the next launch goes over it again.
            working[id] = nil
            endLiveNames(id)
            return
        }
        // Cut short from here on, it is finished at the next launch.
        let wasFailed = store.meeting(id)?.status == .failed
        if wasFailed { store.updateMeeting(id) { $0.status = .finishing } }
        let isGone = await retryMissed(id).isGone
        guard saveMisses(id), let meeting = store.meeting(id) else {
            // Deleted while its last lines were being written.
            working[id] = nil
            endLiveNames(id)
            return
        }
        let segments = store.segments(of: id)

        // A click by mistake is not a meeting.
        if segments.isEmpty, meeting.duration < 10, !recovered, meeting.details.missed == nil, !isGone, !wasFailed {
            working[id] = nil
            endLiveNames(id)
            store.deleteMeeting(id)
            return
        }
        markEchoes(id, among: segments)

        if !segments.isEmpty {
            working[id] = "Telling voices apart"
            switch method {
            case .voices:
                await tellVoicesApart(id)
            case .source:
                if let file = meeting.systemFile, segments.contains(where: { $0.track == .system }) {
                    await separateBySource(id, file: file, expected: meeting.details.people.count)
                    recognizeBySource(id)
                }
            }
        }

        endLiveNames(id)
        lateSpots[id] = nil
        store.updateMeeting(id) {
            $0.details.liveNames = nil
            $0.details.liveUntil = nil
            // One that failed goes through all of this again.
            if !segments.isEmpty { $0.details.forgottenNames = nil }
            $0.status = segments.isEmpty ? .failed : .done
            $0.error = Self.problem($0, hasText: !segments.isEmpty, isGone: isGone)
            $0.sttModel = Transcriber.modelName
            if recovered { $0.recovered = true }
        }
        sweepAudio()
        if !segments.isEmpty { await writeNotes(id) }
        working[id] = nil
        exportMarkdown(id)
        backups.scheduleSoon()
    }

    /// The meeting as Markdown, for the clipboard, a file or an AI assistant.
    func markdown(_ id: String) -> String? {
        guard let meeting = store.meeting(id) else { return nil }
        return meeting.markdown(store.segments(of: id), me: settings.meetingName)
    }

    /// Keeps the Markdown copy in the folder chosen in Settings up to date.
    /// It is a plain file by the user's own choice; nothing is written when no
    /// folder is set.
    ///
    /// A meeting has one file, also after its title changed, and no file is
    /// shared. Only a file Sotto wrote for this meeting is ever replaced or
    /// removed, and only while it is as Sotto left it: once somebody edited
    /// it, it is theirs, and the meeting gets a new one.
    @discardableResult
    func exportMarkdown(_ id: String) -> URL? {
        let path = settings.meetingExportFolderPath
        guard !path.isEmpty, let meeting = store.meeting(id), meeting.status == .done, !meeting.unreadable,
            let text = markdown(id)
        else { return nil }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let data = Data(text.utf8)
        let old = meeting.details.exported
        let oldURL = old.map { URL(fileURLWithPath: $0.folder, isDirectory: true).appendingPathComponent($0.name) }
        let isOurs = old != nil && !isTaken(old!, by: id) && oldURL.flatMap(Self.digest) == old!.digest
        // The name it has stays when it still fits the title.
        let names = meeting.markdownFileNames
        let kept = old.map { $0.folder == path && $0.isLocalDay == true && meeting.isNamed($0.name) ? [$0.name] : [] } ?? []
        let name = (kept + names).first { name in
            if isTaken(.init(folder: path, name: name, digest: Data()), by: id) { return false }
            let url = folder.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path) { return true }
            return (isOurs && old?.folder == path && old?.name.compare(name, options: .caseInsensitive) == .orderedSame) || Self.digest(url) == Self.digest(data)
        }
        do {
            guard let name else { throw SottoError.message("There are too many files with this name.") }
            let url = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            store.updateMeeting(id) { $0.details.exported = .init(folder: path, name: name, digest: Self.digest(data), isLocalDay: true) }
            // Compared as files: another spelling of the same name is the file just written.
            if isOurs, let oldURL, !Self.isSameFile(oldURL, url) { try? FileManager.default.removeItem(at: oldURL) }
            exportProblem[id] = nil
            return url
        } catch {
            exportProblem[id] = "The Markdown copy could not be saved. \(error.localizedDescription)"
            return nil
        }
    }

    /// Sotto up to 0.2 did not note which file it wrote. Called before a
    /// meeting changes: a file that says exactly what Sotto would write now is its own.
    func recognizeExport(_ id: String) {
        let path = settings.meetingExportFolderPath
        guard !path.isEmpty, let meeting = store.meeting(id), meeting.status == .done, meeting.details.exported == nil,
            let text = markdown(id)
        else { return }
        let digest = Self.digest(Data(text.utf8))
        let found = [meeting.markdownFileName, meeting.oldMarkdownFileName].map { Meeting.Export(folder: path, name: $0, digest: digest) }
            .first { !isTaken($0, by: id) && Self.digest(URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent($0.name)) == digest }
        guard var export = found else { return }
        export.isLocalDay = export.name == meeting.markdownFileName
        store.updateMeeting(id) { $0.details.exported = export }
    }

    /// True when another meeting's copy has this name.
    private func isTaken(_ export: Meeting.Export, by id: String) -> Bool {
        store.meetings.contains {
            $0.id != id && $0.details.exported?.folder == export.folder
                && $0.details.exported?.name.compare(export.name, options: .caseInsensitive) == .orderedSame
        }
    }

    private static func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
    private static func digest(_ url: URL) -> Data? { (try? Data(contentsOf: url)).map(digest) }

    private static func isSameFile(_ one: URL, _ two: URL) -> Bool {
        func number(_ url: URL) -> Int? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? Int }
        guard let first = number(one), let second = number(two) else { return true }
        return first == second
    }

    /// Writes (or rewrites) the notes from the saved transcript, and again
    /// when someone was renamed in the meantime.
    func writeNotes(_ id: String) async {
        repeat {
            staleNotes.remove(id)
            await writeNotesOnce(id)
        } while staleNotes.contains(id)
    }

    private func writeNotesOnce(_ id: String) async {
        guard let meeting = store.meeting(id) else { return }
        notesProblem[id] = nil
        guard models.polish == .ready else { return markNotesStale(id) }
        let material = MeetingNotes.material(
            meeting, store.segments(of: id), terms: store.terms, me: settings.meetingName)
        guard material.transcript.wordCount >= 20 else { return store.updateMeeting(id) { $0.details.notesStale = nil } }
        let before = working[id]
        working[id] = "Writing notes"
        defer { working[id] = before == "Writing notes" ? nil : before }
        do {
            let notes = try await MeetingNotes.write(
                transcript: material.transcript, people: material.people, cleaner: cleaner)
            let model = await cleaner.loadedModelID
            store.updateMeeting(id) {
                $0.details.notes = notes
                $0.details.notesModel = model
                $0.details.notesStale = nil
            }
        } catch {
            notesProblem[id] = "Notes could not be written. \(error.localizedDescription)"
            markNotesStale(id)
        }
    }

    /// Remembers that the notes have to be written again once that is possible.
    private func markNotesStale(_ id: String) {
        store.updateMeeting(id) { if $0.details.notes != nil { $0.details.notesStale = true } }
    }

    /// Writes notes again that could not be when a name changed. Runs once
    /// the polish model is ready.
    func refreshStaleNotes() async {
        for id in store.meetings.filter({ $0.details.notesStale == true && $0.status == .done }).map(\.id) {
            guard working[id] == nil, store.meeting(id)?.details.notesStale == true, models.polish == .ready else { continue }
            recognizeExport(id)
            working[id] = "Writing notes"
            await writeNotes(id)
            working[id] = nil
            exportMarkdown(id)
            backups.scheduleSoon()
        }
    }

    func rewriteNotes(_ id: String) {
        guard working[id] == nil else {
            staleNotes.insert(id)
            return
        }
        recognizeExport(id)
        working[id] = "Writing notes"
        Task {
            await writeNotes(id)
            working[id] = nil
            exportMarkdown(id)
            backups.scheduleSoon()
        }
    }

    func setWorking(_ id: String, _ text: String?) { working[id] = text }

    // MARK: Details

    func setTitle(_ id: String, _ title: String) {
        recognizeExport(id)
        defer { exportMarkdown(id) }
        store.updateMeeting(id) {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != $0.title else { return }
            $0.details.title = trimmed
            $0.details.autoTitle = trimmed.isEmpty
            if trimmed.isEmpty { $0.details.title = Meeting.title(with: $0.details.people, at: $0.createdAt) }
        }
    }

    /// Takes "Chris, Dana". With one name, that person is the call audio.
    func setPeople(_ id: String, _ text: String) {
        let before = store.meeting(id)?.details.people
        recognizeExport(id)
        store.updateMeeting(id) {
            let people = Meeting.parsePeople(text)
            guard people != $0.details.people else { return }
            $0.details.people = people
            $0.details.peopleFromCalendar = nil
            $0.details.addedPeople = nil
            if $0.details.autoTitle { $0.details.title = Meeting.title(with: $0.details.people, at: $0.createdAt) }
        }
        guard let meeting = store.meeting(id), meeting.details.people != before else { return }
        // The list decides who a voice is, so older corrections no longer fit.
        corrections[id] = nil
        teachOnlyPerson(id)
        renameInNotes(id)
        exportMarkdown(id)
    }

    /// Notes written before someone was named still say "Them". Once a
    /// finished meeting's names change, its notes are written again.
    func renameInNotes(_ id: String) {
        // Notes being written right now, the first ones included, are written again.
        if working[id] != nil {
            staleNotes.insert(id)
            return
        }
        guard let meeting = store.meeting(id), meeting.status == .done, meeting.details.notes != nil else { return }
        guard models.polish == .ready else { return markNotesStale(id) }
        rewriteNotes(id)
    }

    func copyTranscript(_ id: String) {
        guard let meeting = store.meeting(id) else { return }
        OutputService.copy(meeting.transcript(store.segments(of: id), timestamps: true))
    }

    // MARK: Deleting

    /// Deletes a meeting, and what is only kept in memory to undo corrections in it.
    func delete(_ id: String) {
        corrections[id] = nil
        notesProblem[id] = nil
        exportProblem[id] = nil
        if earlierOffer?.meetingID == id { earlierOffer = nil }
        earlierOffer?.places.removeAll { $0.meetingID == id }
        if earlierOffer?.places.isEmpty == true { earlierOffer = nil }
        store.deleteMeeting(id)
    }

    /// Says what deleting a meeting does not remove.
    func deleteMessage(_ meeting: Meeting) -> String {
        var parts = [
            "The notes, the transcript and any saved audio are deleted from Sotto.",
            backups.staysInBackups("them", since: meeting.createdAt),
        ]
        if let copies = copiesStay(meeting.details.exported.map { [$0.folder] } ?? []) { parts.append(copies) }
        let taught = store.ownerVoice.samples.contains { $0.meetingID == meeting.id }
            || store.terms.contains { $0.profile?.samples.contains { $0.meetingID == meeting.id } == true }
        if taught { parts.append("Voices you named here stay known. Forget Voice in the Directory removes one.") }
        return parts.joined(separator: " ")
    }

    var deleteAllMessage: String {
        let copies = copiesStay(store.meetings.compactMap(\.details.exported?.folder))
        return (["This removes your history, saved audio, every backup snapshot, your settings and the encryption key."] + [copies].compactMap { $0 }
            + ["It cannot be undone."]).joined(separator: " ")
    }

    /// Nil when no meeting is saved as Markdown.
    private func copiesStay(_ used: [String]) -> String? {
        var folders: [String] = []
        for folder in used + [settings.meetingExportFolderPath] where !folder.isEmpty && !folders.contains(folder) { folders.append(folder) }
        guard !folders.isEmpty else { return nil }
        let names = folders.map { "\u{201C}\(($0 as NSString).abbreviatingWithTildeInPath)\u{201D}" }
        return "Markdown copies in \(names.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))) are not deleted. Anyone who can open that folder can read them."
    }

    // MARK: Crash recovery

    /// Finishes any meeting a crash or force quit cut short, from its audio
    /// journals. Runs once the speech model is ready.
    func recoverUnfinished() async {
        let unfinished = store.meetings.filter { !$0.status.isFinished && $0.id != activeID && !$0.unreadable }
        for meeting in unfinished where working[meeting.id] == nil {
            // Recovered or deleted while an earlier one was being worked on.
            guard store.meeting(meeting.id)?.status.isFinished == false else { continue }
            working[meeting.id] = "Recovering this meeting"
            var longest = 0.0
            var unreadableAudio = false
            for (track, file) in [(MeetingSegment.Track.mic, meeting.micFile), (.system, meeting.systemFile)] {
                guard let file else { continue }
                let url = Paths.meetingAudioFile(file)
                // Hours of audio, so not where the window and the shortcuts are answered.
                let vault = self.vault
                let read = await Task.detached(priority: .userInitiated) { () -> (count: Int, chunks: [SpeechSegmenter.Chunk])? in
                    guard let samples = try? AudioJournal.read(url: url, vault: vault), !samples.isEmpty else { return nil }
                    var segmenter = SpeechSegmenter()
                    var chunks = segmenter.feed(samples)
                    if let last = segmenter.flush() { chunks.append(last) }
                    return (samples.count, chunks)
                }.value
                guard let read else {
                    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                    if size > 4096 { unreadableAudio = true }
                    continue
                }
                longest = max(longest, Double(read.count) / Double(AudioJournal.sampleRate))
                // The cuts are the same as during the call, so anything that ends
                // before the last saved segment was already transcribed.
                let done = store.segments(of: meeting.id).filter { $0.track == track }.map(\.end).max() ?? 0
                // What failed during the call gets its next try in `finish`.
                let missed = (store.meeting(meeting.id)?.details.missed ?? []).filter { $0.track == track.rawValue }.map(\.start)
                for chunk in read.chunks where chunk.start >= done - 0.05 && !missed.contains(where: { abs($0 - chunk.start) < 0.05 }) {
                    guard store.meeting(meeting.id) != nil else { break }
                    _ = await transcribe(Job(meetingID: meeting.id, track: track, chunk: chunk))
                }
            }
            if unreadableAudio, store.segments(of: meeting.id).isEmpty {
                store.updateMeeting(meeting.id) {
                    $0.status = .failed
                    $0.error = "The saved audio could not be read with the current key"
                }
                working[meeting.id] = nil
                continue
            }
            store.updateMeeting(meeting.id) {
                if $0.duration < longest { $0.duration = longest }
                $0.status = .finishing
            }
            await finish(meeting.id, recovered: true)
        }
    }

    // MARK: Retention

    /// Applies the audio retention setting to meeting audio. Audio for a
    /// meeting that is not finished is never touched.
    func sweepAudio() {
        let now = Date()
        var referenced = Set<String>()
        for meeting in store.meetings {
            let files = [meeting.micFile, meeting.systemFile].compactMap { $0 }
            guard !files.isEmpty else { continue }
            // Its voices are being told apart from the recording right now.
            guard !separating.contains(meeting.id) else {
                referenced.formUnion(files)
                continue
            }
            let age = now.timeIntervalSince(meeting.createdAt)
            let remove: Bool
            switch (meeting.status, settings.meetingAudio) {
            // Not all of it is text yet, so the recording is all there is.
            case (.done, .untilTranscribed) where meeting.details.missed != nil,
                (.failed, .untilTranscribed) where meeting.details.missed != nil: remove = false
            case (.failed, .thirtyDays) where meeting.details.missed != nil: remove = age > 30 * 86_400
            case (.done, .untilTranscribed): remove = true
            case (.done, .thirtyDays): remove = age > 30 * 86_400
            case (.failed, .untilTranscribed), (.failed, .thirtyDays): remove = age > 7 * 86_400
            default: remove = false
            }
            if remove {
                store.dropWords(of: meeting.id)
                for file in files { try? FileManager.default.removeItem(at: Paths.meetingAudioFile(file)) }
                store.updateMeeting(meeting.id) {
                    $0.micFile = nil
                    $0.systemFile = nil
                    if $0.details.missed != nil {
                        $0.details.missed = nil
                        $0.error = "\($0.status == .done ? "Part of this meeting" : "This meeting") could not be transcribed, and its recording is no longer kept."
                    }
                }
            } else {
                referenced.formUnion(files)
            }
        }
        let onDisk = (try? FileManager.default.contentsOfDirectory(atPath: Paths.meetingAudioDir.path)) ?? []
        // Recordings without a meeting: after a backup from before it was restored.
        // The setting counts for them too, or going back again would find them gone.
        for name in onDisk where !referenced.contains(name) {
            let url = Paths.meetingAudioFile(name)
            switch settings.meetingAudio {
            case .untilTranscribed, .thirtyDays:
                // Like a failed recording: a week, in case the restore is undone.
                let days: Double = settings.meetingAudio == .thirtyDays ? 30 : 7
                let changed = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
                guard now.timeIntervalSince(changed ?? .distantPast) > days * 86_400 else { continue }
            case .forever: continue
            }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
