import Foundation

/// Names while the meeting runs. Everything here is on the side: the
/// recording and the saved transcript are the same with or without it.
extension MeetingController {
    /// How often to look for new audio, in seconds.
    static let liveInterval = 2.0

    func startLiveNames(_ id: String, pretend: (@MainActor (Double) -> [LiveEar.Heard])? = nil) {
        liveSession = nil
        liveView = nil
        liveID = nil
        guard settings.liveNames, method == .voices, let meeting = store.meeting(id) else { return }
        let session = makeLiveSession(id)
        session.pretend = pretend
        let files = [(MeetingSegment.Track.mic, meeting.micFile), (.system, meeting.systemFile)].compactMap { track, file in
            file.map { (track: track, url: Paths.meetingAudioFile($0)) }
        }
        Task(priority: .utility) { [weak self, vault] in
            do {
                try await session.open(files, vault: vault)
            } catch {
                // No model, or no connection to fetch it: the call goes on as it did before live names.
                return
            }
            guard let self, self.activeID == id else { return await session.close() }
            self.liveSession = session
            session.loop = Task(priority: .utility) { await self.runLive(session) }
        }
    }

    func makeLiveSession(_ id: String) -> LiveSession {
        LiveSession(
            meetingID: id, voices: voices,
            transcript: { [weak self] in self?.store.segments(of: id) ?? [] },
            wordTimes: { [weak self] in self?.store.words(ofSegment: $0) ?? [] },
            knowledge: { [weak self] in
                guard let self, let meeting = self.store.meeting(id) else { return .init() }
                return .init(decider: self.decider(for: meeting), onlyTyped: meeting.onlyTypedPerson)
            })
    }

    private func runLive(_ session: LiveSession) async {
        while !Task.isCancelled, activeID == session.meetingID {
            // A dictation goes first, and so does a Mac that is hot or saving power.
            guard settings.liveNames else { return stopLive(session) }
            guard !isDictating(), !Self.isStrained else {
                await session.refresh(recorded: recordedSeconds)
                publish(session)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                continue
            }
            // On its own, so that stopping the meeting ends the waiting, never a step half way.
            let recorded = recordedSeconds
            let step = Task(priority: .utility) { try await session.advance(recorded: recorded) }
            // Whatever went wrong, the pass after the call does without this.
            guard let more = try? await step.value else { return stopLive(session) }
            publish(session)
            if !more { try? await Task.sleep(nanoseconds: UInt64(Self.liveInterval * 1_000_000_000)) }
        }
    }

    static var isStrained: Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
    }

    private var recordedSeconds: Double { started.map { Date().timeIntervalSince($0) } ?? 0 }

    private func publish(_ session: LiveSession) {
        guard liveSession === session else { return }
        if liveID != session.meetingID { liveID = session.meetingID }
        if liveView != session.view { liveView = session.view }
    }

    private func stopLive(_ session: LiveSession) {
        keepLiveNames(session.meetingID)
        if liveSession === session {
            liveSession = nil
            liveView = nil
            liveID = nil
        }
        Task { await session.close() }
    }

    /// The call is over. The names stay on screen, and what was heard is kept
    /// for the pass that follows, also when the next meeting starts right away.
    func stopLiveNames(_ id: String) {
        guard let session = liveSession, session.meetingID == id else { return }
        keepLiveNames(id)
        endedSessions[id] = session
        liveSession = nil
        // Ends the waiting between two looks; a look under way is finished first.
        session.loop?.cancel()
    }

    /// Called for every line as it is transcribed.
    func hintLive(_ segment: MeetingSegment, _ samples: [Float]) {
        guard let session = liveSession, session.meetingID == segment.meetingID, !isDictating(), !Self.isStrained else { return }
        Task(priority: .utility) {
            await session.hint(segment, samples, recorded: recordedSeconds)
            publish(session)
        }
    }

    // MARK: Answers during the call

    /// Names a voice while the meeting runs, for what it said and will say.
    func nameLive(_ voices: [LiveNamer.Voice], clicked: LiveNamer.Voice? = nil, _ name: String) {
        guard let session = liveSession else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Naming somebody again after forgetting them is a new start.
        remember(isOwnName(trimmed) ? MeetingSegment.me : VocabularyText.key(trimmed), in: session.meetingID)
        session.answer(voices, clicked: clicked, trimmed.isEmpty ? nil : isOwnName(trimmed) ? .me : .name(trimmed))
        keepLiveNames(session.meetingID)
        publish(session)
    }

    func liveIsMe(_ voices: [LiveNamer.Voice], clicked: LiveNamer.Voice? = nil) {
        guard let session = liveSession else { return }
        remember(MeetingSegment.me, in: session.meetingID)
        session.answer(voices, clicked: clicked, .me)
        keepLiveNames(session.meetingID)
        publish(session)
    }

    private func remember(_ key: String, in id: String) {
        if key == MeetingSegment.me { store.ownerForgotten = nil } else { store.forgotten[key] = nil }
        store.updateMeeting(id) {
            let left = $0.details.forgottenNames?.filter { $0 != key } ?? []
            $0.details.forgottenNames = left.isEmpty ? nil : left
        }
    }

    func liveNoneIsMe() {
        guard let session = liveSession else { return }
        session.sayNoneIsMe()
        keepLiveNames(session.meetingID)
        publish(session)
    }

    /// Saves the user's answers, so a crash does not lose them.
    func keepLiveNames(_ id: String) {
        guard let session = endedSessions[id] ?? liveSession, session.meetingID == id else { return }
        let names = session.liveNames
        let none = session.noneIsMe
        let until = session.settledUntil
        store.updateMeeting(id) {
            $0.details.liveNames = names.isEmpty ? nil : names
            $0.details.liveUntil = names.isEmpty || until.isEmpty ? nil : until
            $0.details.noneIsMe = none ? true : nil
        }
    }

    // MARK: After the call

    /// The voices heard during the call, complete to the last second, or nil
    /// when the recordings have to be listened to from the start.
    func finishLiveNames(_ id: String) async -> [MeetingSegment.Track: VoiceTrack]? {
        guard let session = endedSessions.removeValue(forKey: id) else { return nil }
        await session.loop?.value
        return await session.finish()
    }

    func endLiveNames(_ id: String) {
        if let left = endedSessions.removeValue(forKey: id) { Task { await left.close() } }
        guard liveID == id else { return }
        liveView = nil
        liveID = nil
    }

    /// Finds the voices the user named during the call again, and gives them
    /// those names for good. A typed name beats anything Sotto worked out.
    func useLiveNames(_ id: String) {
        guard let meeting = store.meeting(id), let names = meeting.details.liveNames, !names.isEmpty else { return }
        // Which of the user's answers each word falls under.
        let words = store.words(of: id)
        let segments = store.segments(of: id)
        // Words count as far as the live session had listened: whoever talks
        // on after a name was given is not that person just for being next.
        let last = names.flatMap(\.spots).map(\.end).max() ?? 0
        let late = lateSpots[id] ?? []
        func counts(_ segment: MeetingSegment, _ middle: Double) -> Bool {
            // Tried again after the call: nobody could name it during the call.
            guard !late.contains(where: { $0.track == segment.track.rawValue && $0.start - 0.05 <= middle && middle <= $0.end + 0.05 }) else { return false }
            return middle < last || segment.end <= (meeting.details.liveUntil?[segment.track.rawValue] ?? 0) + 0.01
        }
        var votes: [Int: [String: Int]] = [:]
        var totals: [String: Int] = [:]
        var covered: [String: [Int: Int]] = [:]
        for segment in segments {
            let near = names.map { live in
                live.spots.filter { $0.track == segment.track.rawValue && $0.start <= segment.end && segment.start <= $0.end }
            }
            let times = words[segment.id] ?? [WordTime(start: 0, end: segment.end - segment.start)]
            for time in times {
                let middle = segment.start + (time.start + time.end) / 2
                guard counts(segment, middle) else { continue }
                totals[segment.speaker, default: 0] += 1
                if let name = near.firstIndex(where: { $0.contains { $0.start <= middle && middle <= $0.end } }) {
                    votes[name, default: [:]][segment.speaker, default: 0] += 1
                    covered[segment.id, default: [:]][name, default: 0] += 1
                }
            }
        }
        var owner: [String: Int] = [:]
        for (name, speakers) in votes {
            for (speaker, count) in speakers where count * 10 >= totals[speaker, default: 1] * 6 { owner[speaker] = name }
        }
        // An answer whose voice went to somebody else keeps its own lines.
        var buried: [Int] = []
        for name in names.indices where !owner.values.contains(name) {
            guard let best = votes[name]?.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) else { continue }
            if owner[best.key] == nil, best.value * 2 > totals[best.key, default: 1] {
                owner[best.key] = name
                continue
            }
            let key = freshKey(id)
            var changes: [String: (speaker: String, echo: Bool)] = [:]
            for segment in segments {
                let mine = covered[segment.id]?[name] ?? 0
                if mine > 0, mine * 2 > (words[segment.id]?.count ?? 1) { changes[segment.id] = (key, segment.echo) }
            }
            guard !changes.isEmpty else {
                buried.append(name)
                continue
            }
            store.relabelSegments(id, changes)
            owner[key] = name
        }
        // One that never has most of a line is cut out of the lines it is in.
        for name in buried {
            let key = freshKey(id)
            if cutOut(id, names[name].spots, as: key) { owner[key] = name }
        }
        // What the user named during the call is no longer in doubt.
        let times = store.words(of: id)
        let settled = store.segments(of: id).filter { line in
            guard let name = owner[line.speaker] else { return false }
            let said = times[line.id] ?? [WordTime(start: 0, end: line.end - line.start)]
            return said.filter { Self.isIn(names[name].spots, line, $0) }.count * 2 > said.count
        }.map(\.id)
        setUnsure(id) { $0.subtracting(settled) }
        // Named before they were forgotten: the name stays, the voice is not learned.
        let forgotten = store.forgotten(since: meeting.createdAt).union(meeting.details.forgottenNames ?? [])
        let ownerGone = forgotten.contains(MeetingSegment.me) || store.ownerForgotten.map { $0 >= meeting.createdAt } == true
        // Whoever was taken for the user but is not makes room before anyone is named.
        if let index = owner[MeetingSegment.me], !names[index].isMe {
            let key = freshKey(id)
            notMe(id, now: key)
            owner[MeetingSegment.me] = nil
            owner[key] = index
        }
        // "them" first: until it has a name it goes by the one typed for the
        // meeting, and somebody else given that name would be joined to it.
        for (speaker, index) in owner.sorted(by: { ($0.key == MeetingSegment.them ? 0 : 1, $0.key) < ($1.key == MeetingSegment.them ? 0 : 1, $1.key) }) {
            let answer = names[index]
            if !answer.isMe, forgotten.contains(VocabularyText.key(answer.name)) { forgetHere(id, speaker) }
            if answer.isMe {
                if speaker == MeetingSegment.me { confirmOwnVoice(id) } else { mergeVoices(id, speaker, into: MeetingSegment.me) }
                if ownerGone { forgetHere(id, MeetingSegment.me) }
            } else {
                setSpeakerName(id, speaker: speaker, name: answer.name)
            }
        }
    }

    /// Cuts the words said at these times out of the lines they are in, for a
    /// voice that never has most of a line. No word is lost: see `splitSegments`.
    private func cutOut(_ id: String, _ spots: [Meeting.Spot], as key: String) -> Bool {
        let words = store.words(of: id)
        var cuts: [String: [Store.SegmentPiece]] = [:]
        for segment in store.segments(of: id) {
            guard let times = words[segment.id] else { continue }
            let speakers = times.map { Self.isIn(spots, segment, $0) ? key : segment.speaker }
            guard speakers.contains(key) else { continue }
            let pieces = VoiceDecider.cut(segment, words: times, speakers: speakers)
            if pieces.count > 1 { cuts[segment.id] = pieces }
        }
        guard !cuts.isEmpty, store.splitSegments(id, cuts) else { return false }
        // The rest of a doubtful line stays in doubt, under whichever id it has now.
        setUnsure(id) { unsure in
            cuts.filter { unsure.contains($0.key) }.reduce(unsure) { all, cut in
                all.subtracting([cut.key]).union(cut.value.map(\.segment).filter { $0.speaker != key }.map(\.id))
            }
        }
        return true
    }

    private static func isIn(_ spots: [Meeting.Spot], _ line: MeetingSegment, _ word: WordTime) -> Bool {
        let middle = line.start + (word.start + word.end) / 2
        return spots.contains { $0.track == line.track.rawValue && $0.start <= middle && middle <= $0.end }
    }
}

extension MeetingController {
    /// Puts live names on the screen without a meeting (self-test screenshots).
    func showLive(_ id: String?, _ view: LiveNamer.View?) {
        liveID = id
        liveView = view
    }
}
