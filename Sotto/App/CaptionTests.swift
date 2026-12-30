import AppKit
import SwiftUI

/// Checks for the captions, with made-up sound and a made-up speech model.
@MainActor
enum CaptionTests {
    typealias Check = (String, Bool, String) -> Void

    static func run(_ model: AppModel, check: Check) async {
        await long(check)
        seams(check)
        await both(check)
        await quiet(check)
        await dictation(check)
        pace(check)
        echo(check)
        voices(check)
        recording(model, check)
        await fromStartToWords(model, check)
        await alone(model, check)
        await keeping(model, check)
        lookingBack(check)
        await meeting(model, check)
        colors(check)
        scrolling(check)
        await window(model, check)
        await practice(model, check)
    }

    // MARK: Made-up parts

    struct Said {
        var text: String
        var start: Double
        var end: Double
    }

    /// `count` words of 0.3 s from `start` on, one after the other.
    static func talk(_ name: String, _ count: Int, from start: Double) -> [Said] {
        (0..<count).map { Said(text: "\(name)\($0)\($0 % 9 == 8 ? "." : "")", start: start + Double($0) * 0.3, end: start + Double($0) * 0.3 + 0.28) }
    }

    /// Two sides, a clock that is pushed on, and a model that hears exactly
    /// what was said, except for a word the sound ends in.
    @MainActor
    final class Room {
        let sounds = [CaptionSound(), CaptionSound()]
        var hearer: CaptionHearer!
        var words: [[Said]] = [[], []]
        var clock = 0.0
        var longest = 0.0
        var isMusic = false
        /// Settled words that were on the screen and are not there any more.
        var lost = 0
        private var sure: [[String]] = [[], []]

        init() {
            hearer = CaptionHearer(sides: [.init(.mic, sounds[0]), .init(.system, sounds[1])]) { [unowned self] in self.hear($0) }
        }

        /// Which side it is stands in the loudness.
        private func hear(_ samples: [Float]) -> CaptionHearer.Heard? {
            let loud = samples.reduce(0) { max($0, abs($1)) }
            let side = loud > 0.25 ? 0 : 1
            let length = Double(samples.count) / 16_000
            longest = max(longest, length)
            if isMusic { return .init(words: [CaptionWord(text: "Mm", start: 0, end: length)], isGuess: true) }
            let from = hearer.sides.first { $0.track.rawValue == side }!.ear.from
            let there = words[side].filter { $0.start < from + length - 0.05 && $0.end > from + 0.1 }
            return .init(words: there.map { word in
                let isCut = word.end > from + length
                return CaptionWord(text: isCut ? String(word.text.prefix(2)) : word.text, start: word.start - from, end: min(word.end - from, length), chance: isCut ? 0.3 : 1)
            })
        }

        func run(to end: Double) async {
            while clock < end {
                let count = 1_600, start = Int(clock * 16_000)
                for side in 0...1 {
                    let level: Float = side == 0 ? 0.3 : 0.2
                    let now = words[side].filter { $0.end > clock - 0.1 && $0.start < clock + 0.2 }
                    sounds[side].append((0..<count).map { index in
                        let time = Double(start + index) / 16_000
                        return isMusic || now.contains { $0.start <= time && time < $0.end } ? (index % 2 == 0 ? level : -level) : 0
                    })
                }
                clock += 0.1
                await hearer.step()
                for side in 0...1 {
                    let now = text(side, sureOnly: true)
                    if Array(now.prefix(sure[side].count)) != sure[side] { lost += 1 }
                    sure[side] = now
                }
            }
        }

        func text(_ side: Int, sureOnly: Bool = false) -> [String] {
            hearer.book.lines.filter { $0.track.rawValue == side }.flatMap(\.words).filter { !sureOnly || $0.isSure }.map(\.text)
        }
    }

    // MARK: What is heard

    private static func long(_ check: Check) async {
        let room = Room()
        room.words[1] = talk("w", 400, from: 1)
        await room.run(to: 10)
        let early = room.text(1)
        check("words show while the sentence goes on", early.count >= 26 && early.first == "w0", "\(early.count) of 30 after 10 s")
        await room.run(to: 124)
        check("two minutes without a pause: every word once and in order", room.text(1) == room.words[1].map(\.text), "\(room.text(1).count) of 400")
        check("a settled word never changes or moves", room.lost == 0, "\(room.lost)")
        check("no pass hears more than the model takes at once", room.longest < 15, "\(room.longest) s")
        check("a long talk stands in pieces", room.hearer.book.lines.count > 8 && room.hearer.book.lines.allSatisfy { $0.words.count <= CaptionBook.longest }, "\(room.hearer.book.lines.count) lines")
        // Stopped, and on again.
        room.words[1] += talk("again", 12, from: 140)
        await room.run(to: 146)
        check("after a pause it goes on in a new line", room.hearer.book.lines.last?.text.hasPrefix("again0 again1") == true && room.text(1).count == 412, "")
    }

    /// Times move a little from pass to pass.
    private static func seams(_ check: Check) {
        func words(_ text: String, _ shift: Double = 0) -> [CaptionWord] {
            text.split(separator: " ").enumerated().map { CaptionWord(text: String($1), start: Double($0) * 0.3 + shift, end: Double($0) * 0.3 + 0.25 + shift) }
        }
        func settled(_ passes: [(String, Double, Double)]) -> String {
            var ear = CaptionEar()
            ear.begin(at: 0)
            var out: [CaptionWord] = []
            for (index, pass) in passes.enumerated() { out += ear.take(words(pass.0, pass.1), end: pass.2, isOver: index == passes.count - 1) }
            return out.map(\.text).joined(separator: " ")
        }
        let text = "the last boat leaves at a quarter past"
        let late = settled([(text, 0, 2.5), (text, 0, 2.5), (text, 0.3, 3.1)]), early = settled([(text, 0, 2.5), (text, 0, 2.5), (text, -0.25, 3.1)])
        check("a word heard later or earlier the next time is there once", late == text && early == text, "\(late) / \(early)")
        let twice = "no no no that that is it now"
        check("a word that was said twice stays twice", settled([(twice, 0, 2.0), (twice, 0, 2.0), (twice, 0.05, 3)]) == twice, "")
    }

    private static func both(_ check: Check) async {
        let room = Room()
        room.words[0] = talk("me", 40, from: 2)
        room.words[1] = talk("them", 40, from: 1)
        await room.run(to: 16)
        check("both at once: each side has all of its words, in lines of its own",
            room.text(0) == room.words[0].map(\.text) && room.text(1) == room.words[1].map(\.text) && room.lost == 0,
            "\(room.text(0).count) and \(room.text(1).count) of 40")
    }

    private static func quiet(_ check: Check) async {
        let room = Room()
        await room.run(to: 180)
        check("three minutes of silence cost no pass", room.hearer.passes == 0 && room.hearer.book.lines.isEmpty, "\(room.hearer.passes)")
        check("only half a minute of sound is in memory", room.sounds[0].held <= CaptionSound.longest + 5.2, "\(room.sounds[0].held) s")
        room.isMusic = true
        await room.run(to: 200)
        check("music the model is not sure of shows nothing", room.hearer.passes > 0 && room.hearer.book.lines.isEmpty, "\(room.hearer.passes) passes")
        check("music does not make passes longer", room.longest < 15, "\(room.longest) s")
        room.isMusic = false
        room.sounds[1].append([Float](repeating: 0, count: 16_000 * 600))
        check("a hole of ten minutes does not stay in memory", room.sounds[1].held <= CaptionSound.longest + 5.2, "\(room.sounds[1].held) s")
    }

    private static func dictation(_ check: Check) async {
        let room = Room()
        room.words[0] = talk("before", 10, from: 1) + talk("dictated", 20, from: 4.4) + talk("after", 10, from: 12)
        await room.run(to: 4.4)
        room.hearer.hold(.mic, true)
        await room.run(to: 10.6)
        await room.hearer.leaveOut(.mic, from: 4.2, to: 10.8)
        await room.run(to: 17)
        let text = room.text(0)
        check("a dictation in the middle of a call stays out, what was said before and after it stays",
            text == room.words[0].map(\.text).filter { !$0.hasPrefix("dictated") }, text.joined(separator: " "))

        let stray = Room()
        stray.words[0] = talk("w", 20, from: 1)
        await stray.run(to: 3)
        stray.hearer.hold(.mic, true)
        await stray.run(to: 3.5)
        stray.hearer.hold(.mic, false)
        await stray.run(to: 9)
        check("a stray press of the key loses nothing", stray.text(0) == stray.words[0].map(\.text), "")
    }

    private static func pace(_ check: Check) {
        let usual = CaptionPace.now(isHot: false, took: 0.04, sides: 2)
        let hot = CaptionPace.now(isHot: true, took: 0.04, sides: 2), busy = CaptionPace.now(isHot: false, took: 0.4, sides: 2)
        check("captions are slower on a hot or busy Mac, and there is a reason to show",
            usual == CaptionPace(every: 0.6, reason: nil) && hot.every >= 2.5 && hot.reason == .hot && busy.every > 3 && busy.reason == .busy, "\(hot.every) s, \(busy.every) s")
        check("captions never take more than a quarter of the time", [0.04, 0.2, 0.5].allSatisfy { CaptionPace.now(isHot: false, took: $0, sides: 2).every >= $0 * 2 * 4 - 0.001 }, "")
    }

    private static func echo(_ check: Check) {
        func words(_ text: String, at start: Double) -> [CaptionWord] {
            text.split(separator: " ").enumerated().map { CaptionWord(text: String($1), start: start + Double($0) * 0.3, end: start + Double($0) * 0.3 + 0.25) }
        }
        let call = words("we can move the whole thing to thursday afternoon", at: 10)
        check("the call out of the speakers is not shown as the owner's", CaptionEcho.own(words("we can move the hole thing to", at: 10.15), call: call, callIsTalking: true) == [], "")
        let answer = words("no that does not work for me", at: 11)
        check("an answer over the call is", CaptionEcho.own(answer, call: call, callIsTalking: true) == answer, "")
        check("one word while the call talks waits for more", CaptionEcho.own(words("sure", at: 12), call: call, callIsTalking: true) == nil
            && CaptionEcho.own(words("sure", at: 12), call: call, callIsTalking: false)?.count == 1, "")
        check("the same words later are the owner's own", CaptionEcho.own(words("move the whole thing", at: 14), call: call, callIsTalking: false)?.count == 4, "")
    }

    private static func voices(_ check: Check) {
        var book = CaptionBook()
        let words = talk("w", 12, from: 0).map { CaptionWord(text: $0.text, start: $0.start, end: $0.end, isSure: true) }
        book.add(words, open: [], on: .system, isOver: true)
        book.add([CaptionWord(text: "Later", start: 9, end: 9.3, isSure: true)], open: [], on: .system)
        let (one, two) = (LiveNamer.Voice(.system, 0), LiveNamer.Voice(.system, 1))
        book.name { line in line.words.map { $0.start < 1.5 ? one : two } }
        check("a line two people share is cut where the voice changes, and no word is lost",
            book.lines.count == 3 && book.lines[0].voice == one && book.lines[1].voice == two && Array(book.lines[0].words + book.lines[1].words) == words
                && book.lines[2].voice == nil, "\(book.lines.map(\.words.count))")
        check("lines keep their numbers", Set(book.lines.map(\.id)).count == 3 && book.lines[0].id == 1, "")
    }

    // MARK: The recording

    private static func recording(_ model: AppModel, _ check: Check) {
        var sound = [Float](repeating: 0, count: 16_000 * 40)
        for index in sound.indices where (index / 16_000) % 5 != 4 { sound[index] = Float(sin(Double(index) * 0.2)) * 0.2 }
        func record(_ copy: (([Float]) -> Void)?) -> (cuts: [Double], journal: [Float]) {
            let url = Paths.meetingAudioFile(UUID().uuidString + ".sjournal")
            try? Paths.ensure()
            guard let writer = try? AudioJournalWriter(url: url, vault: model.vault) else { return ([], []) }
            let track = MeetingTrack(track: .mic, writer: writer, started: Date(), cutting: .close)
            var cuts: [Double] = []
            track.onChunk = { cuts += [$0.start, $0.end] }
            if let copy { track.onSound = { samples, _, _ in copy(samples) } }
            for start in stride(from: 0, to: sound.count, by: 1_600) { track.append(Array(sound[start..<start + 1_600])) }
            track.finish()
            defer { try? FileManager.default.removeItem(at: url) }
            return (cuts, (try? AudioJournal.read(url: url, vault: model.vault)) ?? [])
        }
        let copy = CaptionSound()
        let without = record(nil), with = record(copy.append)
        check("the recording and its cuts are the same with captions", !with.cuts.isEmpty && with.cuts == without.cuts && with.journal == without.journal && with.journal.count == sound.count, "\(with.cuts.count / 2) stretches")
        check("captions are on the clock of the recording", abs(copy.look.end - 40) < 0.01, "\(copy.look.end)")
    }

    // MARK: On their own

    /// Stands in for the tap and the microphone: like them it delivers sound
    /// from its start until it is stopped, and not a sample more.
    final class Capture: SoundCapture {
        let sides: [SoundTaker]
        private(set) var starts = 0, stops = 0
        private var timer: Timer?
        private var given = 0

        init(_ sides: SoundTaker?...) { self.sides = sides.compactMap { $0 } }

        func start() throws {
            starts += 1
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                guard let self else { return }
                given += 1
                // Talks for a second and a half, then is quiet for a second.
                let level: Float = given % 25 < 15 ? 0.2 : 0
                for side in sides { side.append((0..<1_600).map { $0 % 2 == 0 ? level : -level }) }
            }
        }

        func stop() {
            stops += 1
            timer?.invalidate()
            timer = nil
            sides.forEach { $0.finish() }
        }
    }

    /// The whole way, as the shortcut takes it: start, sound, words on the screen, stop.
    private static func fromStartToWords(_ model: AppModel, _ check: Check) async {
        let captions = CaptionsController(store: model.store, settings: model.settings, meetings: model.meetings, transcriber: model.transcriber) { true }
        var capture: Capture?
        captions.open = { mic, system in
            capture = Capture(mic, system)
            try capture?.start()
            return capture
        }
        captions.hear = { samples in
            let length = Double(samples.count) / 16_000
            return .init(words: ["the", "ferry", "leaves"].enumerated().map { CaptionWord(text: $1, start: Double($0) * 0.4, end: Double($0) * 0.4 + 0.3) }.filter { $0.end < length })
        }
        captions.toggle(isShown: false)
        check("captions on their own do not stop what they listen to", captions.isListeningAlone && capture?.starts == 1 && capture?.stops == 0, "\(capture?.stops ?? -1) stops")
        await until(8) { captions.rows.contains { $0.line.text.hasPrefix("the ferry leaves") } }
        check("from the start to words on the screen, through a capture", captions.rows.first?.line.text.hasPrefix("the ferry leaves") == true && capture?.stops == 0, "\(captions.rows.map(\.line.text))")
        captions.stopAlone()
        check("Stop ends the capture, once", capture?.stops == 1 && !captions.isListening && !captions.rows.isEmpty, "\(capture?.stops ?? -1) stops")
        captions.close()
    }

    private static func files() -> Set<String> {
        let all = FileManager.default.enumerator(atPath: Paths.root.path)?.compactMap { $0 as? String } ?? []
        return Set(all.filter { !$0.hasSuffix("-wal") && !$0.hasSuffix("-shm") })
    }

    private static func until(_ seconds: Double = 5, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 30_000_000) }
    }

    private static func alone(_ model: AppModel, _ check: Check) async {
        let store = model.store, settings = model.settings
        let captions = CaptionsController(store: store, settings: settings, meetings: model.meetings, transcriber: model.transcriber) { true }
        var shows = 0
        captions.onShow = { shows += 1 }
        var side: SoundTaker?
        captions.open = { _, system in side = system; return nil }
        captions.hear = { samples in .init(words: [CaptionWord(text: "Cormorants", start: 0.1, end: 0.5), CaptionWord(text: "dive.", start: 0.5, end: min(0.9, Double(samples.count) / 16_000))]) }
        let (before, notes, dictations) = (files(), store.quickNotes().count, store.items.count)
        captions.startAlone()
        check("captions on their own start when asked, and the window shows", captions.isListeningAlone && shows == 1, "")
        side?.append([Float](repeating: 0.2, count: 16_000) + [Float](repeating: 0, count: 16_000))
        await until { captions.rows.first?.line.isOpen == false }
        check("their words show", captions.rows.map(\.line.text) == ["Cormorants dive."], "\(captions.rows.map(\.line.text))")
        captions.mark(captions.rows.first?.id ?? 0)
        captions.stopAlone()
        check("stopping keeps the words on the screen", !captions.isListening && captions.rows.count == 1, "")
        check("nothing is written anywhere", files() == before && store.quickNotes().count == notes && store.items.count == dictations && store.meetings.isEmpty, "\(files().subtracting(before))")
        check("Keep This Text makes a quick note, with the mark", captions.keep() && store.quickNotes().contains { $0.text.contains("\u{2605} Cormorants dive.") }, "")
        captions.closeAsked()
        check("closed, nothing of it is left", captions.kind == nil && captions.rows.isEmpty && captions.hearer == nil && !captions.keep(), "")
        store.quickNotes().filter { $0.text.contains("Cormorants") }.forEach { store.deleteQuickNote($0.id) }

        settings.setOn(.captionsAlone, false)
        captions.startAlone()
        check("switched off, nothing listens", !captions.isListening && captions.kind == nil, "")
        settings.setOn(.captionsAlone, true)
        // Never next to a meeting.
        captions.startAlone()
        captions.follow("none", captions.tracks(from: Date()))
        check("captions open with a meeting", shows == 3, "\(shows)")
        settings.setOn(.captionsOpen, false)
        captions.follow("other", captions.tracks(from: Date()))
        check("unless that is switched off", shows == 3 && captions.isListening, "\(shows)")
        settings.setOn(.captionsOpen, true)
        captions.follow("none", captions.tracks(from: Date()))
        check("a meeting ends captions on their own", !captions.isListeningAlone && captions.kind == .meeting("none"), "")
        settings.setOn(.captions, false)
        await until { !captions.isListening }
        check("switched off during a call, they stop", !captions.isListening && captions.isPaused, "")
        settings.setOn(.captions, true)
        captions.close()
        // One meeting ends and the next begins at once.
        captions.follow("one", captions.tracks(from: Date()))
        captions.meetingEnded("one")
        captions.follow("two", captions.tracks(from: Date()))
        captions.meetingEnded("one")
        check("the end of the last meeting does not end the captions of the next", captions.isListening && captions.kind == .meeting("two"), "")
        captions.close()
    }

    /// Words that are nowhere else are never deleted without a question.
    private static func keeping(_ model: AppModel, _ check: Check) async {
        let store = model.store, settings = model.settings
        let captions = CaptionsController(store: store, settings: settings, meetings: model.meetings, transcriber: model.transcriber) { true }
        var capture: Capture?
        var hides = 0
        captions.onHide = { hides += 1; captions.windowClosed() }
        captions.open = { mic, system in
            capture = Capture(mic, system)
            try capture?.start()
            return capture
        }
        var said = ["one"]
        captions.hear = { samples in
            samples.count > 16_000 ? .init(words: said.enumerated().map { CaptionWord(text: $1, start: 0.1 + Double($0) * 0.2, end: 0.25 + Double($0) * 0.2) }) : .init()
        }
        func text() -> String { captions.rows.map(\.line.text).joined(separator: " ") }
        func notes() -> [QuickNote] { store.quickNotes().filter { $0.text.hasPrefix("Captions, ") } }
        func has(_ word: String) async { await until(8) { captions.rows.contains { !$0.line.isOpen && $0.line.text.contains(word) } } }

        captions.toggle(isShown: false)
        await has("one")
        captions.toggle(isShown: true)
        check("the key only hides captions on their own", hides == 1 && captions.isListeningAlone && text().contains("one"), "")
        captions.closeAsked()
        check("the cross asks before words are deleted", captions.isAsking && captions.isListening && text().contains("one"), "")
        captions.answer(.cancel)
        check("Cancel changes nothing", !captions.isAsking && captions.isListening && text().contains("one"), "")

        captions.stopAlone()
        // What was said last is still heard, and then all of it stands.
        await until { captions.rows.allSatisfy { !$0.line.isOpen } }
        let end = captions.rows.last?.line.end ?? 0
        said = ["two"]
        captions.startAlone()
        await has("two")
        check("Start after a stop goes on below the words that are there", text().hasPrefix("one") && text().contains("two") && captions.rows.last!.line.start > end
            && Set(captions.rows.map(\.id)).count == captions.rows.count, text())

        // Kept while they listen: what comes later is added.
        check("Keep This Text makes one note", captions.keep() && notes().count == 1 && captions.isKept, "")
        said = ["three"]
        await has("three")
        captions.stopAlone()
        await until { notes().first?.text.contains("three") == true }
        check("words said after Keep This Text are in the note too", notes().count == 1 && notes()[0].text.contains("three") && captions.isKept && !captions.hasUnkept, notes().first?.text ?? "")
        // The owner changed the note: it is theirs.
        var own = notes()[0]
        own.text += "\nmy own line"
        store.saveQuickNote(own)
        said = ["four"]
        captions.startAlone()
        await has("four")
        captions.stopAlone()
        await until { captions.hasUnkept }
        check("a note the owner changed is not written over, and the words count as not kept", notes().contains { $0.text.hasSuffix("my own line") } && captions.hasUnkept, "")
        captions.closeAsked()
        captions.answer(.keep)
        check("kept from the question, then closed", captions.kind == nil && notes().contains { $0.text.contains("four") } && notes().count == 2, "\(notes().count) notes")
        notes().forEach { store.deleteQuickNote($0.id) }

        // A meeting takes over.
        said = ["before"]
        captions.startAlone()
        await has("before")
        let first = capture
        _ = captions.makeRoom()
        captions.follow("next", captions.tracks(from: Date()))
        check("a meeting takes over, their words stay in the window, and no note is made", captions.kind == .meeting("next") && first?.stops == 1 && notes().isEmpty && text().contains("before"), text())
        captions.closeAsked()
        check("the cross only hides them then", captions.isListening && !captions.isAsking, "")
        var quit = false
        captions.closeAsked { quit = true }
        check("quitting during a meeting asks for the words from before it", captions.isAsking && !quit, "")
        captions.answer(.keep)
        check("and keeps only those", quit && notes().count == 1 && notes()[0].text.contains("before") && captions.isListening, "\(notes().map(\.text))")
        notes().forEach { store.deleteQuickNote($0.id) }
        captions.meetingEnded("next")
        check("after the meeting they go on by themselves", captions.isListeningAlone && capture?.starts == 1 && capture !== first, "")
        captions.close()
        captions.startAlone()
        captions.closeAsked()
        check("with nothing said nothing is asked and no note is made", captions.kind == nil && notes().isEmpty, "")

        // A setting is switched off in the middle of the meeting. The window closes what a meeting left, and only that.
        said = ["morning"]
        captions.startAlone()
        await has("morning")
        captions.follow("off", captions.tracks(from: Date()))
        settings.setOn(.captions, false)
        await until { !captions.isListening }
        check("captions for meetings switched off during one keep the words from before it, and wait", text().contains("morning") && captions.isPaused && captions.hasUnkept, text())
        captions.meetingEnded("off")
        check("and go on after it", captions.isListeningAlone && text().contains("morning"), "")
        settings.setOn(.captions, true)
        captions.close()

        // Quit right after a word, long before the note is due again.
        let real = model.captions, ready = model.models.speech
        real.close()
        (real.open, real.hear, model.models.speech) = (captions.open, captions.hear, .ready)
        said = ["first"]
        real.startAlone()
        await until(8) { real.rows.contains { $0.line.text.contains("first") } }
        real.keep()
        said = ["last"]
        await until(8) { real.rows.contains { $0.line.text.contains("last") } }
        let before = notes().first?.text ?? ""
        AppDelegate.isDecided = true
        let reply = AppDelegate().applicationShouldTerminate(NSApp)
        AppDelegate.isDecided = false
        check("Quit writes the newest words into the note that was kept", reply == .terminateNow && !before.contains("last") && notes().first?.text.contains("last") == true, notes().first?.text ?? "")
        real.close()
        (real.open, real.hear, model.models.speech) = (nil, nil, ready)
        notes().forEach { store.deleteQuickNote($0.id) }

        // Asked for before the speech model is there: no second press.
        var isReady = false
        let early = CaptionsController(store: store, settings: settings, meetings: model.meetings, transcriber: model.transcriber) { isReady }
        early.open = { _, _ in nil }
        early.startWithSotto()
        check("captions do not start with Sotto unless that is switched on", early.kind == nil && !early.isWanted, "")
        settings[.captionsAtStart] = true
        early.startWithSotto()
        check("captions that start with Sotto wait for the speech model", !early.isListening && early.problem != nil && early.isWanted, "")
        check("which is a start and no trouble", early.isStarting && early.isWaitingForModel && !early.isPaused, "")
        var why: String? = "The speech model did not load."
        early.modelTrouble = { why }
        await until { early.problem == why }
        check("a model that cannot be had is said as Home says it, and they still wait", early.problem == why && !early.isStarting && early.isWaitingForModel, early.problem ?? "")
        early.stopAlone()
        check("Stop ends the wait and its sentence", !early.isWaitingForModel && early.problem == nil && !early.isWanted, "")
        why = nil
        early.startAlone()
        isReady = true
        await until { early.isListening }
        check("and begin by themselves", early.isListeningAlone && early.problem == nil, "")
        early.close()
        settings.reset(.captionsAtStart)
        settings.setOn(.captions, false)
        captions.open = nil
        settings.setOn(.captions, true)
    }

    private static func lookingBack(_ check: Check) {
        func row(_ id: Int, _ end: Double) -> CaptionsController.Row {
            .init(line: CaptionLine(id: id, track: .system, words: [CaptionWord(text: "w", start: end - 1, end: end, isSure: true)]), speaker: nil, showsName: false)
        }
        // Everybody read for four minutes.
        var review = CaptionsController.Review(seconds: 0, rows: [row(1, 20), row(2, 100), row(3, 110)], end: 350)
        review.reach(30)
        check("after a long silence the first press goes back to what was said last", review.shown.map(\.id) == [2, 3] && review.quiet == 240, "\(review.seconds) s")
        review.reach(review.seconds + 30)
        check("each further press shows an older line", review.shown.count == 3, "\(review.seconds) s")
        var talk = CaptionsController.Review(seconds: 0, rows: [row(1, 20), row(2, 100), row(3, 110)], end: 110)
        talk.reach(30)
        check("without a silence it is half a minute", talk.shown.map(\.id) == [2, 3] && talk.seconds == 30 && talk.quiet == nil, "")
    }

    // MARK: In a meeting

    private static func meeting(_ model: AppModel, _ check: Check) async {
        let store = model.store, settings = model.settings, meetings = model.meetings, captions = model.captions
        // An earlier section may have left a meeting that ended.
        captions.close()
        settings.setOn(.captions, false)
        check("switched off, the recording copies nothing", {
            let tracks = captions.tracks(from: Date())
            tracks.mic.take([Float](repeating: 0.2, count: 16_000), end: 16_000, isHole: false)
            return tracks.mic.sound.held == 0 && tracks.mic.sound.look.lastVoice == nil
        }(), "")
        meetings.startPretend(at: 30)
        check("switched off, a meeting has no captions", captions.kind == nil, "")
        captions.toggle(isShown: false)
        check("the window then says that they are off, and offers them", captions.isOffInMeeting && captions.kind == nil, "")
        captions.turnOn()
        check("switched on during a call they begin", captions.kind == .meeting(meetings.activeID ?? "") && captions.isListening, "")
        settings.setOn(.captions, false)
        await until { captions.kind == nil }
        let stopped = captions.kind == nil && !captions.isListening
        settings.setOn(.captions, true)
        await until { captions.kind != nil }
        check("switched off and on again in one call, they come back", stopped && captions.kind == .meeting(meetings.activeID ?? ""), "")
        // Turn 4.1 Off in the middle of a call: nothing of the captions is left to click, and all of it comes back.
        func words() -> String? { MenuWords.captions(captions, isShown: false, meetings: meetings.isRecording, settings) }
        func homeHasButton() async -> Bool {
            let window = SelfTest.stage(AnyView(DashboardWindow.shared.environment(HomeQuiet())), size: NSSize(width: 780, height: 520))
            defer { window.orderOut(nil) }
            try? await Task.sleep(nanoseconds: 400_000_000)
            // Screens describe themselves only once somebody has asked the app the way VoiceOver does.
            var asked: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier), kAXWindowsAttribute as CFString, &asked)
            _ = PracticeDriver.spoken(in: window)
            try? await Task.sleep(nanoseconds: 300_000_000)
            let read = PracticeDriver.spoken(in: window)
            if CommandLine.arguments.contains("--spoken") { print(read) }
            return read.contains("Button: Captions")
        }
        let had = await homeHasButton()
        check("with captions the menu and Home offer them during a call", words() == "Show Captions" && had, words() ?? "nothing")
        let were = Feature.all.filter(settings.isOn)
        Review.turnOff41(settings)
        await until { captions.kind == nil }
        let has = await homeHasButton()
        check("after Turn 4.1 Off neither the menu nor Home offers captions during a call", meetings.isRecording && words() == nil && !has, "menu: \(words() ?? "nothing"), Home: \(has)")
        Review.turnBackOn(.wereOn41, settings)
        await until { captions.kind != nil }
        check("Turn 4.1 Back On brings them back in the same call", captions.kind == .meeting(meetings.activeID ?? "") && words() == "Show Captions" && Set(Feature.all.filter(settings.isOn)) == Set(were), "")
        // Only the switch for meetings is off: the way back is still in the menu.
        settings.setOn(.captions, false)
        await until { captions.kind == nil }
        check("switched off during a call, the menu still leads to Turn On", captions.isOffInMeeting && words() == "Show Captions", words() ?? "nothing")
        captions.turnOn()
        check("and Turn On brings them back in that call", captions.kind == .meeting(meetings.activeID ?? ""), "")
        settings.setOn(.captions, false)
        await until { captions.kind == nil }
        meetings.stop()
        await until { !meetings.isBusy }
        store.meetings.forEach { store.deleteMeeting($0.id) }
        settings.setOn(.captions, true)

        // First in the call, and nobody else is there: after the made-up talk nothing is said any more.
        let heard = SoundKeeper.hasHeardMac.withLock { $0 }
        meetings.startPretend(at: 500)
        meetings.soundChanged(SoundState(trouble: .silent, isCall: true))
        func texts() async -> [String] {
            guard let meeting = meetings.activeID.flatMap(store.meeting) else { return [] }
            var read: [String] = []
            for view in [AnyView(DashboardWindow.shared.environment(LiveMeeting(meeting: meeting))), AnyView(CaptionsView(captions: captions, settings: settings, window: CaptionsWindowState(), meetings: meetings))] {
                let window = SelfTest.stage(view, size: NSSize(width: 720, height: 420))
                try? await Task.sleep(nanoseconds: 400_000_000)
                var asked: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier), kAXWindowsAttribute as CFString, &asked)
                _ = PracticeDriver.spoken(in: window)
                try? await Task.sleep(nanoseconds: 300_000_000)
                read.append(PracticeDriver.spoken(in: window))
                window.orderOut(nil)
            }
            return read
        }
        SoundKeeper.hasHeardMac.withLock { $0 = true }
        let waiting = await texts()
        check("who waits alone in a call reads only that nothing was heard yet, on the page and in the captions",
            waiting.count == 2 && waiting.allSatisfy { $0.contains("Nothing heard from the call yet.") && !$0.contains("system audio") && !$0.contains("Settings") }, waiting.joined(separator: " | "))
        SoundKeeper.hasHeardMac.withLock { $0 = false }
        let never = await texts()
        check("and where no sound was ever heard, how to allow it", never.count == 2 && never.allSatisfy { $0.contains("system audio") && $0.contains("Settings") }, never.joined(separator: " | "))
        SoundKeeper.hasHeardMac.withLock { $0 = heard }
        meetings.stop()
        await until(20) { !meetings.isBusy }
        captions.close()
        store.meetings.forEach { store.deleteMeeting($0.id) }

        store.saveTerms([PracticeMeeting.priya])
        settings.reset(.captionsExplained)
        // Captions on their own when the meeting begins, with their switch for meetings off.
        settings.setOn(.captions, false)
        captions.open = { _, _ in nil }
        let ready = model.models.speech
        model.models.speech = .ready
        captions.startAlone()
        let wasAlone = captions.isListeningAlone
        meetings.startPretend(at: 57)
        check("a meeting ends captions on their own, whatever the switches say", wasAlone && !captions.isListeningAlone, "")
        captions.close()
        meetings.stop()
        await until { !meetings.isBusy }
        store.meetings.forEach { store.deleteMeeting($0.id) }
        (captions.open, model.models.speech) = (nil, ready)
        settings.setOn(.captions, true)
        meetings.startPretend(at: 57)
        check("the first time they say how to switch that off", captions.isFirstTime, "")
        let id = meetings.activeID ?? ""
        await until(8) { captions.rows.contains { $0.speaker?.name == "Priya" } }
        check("the names are the ones of the live transcript", captions.rows.contains { $0.speaker?.name == "Priya" }, "\(Set(captions.rows.compactMap { $0.speaker?.name }))")
        check("with several people at the microphone nobody is taken for the owner", !captions.rows.contains { $0.speaker?.color == 0 }, "")
        guard let line = captions.rows.first(where: { $0.line.text.contains("kitchen can serve") }) else { return check("the kitchen line is there", false, "") }
        captions.mark(line.id)
        check("a click marks a line", captions.rows.first { $0.id == line.id }?.line.isMarked == true && store.side(id).marks?.count == 1, "")
        let shown = meetings.shown(store.meeting(id)!).segments
        let marked = Meeting.marked(store.side(id).marks, in: shown)
        check("the mark stands at that line of the transcript", shown.filter { marked.contains($0.id) }.map(\.text).first?.contains("kitchen can serve") == true && marked.count == 1, "")
        captions.whatDidIMiss()
        let first = captions.review?.shown.count ?? 0
        captions.whatDidIMiss()
        let second = captions.review?.shown.count ?? 0
        let held = captions.review
        check("What did I miss shows the last half minute, and half a minute more", first > 0 && second > first && captions.review?.seconds == 60, "\(first), then \(second) lines")
        try? await Task.sleep(nanoseconds: 700_000_000)
        check("it stands still while the call goes on", captions.review == held && captions.isListening, "")
        captions.backToNow()
        captions.windowClosed()
        check("hidden, the captions of a meeting go on", captions.isListening && !captions.rows.isEmpty, "")
        meetings.stop()
        check("the meeting's end is the captions' end", !captions.isListening && !captions.rows.isEmpty, "")
        await until(20) { !meetings.isBusy }
        try? store.reload()
        check("a mark is still there after a restart", store.side(id).marks?.count == 1, "")
        captions.close()
        meetings.startPretend()
        check("and only the first time", captions.isListening && !captions.isFirstTime, "")
        meetings.stop()
        await until(20) { !meetings.isBusy }
        captions.close()
        store.meetings.filter { $0.id != id }.forEach { store.deleteMeeting($0.id) }
        store.deleteMeeting(id)
        store.deleteTerms(Set(store.terms.map(\.id)))
    }

    // MARK: On the screen

    private static func colors(_ check: Check) {
        for (name, ink) in [("dark", CaptionInk.dark), ("light", .light)] {
            var worst = (value: 99.0, what: "")
            for (what, color) in [("words", ink.text), ("words that may change", ink.quiet), ("warning", ink.warning)] + ink.names.enumerated().map({ ("name \($0)", $1) }) {
                let value = CaptionInk.contrast(color, ink.ground)
                if value < worst.value { worst = (value, what) }
            }
            for (what, ground) in [("marked", ink.marked), ("found", ink.found)] {
                for color in what == "found" ? [ink.text] : [ink.text, ink.quiet] {
                    let value = CaptionInk.contrast(color, ground)
                    if value < worst.value { worst = (value, "on \(what)") }
                }
            }
            check("every word of the \(name) captions is at least 7 to 1", worst.value >= 7, String(format: "%.1f, %@", worst.value, worst.what))
        }
        check("black on white is 21 to 1", abs(CaptionInk.contrast(0, 0xFFFFFF) - 21) < 0.01, "")
    }

    static func rows(_ count: Int, from first: Int = 1) -> [CaptionsController.Row] {
        (first..<first + count).map { index in
            let words = "Line \(index) says that the ferry leaves a little later than the timetable on the wall".split(separator: " ")
            return .init(
                line: CaptionLine(id: index, track: index % 3 == 0 ? .mic : .system, words: words.map { CaptionWord(text: String($0), start: Double(index), end: Double(index) + 1, isSure: true) }, isOpen: false),
                speaker: .init(name: index % 3 == 0 ? "Me" : "Dana", color: index % 3 == 0 ? 0 : 1), showsName: index % 3 != 2)
        }
    }

    private static func scrolling(_ check: Check) {
        let scroll = CaptionScroll()
        scroll.frame = NSRect(x: 0, y: 0, width: 600, height: 200)
        func show(_ rows: [CaptionsController.Row], follows: Bool, focus: Int? = nil) {
            scroll.show(rows, ink: .dark, size: 22, query: "", focus: focus, follows: follows)
            scroll.layoutSubtreeIfNeeded()
        }
        var all = rows(1_200)
        show(all, follows: true)
        let bottom = scroll.contentView.bounds.maxY
        check("the newest words are in sight", abs(bottom - scroll.text.frame.height) < 1 && scroll.text.frame.height > 20_000, "\(Int(scroll.text.frame.height)) points of text")
        var follows = true
        scroll.onFollow = { follows = $0 }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 5_000))
        check("scrolling up is noticed", !follows, "")
        let place = scroll.text.rect(of: scroll.text.lines[200].range)
        let began = Date()
        for index in 1_201...1_240 {
            all += rows(1, from: index)
            show(all, follows: false)
        }
        let took = Date().timeIntervalSince(began) / 40 * 1_000
        check("it stays where somebody reads while new lines come", scroll.contentView.bounds.minY == 5_000 && scroll.text.rect(of: scroll.text.lines[200].range) == place, "\(scroll.contentView.bounds.minY)")
        check("an hour of lines is no work", took < 60, String(format: "%.0f ms a line", took))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.text.frame.height))
        check("scrolling back down follows again", follows, "")
        // Names, and a line of two people, come while somebody reads further up.
        var plain = rows(300).map { row in CaptionsController.Row(line: row.line, speaker: .init(name: "Them", color: -1), showsName: false) }
        for index in plain.indices { for word in plain[index].line.words.indices { plain[index].line.words[word].start += Double(word) * 0.01 } }
        show(plain, follows: true)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 6_000))
        show(plain, follows: false)
        guard let reading = scroll.firstWord() else { return check("a word is in sight", false, "") }
        let distance = scroll.height(of: reading) - scroll.contentView.bounds.minY
        var named = plain.map { row in CaptionsController.Row(line: row.line, speaker: row.speaker, showsName: true) }
        show(named, follows: false)
        let afterNames = scroll.height(of: reading) - scroll.contentView.bounds.minY
        // Every line is cut in two, the one being read as well.
        named = named.flatMap { row -> [CaptionsController.Row] in
            var (one, two) = (row.line, CaptionLine(id: row.id + 5_000, track: row.line.track, words: Array(row.line.words[6...]), isOpen: false))
            one.words = Array(row.line.words[..<6])
            two.isMarked = false
            return [.init(line: one, speaker: row.speaker, showsName: true), .init(line: two, speaker: .init(name: "Dana", color: 1), showsName: true)]
        }
        show(named, follows: false)
        let afterCuts = scroll.height(of: reading) - scroll.contentView.bounds.minY
        check("names and cuts above and in the line do not move the words somebody reads", abs(afterNames - distance) < 1 && abs(afterCuts - distance) < 1,
            "\(Int(distance)), \(Int(afterNames)), \(Int(afterCuts)) points from the edge")
        // An open line whose last words settle: the first ones do not move.
        var line = rows(1, from: 2_000)[0]
        for index in line.line.words.indices.suffix(4) { line.line.words[index].isSure = false }
        show([line], follows: true)
        let before = scroll.text.rect(of: NSRange(location: 0, length: 30))
        for index in line.line.words.indices { line.line.words[index].isSure = true }
        show([line], follows: true)
        check("a word that settles moves nothing", scroll.text.rect(of: NSRange(location: 0, length: 30)) == before, "")
    }

    private static func window(_ model: AppModel, _ check: Check) async {
        let captions = CaptionsController(store: model.store, settings: model.settings, meetings: model.meetings, transcriber: model.transcriber) { true }
        captions.open = { _, _ in nil }
        captions.hear = { _ in nil }
        let window = CaptionsWindow(captions: captions, settings: model.settings, offscreen: true)
        window.toggle()
        guard let panel = window.panel else { return check("the window opens", false, "") }
        check("the shortcut opens the window and starts", window.isShown && captions.isListeningAlone, "")
        check("it floats over other windows and a full-screen call, on every space",
            panel.level == .floating && panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]) && !panel.hidesOnDeactivate, "")
        panel.makeKey()
        check("it does not take the keyboard", !panel.canBecomeKey && !panel.isKeyWindow && !panel.canBecomeMain && panel.styleMask.contains(.nonactivatingPanel), "")
        window.state.find()
        let canType = panel.canBecomeKey
        window.state.stopFinding()
        check("only Find can be typed in, and gives the keyboard back", canType && !panel.canBecomeKey && !panel.isKeyWindow && window.isShown, "")
        let size = model.settings[.captionSize]
        window.state.resizeText(1, model.settings)
        let bigger = model.settings[.captionSize]
        for _ in 0..<40 { window.state.resizeText(1, model.settings) }
        check("the text gets bigger, up to a limit", bigger == size + 2 && model.settings[.captionSize] == CaptionsWindowState.sizes.upperBound, "")
        model.settings.reset(.captionSize)
        let frame = panel.frame
        captions.whatDidIMiss()
        try? await Task.sleep(nanoseconds: 100_000_000)
        let grown = panel.frame
        captions.backToNow()
        try? await Task.sleep(nanoseconds: 100_000_000)
        check("looking back makes room and gives it back", grown.height > frame.height && panel.frame == frame, "\(Int(frame.height)) to \(Int(grown.height)) points")
        window.toggle()
        check("the shortcut only hides it: they listen on, and the menu bar shows that", !window.isShown && captions.isListeningAlone, "")
        window.toggle()
        check("and shows it again", window.isShown && captions.isListeningAlone, "")
        check("a test window cannot be seen", panel.alphaValue == 0 && panel.ignoresMouseEvents, "")
        check("macOS is asked to leave it out of a shared screen", panel.sharingType == .none, "")
        // Dragged and resized while it is larger for looking back.
        captions.whatDidIMiss()
        await until { panel.frame.height > frame.height }
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX + 200, y: panel.frame.minY + 40))
        captions.backToNow()
        await until { panel.frame.height == frame.height }
        check("moved while looking back, it stays where it was put", panel.frame == frame.offsetBy(dx: 200, dy: 40), "\(panel.frame.origin)")
        captions.whatDidIMiss()
        await until { panel.frame.height > frame.height }
        panel.setContentSize(NSSize(width: 600, height: 300))
        window.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification))
        captions.backToNow()
        try? await Task.sleep(nanoseconds: 100_000_000)
        check("and keeps the size it was given", panel.frame.size == NSSize(width: 600, height: 300), "\(panel.frame.size)")
        captions.closeAsked()
        check("the cross ends them when there is nothing to lose", !window.isShown && captions.kind == nil, "")

        // Scrolled up in one call when the next begins.
        window.state.isFollowing = true
        captions.follow("a", captions.tracks(from: Date()))
        window.state.seen = 700
        window.state.isFollowing = false
        captions.meetingEnded("a")
        captions.follow("b", captions.tracks(from: Date()))
        check("the next call begins at its newest words", window.isShown && window.state.isFollowing && window.state.seen == 0, "")
        captions.meetingEnded("b")
        captions.close()

        // Hidden while somebody had scrolled up, and then the meeting ends.
        captions.follow("one", captions.tracks(from: Date()))
        window.state.isFollowing = false
        window.hide()
        let goesOn = captions.isListening
        CaptionsWindow.stays = 0.1
        captions.meetingEnded("one")
        await until { captions.kind == nil }
        CaptionsWindow.stays = 20
        check("after a meeting the words do not stay in memory behind a hidden window", goesOn && captions.kind == nil, "")

        // Hidden before a meeting that opens it: afterwards it goes again, however that went.
        CaptionsWindow.stays = 0.15
        func meeting(_ id: String) { captions.follow(id, captions.tracks(from: Date())) }
        func gone() async -> Bool { await until(2) { !window.isShown }; return !window.isShown }
        captions.startAlone()
        window.hide()
        meeting("locked")
        let opened = window.isShown
        captions.pause(for: .locked)
        captions.meetingEnded("locked")
        let afterLock = await gone()
        captions.isBack(from: .locked)
        check("a window hidden before a meeting is hidden again when it ends behind the lock", opened && afterLock && captions.isListeningAlone, "\(opened) \(afterLock)")
        meeting("first")
        captions.meetingEnded("first")
        meeting("second")
        try? await Task.sleep(nanoseconds: 300_000_000)
        let stood = window.isShown
        captions.meetingEnded("second")
        let afterSecond = await gone()
        check("also after two meetings back to back, and not during the second", stood && afterSecond, "\(stood) \(afterSecond)")
        captions.hearer?.add(rows(1, from: -5)[0].line.words, open: [], on: .system, isOver: true)
        captions.show()
        captions.stopAlone()
        meeting("stopped")
        captions.meetingEnded("stopped")
        let afterStop = await gone()
        check("and after captions that were stopped, with their words", afterStop && captions.hasUnkept, "\(afterStop)")
        captions.toggle(isShown: false)
        meeting("open")
        captions.meetingEnded("open")
        try? await Task.sleep(nanoseconds: 400_000_000)
        check("one that was open stays", window.isShown, "")
        CaptionsWindow.stays = 20
        window.hide()
        captions.close()

        let visible = NSRect(x: 100, y: 50, width: 1_400, height: 850)
        check("it stands where it was left on that display", CaptionsWindow.frame([10, 20, 500, 300], in: visible) == NSRect(x: 110, y: 70, width: 500, height: 300), "")
        check("on a smaller display it comes back into sight", visible.contains(CaptionsWindow.frame([3_000, 2_000, 2_500, 1_200], in: visible)), "")
        check("the menu says what it does", MenuWords.captions(captions, isShown: false, meetings: false, model.settings) == "Start Captions"
            && MenuWords.captions(captions, isShown: false, meetings: true, model.settings) == "Show Captions", "")
    }

    private static func practice(_ model: AppModel, _ check: Check) async {
        let hearer = CaptionHearer(sides: []) { _ in nil }
        var given: [Int: Int] = [:]
        for time in stride(from: 0.0, to: 95, by: 0.3) { hearer.pretend(PracticeMeeting.lines, at: time, given: &given) }
        let wanted = PracticeMeeting.lines.map { WordTime.split($0.map(\.text).joined(separator: " ")).count }.reduce(0, +)
        check("the practice meeting has captions, every word once", hearer.book.lines.flatMap(\.words).count == wanted && hearer.book.lines.allSatisfy { $0.words.allSatisfy(\.isSure) }, "\(hearer.book.lines.count) lines")
    }

    // MARK: Pictures

    /// `--captions-snapshot <dir>`: the window in its states, from made-up lines, without showing it.
    static func pictures(_ model: AppModel, to folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let settings = model.settings, meetings = model.meetings, captions = model.captions, store = model.store
        settings.meetingName = Practice.ownName
        store.saveTerms([PracticeMeeting.priya])
        func shot(_ name: String, _ captions: CaptionsController, _ given: CaptionsWindowState? = nil, size wanted: NSSize? = nil) async {
            let (state, size) = (given ?? CaptionsWindowState(), wanted ?? CaptionsWindow.usual)
            for look in [CaptionLook.dark, .light] {
                settings[.captionLook] = look
                let window = SelfTest.stage(AnyView(CaptionsView(captions: captions, settings: settings, window: state, meetings: meetings)), size: size, dark: look == .dark)
                try? await Task.sleep(nanoseconds: 400_000_000)
                SelfTest.capture(window, to: folder.appendingPathComponent("captions-\(name)-\(look.rawValue).png"))
                window.orderOut(nil)
            }
        }
        meetings.startPretend(at: 64.4)
        await until(8) { captions.rows.contains { $0.speaker?.name == "Priya" } }
        await shot("live", captions)
        meetings.soundChanged(SoundState(trouble: .stopped(since: Date().addingTimeInterval(-90)), isCall: true))
        await shot("call-stopped", captions)
        let stopped = SelfTest.stage(AnyView(DashboardWindow.shared.makeRootView(tab: .meetings)), size: NSSize(width: 1_100, height: 760))
        try? await Task.sleep(nanoseconds: 900_000_000)
        SelfTest.capture(stopped, to: folder.appendingPathComponent("captions-call-stopped-in-meeting.png"))
        stopped.orderOut(nil)
        meetings.soundChanged(SoundState())
        await shot("small", captions, size: CaptionsWindow.least)
        if let line = captions.rows.first(where: { $0.line.text.contains("starters are fine") }) { captions.mark(line.id) }
        let up = CaptionsWindowState()
        up.isFollowing = false
        await shot("scrolled-up", captions, up, size: NSSize(width: 720, height: 320))
        let finding = CaptionsWindowState()
        (finding.isFinding, finding.query) = (true, "band")
        await shot("find", captions, finding, size: NSSize(width: 720, height: 260))
        captions.whatDidIMiss()
        await shot("missed", captions, size: NSSize(width: 720, height: 440))
        captions.backToNow()
        let id = meetings.activeID ?? ""
        if let line = captions.rows.first(where: { $0.line.text.contains("kitchen can serve") }) { captions.mark(line.id) }
        await until(40) { store.segments(of: id).count > 8 }
        let live = SelfTest.stage(AnyView(DashboardWindow.shared.makeRootView(tab: .meetings)), size: NSSize(width: 1_100, height: 760))
        try? await Task.sleep(nanoseconds: 900_000_000)
        SelfTest.capture(live, to: folder.appendingPathComponent("captions-in-meeting.png"))
        live.orderOut(nil)
        meetings.stop()
        await shot("ended", captions)
        await until(20) { !meetings.isBusy }
        captions.close()
        if let meeting = store.meeting(id) {
            for dark in [false, true] {
                let page = SelfTest.stage(AnyView(DashboardWindow.shared.environment(MeetingDetail(meeting: meeting) {}).background(Color(nsColor: .windowBackgroundColor))), size: NSSize(width: 700, height: 1_300), dark: dark)
                try? await Task.sleep(nanoseconds: 900_000_000)
                SelfTest.capture(page, to: folder.appendingPathComponent("captions-meeting-page-\(dark ? "dark" : "light").png"))
                page.orderOut(nil)
            }
        }

        let own = CaptionsController(store: store, settings: settings, meetings: meetings, transcriber: model.transcriber) { false }
        await shot("start", own)
        own.startAlone()
        await shot("not-ready", own)
        own.isHot = { true }
        own.pretend(nil, since: Date().addingTimeInterval(-30))
        try? await Task.sleep(nanoseconds: 500_000_000)
        await shot("alone", own)
        own.pause(for: .locked)
        await shot("alone-paused", own)
        own.stopAlone()
        await shot("alone-stopped", own)
        own.closeAsked()
        await shot("asking", own)
        own.answer(.keep)
        store.quickNotes().forEach { store.deleteQuickNote($0.id) }
        // A first meeting, right after captions on their own, that hears nothing from the call.
        own.isHot = { false }
        own.open = { _, system in system.append([Float](repeating: 0.1, count: 1_600)); return nil }
        settings.reset(.captionsExplained)
        own.pretend(nil, since: Date().addingTimeInterval(-30))
        try? await Task.sleep(nanoseconds: 500_000_000)
        own.follow("first", own.tracks(from: Date()))
        try? await Task.sleep(nanoseconds: 300_000_000)
        await shot("first-time", own, size: NSSize(width: 720, height: 260))
        await shot("first-time-small", own, size: CaptionsWindow.least)
        own.close()
        // Somebody scrolled up at the end of a long day, while the sound of the Mac does not come.
        let day = CaptionsController(store: store, settings: settings, meetings: meetings, transcriber: model.transcriber) { true }
        let source = SoundTests.Source()
        source.fails = .max
        day.sources = .init(microphone: { SoundKeeper(source, queue: .main, patience: .microphone) }, mac: { SoundKeeper(source, queue: .main, patience: .mac) })
        day.startAlone()
        for row in rows(1_400) { day.hearer?.add(row.line.words, open: [], on: .system, isOver: true) }
        day.show()
        await until(6) { day.sound.stoppedAt != nil }
        let top = CaptionsWindowState()
        top.trim(day.rows)
        top.isFollowing = false
        top.seen = day.rows.last?.id ?? 0
        await shot("long-day", day, top, size: NSSize(width: 720, height: 300))
        await shot("long-day-small", day, top, size: CaptionsWindow.least)
        day.close()
        settings.reset(.captionLook)
        for dark in [false, true] {
            DashboardWindow.shared.navigation.settingsTarget = "captions"
            let page = SelfTest.stage(AnyView(DashboardWindow.shared.makeRootView(tab: .settings).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, dark ? .dark : .light)), size: NSSize(width: 900, height: 700), dark: dark)
            try? await Task.sleep(nanoseconds: 900_000_000)
            SelfTest.capture(page, to: folder.appendingPathComponent("captions-settings-\(dark ? "dark" : "light").png"))
            page.orderOut(nil)
        }
        print("pictures: \(folder.path)")
    }
}
