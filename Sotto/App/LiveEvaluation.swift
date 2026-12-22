import AVFoundation
import Foundation

/// Live names measured on the development meetings. The clock is simulated:
/// the recordings are written to real journals a second at a time, lines
/// arrive when they would have been transcribed, and the time the live work
/// really takes is added to the clock, so falling behind shows.
///
///     Sotto --selftest --voice-eval live --split validation --situation "mixed" [--real-time]
extension VoiceEvaluation {
    /// Seconds from the end of a line to its text, as measured on this Mac.
    static let transcribing = 0.4

    private struct Tally {
        var words = 0
        /// By the name on the screen when the call ends.
        var right = 0, wrong = 0, none = 0
        /// Seconds from a word to the first name it showed.
        var delays: [Double] = []
        /// Seconds from a word to its text, names aside.
        var appeared: [Double] = []
        /// Names that were shown and then changed: words, and separate moments.
        var changedWords = 0
        var changes = 0
        var shown = 0
        /// Every word that was on the screen, and unnamed ones whose number changed.
        var all = 0
        var renumbered = 0
        var hours = 0.0
    }

    static func liveAll(_ model: AppModel) async -> Int32 {
        let all = entries()
        model.settings.audioRetention = .forever
        model.settings.learnOwnVoice = false
        applyTuning(model)
        let known = !CommandLine.arguments.contains("--no-owner")
        for situation in Situation.all where situation.learnMic == nil && (argument(after: "--situation").map { situation.name.contains($0) } ?? true) {
            say("\n\(situation.name)")
            say("meeting   words wrong live / after   names right wrong none (words)   to a name: median, 9 of 10   changed words, moments/h   busy s/h   finish s")
            var total = Tally()
            var live = [Double](), after = [Double](), busy = [Double](), finish = [Double]()
            var afterNames = Tally()
            for group in Dictionary(grouping: all, by: { $0.group + $0.owner }).sorted(by: { $0.key < $1.key }).map(\.value) {
                model.store.deleteAll()
                try? Paths.ensure()
                model.meetings.corrections = [:]
                // People are met in the first session; every second one is never introduced.
                let met = Set(group[0].people.filter { $0 != group[0].owner }.enumerated().filter { $0.offset % 2 == 0 }.map(\.element))
                for (number, entry) in group.enumerated() {
                    do {
                        // Dictations from another session than the one being scored.
                        model.store.saveOwnerVoice(known ? await ownerVoice(entry, all: all, model: model) : OwnerVoice())
                        let introduced = met.intersection(entry.people)
                        let run = try await liveOne(model, entry, situation, introduced: introduced, teach: number == 0)
                        guard let run else { continue }
                        live.append(run.live)
                        after.append(run.after)
                        busy.append(run.busy)
                        finish.append(run.finish)
                        if number > 0 || known {
                            total.words += run.tally.words
                            total.right += run.tally.right
                            total.wrong += run.tally.wrong
                            total.none += run.tally.none
                            afterNames.right += run.final.right
                            afterNames.wrong += run.final.wrong
                            afterNames.none += run.final.none
                            afterNames.words += run.final.words
                        }
                        total.delays += run.tally.delays
                        total.appeared += run.tally.appeared
                        total.changedWords += run.tally.changedWords
                        total.changes += run.tally.changes
                        total.shown += run.tally.shown
                        total.all += run.tally.all
                        total.renumbered += run.tally.renumbered
                        total.hours += run.tally.hours
                        say(line(entry.id, run.live, run.after, run.tally, busy: run.busy, finish: run.finish))
                    } catch {
                        say("\(entry.id): \(error)")
                    }
                }
            }
            func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(max(1, values.count)) }
            say(line("ALL", mean(live), mean(after), total, busy: mean(busy), finish: mean(finish)))
            let text = total.appeared.sorted()
            if !text.isEmpty { say(String(format: "text itself after a word: median %.1f s, 9 of 10 %.1f s", text[text.count / 2], text[text.count * 9 / 10])) }
            say(String(
                format: "words that never showed a name (strangers included): %.1f%%, unnamed words whose speaker number changed: %.1f%%",
                share(total.all - total.shown, total.all), share(total.renumbered, total.all)))
            say(String(
                format: "names after the call: right %.1f%% wrong %.1f%% none %.1f%%", share(afterNames.right, afterNames.words),
                share(afterNames.wrong, afterNames.words), share(afterNames.none, afterNames.words)))
        }
        return 0
    }

    private static func share(_ part: Int, _ whole: Int) -> Double { Double(part) / Double(max(1, whole)) * 100 }

    private static func line(_ name: String, _ live: Double, _ after: Double, _ tally: Tally, busy: Double, finish: Double) -> String {
        let delays = tally.delays.sorted()
        func at(_ share: Double) -> Double { delays.isEmpty ? 0 : delays[min(delays.count - 1, Int(Double(delays.count) * share))] }
        return String(
            format: "%-9@ %5.1f%% / %.1f%%   %5.1f%% %4.1f%% %5.1f%%   %5.1f s, %.1f s   %4.1f%%, %.1f   %5.1f   %5.1f", name as NSString,
            live * 100, after * 100, share(tally.right, tally.words), share(tally.wrong, tally.words), share(tally.none, tally.words),
            at(0.5), at(0.9), share(tally.changedWords, tally.shown), Double(tally.changes) / max(tally.hours, 0.01), busy, finish)
    }

    private struct Run {
        var live: Double
        var after: Double
        var tally: Tally
        var final: Tally
        var busy: Double
        var finish: Double
    }

    private static func liveOne(
        _ model: AppModel, _ entry: Entry, _ situation: Situation, introduced: Set<String>, teach: Bool
    ) async throws -> Run? {
        let store = model.store
        let meetings = model.meetings
        let realTime = CommandLine.arguments.contains("--real-time")
        let limit = argument(after: "--minutes").flatMap(Double.init).map { $0 * 60 } ?? .infinity
        let id = UUID().uuidString
        try store.beginMeeting(id: id, micFile: id + ".mic.sjournal", systemFile: id + ".call.sjournal")
        let reference = try words(entry)
        struct Side {
            var track: MeetingSegment.Track
            /// Read from disk as it goes, so memory shows Sotto and not the test.
            var recording: AVAudioFile?
            func samples(_ from: Double, _ to: Double) throws -> [Float] {
                let first = Int(from * 16_000), count = max(0, Int(to * 16_000) - Int(from * 16_000))
                guard let recording else { return [Float](repeating: 0, count: count) }
                recording.framePosition = AVAudioFramePosition(min(first, Int(recording.length)))
                let there = min(count, Int(recording.length) - Int(recording.framePosition))
                guard there > 0, let buffer = AVAudioPCMBuffer(pcmFormat: recording.processingFormat, frameCapacity: AVAudioFrameCount(there)) else { return [] }
                try recording.read(into: buffer, frameCount: AVAudioFrameCount(there))
                return (0..<Int(buffer.frameLength)).map { Float(Int16(max(-1, min(1, buffer.floatChannelData![0][$0])) * 32767)) / 32768 }
            }
            var chunks: [HeardChunk]
            var writer: AudioJournalWriter
            var url: URL
        }
        var sides: [Side] = []
        for (track, file, name) in [(MeetingSegment.Track.mic, Optional(situation.mic), "mic"), (.system, situation.call, "call")] {
            let url = Paths.meetingAudioFile("\(id).\(name).sjournal")
            let recording = try file.map { try AVAudioFile(forReading: folder(entry).appendingPathComponent($0 + ".wav")) }
            let chunks = try file.map { try JSONDecoder().decode([HeardChunk].self, from: Data(contentsOf: root.appendingPathComponent("cache/\(entry.id)/\($0).words.json"))) } ?? []
            sides.append(Side(track: track, recording: recording, chunks: chunks, writer: try AudioJournalWriter(url: url, vault: model.vault), url: url))
        }
        let length = min(limit, entry.seconds)
        let session = meetings.makeLiveSession(id)
        try await session.open(sides.map { ($0.track, $0.url) }, vault: model.vault)

        // What each word showed, by its place in the recording.
        struct Shown {
            var name: String?
            var named = false
            var changed = false
            /// What it showed before it was hidden as an echo.
            var before: String?
            /// The number of an unnamed voice, and whether that changed.
            var speaker: String?
            var renumbered = false
        }
        var screen: [String: Shown] = [:]
        var tally = Tally()
        var lineLabels: [String: String] = [:]
        var times: [String: [WordTime]] = [:]
        func look(_ view: LiveNamer.View, at clock: Double) {
            var moments = Set<String>()
            // Lines only come in at the end and are only ever cut, so a word
            // keeps its number within its recording.
            var number = [0, 0]
            for segment in view.segments {
                let track = segment.track.rawValue
                let count = segment.text.wordCount
                defer { number[track] += count }
                let name = segment.echo ? nil : view.shown(segment.speaker)
                let label = "\(name ?? "")|\(segment.speaker)|\(count)|\(segment.echo)"
                guard lineLabels.updateValue(label, forKey: segment.id) != label else { continue }
                for index in 0..<count {
                    let slot = "\(track):\(number[track] + index)"
                    var word = screen[slot] ?? Shown()
                    // A line that turns out to be an echo disappears; that is no other name.
                    if segment.echo {
                        word.before = word.name ?? word.before
                        word.name = nil
                    } else if let name {
                        word.name = word.name ?? word.before
                        word.before = nil
                        let when = segment.start + (segment.end - segment.start) * (Double(index) + 0.5) / Double(count)
                        if !word.named { tally.delays.append(max(0, clock - when)) }
                        word.named = true
                        if let old = word.name, old != name {
                            word.changed = true
                            moments.insert(old + ">" + name)
                        }
                        word.name = name
                    } else if let old = word.name {
                        word.changed = true
                        moments.insert(old + ">")
                        word.name = nil
                    } else if segment.speaker != LiveNamer.pending {
                        if let old = word.speaker, old != segment.speaker { word.renumbered = true }
                        word.speaker = segment.speaker
                    }
                    screen[slot] = word
                }
            }
            tally.changes += moments.count
        }

        var clock = 0.0
        var free = 0.0
        var waited = 0.0
        var next = [0, 0]
        var busy = 0.0
        let began = Date()
        let cpuBefore = cpuSeconds()
        var highest = 0.0
        while clock < length {
            clock = min(length, clock + 1)
            for index in sides.indices {
                try sides[index].writer.append(try sides[index].samples(max(0, clock - 1), clock))
                while next[index] < sides[index].chunks.count, sides[index].chunks[next[index]].end + transcribing <= clock {
                    let chunk = sides[index].chunks[next[index]]
                    next[index] += 1
                    let segment = MeetingSegment(
                        id: UUID().uuidString, meetingID: id, track: sides[index].track,
                        speaker: sides[index].track == .mic ? MeetingSegment.me : MeetingSegment.them, start: chunk.start, end: chunk.end, text: chunk.text)
                    store.addSegment(segment)
                    store.saveWords(chunk.words, for: segment)
                    tally.appeared += (0..<chunk.words.count).map { clock - chunk.start - chunk.words[$0].end }
                    times[segment.id] = chunk.words
                    meetings.markRecentEchoes(segment)
                    if !CommandLine.arguments.contains("--no-hints") {
                        let part = try sides[index].samples(chunk.start, chunk.end)
                        // It waits for the listening under way, as in the app.
                        let started = Date()
                        await session.hint(segment, part, recorded: clock)
                        let took = Date().timeIntervalSince(started)
                        busy += took
                        waited = max(waited, clock) + took
                        look(session.view, at: waited)
                    }
                }
            }
            if clock >= free {
                free = max(free, waited)
                var more = true
                while more, free <= clock {
                    let started = Date()
                    more = try await session.advance(recorded: clock)
                    let took = Date().timeIntervalSince(started)
                    busy += took
                    free = max(free, clock) + took
                    look(session.view, at: free)
                }
                waited = free
                free += MeetingController.liveInterval
            }
            if realTime {
                let ahead = clock - Date().timeIntervalSince(began)
                if ahead > 0 { try await Task.sleep(nanoseconds: UInt64(ahead * 1_000_000_000)) }
                highest = max(highest, footprint())
                if Int(clock) % 300 == 0 {
                    say(String(format: "  %.0f min: %.0f MB, processor %.1f%% of one core so far, %.1f s behind", clock / 60, footprint(),
                        (cpuSeconds() - cpuBefore) / Date().timeIntervalSince(began) * 100, session.view.behind))
                }
            }
        }
        for side in sides { side.writer.close() }
        for index in sides.indices {
            while next[index] < sides[index].chunks.count, sides[index].chunks[next[index]].end <= length + 1 {
                let chunk = sides[index].chunks[next[index]]
                next[index] += 1
                let segment = MeetingSegment(
                    id: UUID().uuidString, meetingID: id, track: sides[index].track,
                    speaker: sides[index].track == .mic ? MeetingSegment.me : MeetingSegment.them, start: chunk.start, end: chunk.end, text: chunk.text)
                store.addSegment(segment)
                store.saveWords(chunk.words, for: segment)
            }
        }
        let last = session.view
        if CommandLine.arguments.contains("--explain") {
            for (speaker, voices) in last.voices.sorted(by: { $0.key < $1.key }) {
                let lines = last.segments.filter { $0.speaker == speaker }
                say("  \(speaker) \(last.shown(speaker) ?? "-") from \(voices.map { "\($0.track).\($0.channel)" }): mic \(lines.filter { $0.track == .mic && !$0.echo }.reduce(0) { $0 + $1.text.wordCount }) shown, \(lines.filter { $0.track == .mic && $0.echo }.reduce(0) { $0 + $1.text.wordCount }) hidden, call \(lines.filter { $0.track == .system }.reduce(0) { $0 + $1.text.wordCount })")
            }
        }
        tally.hours = length / 3600
        tally.changedWords = screen.values.filter(\.changed).count
        tally.shown = screen.values.filter(\.named).count
        tally.all = screen.count
        tally.renumbered = screen.values.filter(\.renumbered).count

        // Live, as the call ends: who said each word, and under which name.
        // Lines without a voice yet count too: they are on the screen, unnamed.
        let inView = Set(last.segments.map(\.id))
        let spoken = last.segments.filter { !$0.echo } + store.segments(of: id).filter { !inView.contains($0.id) && !$0.echo }.map { line in
            var line = line
            line.speaker = LiveNamer.pending
            return line
        }
        var allTimes = store.words(of: id)
        for segment in last.segments where allTimes[segment.id]?.count != segment.text.wordCount {
            let count = max(1, segment.text.wordCount)
            let step = (segment.end - segment.start) / Double(count)
            allTimes[segment.id] = (0..<count).map { WordTime(start: Double($0) * step, end: Double($0 + 1) * step) }
        }
        let liveScore = judge(spoken, allTimes, reference, entry, introduced: teach ? [] : introduced) { last.shown($0) }
        (tally.words, tally.right, tally.wrong, tally.none) = (liveScore.nameable, liveScore.right, liveScore.wrong, liveScore.none)

        // The pass after the call, on what the live work already heard.
        meetings.endedSessions[id] = session
        store.updateMeeting(id) {
            $0.duration = length
            $0.status = .finishing
        }
        let started = Date()
        await meetings.finish(id)
        let finish = Date().timeIntervalSince(started)
        let done = store.meeting(id)!
        let after = judge(store.segments(of: id).spoken, store.words(of: id), reference, entry, introduced: teach ? [] : introduced) {
            $0 == MeetingSegment.me ? "Me" : done.details.speakerNames[$0]
        }

        if teach {
            let keys = after.speakers
            for person in introduced { if let key = keys[person], key != MeetingSegment.me { meetings.setSpeakerName(id, speaker: key, name: person) } }
        }
        if realTime { say(String(format: "  highest memory %.0f MB, processor %.1f%% of one core", highest, (cpuSeconds() - cpuBefore) / Date().timeIntervalSince(began) * 100)) }
        for side in sides { try? FileManager.default.removeItem(at: side.url) }
        return Run(
            live: liveScore.credit, after: after.credit, tally: tally,
            final: Tally(words: after.nameable, right: after.right, wrong: after.wrong, none: after.none),
            busy: busy / (length / 3600), finish: finish)
    }

    /// Following a recording as it is made has to end with exactly what
    /// listening to all of it gives.
    static func compareEars(_ model: AppModel) async -> Int32 {
        var different = 0
        for entry in entries() {
            for file in (argument(after: "--files") ?? "headset,call,far-table").split(separator: ",").map(String.init) {
                do {
                    let name = UUID().uuidString + ".sjournal"
                    let url = Paths.meetingAudioFile(name)
                    let samples = try audio(folder(entry).appendingPathComponent(file + ".wav"))
                    let writer = try AudioJournalWriter(url: url, vault: model.vault)
                    try await model.voices.follow(name, [(.mic, url)], vault: model.vault)
                    var offset = 0
                    var following = 0.0
                    while offset < samples.count {
                        let end = min(samples.count, offset + 32_000)
                        try writer.append(Array(samples[offset..<end]))
                        offset = end
                        let started = Date()
                        _ = try await model.voices.hearMore(name, seconds: LiveSession.step)
                        following += Date().timeIntervalSince(started)
                    }
                    writer.close()
                    var started = Date()
                    let live = await model.voices.finishFollowing(name)?[.mic]
                    let tail = Date().timeIntervalSince(started)
                    started = Date()
                    let whole = try await model.voices.listen(to: try AudioJournal.read(url: url, vault: model.vault))
                    let listening = Date().timeIntervalSince(started)
                    try? FileManager.default.removeItem(at: url)
                    let rows = zip(live?.activity ?? [], whole.activity).reduce(0) { $0 + zip($1.0, $1.1).filter { ($0 >= 128) != ($1 >= 128) }.count }
                    let counts = live?.prints.map(\.count) == whole.prints.map(\.count)
                    let sound = (0..<min(live?.count ?? 0, whole.count)).compactMap { voice -> Float? in
                        guard let a = live?.summary(voice), let b = whole.summary(voice) else { return nil }
                        return VoicePrints.similarity(a, b)
                    }.min() ?? 1
                    let same = live?.count == whole.count && rows == 0 && counts && sound > 0.9999
                    if !same { different += 1 }
                    say(String(
                        format: "%@ %@ %@: %d and %d voices, %d frames differ, least alike %.5f; following %.1f s, last part %.2f s, all at once %.1f s",
                        entry.id, file, same ? "same" : "DIFFERENT", live?.count ?? 0, whole.count, rows, sound, following, tail, listening))
                } catch {
                    different += 1
                    say("\(entry.id) \(file): \(error)")
                }
            }
        }
        return different == 0 ? 0 : 1
    }

    private struct Judged {
        var credit = 0.0
        var words = 0, nameable = 0, right = 0, wrong = 0, none = 0
        var speakers: [String: String] = [:]
    }

    private static func judge(
        _ segments: [MeetingSegment], _ times: [String: [WordTime]], _ reference: [SpokenWord], _ entry: Entry,
        introduced: Set<String>, name: (String) -> String?
    ) -> Judged {
        var out = Judged()
        var counts: [String: [String: Int]] = [:]
        for track in [MeetingSegment.Track.mic, .system] {
            var said: [(text: String, middle: Double)] = []
            var speakers: [String] = []
            for segment in segments where segment.track == track {
                for (text, time) in zip(WordTime.split(segment.text), times[segment.id] ?? []) {
                    said.append((text, segment.start + (time.start + time.end) / 2))
                    speakers.append(segment.speaker)
                }
            }
            for (speaker, person) in zip(speakers, whoSaid(said, reference)) {
                guard let person else { continue }
                out.words += 1
                // No voice yet: credited to nobody.
                if speaker != LiveNamer.pending { counts[speaker, default: [:]][person, default: 0] += 1 }
                let shown = name(speaker)
                let expected = person == entry.owner ? "Me" : introduced.contains(person) ? person : nil
                // Of the words of people Sotto could know. A stranger can only be named wrong.
                if expected != nil { out.nameable += 1 }
                if let shown, shown != expected { out.wrong += 1 } else if shown != nil { out.right += 1 } else if expected != nil { out.none += 1 }
            }
        }
        let people = Array(Set(counts.values.flatMap(\.keys))).sorted()
        out.credit = 1 - Double(bestAssignment(counts, people: people)) / Double(max(1, out.words))
        for person in people {
            if let best = counts.max(by: { ($0.value[person] ?? 0, $1.key) < ($1.value[person] ?? 0, $0.key) }),
                best.value.max(by: { $0.value < $1.value })?.key == person
            {
                out.speakers[person] = best.key
            }
        }
        return out
    }

    static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// Memory macOS counts against this process, in MB.
    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}
