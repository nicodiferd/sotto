import AVFoundation
import AppKit
import Foundation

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
    @Published private(set) var micLevel: Float = 0
    @Published private(set) var systemLevel: Float = 0
    /// True once anything was heard from the call. Until then the screen
    /// explains the system audio permission, which macOS will not report on.
    @Published private(set) var heardCall = false
    /// Why the call audio is not being recorded, when it could not start.
    @Published private(set) var captureProblem: String?
    /// What Sotto is doing to a meeting after it ended, by meeting id.
    @Published private(set) var working: [String: String] = [:]
    /// Why notes could not be written, by meeting id.
    @Published private(set) var notesProblem: [String: String] = [:]
    /// Shown once when a meeting could not start.
    @Published var startProblem: String?

    private let store: Store
    private let vault: Vault
    private let settings: AppSettings
    private let models: ModelStatus
    private let transcriber: Transcriber
    private let cleaner: Cleaner
    private let backups: BackupService
    private let permissions: Permissions
    private let separator = SpeakerSeparator()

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
    }

    var isRecording: Bool { activeID != nil }

    func toggle() {
        if isRecording { stop() } else { start() }
    }

    // MARK: Recording

    /// Starts a meeting whose title and people are known up front.
    func start(title: String, people: String) {
        start()
        guard let id = activeID else { return }
        if !title.trimmingCharacters(in: .whitespaces).isEmpty { setTitle(id, title) }
        if !Meeting.parsePeople(people).isEmpty { setPeople(id, people) }
    }

    func start() {
        guard !isRecording else { return }
        startProblem = nil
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
        capture.mic.onLevel = { [weak self] level in self?.micLevel = level }
        capture.system.onLevel = { [weak self] level in
            guard let self else { return }
            self.systemLevel = level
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
            for await job in stream { await self?.transcribe(job) }
        }
        captureProblem = capture.systemError
        heardCall = false
        micLevel = 0
        systemLevel = 0
        started = now
        activeID = id
    }

    func stop() {
        guard let id = activeID, let capture else { return }
        let duration = started.map { Date().timeIntervalSince($0) } ?? 0
        capture.stop()
        jobs?.finish()
        self.capture = nil
        jobs = nil
        activeID = nil
        started = nil
        micLevel = 0
        systemLevel = 0
        captureProblem = nil
        if settings.playSounds { NSSound(named: "Pop")?.play() }

        store.updateMeeting(id) {
            $0.duration = duration
            $0.status = .finishing
        }
        working[id] = "Finishing the transcript"
        let pending = transcription
        transcription = nil
        Task {
            await pending?.value
            await finish(id)
        }
    }

    private func transcribe(_ job: Job) async {
        guard let text = try? await transcriber.transcribe(job.chunk.samples), !text.isEmpty else { return }
        let segment = MeetingSegment(
            id: UUID().uuidString, meetingID: job.meetingID, track: job.track,
            speaker: job.track == .mic ? MeetingSegment.me : MeetingSegment.them,
            start: job.chunk.start, end: job.chunk.end, text: text)
        guard store.addSegment(segment) else { return }
        // Only the last stretch of the call can have just come out of the speakers.
        let recent = store.segments(of: job.meetingID).filter { $0.end > segment.start - 30 }
        markEchoes(job.meetingID, among: recent)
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

    private func finish(_ id: String, recovered: Bool = false) async {
        guard let meeting = store.meeting(id) else { return }
        let segments = store.segments(of: id)

        // A click by mistake is not a meeting.
        if segments.isEmpty, meeting.duration < 10, !recovered {
            working[id] = nil
            store.deleteMeeting(id)
            return
        }
        markEchoes(id, among: segments)

        if let file = meeting.systemFile, segments.contains(where: { $0.track == .system }) {
            working[id] = "Telling voices apart"
            await separateSpeakers(id, file: file, expected: meeting.details.people.count)
            recognizeVoices(id)
        }

        store.updateMeeting(id) {
            $0.status = segments.isEmpty ? .failed : .done
            $0.error = segments.isEmpty ? "No speech was heard" : nil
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
    @discardableResult
    func exportMarkdown(_ id: String) -> URL? {
        let path = settings.meetingExportFolderPath
        guard !path.isEmpty, let meeting = store.meeting(id), meeting.status == .done,
            let text = markdown(id)
        else { return nil }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let url = folder.appendingPathComponent(meeting.markdownFileName)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            notesProblem[id] = "The Markdown copy could not be saved: \(error.localizedDescription)"
            return nil
        }
    }

    /// Splits the call audio into voices and remembers what each sounds
    /// like. With one voice the call stays "them"; with more, each gets a key.
    private func separateSpeakers(_ id: String, file: String, expected: Int) async {
        guard let samples = try? AudioJournal.read(url: Paths.meetingAudioFile(file), vault: vault),
            samples.count > AudioJournal.sampleRate * 2,
            var voices = try? await separator.voices(in: samples, maxSpeakers: expected >= 2 ? expected : nil)
        else { return }
        // A stray second of noise is not a person.
        let total = voices.seconds.values.reduce(0, +)
        let real = Set(voices.seconds.filter { $0.value >= max(3, total * 0.03) }.keys)
        voices.spans.removeAll { !real.contains($0.speaker) }
        voices.prints = voices.prints.filter { real.contains($0.key) }

        let segments = store.segments(of: id)
        let assigned = SpeakerSeparator.assign(segments, from: voices.spans)
        let heard = Set(assigned.values)
        guard heard.count > 1 else {
            // One voice on the call is simply "them"; its print is still worth keeping.
            let only = heard.first ?? voices.prints.keys.first
            if let only, let print = voices.prints[only] {
                store.updateMeeting(id) { $0.details.voices = [MeetingSegment.them: print] }
            }
            return
        }
        var changes: [String: (speaker: String, echo: Bool)] = [:]
        for segment in segments {
            if let speaker = assigned[segment.id] { changes[segment.id] = (speaker, segment.echo) }
        }
        store.relabelSegments(id, changes)
        store.updateMeeting(id) { $0.details.voices = voices.prints.filter { heard.contains($0.key) } }
    }

    /// Names the voices Sotto has heard before, and the one remaining voice
    /// when exactly one expected person is left.
    private func recognizeVoices(_ id: String) {
        guard let meeting = store.meeting(id), let voices = meeting.details.voices, !voices.isEmpty else { return }
        let unnamed = voices.filter { (meeting.details.speakerNames[$0.key] ?? "").isEmpty }
        let people = store.terms.filter { $0.kind == .person && $0.voice != nil }
        let matches = VoicePrints.match(unnamed, people: people)
        var names = meeting.details.speakerNames
        var recognized = meeting.details.recognized ?? []
        for (key, person) in matches {
            names[key] = person.text
            recognized.append(key)
        }
        // Someone expected and not yet heard, and one voice nobody claimed: that is them.
        let named = Set(names.values.map(VocabularyText.key))
        let waiting = meeting.details.people.filter { !named.contains(VocabularyText.key($0)) }
        let open = voices.keys.filter { (names[$0] ?? "").isEmpty }
        if waiting.count == 1, open.count == 1, let key = open.first {
            names[key] = waiting[0]
            if let print = voices[key] { learnVoice(waiting[0], print) }
        }
        guard names != meeting.details.speakerNames else { return }
        store.updateMeeting(id) {
            $0.details.speakerNames = names
            $0.details.recognized = recognized.isEmpty ? nil : recognized
            for name in names.values where !$0.details.people.contains(where: { VocabularyText.key($0) == VocabularyText.key(name) }) {
                $0.details.people.append(name)
            }
            if $0.details.autoTitle { $0.details.title = Meeting.title(with: $0.details.people, at: $0.createdAt) }
        }
    }

    /// Remembers what a named person sounds like, on their Directory entry.
    /// Someone new is added to the Directory as a person.
    private func learnVoice(_ name: String, _ print: [Float]) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !print.isEmpty else { return }
        let key = VocabularyText.key(trimmed)
        var person = store.terms.first { $0.key == key }
            ?? VocabularyTerm(
                text: trimmed, source: .meetings, fixCase: !English.isEveryday(trimmed), kind: .person)
        person.voice = VoicePrints.merged(person.voice, count: person.voiceCount ?? 0, with: print)
        person.voiceCount = (person.voiceCount ?? 0) + 1
        store.saveTerms([person])
    }

    /// Writes (or rewrites) the notes from the saved transcript.
    func writeNotes(_ id: String) async {
        guard let meeting = store.meeting(id) else { return }
        notesProblem[id] = nil
        guard models.polish == .ready else { return }
        let material = MeetingNotes.material(
            meeting, store.segments(of: id), terms: store.terms, me: settings.meetingName)
        guard material.transcript.wordCount >= 20 else { return }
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
            }
        } catch {
            notesProblem[id] = error.localizedDescription
        }
    }

    func rewriteNotes(_ id: String) {
        guard working[id] == nil else { return }
        Task {
            await writeNotes(id)
            working[id] = nil
            exportMarkdown(id)
            backups.scheduleSoon()
        }
    }

    // MARK: Details

    func setTitle(_ id: String, _ title: String) {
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
        store.updateMeeting(id) {
            $0.details.people = Meeting.parsePeople(text)
            if $0.details.autoTitle { $0.details.title = Meeting.title(with: $0.details.people, at: $0.createdAt) }
        }
        guard let meeting = store.meeting(id), meeting.details.people != before else { return }
        // One name and one voice on the call: that voice is theirs.
        if meeting.details.people.count == 1, meeting.details.voices?.count == 1,
            let print = meeting.details.voices?[MeetingSegment.them],
            (meeting.details.speakerNames[MeetingSegment.them] ?? "").isEmpty
        {
            learnVoice(meeting.details.people[0], print)
        }
        renameInNotes(id)
    }

    func setSpeakerName(_ id: String, speaker: String, name: String) {
        let before = store.meeting(id)?.details.speakerNames
        store.updateMeeting(id) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            $0.details.speakerNames[speaker] = trimmed.isEmpty ? nil : trimmed
            // A name the user typed is theirs, not a guess.
            $0.details.recognized?.removeAll { $0 == speaker }
        }
        guard let meeting = store.meeting(id), meeting.details.speakerNames != before else { return }
        if let name = meeting.details.speakerNames[speaker], let print = meeting.details.voices?[speaker] {
            learnVoice(name, print)
        }
        renameInNotes(id)
    }

    /// Notes written before someone was named still say "Them". Once a
    /// finished meeting's names change, its notes are written again.
    private func renameInNotes(_ id: String) {
        guard let meeting = store.meeting(id), meeting.status == .done, meeting.details.notes != nil,
            models.polish == .ready
        else { return }
        rewriteNotes(id)
    }

    func copyTranscript(_ id: String) {
        guard let meeting = store.meeting(id) else { return }
        OutputService.copy(meeting.transcript(store.segments(of: id), timestamps: true))
    }

    // MARK: Crash recovery

    /// Finishes any meeting a crash or force quit cut short, from its audio
    /// journals. Runs once the speech model is ready.
    func recoverUnfinished() async {
        let unfinished = store.meetings.filter { !$0.status.isFinished && $0.id != activeID && !$0.unreadable }
        for meeting in unfinished where working[meeting.id] == nil {
            working[meeting.id] = "Recovering this meeting"
            var longest = 0.0
            var unreadableAudio = false
            for (track, file) in [(MeetingSegment.Track.mic, meeting.micFile), (.system, meeting.systemFile)] {
                guard let file else { continue }
                let url = Paths.meetingAudioFile(file)
                guard let samples = try? AudioJournal.read(url: url, vault: vault), !samples.isEmpty else {
                    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                    if size > 4096 { unreadableAudio = true }
                    continue
                }
                longest = max(longest, Double(samples.count) / Double(AudioJournal.sampleRate))
                // The cuts are the same as during the call, so anything that ends
                // before the last saved segment was already transcribed.
                let done = store.segments(of: meeting.id).filter { $0.track == track }.map(\.end).max() ?? 0
                var segmenter = SpeechSegmenter()
                var chunks = segmenter.feed(samples)
                if let last = segmenter.flush() { chunks.append(last) }
                for chunk in chunks where chunk.start >= done - 0.05 {
                    await transcribe(Job(meetingID: meeting.id, track: track, chunk: chunk))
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
            let age = now.timeIntervalSince(meeting.createdAt)
            let remove: Bool
            switch (meeting.status, settings.audioRetention) {
            case (.done, .untilTranscribed): remove = true
            case (.done, .thirtyDays): remove = age > 30 * 86_400
            case (.failed, .untilTranscribed), (.failed, .thirtyDays): remove = age > 7 * 86_400
            default: remove = false
            }
            if remove {
                for file in files { try? FileManager.default.removeItem(at: Paths.meetingAudioFile(file)) }
                store.updateMeeting(meeting.id) {
                    $0.micFile = nil
                    $0.systemFile = nil
                }
            } else {
                referenced.formUnion(files)
            }
        }
        let onDisk = (try? FileManager.default.contentsOfDirectory(atPath: Paths.meetingAudioDir.path)) ?? []
        for name in onDisk where !referenced.contains(name) {
            try? FileManager.default.removeItem(at: Paths.meetingAudioFile(name))
        }
    }
}
