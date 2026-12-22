import AVFoundation

/// One side of a meeting: the audio is flushed to its encrypted journal about
/// once a second, and cut into stretches of speech for transcription.
final class MeetingTrack {
    let track: MeetingSegment.Track

    /// A stretch of speech is ready to transcribe. Called on the track's queue.
    var onChunk: ((SpeechSegmenter.Chunk) -> Void)?
    /// Loudness from 0 to 1, about ten times a second. Called on the main queue.
    var onLevel: ((Float) -> Void)?

    private let queue: DispatchQueue
    private let writer: AudioJournalWriter
    private let started: Date
    private var segmenter = SpeechSegmenter()
    private var pending: [Float] = []
    private var written = 0
    private var peak: Float = 0
    private var lastLevel = Date.distantPast
    private var closed = false

    init(track: MeetingSegment.Track, writer: AudioJournalWriter, started: Date) {
        self.track = track
        self.writer = writer
        self.started = started
        queue = DispatchQueue(label: "app.sotto.meeting.\(track.rawValue)")
    }

    /// Takes 16 kHz mono samples that were just captured.
    func append(_ samples: [Float]) {
        let now = Date()
        queue.async { [self] in
            guard !closed, !samples.isEmpty else { return }
            // A device change leaves a hole. Fill it with silence so both
            // sides of the call stay on the same clock.
            let expected = Int(now.timeIntervalSince(started) * Double(AudioJournal.sampleRate)) - samples.count
            let gap = expected - written
            if gap > AudioJournal.sampleRate / 2 {
                consume([Float](repeating: 0, count: min(gap, AudioJournal.sampleRate * 600)))
            }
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

    private func consume(_ samples: [Float]) {
        written += samples.count
        pending.append(contentsOf: samples)
        if pending.count >= AudioJournal.sampleRate {
            try? writer.append(pending)
            pending.removeAll(keepingCapacity: true)
        }
        for chunk in segmenter.feed(samples) { onChunk?(chunk) }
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

/// Starts something again until it works, for example a microphone while a
/// headset is being switched. Used on the main queue.
final class KeepTrying {
    private let start: () throws -> Void
    private let every: TimeInterval
    private var round = 0
    /// False when a try failed, true once one worked after that.
    var onChange: ((Bool) -> Void)?
    private var isDown = false

    init(every: TimeInterval = 1, start: @escaping () throws -> Void) {
        self.every = every
        self.start = start
    }

    func go() {
        round += 1
        attempt(round)
    }

    func stop() { round += 1 }

    private func attempt(_ number: Int) {
        guard number == round else { return }
        do {
            try start()
            if isDown {
                isDown = false
                onChange?(true)
            }
        } catch {
            if !isDown {
                isDown = true
                onChange?(false)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + every) { [weak self] in self?.attempt(number) }
        }
    }
}

/// Records both sides of a call: the microphone, and what the Mac is playing.
final class MeetingCapture {
    let mic: MeetingTrack
    let system: MeetingTrack

    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var configurationObserver: NSObjectProtocol?
    private let tap = SystemAudioTap()
    private lazy var restart: KeepTrying = {
        let restart = KeepTrying { [weak self] in try self?.startMicrophone() }
        restart.onChange = { [weak self] works in self?.onMicrophone?(works) }
        return restart
    }()
    /// False while the microphone is gone and Sotto keeps trying to start it, true when it is back.
    var onMicrophone: ((Bool) -> Void)?
    /// Set when the call audio could not be captured. The microphone still records.
    private(set) var systemError: String?

    private let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(AudioJournal.sampleRate), channels: 1,
        interleaved: false)!

    /// Device uid of the microphone to use; empty means the system default.
    private let microphone: String
    /// Take what the speakers are playing out of the microphone, so a call
    /// on speakers does not put the other side's words in the user's mouth.
    private let cancelEcho: Bool
    /// False when echo removal was asked for and macOS could not provide it.
    private(set) var echoRemovalActive = false

    init(mic: MeetingTrack, system: MeetingTrack, microphone: String = "", cancelEcho: Bool = false) {
        self.mic = mic
        self.system = system
        self.microphone = microphone
        self.cancelEcho = cancelEcho
    }

    func start() throws {
        try startMicrophone()
        tap.onSamples = { [system] samples in system.append(samples) }
        do {
            try tap.start()
        } catch {
            systemError = error.localizedDescription
        }
    }

    func stop() {
        restart.stop()
        stopMicrophone()
        tap.stop()
        mic.finish()
        system.finish()
    }

    // MARK: Microphone

    private func startMicrophone() throws {
        let engine = AVAudioEngine()
        AudioDevices.select(uid: microphone, on: engine)
        let input = engine.inputNode
        echoRemovalActive = false
        if cancelEcho {
            // Apple's voice processing, the same echo removal call apps use.
            // Other sound is left at full volume. If it cannot be turned on,
            // the meeting is recorded without it rather than not at all.
            if (try? input.setVoiceProcessingEnabled(true)) != nil {
                input.voiceProcessingOtherAudioDuckingConfiguration = .init(
                    enableAdvancedDucking: false, duckingLevel: .min)
                echoRemovalActive = true
            }
        }
        var format = input.outputFormat(forBus: 0)
        if echoRemovalActive, format.sampleRate <= 0 || format.channelCount == 0 {
            try? input.setVoiceProcessingEnabled(false)
            echoRemovalActive = false
            format = input.outputFormat(forBus: 0)
        }
        // Voice processing can hand over several channels; the voice is the first.
        firstChannelOnly = echoRemovalActive && format.channelCount > 1
        let source = firstChannelOnly
            ? AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false)
            : format
        guard format.sampleRate > 0, format.channelCount > 0, let source,
            let converter = AVAudioConverter(from: source, to: target)
        else {
            throw SottoError.noInputDevice
        }
        self.converter = converter
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.handle(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            self.converter = nil
            throw error
        }
        self.engine = engine
        // Plugging in a headset mid call stops the engine; start again on the new microphone.
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            guard let self, self.engine != nil else { return }
            self.stopMicrophone()
            self.restart.go()
        }
    }

    private func stopMicrophone() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        converter = nil
    }

    private var firstChannelOnly = false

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

    private func handle(_ original: AVAudioPCMBuffer) {
        guard let converter else { return }
        guard let buffer = firstChannelOnly ? Self.firstChannel(of: original) : original else { return }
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
        mic.append(Array(UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength))))
    }
}
