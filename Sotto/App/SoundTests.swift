import AppKit
import AVFoundation
import CoreAudio
import Foundation

/// Checks that the sound of a call can be trusted: sources that fail, change
/// their rate, go quiet and come back, on a clock that is pushed on, and
/// captions and meetings that hand one sound to each other. Nothing here opens
/// a microphone or listens to the Mac.
@MainActor
enum SoundTests {
    typealias Check = (String, Bool, String) -> Void

    static func run(_ model: AppModel, check: Check) async {
        keeping(check)
        quiet(check)
        speed(check)
        track(check)
        await listening(check)
        await day(model, check)
    }

    /// On a private device made up of nothing: no sound is opened, and no other app sees it.
    private static func listening(_ check: Check) async {
        var device = AudioObjectID(kAudioObjectUnknown)
        let made: [String: Any] = [kAudioAggregateDeviceNameKey: "Sotto self test", kAudioAggregateDeviceUIDKey: UUID().uuidString, kAudioAggregateDeviceIsPrivateKey: true]
        guard AudioHardwareCreateAggregateDevice(made as CFDictionary, &device) == noErr else { return check("a made-up device", false, "") }
        defer { AudioHardwareDestroyAggregateDevice(device) }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioAggregateDevicePropertyFullSubDeviceList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let count = Mutex()
        func change() async -> Int {
            count.value = 0
            for list in [["made up"], []] as [[String]] {
                var list = list as CFArray
                _ = withUnsafePointer(to: &list) { AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<CFArray>.size), $0) }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            return count.value
        }
        for _ in 0..<5 { PropertyListener(device, address) { count.add() }?.stop() }
        let listener = PropertyListener(device, address) { count.add() }
        let one = await change()
        listener?.stop()
        let none = await change()
        check("a listener to a device is gone once it is stopped, and they do not pile up", one == 2 && none == 0, "\(one) notices for 2 changes, then \(none)")
    }

    private final class Mutex: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { get { lock.withLock { count } } set { lock.withLock { count = newValue } } }
        func add() { lock.withLock { count += 1 } }
    }

    // MARK: Made-up parts

    final class Source: SoundSource {
        var onSamples: (([Float]) -> Void)?
        var onNotice: (() -> Void)?
        /// So many tries fail from now on.
        var fails = 0
        /// Ways that open and deliver nothing.
        var deaf: Set<Int> = []
        var delivers = true
        var level: Float = 0.1
        var staleUntil = 0
        var isAlwaysStale = false
        var use = SoundUse(isPlaying: true, isCall: true)
        private(set) var opens = 0, tries = 0, given = 0, blamed = 0
        private(set) var way: Int?
        var isStale: Bool { way != nil && (isAlwaysStale || opens < staleUntil) }
        func accept() { isAlwaysStale = false }
        func gaveNothing(wasOpen: Bool) { blamed += 1 }

        func open(_ way: Int) throws {
            tries += 1
            if fails > 0 {
                fails -= 1
                throw SottoError.message("Made up.")
            }
            opens += 1
            self.way = way
        }
        func close() { way = nil }
        func tick() {
            guard let way, delivers, !deaf.contains(way) else { return }
            given += 1
            onSamples?([Float](repeating: level, count: 1_600))
        }
    }

    /// A keeper on a clock of its own: ten pieces a second, two looks.
    final class Room {
        let source = Source()
        let keeper: SoundKeeper
        private(set) var now = Date(timeIntervalSince1970: 1_000_000)
        private(set) var states: [SoundState] = []
        private var step = 0
        var last: SoundState { states.last ?? SoundState() }
        /// Seconds from the start.
        var time: Double { now.timeIntervalSince1970 - 1_000_000 }

        init(_ patience: SoundKeeper.Patience = .mac) {
            keeper = SoundKeeper(source, queue: .main, patience: patience, hasTimer: false)
            keeper.onState = { [weak self] in self?.states.append($0) }
        }
        func start() {
            SoundClock.now = { [unowned self] in now }
            try? keeper.start()
        }
        func pass(_ seconds: Double, each: ((Room) -> Void)? = nil) {
            for _ in 0..<Int((seconds * 10).rounded()) {
                step += 1
                now += 0.1
                source.tick()
                if step % 5 == 4 { keeper.look() }
                each?(self)
            }
        }
        /// Seconds until sound comes again.
        func untilSound(_ most: Double = 60) -> Double {
            let (from, given) = (time, source.given)
            while source.given == given, time - from < most { pass(0.1) }
            return time - from
        }
    }

    private static func room(_ patience: SoundKeeper.Patience = .mac, _ act: (Room) -> Void) {
        let heard = SoundKeeper.hasHeardMac.withLock { heard -> Bool in
            defer { heard = false }
            return heard
        }
        defer { SoundKeeper.hasHeardMac.withLock { $0 = heard } }
        let room = Room(patience)
        act(room)
        room.keeper.stop()
        SoundClock.now = { Date() }
    }

    // MARK: It comes back

    private static func keeping(_ check: Check) {
        room { room in
            room.source.fails = 2
            room.start()
            let took = room.untilSound()
            check("a sound of the Mac that fails twice at the start is tried until it works", room.source.opens == 1 && took <= 3 && room.last == SoundState(), "\(took) s, \(room.source.tries) tries")
            room.pass(20)
            // A headset is being connected: the device is another one, and does not open yet.
            (room.source.staleUntil, room.source.fails) = (room.source.opens + 1, 2)
            room.keeper.look()
            let again = room.untilSound()
            check("and after a change of device as well, under 3 seconds", again < 3 && room.source.opens == 2, "\(again) s")
            room.pass(5)
            let stopped = room.time
            (room.source.staleUntil, room.source.fails) = (room.source.opens + 1, 8)
            room.pass(6)
            let since = room.last.stoppedAt.map { $0.timeIntervalSince1970 - 1_000_000 } ?? -1
            check("a longer hole is said, with the time it began", abs(since - stopped) < 0.6 && room.last.isCall, "\(since), it was \(stopped)")
            _ = room.untilSound()
            room.pass(1)
            check("and the line goes away by itself", room.last == SoundState(), "\(room.last)")
        }
        room { room in
            room.source.fails = .max
            room.start()
            room.pass(10)
            let quick = room.source.tries
            room.pass(290)
            check("one that never works is tried once a second, then slower, and never given up", (9...12).contains(quick) && (30...60).contains(room.source.tries), "\(quick), then \(room.source.tries) in 5 minutes")
            room.keeper.lookAgain()
            room.source.fails = 0
            check("it is said the whole time", room.last.stoppedAt != nil, "")
        }
        room { room in
            room.start()
            room.pass(5)
            room.source.staleUntil = room.source.opens + 1
            room.pass(0.5)
            check("a new rate or format opens it again at once", room.source.opens == 2 && room.last == SoundState(), "\(room.source.opens)")
            room.pass(10)
            room.source.isAlwaysStale = true
            room.pass(30)
            check("one that says it changed every time is not cut into pieces", room.source.opens <= 6 && room.source.given > 440, "\(room.source.opens) times open")
        }
        room(.microphone) { room in
            room.start()
            room.pass(10)
            room.source.delivers = false
            room.pass(2.5) { if $0.source.opens == 2 { $0.source.delivers = true } }
            check("a meeting's microphone that stops without a notice is opened again within 2 seconds", room.source.opens == 2 && room.last == SoundState(), "\(room.source.opens)")
            room.source.delivers = false
            room.pass(12)
            check("and what does not come back is said", room.last.stoppedAt != nil, "")
            room.source.delivers = true
            room.pass(12)
            check("until it does", room.last == SoundState(), "")
        }
        room(.microphone) { room in
            room.start()
            room.pass(5)
            // The lid was closed for an hour: the clock jumped, and nothing was delivered.
            room.source.delivers = false
            SoundClock.now = { [now = room.now] in now + 3_600 }
            room.keeper.look()
            check("after sleep a microphone is looked at at once", room.source.opens == 2, "")
            check("and is not blamed for the sleep: the meeting stays with it", room.source.blamed == 0, "\(room.source.blamed) times")
        }
        room(.microphone) { room in
            room.start()
            room.pass(5)
            room.source.delivers = false
            room.pass(3)
            check("one that stops while the Mac is awake is", room.source.blamed == 1, "\(room.source.blamed) times")
        }
        var tries = 0
        let source = Source()
        source.fails = .max
        let stopped = SoundKeeper(source, queue: .main, patience: .mac, hasTimer: false)
        try? stopped.start()
        tries = source.tries
        stopped.stop()
        for _ in 0..<5 { stopped.look() }
        check("but not after the meeting ended", source.tries == tries && tries == 1, "\(source.tries) tries")
    }

    // MARK: Quiet, or gone

    private static func quiet(_ check: Check) {
        room { room in
            room.source.use = SoundUse(isPlaying: false)
            room.source.delivers = false
            room.start()
            room.pass(1_200)
            check("a room where no app plays is no trouble", room.states.allSatisfy { $0 == SoundState() } && room.source.opens <= 2, "\(room.source.opens) times open")
            room.source.use.isPlaying = true
            room.source.delivers = true
            room.pass(3)
            check("and the first sound after it is heard", room.source.given > 25 && room.last == SoundState(), "")
        }
        room { room in
            room.start()
            room.pass(30)
            // Everybody is muted, or an app holds the device and plays nothing.
            room.source.level = 0
            room.pass(600)
            check("a call where nobody talks for ten minutes is no trouble", room.states.allSatisfy { $0 == SoundState() }, "\(room.states)")
            check("it is opened again a few times meanwhile, in case it went deaf", (2...8).contains(room.source.opens), "\(room.source.opens)")
        }
        room { room in
            room.start()
            room.pass(30)
            let last = room.time
            // The headset was switched, and since then there is only silence.
            (room.source.level, room.source.staleUntil) = (0, room.source.opens + 1)
            room.pass(45)
            let since = room.last.stoppedAt.map { $0.timeIntervalSince1970 - 1_000_000 } ?? -1
            check("only silence after a change of device is said, since the last sound", abs(since - last) < 0.2, "\(since), it was \(last)")
            room.source.use.isPlaying = false
            room.pass(5)
            check("when no app plays any more nothing is missing", room.last == SoundState(), "")
        }
        room { room in
            room.start()
            room.pass(30)
            // An app plays, and nothing arrives at all.
            room.source.deaf = [room.source.way ?? 0]
            let took = room.untilSound()
            check("a sound that stops while an app plays is opened another way", took < 5 && room.source.opens == 2, "\(took) s")
            room.source.deaf = [0, 1]
            room.pass(12)
            check("and said while no way works", room.last.stoppedAt != nil, "")
            room.source.deaf = []
            room.pass(12)
            check("until one does", room.last == SoundState(), "")
        }
        room { room in
            room.source.level = 0
            room.start()
            room.pass(25)
            check("a Mac that gives only silence is told apart from one that stopped", room.last == SoundState(trouble: .silent, isCall: true), "\(room.last)")
            let opens = room.source.opens
            room.pass(120)
            check("it is opened again now and then: it may be allowed by now", room.source.opens > opens, "")
            room.source.level = 0.1
            room.pass(1)
            check("and the first sound takes the line away", room.last == SoundState(), "")
            // Another keeper, for captions after a lock or for the next meeting, and only silence comes.
            func later(isCall: Bool) -> (states: [SoundState], opens: Int) {
                let next = Source()
                (next.level, next.use) = (0, SoundUse(isPlaying: true, isCall: isCall))
                let keeper = SoundKeeper(next, queue: .main, patience: .mac, hasTimer: false)
                var states: [SoundState] = []
                keeper.onState = { states.append($0) }
                var now = room.now
                SoundClock.now = { now }
                try? keeper.start()
                for step in 1...2_000 { now += 0.1; next.tick(); if step % 5 == 0 { keeper.look() } }
                let said = states
                keeper.stop()
                return (said, next.opens)
            }
            let call = later(isCall: true), web = later(isCall: false)
            check("a later meeting that gets only silence from its call still says so", call.states.last == SoundState(trouble: .silent, isCall: true), "\(call.states)")
            check("and is tried again every 40 seconds, without a call more rarely", call.opens >= 5 && web.opens <= 4, "\(call.opens) and \(web.opens) times open in 200 s")
            let silent = SoundState(trouble: .silent)
            let isAsked = CaptionsController.maySaySilent(silent)
            SoundKeeper.hasHeardMac.withLock { $0 = false }
            check("captions on their own ask to allow sound only when none was ever heard", !isAsked && CaptionsController.maySaySilent(silent), "")
        }
    }

    // MARK: The right speed

    /// One second and more of a tone in pieces as a device gives them. Returns 16 kHz.
    private static func through(_ speed: RightSpeed, real: Double, seconds: Double, from start: inout Double, tone: Double = 440, stamped: Bool = true) -> [Float] {
        var out: [Float] = []
        let count = 256, pieces = Int(seconds * real) / count
        for piece in 0..<pieces {
            let samples = (0..<count).map { Float(sin(2 * .pi * tone * Double(piece * count + $0) / real)) * 0.3 }
            out += samples.withUnsafeBytes { speed.take($0, at: stamped ? start : nil, frame: stamped ? start * real : nil) }
            start += Double(count) / real
        }
        return out
    }

    private static func pitch(_ samples: [Float]) -> Double {
        guard samples.count > 3_200 else { return 0 }
        let middle = samples[800..<(samples.count - 800)]
        let crossings = zip(middle, middle.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        return Double(crossings) / (Double(middle.count) / 16_000)
    }

    private static func speed(_ check: Check) {
        func make(_ rate: Double) -> RightSpeed { RightSpeed(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!)! }
        var time = 100.0
        let plain = through(make(48_000), real: 48_000, seconds: 2, from: &time)
        check("sound at the rate it names comes through as it is", abs(pitch(plain) - 440) < 5 && abs(Double(plain.count) / 16_000 - 2) < 0.15, "\(Int(pitch(plain))) Hz")
        var worst = ""
        for (named, real) in [(48_000.0, 24_000.0), (48_000, 16_000), (44_100, 48_000), (24_000, 48_000), (16_000, 44_100)] {
            let out = through(make(named), real: real, seconds: 2, from: &time)
            if abs(pitch(out) - 440) > 5 || abs(Double(out.count) / 16_000 - 2) > 0.3 { worst += " \(Int(named)) that is \(Int(real)): \(Int(pitch(out))) Hz, \(Double(out.count) / 16_000) s;" }
        }
        check("a rate that is not the one it names is found out before a sample goes through", worst.isEmpty, worst)
        // The headset goes to call quality in the middle, and nothing says so.
        let speed = make(48_000)
        let before = through(speed, real: 48_000, seconds: 1, from: &time), after = through(speed, real: 24_000, seconds: 1, from: &time)
        check("also when it changes in the middle", abs(pitch(before) - 440) < 8 && abs(pitch(after) - 440) < 8, "\(Int(pitch(before))) and \(Int(pitch(after))) Hz")
        let blind = through(make(48_000), real: 48_000, seconds: 1, from: &time, stamped: false)
        check("without times the named rate counts", abs(pitch(blind) - 440) < 8, "")
    }

    // MARK: The captions' clock

    private static func track(_ check: Check) {
        // A dictation leaves out everything up to now, which may be the middle of a frame of 20 ms.
        let left = CaptionSound()
        left.append([Float](repeating: 0.1, count: 1_365))
        left.forget(before: 10)
        left.append([Float](repeating: 0.1, count: 1_365))
        check("sound goes on after a dictation was left out", left.held > 0.08 && left.look.lastVoice != nil, "\(left.held) s")
        var now = Date(timeIntervalSince1970: 2_000_000)
        SoundClock.now = { now }
        defer { SoundClock.now = { Date() } }
        let track = CaptionTrack(began: now)
        track.begin()
        now += 3 * 3_600
        track.append([Float](repeating: 0.1, count: 1_600))
        check("three quiet hours before the first sound take no memory", track.sound.held < 2 && abs(track.sound.look.end - 3 * 3_600) < 0.2, "\(track.sound.held) s, ends at \(track.sound.look.end)")
        // Somebody talks, and then the sound stops: the line has to end.
        track.append([Float](repeating: 0.2, count: 1_600))
        now += 2
        track.passed()
        check("a sound that stops ends the line that was said", track.sound.look.end - (track.sound.look.lastVoice ?? 0) >= CaptionSound.pause, "")
        // A recording takes over: its clock begins at another time, and nothing comes twice.
        now += 0.6
        track.followMeeting(isOn: true)
        now += 1
        track.take([Float](repeating: 0, count: 8_000), end: 8_000, isHole: true)
        let before = track.sound.look.end
        track.take([Float](repeating: 0.1, count: 1_600), end: 9_600, isHole: false)
        let offset = track.offset ?? -1
        check("the clock of a meeting has its place on the one of the captions", abs(track.sound.look.end - 0.6 - offset) < 0.001 && track.sound.look.end > before, "\(offset)")
        track.take([Float](repeating: 0.1, count: 1_600), end: 11_200, isHole: false)
        check("and keeps it", track.offset == offset && abs(track.sound.look.end - 0.7 - offset) < 0.001, "")
    }

    // MARK: Five meetings in a day

    /// Something that plays without a pause and counts its samples: whatever
    /// is not taken when it plays is gone, like a sentence in a call.
    final class World: @unchecked Sendable {
        private let lock = NSLock()
        private var open: [ObjectIdentifier: Player] = [:]
        private var timer: DispatchSourceTimer?
        private let began = Date()
        private var played = 0
        /// The most that listened at one time.
        private(set) var most = 0
        private(set) var opens = 0

        final class Player: SoundSource {
            let world: World
            let isMac: Bool
            var onSamples: (([Float]) -> Void)?
            var onNotice: (() -> Void)?
            init(_ world: World, isMac: Bool) { (self.world, self.isMac) = (world, isMac) }
            func open(_ way: Int) throws { world.set(self, true) }
            func close() { world.set(self, false) }
        }

        /// Every sample is a number that says when it was played.
        static func value(_ place: Int) -> Float { Float(place + 1) / 2_000_000 }
        static func place(_ value: Float) -> Int { Int((Double(value) * 2_000_000).rounded()) - 1 }

        func start() {
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "app.sotto.test.world"))
            timer.schedule(deadline: .now(), repeating: 0.05)
            timer.setEventHandler { [weak self] in self?.play() }
            timer.resume()
            self.timer = timer
        }
        func stop() { timer?.cancel() }

        private func play() {
            lock.lock()
            defer { lock.unlock() }
            let end = Int(Date().timeIntervalSince(began) * 16_000)
            guard end > played else { return }
            let samples = (played..<end).map(Self.value)
            played = end
            for player in open.values { player.onSamples?(player.isMac ? samples : [Float](repeating: 0, count: samples.count)) }
        }

        fileprivate func set(_ player: Player, _ isOpen: Bool) {
            lock.lock()
            defer { lock.unlock() }
            open[ObjectIdentifier(player)] = isOpen ? player : nil
            if isOpen, player.isMac { opens += 1 }
            most = max(most, open.values.filter(\.isMac).count)
        }

        var sources: MeetingCapture.Sources {
            .init(
                microphone: { SoundKeeper(Player(self, isMac: false), queue: .main, patience: .microphone) },
                mac: { SoundKeeper(Player(self, isMac: true), queue: DispatchQueue(label: "app.sotto.test.mac"), patience: .mac) })
        }
        /// So many microphones or taps are open.
        var count: Int { lock.withLock { open.count } }
    }

    /// Hears one word in every half second, named after when it was played.
    static func hear(_ samples: [Float]) -> CaptionHearer.Heard {
        var words: [CaptionWord] = []
        let length = 8_000
        guard let index = samples.firstIndex(where: { $0 != 0 }) else { return .init() }
        let first = World.place(samples[index]) - index
        for number in max(0, first / length)...max(0, (first + samples.count) / length) {
            let start = number * length + 800 - first, end = start + 6_400
            guard start >= 0, end <= samples.count, samples[start] != 0, samples[end - 1] != 0 else { continue }
            words.append(CaptionWord(text: "w\(number)", start: Double(start) / 16_000, end: Double(end) / 16_000))
        }
        return .init(words: words)
    }

    static func until(_ seconds: Double = 5, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    private static func day(_ model: AppModel, _ check: Check) async {
        let meetings = model.meetings, store = model.store, settings = model.settings
        let world = World()
        let captions = CaptionsController(store: store, settings: settings, meetings: meetings, transcriber: model.transcriber, sources: world.sources) { true }
        let (had, speech, sounds, quietStart) = (meetings.captions, model.models.speech, settings.playSounds, settings[.captionsExplained])
        (meetings.captions, meetings.sources, model.models.speech, settings.playSounds) = (captions, world.sources, .ready, false)
        settings[.captionsExplained] = true
        defer {
            (meetings.captions, meetings.sources, model.models.speech, settings.playSounds) = (had, nil, speech, sounds)
            settings[.captionsExplained] = quietStart
        }
        captions.hear = { hear($0) }
        let notes = store.quickNotes().count
        world.start()
        captions.startAlone()
        func words() -> [Int] { captions.rows.flatMap(\.line.words).compactMap { Int($0.text.dropFirst()) } }
        await until { words().count >= 3 }
        var inMeetings = 0
        for round in 0..<5 {
            meetings.start()
            guard let id = meetings.activeID else { return check("a meeting begins", false, meetings.startProblem ?? "") }
            if captions.kind == .meeting(id) { inMeetings += 1 }
            if round == 1 {
                // A dictation in between.
                captions.dictation(.began(Date()))
                try? await Task.sleep(nanoseconds: 500_000_000)
                captions.dictation(.dictated)
            }
            let count = words().count
            await until { words().count >= count + 3 }
            meetings.stop()
            check("after meeting \(round + 1) the captions go on by themselves", captions.isListeningAlone && captions.isWanted, "")
            let after = words().count
            await until { words().count >= after + 2 }
        }
        let side = captions.hearer?.sides.first { $0.track == .system }?.sound.cut(from: 0).samples ?? []
        let places = side.filter { $0 != 0 }.map(World.place)
        let jumps = zip(places, places.dropFirst()).filter { $1 != $0 + 1 }
        check("from captions to five meetings and back not one sample is lost or doubled", places.count > 16_000 * 10 && jumps.isEmpty, "\(places.count) samples, \(jumps.count) jumps, \(jumps.prefix(3))")
        let said = words()
        check("and every word stands there once", said.count > 15 && zip(said, said.dropFirst()).allSatisfy { $1 == $0 + 1 }, "\(said)")
        check("each meeting had them", inMeetings == 5, "\(inMeetings)")
        check("one tap listened the whole day, never two", world.most == 1 && world.opens == 1, "\(world.opens) opened, \(world.most) at once")
        check("nobody asked for a note, and there is none", store.quickNotes().count == notes && captions.hasUnkept, "")

        // Lock, sleep and wake, in the order macOS says them.
        captions.pause(for: .asleep)
        captions.pause(for: .locked)
        await until { world.count == 0 }
        check("locked and asleep, nothing is open", world.count == 0 && !captions.isListening && captions.isPaused, "\(world.count) open")
        await until { captions.hearer?.sides.allSatisfy { $0.sound.held == 0 } == true }
        check("no sound is left once it stops", captions.hearer?.sides.allSatisfy { $0.sound.held == 0 } == true, "")
        let rest = words()
        captions.isBack(from: .asleep)
        check("awake but still locked they rest", captions.isPaused && world.count == 0, "")
        try? await Task.sleep(nanoseconds: 700_000_000)
        captions.isBack(from: .locked)
        check("unlocked, they go on without a press", captions.isListeningAlone && !captions.isPaused, "")
        await until { words().count >= rest.count + 2 }
        let all = words()
        check("in the same window, below the same words", all.starts(with: rest) && all.count > rest.count && Set(all).count == all.count, "\(rest.count), then \(all.count) words")
        // Locked while a meeting runs, which ends before anybody is back.
        meetings.start()
        captions.pause(for: .locked)
        check("a lock does not end a meeting's captions", captions.isListening && meetings.isRecording, "")
        meetings.stop()
        check("a meeting that ends behind the lock leaves them resting", captions.isPaused, "")
        captions.isBack(from: .locked)
        check("and they go on after it", captions.isListeningAlone, "")
        // The displays go dark without a lock, as macOS says it.
        let attendance = Attendance(model.controller, captions), mac = NSWorkspace.shared.notificationCenter
        mac.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        await until { world.count == 0 }
        check("with all displays asleep captions rest and nothing is open", captions.isPaused && world.count == 0, "\(world.count) open")
        mac.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        await until { captions.isListeningAlone }
        check("and go on when they wake", captions.isListeningAlone, "")
        meetings.start()
        mac.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        await until(0.3) { false }
        check("a meeting and its captions go on behind dark displays", meetings.isRecording && captions.isListening && world.count == 2, "\(world.count) open")
        meetings.stop()
        check("captions rest when it ends there", captions.isPaused, "")
        mac.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        await until { captions.isListeningAlone }
        withExtendedLifetime(attendance) {}
        // Captions for meetings switched off: they rest during one.
        settings.setOn(.captions, false)
        meetings.start()
        let rested = !captions.isListening && captions.isOffInMeeting && meetings.isRecording
        meetings.stop()
        check("with captions for meetings switched off they rest during one and go on after it", rested && captions.isListeningAlone, "")
        settings.setOn(.captions, true)
        captions.stopAlone()
        meetings.start()
        meetings.stop()
        check("stopped by the owner they stay stopped, with the words still there", !captions.isListening && captions.kind == .alone && captions.hasUnkept && !captions.isPaused, "")
        captions.isBack(from: .locked)
        check("also after a lock", !captions.isListening, "")
        captions.close()
        world.stop()
        await until(30) { !meetings.isBusy }
        store.meetings.forEach { store.deleteMeeting($0.id) }
    }
}
