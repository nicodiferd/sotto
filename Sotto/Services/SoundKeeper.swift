import Foundation
import os

/// Something that delivers sound: a microphone, or what the Mac plays. The
/// self test has some of its own that fail, change and go quiet when told.
protocol SoundSource: AnyObject {
    /// 16 kHz mono, on any queue.
    var onSamples: (([Float]) -> Void)? { get set }
    /// macOS says that something about it changed: a look now is worth it.
    var onNotice: (() -> Void)? { get set }
    /// Opens it. The ways are tried in turn when one does not deliver.
    func open(_ way: Int) throws
    func close()
    /// It opened and delivered nothing, or did not open: the next opening may take another device.
    func gaveNothing(wasOpen: Bool)
    /// The device, its rate or its format is not the one it was opened with.
    var isStale: Bool { get }
    /// It stays open as it is, whatever changed.
    func accept()
    /// Who uses the sound of this Mac right now. Only asked while nothing is heard.
    var use: SoundUse { get }
}

extension SoundSource {
    func gaveNothing(wasOpen: Bool) {}
    func accept() {}
    var isStale: Bool { false }
    var use: SoundUse { SoundUse() }
}

struct SoundUse: Equatable {
    /// Another app plays to a device: then sound has to arrive.
    var isPlaying = true
    /// Another app listens to a microphone: there is a call.
    var isCall = false
}

/// What is known about a sound, as far as macOS tells.
struct SoundState: Equatable {
    enum Trouble: Equatable {
        case none
        /// An app plays, and nothing but exact silence ever came: macOS may not let Sotto listen.
        case silent
        /// It was heard or should be, and does not come since then. Sotto keeps trying.
        case stopped(since: Date)
    }
    var trouble = Trouble.none
    var isCall = false

    var stoppedAt: Date? { if case .stopped(let since) = trouble { return since } else { return nil } }
}

/// The time by which sound is placed. A self test pushes its own on.
enum SoundClock {
    nonisolated(unsafe) static var now: () -> Date = { Date() }
}

/// Keeps one sound coming: opens it, looks at it twice a second, and opens it
/// again when it fails, changes or stops, until it is stopped. Who takes the
/// sound can change while it runs, without a sample lost or given twice.
///
/// Quiet is no fault. A microphone delivers all the time, but the sound of the
/// Mac may rest while no app plays, and an app can play silence. So it counts
/// as stopped when it cannot be opened, when nothing arrives although an app
/// plays, and when only silence arrives after it had to be opened again.
final class SoundKeeper {
    struct Patience {
        /// How long it may take to begin, and to pause between two pieces.
        var first: TimeInterval
        var pause: TimeInterval
        /// There is another way to open it, tried when the first gives nothing even if nobody plays.
        var ways = 1
        /// After this much exact silence from an app that plays it is opened again, just in case. Nil: silence is never a sign.
        var silence: TimeInterval?
        /// How often it may say within three seconds that it changed. A microphone always stops with it.
        var changes = Int.max

        /// A headset has to change to its call mode first.
        static let microphone = Patience(first: 5, pause: 1.5)
        static let mac = Patience(first: 2, pause: 2, ways: 2, silence: 20, changes: 3)
    }

    /// Trouble that is over sooner is not worth a line on the screen.
    static let says: TimeInterval = 3
    /// Once a second this often, then slower.
    static let quickTries = 10
    static let slowest: TimeInterval = 10

    private let source: SoundSource
    private let queue: DispatchQueue
    private let patience: Patience
    private var timer: DispatchSourceTimer?

    /// On the main queue, when it is different from before.
    var onState: ((SoundState) -> Void)? {
        didSet { let state = said.withLock { $0 }; onState?(state) }
    }
    /// Sound of the Mac was heard since Sotto was opened: macOS lets it listen, and silence is only silence.
    static let hasHeardMac = OSAllocatedUnfairLock(initialState: false)
    private let said = OSAllocatedUnfairLock(initialState: SoundState())

    private let hand = NSLock()
    private var taker: SoundTaker?

    /// Written where the sound arrives, so that a busy queue never looks like a dead device.
    private struct Life {
        /// Counts the openings: a last piece of the one before says nothing about this one.
        var number = 0
        var lastAt: Date?
        /// The same over all openings.
        var everAt: Date?
        /// The last that was not exact silence, over all openings.
        var soundAt: Date?
    }
    private let life = OSAllocatedUnfairLock(initialState: Life())

    // Its queue only.
    private var isRunning = false
    private var isOpen = false
    private var way = 0
    private var openedAt = Date.distantPast
    private var tries = 0
    /// How often it was found changed right after it was opened.
    private var changes = 0
    private var nextTry = Date.distantPast
    /// When it was found out that it does not come, and since when.
    private var trouble: (found: Date, since: Date)?
    private var startedAt = Date.distantPast
    /// It was opened again after a change or a failure: only sound proves that it works.
    private var doubted: Date?
    private var silenceWait: TimeInterval = 0
    private var use = SoundUse(isPlaying: false)
    private var usedSince: Date?
    private var askedAt = Date.distantPast
    private var lookedAt = Date.distantPast
    private var hasSlept = false

    /// Without its timer the self test looks itself, on a clock of its own.
    private let hasTimer: Bool

    init(_ source: SoundSource, queue: DispatchQueue, patience: Patience, hasTimer: Bool = true) {
        (self.source, self.queue, self.patience, self.hasTimer) = (source, queue, patience, hasTimer)
        source.onNotice = { [weak self] in
            // Not inside the notice: what sent it may wait for it.
            queue.async { self?.noticed() }
        }
    }

    private func sync<T>(_ act: () throws -> T) rethrows -> T { queue === DispatchQueue.main ? try act() : try queue.sync(execute: act) }

    // MARK: Who takes it

    /// From here on `next` gets the sound. `before` runs while nothing is delivered: what is under way ends there.
    func give(to next: SoundTaker?, before: () -> Void = {}) {
        hand.lock()
        defer { hand.unlock() }
        before()
        taker = next
    }

    private func take(_ samples: [Float], from number: Int) {
        guard !samples.isEmpty else { return }
        let now = SoundClock.now(), isSound = samples.contains { $0 != 0 }
        let isPresent = life.withLock { life -> Bool in
            guard number == life.number else { return false }
            (life.lastAt, life.everAt) = (now, now)
            if isSound { life.soundAt = now }
            return true
        }
        guard isPresent else { return }
        if isSound, patience.silence != nil { Self.hasHeardMac.withLock { $0 = true } }
        hand.lock()
        defer { hand.unlock() }
        taker?.append(samples)
    }

    // MARK: Running

    /// Throws only when the first try has to work.
    func start(mustWork: Bool = false) throws {
        try sync {
            guard !isRunning else { return }
            let now = SoundClock.now()
            (isRunning, startedAt, lookedAt, way, tries, nextTry, trouble, doubted) = (true, now, now, 0, 0, .distantPast, nil, nil)
            silenceWait = patience.silence ?? 0
            do { try open(now) } catch {
                if mustWork {
                    isRunning = false
                    throw error
                }
                failed(now)
            }
        }
        guard hasTimer else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.look(SoundClock.now()) }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
        sync {
            isRunning = false
            shut()
            say(SoundState())
        }
        give(to: nil)
    }

    /// After sleep, or when a device came: whatever it waited for is tried at once.
    func lookAgain() { queue.async { [weak self] in self?.noticed() } }

    private func noticed() {
        (tries, nextTry) = (0, .distantPast)
        look(SoundClock.now())
    }

    /// For the self test, from outside of its queue.
    func look() { sync { look(SoundClock.now()) } }

    /// Twice a second, and when macOS says that something changed. On its queue.
    private func look(_ now: Date) {
        guard isRunning else { return }
        // Nobody looks while the Mac sleeps.
        hasSlept = now.timeIntervalSince(lookedAt) > 5
        lookedAt = now
        if !isOpen {
            if now >= nextTry { openAgain(now) }
        } else if source.isStale {
            changes = now.timeIntervalSince(openedAt) > 3 ? 1 : changes + 1
            if changes > patience.changes {
                // It never says the same twice: opening it for ever would leave nothing but holes.
                source.accept()
                judge(now)
            } else {
                tries = 0
                openAgain(now, from: now)
            }
        } else {
            judge(now)
        }
        let (last, sound) = life.withLock { ($0.lastAt, $0.soundAt) }
        // Time goes on for whoever keeps a clock by the sound.
        if now.timeIntervalSince(last ?? startedAt) > 1 {
            hand.lock()
            taker?.passed()
            hand.unlock()
        }
        say(state(now, sound))
    }

    private func judge(_ now: Date) {
        let (last, sound) = life.withLock { ($0.lastAt, $0.soundAt) }
        let isLate = now.timeIntervalSince(last ?? openedAt) > (last == nil ? patience.first : patience.pause)
        if patience.silence == nil {
            use = SoundUse()
            usedSince = .distantPast
        } else if now.timeIntervalSince(sound ?? .distantPast) > 2 {
            ask(now, playedUntil: sound)
        } else {
            (usedSince, askedAt) = (nil, .distantPast)
        }
        let playing = usedSince.map { now.timeIntervalSince($0) }
        if isLate {
            // An app that only just began to play: the sound may be on its way.
            if let playing, playing > patience.pause { return stalled(now) }
            if last == nil, way + 1 < patience.ways {
                way += 1
                return openAgain(now)
            }
            // It is open, and nobody plays any more: there is nothing to miss.
            if playing == nil { trouble = nil }
        } else if last != nil {
            tries = 0
            trouble = nil
        }
        // Exact silence from an app that plays: a muted call, or a device that has gone deaf. Opening it again costs nothing then.
        if !isLate, last != nil, let usedSince, silenceWait > 0 {
            let from = max(sound ?? startedAt, openedAt, usedSince)
            if now.timeIntervalSince(from) >= silenceWait {
                silenceWait = min(silenceWait * 2, sound == nil && (use.isCall || !Self.hasHeardMac.withLock { $0 }) ? 40 : 320)
                way = (way + 1) % patience.ways
                let doubt = doubted
                openAgain(now)
                doubted = doubt
            }
        }
        if let sound, let since = doubted, sound > since { doubted = nil }
        if let sound, now.timeIntervalSince(sound) < 1 { silenceWait = patience.silence ?? 0 }
    }

    /// An app that plays now, right after there was sound, has played all along.
    private func ask(_ now: Date, playedUntil sound: Date? = nil) {
        guard now.timeIntervalSince(askedAt) >= 2 else { return }
        let isFirst = askedAt == .distantPast
        askedAt = now
        use = source.use
        if !use.isPlaying { usedSince = nil } else if usedSince == nil { usedSince = isFirst ? sound ?? now : now }
    }

    private func state(_ now: Date, _ sound: Date?) -> SoundState {
        var state = SoundState(isCall: use.isCall)
        if let trouble {
            // Asked here too, for a sound that cannot even be opened.
            if patience.silence != nil { ask(now) }
            if now.timeIntervalSince(trouble.found) >= Self.says { state.trouble = .stopped(since: trouble.since) }
        } else if let silence = patience.silence, let usedSince {
            if let sound, let doubted, sound < doubted {
                if now.timeIntervalSince(max(doubted, usedSince)) >= silence * 1.5 { state.trouble = .stopped(since: sound) }
            } else if sound == nil, now.timeIntervalSince(max(startedAt, usedSince)) >= silence {
                state.trouble = .silent
            }
        }
        // Who uses the sound only matters next to trouble.
        if state.trouble == .none { state.isCall = false }
        return state
    }

    private func say(_ state: SoundState) {
        let isNew = said.withLock { old -> Bool in
            defer { old = state }
            return old != state
        }
        guard isNew else { return }
        if queue === DispatchQueue.main { onState?(state) } else { DispatchQueue.main.async { [weak self] in self?.onState?(state) } }
    }

    // MARK: Opening

    private func open(_ now: Date) throws {
        let number = life.withLock { life -> Int in
            life.number += 1
            life.lastAt = nil
            return life.number
        }
        source.onSamples = { [weak self] in self?.take($0, from: number) }
        try source.open(way)
        isOpen = true
        // Opening one can take a while by itself.
        openedAt = SoundClock.now()
    }

    private func shut() {
        guard isOpen else { return }
        isOpen = false
        source.close()
    }

    private func openAgain(_ now: Date, from changed: Date? = nil) {
        shut()
        if doubted == nil || changed != nil { doubted = now }
        do { try open(now) } catch { failed(now) }
    }

    private func stalled(_ now: Date) {
        found(now)
        shut()
        // After sleep the device is not to blame.
        if !hasSlept { source.gaveNothing(wasOpen: true) }
        way = (way + 1) % patience.ways
        // At once the first time, then with the same patience as one that does not open.
        nextTry = tries == 0 ? now : now.addingTimeInterval(wait)
        tries += 1
        if now >= nextTry { openAgain(now) }
    }

    private func failed(_ now: Date) {
        isOpen = false
        found(now)
        source.gaveNothing(wasOpen: false)
        way = (way + 1) % patience.ways
        tries += 1
        nextTry = now.addingTimeInterval(wait)
    }

    private var wait: TimeInterval { tries <= Self.quickTries ? 1 : min(Self.slowest, pow(2, Double(tries - Self.quickTries))) }

    private func found(_ now: Date) {
        if trouble == nil { trouble = (now, life.withLock { $0.everAt } ?? startedAt) }
    }
}
