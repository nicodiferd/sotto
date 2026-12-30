import Foundation

/// Runs the method up to 0.2 and the current one on a kept recording and puts
/// them side by side. Reads only: neither result is saved.
extension MeetingController {
    func compareMethods(_ id: String) async -> String? {
        guard let meeting = store.meeting(id) else { return nil }
        let stored = store.segments(of: id)
        let vault = self.vault
        func recording(_ file: String?) async -> [Float]? {
            guard let file else { return nil }
            let url = Paths.meetingAudioFile(file)
            return await Task.detached { try? AudioJournal.read(url: url, vault: vault) }.value.flatMap { $0.isEmpty ? nil : $0 }
        }
        let mic = await recording(meeting.micFile)
        let call = await recording(meeting.systemFile)
        guard mic != nil || call != nil, !stored.isEmpty else { return nil }

        // The old method labelled whole stretches, so the pieces the new one
        // cut are put back together first. The same audio always gives the same stretches.
        let cutting = SpeechSegmenter.Cutting(meeting.details.cutting)
        var stretchOf: [String: MeetingSegment] = [:]
        for (track, samples) in [(MeetingSegment.Track.mic, mic), (.system, call)] {
            guard let samples else { continue }
            let chunks = await Task.detached { () -> [Range<Double>] in
                var segmenter = SpeechSegmenter(cutting)
                var chunks = segmenter.feed(samples)
                if let last = segmenter.flush() { chunks.append(last) }
                return chunks.map { $0.start..<$0.end }
            }.value
            for chunk in chunks {
                let inside = stored.filter {
                    $0.track == track && chunk.contains(min(($0.start + $0.end) / 2, chunk.upperBound - 0.001))
                }
                guard let first = inside.first else { continue }
                var whole = first
                whole.start = chunk.lowerBound
                whole.end = chunk.upperBound
                whole.text = inside.map(\.text).joined(separator: " ")
                whole.speaker = track == .mic ? MeetingSegment.me : MeetingSegment.them
                whole.echo = false
                for piece in inside { stretchOf[piece.id] = whole }
            }
        }
        let stretches = Dictionary(stretchOf.values.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }).values
            .sorted { $0.start < $1.start }

        // Old: microphone is me, the call split by voice, a stretch at a time.
        var started = Date()
        var before: [String: String] = [:]
        for stretch in stretches { before[stretch.id] = stretch.speaker == MeetingSegment.me ? "Me" : "Them" }
        if let call {
            let expected = meeting.details.people.count
            if var voices = try? await sourceSeparator.voices(in: call, maxSpeakers: expected >= 2 ? expected : nil) {
                let total = voices.seconds.values.reduce(0, +)
                let real = Set(voices.seconds.filter { $0.value >= max(3, total * 0.03) }.keys)
                voices.spans.removeAll { !real.contains($0.speaker) }
                let assigned = SourceSeparator.assign(stretches, from: voices.spans)
                if Set(assigned.values).count > 1 {
                    for (segment, speaker) in assigned { before[segment] = "Speaker \(speaker.dropFirst())" }
                }
            }
        }
        for echo in EchoDetector.echoes(in: stretches) { before[echo] = "(echo)" }
        let oldSeconds = Date().timeIntervalSince(started)

        // New: both sources, by voice, a word at a time.
        started = Date()
        guard let outcome = await decideVoices(id) else { return nil }
        let newSeconds = Date().timeIntervalSince(started)
        var after = Meeting(id: id, createdAt: meeting.createdAt)
        after.details.people = meeting.details.people
        after.details.speakerNames = outcome.names
        after.details.suggestions = outcome.suggestions
        func label(_ piece: MeetingSegment) -> String {
            let decided = outcome.labels[piece.id]
            if decided?.echo ?? piece.echo { return "(echo)" }
            let key = decided?.speaker ?? piece.speaker
            let guess = outcome.names[key] == nil ? outcome.suggestions[key].map { " (\($0.name)?)" } ?? "" : ""
            return after.name(for: key) + guess
        }

        var lines: [String] = []
        var words = 0
        var different = 0
        var oldPeople = Set<String>()
        var newPeople = Set<String>()
        func pad(_ text: String) -> String { text.padding(toLength: 22, withPad: " ", startingAt: 0) }
        for segment in stored.sorted(by: { ($0.start, $0.track.rawValue) < ($1.start, $1.track.rawValue) }) {
            let old = stretchOf[segment.id].flatMap { before[$0.id] } ?? "?"
            for piece in outcome.splits[segment.id]?.map(\.segment) ?? [segment] {
                let new = label(piece)
                if old != "(echo)" { oldPeople.insert(old) }
                if new != "(echo)" { newPeople.insert(new) }
                words += piece.text.wordCount
                if (old == "Me") != (new == "Me") { different += piece.text.wordCount }
                lines.append("\(pad(formatClock(piece.start)).prefix(9))\(pad(old))\(pad(new))\(piece.text)")
            }
        }
        let share = words == 0 ? 0 : Double(different) / Double(words) * 100
        return """
            \(meeting.title)
            Up to 0.2: \(oldPeople.count) people (\(oldPeople.sorted().joined(separator: ", "))), \(String(format: "%.0f", oldSeconds)) s
            By voice:  \(newPeople.count) people (\(newPeople.sorted().joined(separator: ", "))), \(String(format: "%.0f", newSeconds)) s
            Your voice: \(store.ownerVoice.profile == nil ? "not known yet, so the microphone counts as you" : "known from \(store.ownerVoice.profile!.samples.count) recordings")
            \(String(format: "%.1f", share))% of the words are yours by one method and not by the other. Nothing was saved.

            time     up to 0.2             by voice              words
            \(lines.joined(separator: "\n"))
            """
    }
}
