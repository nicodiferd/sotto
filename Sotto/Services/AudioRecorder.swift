import AVFoundation
import os

/// What a dictation records from. The self test has one that needs no sound.
protocol DictationMicrophone: AnyObject {
    var access: AVAuthorizationStatus { get }
    /// False when the microphone chosen in Settings was not found.
    var usedChosenMicrophone: Bool { get }
    /// Called on the main queue for every buffer.
    var onLevel: ((MicSound) -> Void)? { get set }
    func start(writer: AudioJournalWriter?, microphone: String) throws
    /// Returns every sample.
    @discardableResult func stop() -> [Float]
    /// Every sample until now, while recording.
    func soFar() -> [Float]
    /// All of the last recording is on the disk too.
    var isWhole: Bool { get }
}

extension DictationMicrophone {
    func soFar() -> [Float] { [] }
    var isWhole: Bool { true }
}

/// Captures the microphone as 16 kHz mono and streams it into the encrypted
/// journal about once per second. The engine only exists while recording.
///
/// A microphone that is unplugged or switched in the middle stops the engine.
/// With `followsChanges` the recorder opens the next one and goes on into the
/// same recording, so what was said before stays. It says that another one took
/// over only when that one delivers, never opens one again that failed while
/// there is another, and when none is left it says so and keeps trying.
class AudioRecorder: DictationMicrophone, MicrophoneReporting {
    var access: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }

    private var engine: AVAudioEngine?
    private var writer: AudioJournalWriter?
    private let queue = DispatchQueue(label: "app.sotto.audio")
    private var all: [Float] = []
    private var pending: [Float] = []
    private(set) var isWhole = true

    var onLevel: ((MicSound) -> Void)?
    var onChange: ((MicrophoneChange) -> Void)?
    var followsChanges = false
    var nextMicrophone: (inout Set<String>) -> String? = { _ in "" }
    private(set) var microphoneName: String?

    private let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(AudioJournal.sampleRate), channels: 1,
        interleaved: false)!

    /// Between `start` and `stop`, also while a microphone is being replaced.
    private(set) var isRunning = false

    /// False when the microphone chosen in Settings was not found and the
    /// system default was used instead.
    private(set) var usedChosenMicrophone = true

    private var observer: NSObjectProtocol?
    private var watchdog: Timer?

    /// When the microphone that is open delivered. Written where the sound
    /// arrives, so that a busy main thread never looks like a dead microphone.
    private struct Life {
        /// Counts the openings: a last buffer of the one before says nothing about this one.
        var number = 0
        var openedAt = Date()
        var lastAt: Date?
    }
    private let life = OSAllocatedUnfairLock(initialState: Life())
    var lastSampleAt: Date? { life.withLock { $0.lastAt } }

    // Main queue only.
    /// The uid of the one that is open, never empty when macOS knows it.
    private var current = ""
    /// The one that is open has delivered.
    private var hasArrived = false
    /// The name the pill was told last.
    private var saidName: String?
    /// It was said that the microphone is lost, and that there is no other.
    private var saidLost = false, saidGone = false
    /// Those that delivered nothing in this recording.
    private var failed: Set<String> = []
    private var tries: [String: Int] = [:]
    /// When the last one left is opened again, and how long to wait the time after.
    private var again = (at: Date.distantPast, wait: 0.0)

    /// A microphone that has delivered and then delivers nothing for this long is dead.
    static let silenceLimit = 1.5
    /// How long one may take to begin: a Bluetooth headset has to change to its call mode first.
    static let firstWait = 5.0
    /// How often one may fail to open, or change before it delivers, until it counts as failed.
    private static let triesEach = 4

    /// Without a `writer` the audio only stays in memory.
    /// `microphone` is a device uid from `AudioDevices`; empty means the system default.
    func start(writer: AudioJournalWriter?, microphone: String = "") throws {
        self.writer = writer
        queue.sync {
            all.removeAll(keepingCapacity: true)
            pending.removeAll(keepingCapacity: true)
        }
        (failed, tries, saidLost, saidGone) = ([], [:], false, false)
        again = (.distantPast, Self.firstWait)
        do {
            try use(microphone)
        } catch {
            self.writer = nil
            throw error
        }
        isRunning = true
        saidName = microphoneName
        guard followsChanges else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.look() }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func use(_ microphone: String) throws {
        current = actual(microphone)
        hasArrived = false
        life.withLock { $0 = Life(number: $0.number + 1) }
        try open(microphone)
        // Opening one can take a while by itself.
        life.withLock { $0.openedAt = Date() }
    }

    /// The uid behind a choice: an empty one, or one that is not connected, is the system default.
    func actual(_ microphone: String) -> String { Microphones.actual(microphone) }

    /// Opens the microphone and starts taking sound from it. Overridden by
    /// the self test, which has no microphone.
    func open(_ microphone: String) throws {
        let engine = AVAudioEngine()
        usedChosenMicrophone = AudioDevices.select(uid: microphone, on: engine)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
            let converter = AVAudioConverter(from: format, to: target)
        else {
            throw SottoError.noInputDevice
        }

        let number = life.withLock { $0.number }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.handle(buffer, converter, from: number)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
        microphoneName = Microphones.name(uid: usedChosenMicrophone ? microphone : "")
        guard followsChanges else { return }
        // Plugging in a headset stops the engine. The block runs on the main
        // queue, but the engine's own queue waits for it: see `HeldAWhile`.
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in self?.microphoneChanged() }
    }

    /// Lets go of the microphone. What was recorded stays.
    func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        HeldAWhile.hold(engine)
    }

    /// The microphone changed or went away: go on with the next one.
    func microphoneChanged() {
        guard isRunning, followsChanges else { return }
        let hadSound = lastSampleAt != nil
        close()
        // A headset that changes to its call mode does this before it delivers. Nothing was lost yet.
        if hadSound { sayLost() } else { failedOnce() }
        goOn(Date())
    }

    /// Twice a second: is the microphone still delivering, and if not, is there another one?
    func look(_ now: Date = Date()) {
        guard isRunning, followsChanges else { return }
        guard isOpen else { return goOn(now) }
        let (opened, last) = life.withLock { ($0.openedAt, $0.lastAt) }
        guard now.timeIntervalSince(last ?? opened) > (last == nil ? Self.firstWait : Self.silenceLimit) else { return }
        failed.insert(current)
        if nextMicrophone(&failed) != nil {
            close()
            sayLost()
            goOn(now)
        } else {
            // It stays open: a slow one may still begin.
            sayGone(now)
            guard now >= again.at else { return }
            close()
            tryAgain(now)
        }
    }

    /// Opens the next microphone that has not failed.
    private func goOn(_ now: Date) {
        for _ in 0..<8 {
            guard let next = nextMicrophone(&failed) else { break }
            do { return try use(next) } catch {
                failedOnce()
                // A headset that is being switched needs a moment.
                guard failed.contains(current) else { return }
            }
        }
        sayGone(now)
        if now >= again.at { tryAgain(now) }
    }

    /// There is only what failed before: once more, each time after a longer wait.
    private func tryAgain(_ now: Date) {
        again = (now.addingTimeInterval(again.wait * 2), min(again.wait * 2, 40))
        try? use(current)
    }

    private func failedOnce() {
        tries[current, default: 0] += 1
        if tries[current, default: 0] >= Self.triesEach { failed.insert(current) }
    }

    private func sayLost() {
        guard !saidLost else { return }
        saidLost = true
        onChange?(.lost)
    }

    private func sayGone(_ now: Date) {
        guard !saidGone else { return }
        (saidLost, saidGone) = (true, true)
        again = (now.addingTimeInterval(Self.firstWait), Self.firstWait)
        onChange?(.gone)
    }

    /// The first samples of the microphone that is open. Only now is it true that it took over.
    private func arrived() {
        guard isRunning, !hasArrived else { return }
        hasArrived = true
        tries = [:]
        failed.remove(current)
        guard saidLost || saidName != microphoneName else { return }
        (saidLost, saidGone, saidName) = (false, false, microphoneName)
        onChange?(.switched(to: microphoneName))
    }

    /// A microphone is open right now.
    var isOpen: Bool { engine != nil }

    private func handle(_ buffer: AVAudioPCMBuffer, _ converter: AVAudioConverter, from number: Int) {
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }

        var consumed = false
        var conversionError: NSError?
        converter.convert(to: output, error: &conversionError) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        guard conversionError == nil, let channel = output.floatChannelData, output.frameLength > 0 else { return }
        take(Array(UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength))), from: number)
    }

    /// Sound at 16 kHz. `number` says which opening it comes from; nil is the present one.
    func take(_ samples: [Float], from number: Int? = nil) {
        guard !samples.isEmpty else { return }
        let sound = MicSound(samples)
        let mine = life.withLock { life -> Int? in
            guard number == nil || number == life.number else { return nil }
            life.lastAt = sound.at
            return life.number
        }

        queue.async { [weak self] in
            guard let self else { return }
            self.all.append(contentsOf: samples)
            self.pending.append(contentsOf: samples)
            if self.pending.count >= AudioJournal.sampleRate {
                self.writePending()
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, let mine, mine == self.life.withLock({ $0.number }) else { return }
            self.arrived()
            self.onLevel?(sound)
        }
    }

    func soFar() -> [Float] { queue.sync { all } }

    func soFar(from first: Int) -> (part: [Float], count: Int) {
        queue.sync { (Array(all[min(max(first, 0), all.count)...]), all.count) }
    }

    /// What cannot be written now, on a full disk, is tried again with the next second.
    private func writePending() {
        guard !pending.isEmpty else { return }
        do {
            try writer?.append(pending)
            pending.removeAll(keepingCapacity: true)
        } catch {}
    }

    /// Stops the microphone, flushes the last partial chunk and returns every
    /// sample, also when the microphone is gone at that moment.
    @discardableResult
    func stop() -> [Float] {
        guard isRunning else { return [] }
        isRunning = false
        watchdog?.invalidate()
        watchdog = nil
        close()

        var samples: [Float] = []
        queue.sync {
            writePending()
            isWhole = pending.isEmpty
            pending.removeAll()
            writer?.close()
            writer = nil
            samples = all
            all = []
        }
        return samples
    }
}
