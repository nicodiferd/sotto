import AppKit
import AVFoundation

/// Whoever takes the sound of one side: a meeting that records it, or
/// captions that only keep a moment of it in memory.
protocol SoundTaker: AnyObject {
    /// 16 kHz mono samples that were just captured. Called on any queue.
    func append(_ samples: [Float])
    /// Nothing was captured for a while, and time went on.
    func passed()
    func finish()
}

/// One side of a meeting: the audio is flushed to its encrypted journal about
/// once a second, and cut into stretches of speech for transcription.
final class MeetingTrack: SoundTaker {
    let track: MeetingSegment.Track

    /// A stretch of speech is ready to transcribe. Called on the track's queue.
    var onChunk: ((SpeechSegmenter.Chunk) -> Void)?
    /// Loudness from 0 to 1, about ten times a second. Called on the main queue.
    var onLevel: ((Float) -> Void)?
    /// A copy for the captions: the samples, how many there are with them, and
    /// whether they only fill a hole. Set before the capture starts, called on
    /// the track's queue: it only puts them aside.
    var onSound: ((_ samples: [Float], _ end: Int, _ isHole: Bool) -> Void)?

    private let queue: DispatchQueue
    private let writer: AudioJournalWriter
    private let started: Date
    private var segmenter: SpeechSegmenter
    private var pending: [Float] = []
    private var written = 0
    private var peak: Float = 0
    private var lastLevel = Date.distantPast
    private var closed = false

    init(track: MeetingSegment.Track, writer: AudioJournalWriter, started: Date, cutting: SpeechSegmenter.Cutting = .long) {
        segmenter = SpeechSegmenter(cutting)
        self.track = track
        self.writer = writer
        self.started = started
        queue = DispatchQueue(label: "app.sotto.meeting.\(track.rawValue)")
    }

    /// Takes 16 kHz mono samples that were just captured.
    func append(_ samples: [Float]) {
        let now = SoundClock.now()
        queue.async { [self] in
            guard !closed, !samples.isEmpty else { return }
            // A device change leaves a hole. Fill it with silence so both
            // sides of the call stay on the same clock.
            fill(to: now, less: samples.count, over: AudioJournal.sampleRate / 2)
            consume(samples)

            var loudest: Float = 0
            for sample in samples { loudest = max(loudest, abs(sample)) }
            peak = max(peak, loudest)
            if now.timeIntervalSince(lastLevel) >= 0.1 {
                lastLevel = now
                let decibels = 20 * log10(max(peak, 0.000_01))
                let level = max(0, min(1, (decibels + 50) / 50))
                peak = 0
                DispatchQueue.main.async { [weak self] in self?.onLevel?(level) }
            }
        }
    }

    /// So that a hole is there while it lasts: the last words before it are cut
    /// and transcribed, and whoever follows the recording is not held up.
    func passed() {
        let now = SoundClock.now()
        queue.async { [self] in
            // Half a second stays open for sound that is on its way.
            if !closed { fill(to: now, less: AudioJournal.sampleRate / 2, over: AudioJournal.sampleRate / 2) }
        }
    }

    private func fill(to now: Date, less: Int, over: Int) {
        let gap = Int(now.timeIntervalSince(started) * Double(AudioJournal.sampleRate)) - less - written
        if gap > over { consume([Float](repeating: 0, count: min(gap, AudioJournal.sampleRate * 600)), isHole: true) }
    }

    private func consume(_ samples: [Float], isHole: Bool = false) {
        written += samples.count
        pending.append(contentsOf: samples)
        if pending.count >= AudioJournal.sampleRate {
            try? writer.append(pending)
            pending.removeAll(keepingCapacity: true)
        }
        for chunk in segmenter.feed(samples) { onChunk?(chunk) }
        onSound?(samples, written, isHole)
    }

    /// Flushes the last second and the stretch of speech in progress.
    func finish() {
        queue.sync {
            guard !closed else { return }
            closed = true
            if !pending.isEmpty { try? writer.append(pending) }
            pending = []
            writer.close()
            if let chunk = segmenter.flush() { onChunk?(chunk) }
        }
    }
}

/// What listens to the Mac and the microphone, until it is stopped.
protocol SoundCapture: AnyObject {
    func start() throws
    func stop()
    /// Lets go of what listens to the Mac, which runs on and gives its sound to
    /// whoever had it. For the next capture.
    func release() -> SoundKeeper?
}

extension SoundCapture {
    func release() -> SoundKeeper? { nil }
}

/// Captures both sides of a call: the microphone, and what the Mac is playing.
final class MeetingCapture: SoundCapture {
    /// The self test has sources without a sound.
    struct Sources {
        var microphone: () -> SoundKeeper
        var mac: () -> SoundKeeper

        static func real(_ settings: AppSettings) -> Sources {
            Sources(microphone: { CallMicrophone.keeper(settings) }, mac: { SystemAudioTap.keeper() })
        }
    }

    /// Nil when only the sound of the Mac is wanted.
    private let mic: SoundTaker?
    private let system: SoundTaker
    private let microphone: SoundKeeper?
    /// The sound of the Mac. One that runs already comes from the capture before.
    private var mac: SoundKeeper?
    private let isTakenOver: Bool
    private let previous: SoundTaker?
    private var wake: NSObjectProtocol?

    var onMicrophone: ((SoundState) -> Void)? { didSet { microphone?.onState = onMicrophone } }
    var onMac: ((SoundState) -> Void)? { didSet { mac?.onState = onMac } }

    /// `running` listens to the Mac already, and gives its sound to `previous`.
    init(mic: SoundTaker?, system: SoundTaker, sources: Sources, running: SoundKeeper? = nil, previous: SoundTaker? = nil) {
        (self.mic, self.system, self.previous) = (mic, system, previous)
        microphone = mic == nil ? nil : sources.microphone()
        mac = running ?? sources.mac()
        isTakenOver = running != nil
    }

    /// Throws only when the microphone has to work and does not. A sound of
    /// the Mac that was taken over then goes on to whoever had it.
    func start() throws { try start(needsMicrophone: true) }

    func start(needsMicrophone: Bool) throws {
        if isTakenOver { mac?.give(to: system) }
        microphone?.give(to: mic)
        do { try microphone?.start(mustWork: needsMicrophone) } catch {
            if isTakenOver { mac?.give(to: previous) }
            throw error
        }
        if !isTakenOver {
            mac?.give(to: system)
            try mac?.start()
        }
        wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.microphone?.lookAgain()
            self?.mac?.lookAgain()
        }
    }

    deinit { if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) } }

    func release() -> SoundKeeper? {
        defer { mac = nil }
        mac?.onState = nil
        return mac
    }

    /// The sound of the Mac goes on to `next`, right behind the last sample of
    /// this recording: none is lost, none comes twice.
    func handOver(to next: SoundTaker) -> SoundKeeper? {
        microphone?.stop()
        mic?.finish()
        mac?.give(to: next) { system.finish() }
        return release()
    }

    func stop() {
        if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
        wake = nil
        microphone?.stop()
        mic?.finish()
        if let mac {
            mac.stop()
            system.finish()
        }
    }
}

/// The microphone of a meeting, or of captions. Used on the main queue.
final class CallMicrophone: SoundSource {
    var onSamples: (([Float]) -> Void)?
    var onNotice: (() -> Void)?

    static func keeper(_ settings: AppSettings) -> SoundKeeper {
        SoundKeeper(CallMicrophone(settings), queue: .main, patience: .microphone)
    }

    private let settings: AppSettings
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var hasChanged = false
    /// The uid of the one that is open, and those that gave nothing in this recording.
    private var current = ""
    private var failed: Set<String> = []
    private var tries: [String: Int] = [:]

    init(_ settings: AppSettings) { self.settings = settings }

    var isStale: Bool { hasChanged }
    func gaveNothing(wasOpen: Bool) {
        // One that does not open may be a headset that is being switched: once more.
        tries[current, default: 0] += wasOpen ? 2 : 1
        if !current.isEmpty, tries[current, default: 0] >= 2 { failed.insert(current) }
    }

    func open(_ way: Int) throws {
        hasChanged = false
        // As in a dictation: the wanted one, and when it gives nothing the next. None left: from the beginning.
        let (uid, wantsNoEcho) = MainActor.assumeIsolated { () -> (String, Bool) in
            if let next = Microphones.next(settings, leavingOut: &failed) { return (next, settings.meetingEchoCancellation) }
            (failed, tries) = ([], [:])
            return (Microphones.wanted(settings), settings.meetingEchoCancellation)
        }
        current = Microphones.actual(uid)
        let engine = AVAudioEngine()
        AudioDevices.select(uid: uid, on: engine)
        let input = engine.inputNode
        var isCancelling = false
        if wantsNoEcho {
            // Take what the speakers play out of the microphone, so that a call
            // on speakers does not put the other side's words in the user's
            // mouth: Apple's voice processing, the same echo removal call apps
            // use. Other sound is left at full volume. If it cannot be turned
            // on, the meeting is recorded without it rather than not at all.
            if (try? input.setVoiceProcessingEnabled(true)) != nil {
                input.voiceProcessingOtherAudioDuckingConfiguration = .init(
                    enableAdvancedDucking: false, duckingLevel: .min)
                isCancelling = true
            }
        }
        var format = input.outputFormat(forBus: 0)
        if isCancelling, format.sampleRate <= 0 || format.channelCount == 0 {
            try? input.setVoiceProcessingEnabled(false)
            isCancelling = false
            format = input.outputFormat(forBus: 0)
        }
        // Voice processing can hand over several channels; the voice is the first.
        let firstOnly = isCancelling && format.channelCount > 1
        let source = firstOnly
            ? AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false)
            : format
        guard format.sampleRate > 0, format.channelCount > 0, let source, let converter = To16k(source) else {
            throw SottoError.noInputDevice
        }
        let give = onSamples
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            guard let buffer = firstOnly ? Self.firstChannel(of: buffer) : buffer else { return }
            give?(converter.convert(buffer))
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
        // Plugging in a headset mid call stops the engine; start again on the new microphone.
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            guard let self, self.engine != nil else { return }
            self.hasChanged = true
            self.onNotice?()
        }
    }

    func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        // Its own notice may be what got us here.
        HeldAWhile.hold(engine)
    }

    /// A one channel copy of the first channel, or nil when the buffer is not float audio.
    private static func firstChannel(of buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let channels = buffer.floatChannelData,
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1,
                interleaved: false),
            let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
            let destination = copy.floatChannelData
        else { return nil }
        // Interleaved audio steps over the other channels.
        let stride = buffer.format.isInterleaved ? Int(buffer.format.channelCount) : 1
        for frame in 0..<Int(buffer.frameLength) { destination[0][frame] = channels[0][frame * stride] }
        copy.frameLength = buffer.frameLength
        return copy
    }
}
