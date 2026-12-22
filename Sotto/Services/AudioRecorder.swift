import AVFoundation

/// Captures the microphone as 16 kHz mono and streams it into the encrypted
/// journal about once per second. The engine only exists while recording.
final class AudioRecorder {
    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var writer: AudioJournalWriter?
    private let queue = DispatchQueue(label: "app.sotto.audio")
    private var all: [Float] = []
    private var pending: [Float] = []

    /// Called on the main queue with a 0...1 loudness value for the HUD.
    var onLevel: ((Float) -> Void)?

    private let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(AudioJournal.sampleRate), channels: 1,
        interleaved: false)!

    var isRunning: Bool { engine != nil }

    /// False when the microphone chosen in Settings was not found and the
    /// system default was used instead.
    private(set) var usedChosenMicrophone = true

    /// Without a `writer` the audio only stays in memory.
    /// `microphone` is a device uid from `AudioDevices`; empty means the system default.
    func start(writer: AudioJournalWriter?, microphone: String = "") throws {
        let engine = AVAudioEngine()
        usedChosenMicrophone = AudioDevices.select(uid: microphone, on: engine)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
            let converter = AVAudioConverter(from: format, to: target)
        else {
            throw SottoError.noInputDevice
        }

        self.converter = converter
        self.writer = writer
        queue.sync {
            all.removeAll(keepingCapacity: true)
            pending.removeAll(keepingCapacity: true)
        }

        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.handle(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            self.converter = nil
            self.writer = nil
            throw error
        }
        self.engine = engine
    }

    private func handle(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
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

        let samples = Array(UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength)))
        var sum: Float = 0
        for sample in samples { sum += sample * sample }
        let rms = (sum / Float(samples.count)).squareRoot()
        // Map roughly -50 dB...0 dB onto 0...1 so quiet speech still moves the meter.
        let decibels = 20 * log10(max(rms, 0.000_01))
        let level = max(0, min(1, (decibels + 50) / 50))

        queue.async { [weak self] in
            guard let self else { return }
            self.all.append(contentsOf: samples)
            self.pending.append(contentsOf: samples)
            if self.pending.count >= AudioJournal.sampleRate {
                try? self.writer?.append(self.pending)
                self.pending.removeAll(keepingCapacity: true)
            }
        }
        DispatchQueue.main.async { [weak self] in
            self?.onLevel?(level)
        }
    }

    /// Stops the microphone, flushes the last partial chunk and returns every sample.
    @discardableResult
    func stop() -> [Float] {
        guard let engine else { return [] }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        converter = nil

        var samples: [Float] = []
        queue.sync {
            if !pending.isEmpty {
                try? writer?.append(pending)
                pending.removeAll()
            }
            writer?.close()
            writer = nil
            samples = all
            all = []
        }
        return samples
    }
}
