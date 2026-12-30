import AVFoundation
import FluidAudio
import Foundation

/// Captions measured on public meetings (AMI) against a clock. The sound
/// arrives as it would from the microphone and the call, the time each pass
/// really takes is added to the clock, and what stands on the screen is
/// compared with the transcript that is saved.
///
///     Sotto --selftest --bench captions --split validation [--only ES2011a] [--minutes 10] [--ways passes-0.6,nemotron-560]
///     ... --real-time [--dictations]     with a real clock: processor, memory, a dictation next to it
///     ... --day [16]     a day of made-up words: memory, the list, the window (no model, no meetings)
///
/// `--mic headset-leak` puts the call into the microphone as well. See docs/captions.md.
@MainActor
enum CaptionBench {
    /// Sound is handed over in pieces, and the loop looks this often.
    private static let handover = 0.085
    private static let tick = 0.1

    struct Shown {
        var text: String
        /// When this text was first on the screen.
        var at: Double
        var end: Double?
        var changed = false
    }

    /// What one side's words looked like over time, by their place in the order.
    struct Screen {
        private(set) var words: [Shown] = []
        /// Words that were on the screen and became another one, or went away.
        private(set) var changes = 0
        private(set) var changedSure = 0

        mutating func look(_ now: [(text: String, end: Double?, isSure: Bool)], at clock: Double, sureBefore: Int) {
            for (index, word) in now.enumerated() {
                guard index < words.count else {
                    words.append(Shown(text: word.text, at: clock, end: word.end))
                    continue
                }
                words[index].end = word.end
                guard !WordAgreement.same(words[index].text, word.text) else {
                    words[index].text = word.text
                    continue
                }
                if index < sureBefore { changedSure += 1 }
                changes += 1
                words[index] = Shown(text: word.text, at: clock, end: word.end, changed: true)
            }
            if words.count > now.count {
                changes += words.count - now.count
                words.removeLast(words.count - now.count)
            }
        }
    }

    struct Total {
        var delays: [Double] = []
        var words = 0, changed = 0, changes = 0, changedSure = 0
        var wrongFinal = 0, final = 0
        var wrongSaid = 0, wrongSaidFinal = 0, said = 0
        var busy = 0.0, seconds = 0.0, passes = 0, cpu = 0.0
    }

    static func run(_ model: AppModel) async -> Int32 {
        if CommandLine.arguments.contains("--day") { return await day(model) }
        let entries = VoiceEvaluation.entries()
        guard !entries.isEmpty || CommandLine.arguments.contains("--play") else { return 1 }
        model.settings.setOn(.ultraModel, true)
        await model.loadSpeechModel()
        guard model.models.speech == .ready else { return 1 }
        let transcriber = model.transcriber
        _ = await transcriber.caption([Float](repeating: 0, count: 32_000), names: nil)
        let limit = VoiceEvaluation.argument(after: "--minutes").flatMap(Double.init).map { $0 * 60 } ?? .infinity
        let mic = VoiceEvaluation.argument(after: "--mic") ?? "headset"
        // Any sound, to read what it shows: music, a talk.
        if let file = VoiceEvaluation.argument(after: "--play") {
            guard let all = try? SelfTest.loadAudio(URL(fileURLWithPath: file)) else { return 1 }
            var one = Total()
            let sound = Array(all.prefix(Int(min(limit, 86_400) * 16_000)))
            _ = await passes([.system: sound], every: CaptionPace.usual, transcriber, &one)
            VoiceEvaluation.say(String(format: "%.0f s of sound, %d passes, %.1f s of work", Double(sound.count) / 16_000, one.passes, one.busy))
            return 0
        }
        if CommandLine.arguments.contains("--same-transcript") { return await sameTranscript(entries, limit: min(limit, 600), mic: mic, transcriber) }
        if CommandLine.arguments.contains("--real-time") { return await realTime(entries, limit: limit, mic: mic, transcriber) }
        if let edge = VoiceEvaluation.argument(after: "--edge").flatMap(Double.init) { CaptionEar.edge = edge }
        if let chance = VoiceEvaluation.argument(after: "--edge-chance").flatMap(Float.init) { CaptionEar.sureEnough = chance }
        VoiceEvaluation.say("way              delay: median, 9 of 10   shown words that changed   settled ones   other than the transcript   wrong: captions, transcript   busy s/h, processor s/h")
        for way in (VoiceEvaluation.argument(after: "--ways") ?? "passes-0.6").split(separator: ",").map(String.init) {
            var total = Total()
            for entry in entries {
                do {
                    let folder = VoiceEvaluation.folder(entry)
                    let sides: [(MeetingSegment.Track, String)] = [(.mic, mic), (.system, "call")]
                    var sound: [MeetingSegment.Track: [Float]] = [:]
                    for (track, file) in sides {
                        let all = try VoiceEvaluation.audio(folder.appendingPathComponent(file + ".wav"))
                        sound[track] = Array(all.prefix(Int(min(limit, entry.seconds) * 16_000)))
                    }
                    let length = Double(sound[.mic]?.count ?? 0) / 16_000
                    let cpu = VoiceEvaluation.cpuSeconds()
                    var one = Total()
                    let screens = way.hasPrefix("passes")
                        ? await passes(sound, every: Double(way.dropFirst(7)) ?? CaptionPace.usual, transcriber, &one)
                        : try await streaming(sound, way, &one)
                    one.cpu = VoiceEvaluation.cpuSeconds() - cpu
                    one.seconds = length
                    let spoken = try VoiceEvaluation.words(entry).filter { $0.e < length }
                    for (track, file) in sides {
                        let chunks = try await VoiceEvaluation.heard(entry, file, samples: try VoiceEvaluation.audio(folder.appendingPathComponent(file + ".wav")), model: model)
                        let final = chunks.flatMap { chunk in zip(WordTime.split(chunk.text), chunk.words).map { (text: $0, end: chunk.start + $1.end) } }
                            .filter { $0.end < length - 1 }
                        let shown = screens[track]?.words ?? []
                        let pairs = align(shown.map(\.text), final.map(\.text))
                        one.wrongFinal += pairs.wrong
                        one.final += final.count
                        one.delays += pairs.same.map { max(0, shown[$0.0].at - final[$0.1].end) }
                        one.words += shown.count
                        one.changed += shown.filter(\.changed).count
                        one.changes += screens[track]?.changes ?? 0
                        one.changedSure += screens[track]?.changedSure ?? 0
                        let said = spoken.filter { ($0.p == entry.owner) == (track == .mic) }.map(\.w)
                        one.said += said.count
                        one.wrongSaid += align(shown.map(\.text), said).wrong
                        one.wrongSaidFinal += align(final.map(\.text), said).wrong
                    }
                    VoiceEvaluation.say(line("\(entry.id) \(way)", one))
                    total.delays += one.delays
                    (total.words, total.changed, total.changes, total.changedSure) = (total.words + one.words, total.changed + one.changed, total.changes + one.changes, total.changedSure + one.changedSure)
                    (total.wrongFinal, total.final) = (total.wrongFinal + one.wrongFinal, total.final + one.final)
                    (total.wrongSaid, total.wrongSaidFinal, total.said) = (total.wrongSaid + one.wrongSaid, total.wrongSaidFinal + one.wrongSaidFinal, total.said + one.said)
                    (total.busy, total.seconds, total.passes, total.cpu) = (total.busy + one.busy, total.seconds + one.seconds, total.passes + one.passes, total.cpu + one.cpu)
                } catch {
                    VoiceEvaluation.say("\(entry.id) \(way): \(error)")
                }
            }
            VoiceEvaluation.say(line("ALL \(way)", total))
        }
        return 0
    }

    private static func line(_ name: String, _ total: Total) -> String {
        let delays = total.delays.sorted()
        func at(_ share: Double) -> Double { delays.isEmpty ? 0 : delays[min(delays.count - 1, Int(Double(delays.count) * share))] }
        func share(_ part: Int, _ whole: Int) -> Double { Double(part) / Double(max(1, whole)) * 100 }
        let hours = max(total.seconds / 3_600, 0.001)
        return String(
            format: "%@: %.2f s, %.2f s | %.1f%% | %d | %.1f%% of %d | %.1f%%, %.1f%% of %d | %.0f, %.0f (%d passes)", name, at(0.5), at(0.9),
            share(total.changes, total.words), total.changedSure, share(total.wrongFinal, total.final), total.final, share(total.wrongSaid, total.said),
            share(total.wrongSaidFinal, total.said), total.said, total.busy / hours, total.cpu / hours, total.passes)
    }

    // MARK: Ways

    private static func passes(
        _ sound: [MeetingSegment.Track: [Float]], every: Double, _ transcriber: Transcriber, _ total: inout Total
    ) async -> [MeetingSegment.Track: Screen] {
        let taps = sound.mapValues { _ in CaptionSound() }
        let hearer = CaptionHearer(sides: taps.map { CaptionHearer.Side($0.key, $0.value) }) { await transcriber.caption($0, names: nil) }
        hearer.pace.every = every
        var screens = sound.mapValues { _ in Screen() }
        var sure = sound.mapValues { _ in 0 }
        var given = 0
        var clock = 0.0
        let length = Double(sound.values.map(\.count).max() ?? 0) / 16_000
        while clock < length + 2 {
            let until = max(given, Int((clock - handover) * 16_000))
            for (track, tap) in taps {
                let all = sound[track]!
                if given < all.count { tap.append(Array(all[given..<min(until, all.count)])) }
                // Quiet after the end, so that the last words settle.
                if until > all.count { tap.append([Float](repeating: 0, count: until - max(given, all.count))) }
            }
            given = until
            let started = ContinuousClock.now
            let did = await hearer.step()
            guard did else {
                clock += tick
                continue
            }
            let took = (ContinuousClock.now - started) / .seconds(1)
            total.busy += took
            clock += took
            for track in taps.keys {
                let words = hearer.book.lines.filter { $0.track == track }.flatMap(\.words)
                screens[track]!.look(words.map { ($0.text, $0.end, $0.isSure) }, at: clock, sureBefore: sure[track]!)
                sure[track] = words.filter(\.isSure).count
            }
        }
        total.passes = hearer.passes
        if CommandLine.arguments.contains("--text") {
            for line in hearer.book.lines { VoiceEvaluation.say(String(format: "  %6.1f %@ %@", line.start, line.track == .mic ? "mic " : "call", String(format: "[%.2f] ", line.words.reduce(0) { $0 + Double($1.chance) } / Double(max(1, line.words.count))) + line.text)) }
        }
        return screens
    }

    /// The streaming models of FluidAudio, one per side, fed with everything.
    private static func streaming(
        _ sound: [MeetingSegment.Track: [Float]], _ way: String, _ total: inout Total
    ) async throws -> [MeetingSegment.Track: Screen] {
        let variants: [String: StreamingModelVariant] = [
            "nemotron-560": .nemotron560ms, "nemotron-1120": .nemotron1120ms, "eou-320": .parakeetEou320ms, "unified-320": .parakeetUnified320ms,
            "unified-640": .parakeetUnified640ms, "unified-1120": .parakeetUnified1120ms,
        ]
        guard let variant = variants[way] else { throw SottoError.message("unknown way \(way)") }
        let folder = Bench.root.appendingPathComponent("models/streaming", isDirectory: true)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        var screens: [MeetingSegment.Track: Screen] = [:]
        // Each side has a clock of its own: what the other one needs is added at the end.
        for (track, all) in sound {
            let manager = variant.createManager()
            switch manager {
            case let one as StreamingNemotronAsrManager: try await one.loadModels(to: folder)
            case let one as StreamingUnifiedAsrManager: try await one.loadModels(to: folder)
            case let one as StreamingEouAsrManager: try await one.loadModels(to: folder)
            default: throw SottoError.message("no such model")
            }
            var screen = Screen()
            var clock = 0.0
            var given = 0
            while given < all.count {
                clock += handover
                let until = min(all.count, max(given, Int((clock - handover) * 16_000)))
                guard until > given, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(until - given)) else { continue }
                for index in given..<until { buffer.floatChannelData![0][index - given] = all[index] }
                buffer.frameLength = AVAudioFrameCount(until - given)
                given = until
                let started = ContinuousClock.now
                try await manager.appendAudio(buffer)
                try await manager.processBufferedAudio()
                let text = await manager.getPartialTranscript()
                let took = (ContinuousClock.now - started) / .seconds(1)
                total.busy += took
                clock += took
                let words = WordTime.split(text)
                if words.count != screen.words.count || words.last != screen.words.last?.text {
                    screen.look(words.map { ($0, nil, false) }, at: clock, sureBefore: 0)
                }
            }
            await manager.cleanup()
            screens[track] = screen
        }
        return screens
    }

    // MARK: With a real clock

    private static func realTime(_ entries: [VoiceEvaluation.Entry], limit: Double, mic: String, _ transcriber: Transcriber) async -> Int32 {
        var sound: [MeetingSegment.Track: [Float]] = [.mic: [], .system: []]
        do {
            for entry in entries where Double(sound[.mic]!.count) / 16_000 < limit {
                let folder = VoiceEvaluation.folder(entry)
                let mic = try VoiceEvaluation.audio(folder.appendingPathComponent(mic + ".wav")), call = try VoiceEvaluation.audio(folder.appendingPathComponent("call.wav"))
                let count = min(mic.count, call.count)
                sound[.mic]! += mic.prefix(count)
                sound[.system]! += call.prefix(count)
            }
        } catch {
            VoiceEvaluation.say("\(error)")
            return 1
        }
        let length = min(limit, Double(sound[.mic]!.count) / 16_000)
        let clip = Array(sound[.mic]!.dropFirst(16_000 * 60).prefix(16_000 * 10))
        let dictates = CommandLine.arguments.contains("--dictations")
        let isOff = CommandLine.arguments.contains("--off")
        var full: [Double] = []
        let taps = sound.mapValues { _ in CaptionSound() }
        let hearer = CaptionHearer(sides: taps.map { CaptionHearer.Side($0.key, $0.value) }) { await transcriber.caption($0, names: nil) }
        var given = 0
        let began = Date()
        let cpu = VoiceEvaluation.cpuSeconds()
        let before = VoiceEvaluation.footprint()
        var highest = before
        let loop = Task {
            while !Task.isCancelled, !isOff {
                hearer.pace = CaptionPace.now(isHot: false, took: hearer.took)
                if await !hearer.step() { try? await Task.sleep(nanoseconds: 100_000_000) }
            }
        }
        var minute = 0
        var dictated = 0
        while Date().timeIntervalSince(began) < length {
            try? await Task.sleep(nanoseconds: UInt64(handover * 1e9))
            let now = Date().timeIntervalSince(began)
            let until = min(sound[.mic]!.count, Int(now * 16_000))
            for (track, tap) in taps { tap.append(Array(sound[track]![given..<until])) }
            given = until
            if dictates, Int(now / 5) > dictated {
                dictated = Int(now / 5)
                let started = ContinuousClock.now
                _ = try? await transcriber.hear(clip)
                full.append((ContinuousClock.now - started) / .milliseconds(1))
            }
            if Int(now / 60) > minute {
                minute = Int(now / 60)
                highest = max(highest, VoiceEvaluation.footprint())
                if minute % 5 == 0 {
                    VoiceEvaluation.say(String(
                        format: "%d min: processor %.1f%% of one core, memory %.0f MB (was %.0f), %d passes of %.0f ms, %d lines", minute,
                        (VoiceEvaluation.cpuSeconds() - cpu) / now * 100, VoiceEvaluation.footprint(), before, hearer.passes, hearer.took * 1_000, hearer.book.lines.count))
                }
            }
        }
        loop.cancel()
        await loop.value
        let seconds = Date().timeIntervalSince(began)
        VoiceEvaluation.say(String(
            format: "captions %@, %.0f min: processor %.1f%% of one core, memory %.0f to %.0f MB, %d passes, %.0f ms lately", isOff ? "off" : "on", seconds / 60,
            (VoiceEvaluation.cpuSeconds() - cpu) / seconds * 100, before, highest, hearer.passes, hearer.took * 1_000))
        if !full.isEmpty {
            full.sort()
            VoiceEvaluation.say(String(format: "a dictation of 10 s next to it: median %.0f ms, 9 of 10 %.0f ms, slowest %.0f ms (%d)", full[full.count / 2], full[full.count * 9 / 10], full.last!, full.count))
        }
        return 0
    }

    /// The stretches a meeting saves, heard alone and heard while captions ask for the same model all the time.
    private static func sameTranscript(_ entries: [VoiceEvaluation.Entry], limit: Double, mic: String, _ transcriber: Transcriber) async -> Int32 {
        var different = 0, count = 0, alone = 0.0, beside = 0.0
        for entry in entries {
            for file in [mic, "call"] {
                guard let all = try? VoiceEvaluation.audio(VoiceEvaluation.folder(entry).appendingPathComponent(file + ".wav")) else { return 1 }
                var segmenter = SpeechSegmenter(.close)
                let chunks = segmenter.feed(Array(all.prefix(Int(min(limit, entry.seconds) * 16_000))))
                func texts() async -> (texts: [String], seconds: Double) {
                    let began = ContinuousClock.now
                    var out: [String] = []
                    for chunk in chunks { out.append((try? await transcriber.hear(chunk.samples))?.text ?? "failed") }
                    return (out, (ContinuousClock.now - began) / .seconds(1))
                }
                let first = await texts()
                let captions = Task { while !Task.isCancelled { for chunk in chunks.shuffled() where !Task.isCancelled { _ = await transcriber.caption(chunk.samples, names: nil) } } }
                let second = await texts()
                captions.cancel()
                await captions.value
                count += chunks.count
                different += zip(first.texts, second.texts).filter { $0 != $1 }.count
                (alone, beside) = (alone + first.seconds, beside + second.seconds)
            }
        }
        VoiceEvaluation.say(String(format: "%d of %d stretches differ with captions at the same time; %.0f ms a stretch alone, %.0f ms beside captions that never pause",
            different, count, alone / Double(max(1, count)) * 1_000, beside / Double(max(1, count)) * 1_000))
        return different == 0 ? 0 : 1
    }

    // MARK: Comparing

    /// The fewest words to change, leave out or put in, and the pairs that are the same.
    static func align(_ a: [String], _ b: [String]) -> (wrong: Int, same: [(Int, Int)]) {
        func plain(_ words: [String]) -> [(key: String, place: Int)] {
            words.enumerated().compactMap { index, word in
                let key = word.lowercased().filter { $0.isLetter || $0.isNumber }
                return key.isEmpty ? nil : (key, index)
            }
        }
        let (x, y) = (plain(a), plain(b))
        guard !x.isEmpty, !y.isEmpty else { return (max(x.count, y.count), []) }
        let width = y.count + 1
        var from = [UInt8](repeating: 0, count: (x.count + 1) * width)
        var row = Array(0...y.count)
        for j in 1...y.count { from[j] = 2 }
        for i in 1...x.count {
            var corner = row[0]
            row[0] = i
            from[i * width] = 1
            for j in 1...y.count {
                let same = x[i - 1].key == y[j - 1].key
                let options = (corner + (same ? 0 : 1), row[j] + 1, row[j - 1] + 1)
                corner = row[j]
                if options.0 <= options.1, options.0 <= options.2 {
                    row[j] = options.0
                } else if options.1 <= options.2 {
                    row[j] = options.1
                    from[i * width + j] = 1
                } else {
                    row[j] = options.2
                    from[i * width + j] = 2
                }
            }
        }
        var same: [(Int, Int)] = []
        var (i, j) = (x.count, y.count)
        while i > 0 || j > 0 {
            switch from[i * width + j] {
            case 0:
                if x[i - 1].key == y[j - 1].key { same.append((x[i - 1].place, y[j - 1].place)) }
                (i, j) = (i - 1, j - 1)
            case 1: i -= 1
            default: j -= 1
            }
        }
        return (row[y.count], same)
    }
}
