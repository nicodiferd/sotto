import AVFoundation
import AudioToolbox
import CoreAudio

/// Listens to what the Mac is playing (the other side of a call) through a
/// Core Audio tap, and hands it on as 16 kHz mono. Nothing is muted or
/// changed for the user, and no screen recording permission is involved:
/// macOS asks once for "System Audio Recording Only".
///
/// macOS gives no way to ask whether that permission was granted. Without it
/// the tap runs and delivers silence. `SoundKeeper` decides when it is opened
/// again.
final class SystemAudioTap: SoundSource {
    var onSamples: (([Float]) -> Void)?
    var onNotice: (() -> Void)?

    static func keeper() -> SoundKeeper {
        let queue = DispatchQueue(label: "app.sotto.systemaudio", qos: .userInitiated)
        return SoundKeeper(SystemAudioTap(queue: queue), queue: queue, patience: .mac)
    }

    private let queue: DispatchQueue
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var speed: RightSpeed?
    private var openedWith: Made?
    private var listeners: [PropertyListener] = []

    init(queue: DispatchQueue) { self.queue = queue }

    /// What a tap was opened on. Any of it changes: it is opened again.
    private struct Made: Equatable {
        var output: AudioObjectID?
        var outputRate: Double?
        var rate: Double
        var channels: UInt32
        var frame: UInt32
    }

    private func made(_ tap: AudioObjectID) -> Made? {
        guard let format: AudioStreamBasicDescription = Self.read(tap, kAudioTapPropertyFormat) else { return nil }
        let output = Self.defaultOutput()
        return Made(
            output: output, outputRate: output.flatMap { Self.read($0, kAudioDevicePropertyNominalSampleRate) },
            rate: format.mSampleRate, channels: format.mChannelsPerFrame, frame: format.mBytesPerFrame)
    }

    var isStale: Bool { tapID == kAudioObjectUnknown || made(tapID) != openedWith }
    func accept() { openedWith = made(tapID) }

    /// Asks Core Audio about processes, never for their sound.
    var use: SoundUse {
        var use = SoundUse(isPlaying: false)
        let own = Set(Self.ownProcessObjects())
        for process in Self.processes() where !own.contains(process) {
            if !use.isPlaying { use.isPlaying = Self.read(process, kAudioProcessPropertyIsRunningOutput) ?? UInt32(0) != 0 }
            if !use.isCall { use.isCall = Self.read(process, kAudioProcessPropertyIsRunningInput) ?? UInt32(0) != 0 }
        }
        return use
    }

    // MARK: Opening

    /// Way 0 runs on the tap alone, way 1 on the clock of the output device.
    func open(_ way: Int) throws {
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: Self.ownProcessObjects())
        description.uuid = UUID()
        description.name = "Sotto meeting"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        try Self.check(AudioHardwareCreateProcessTap(description, &tap), "listen to the call audio")
        tapID = tap

        do {
            guard var streamFormat: AudioStreamBasicDescription = Self.read(tap, kAudioTapPropertyFormat), let made = made(tap) else {
                throw SottoError.message("Sotto could not read the call audio format.")
            }
            guard let format = AVAudioFormat(streamDescription: &streamFormat), let speed = RightSpeed(format) else {
                throw SottoError.message("The call audio is in a format Sotto cannot read.")
            }
            self.speed = speed
            openedWith = made

            var aggregate: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Sotto meeting",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [
                    [
                        kAudioSubTapDriftCompensationKey: true,
                        kAudioSubTapUIDKey: description.uuid.uuidString,
                    ]
                ],
            ]
            if way == 1, let output = Self.defaultOutput().flatMap(Self.uid) {
                aggregate[kAudioAggregateDeviceMainSubDeviceKey] = output
                aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: output]]
            }
            var device = AudioObjectID(kAudioObjectUnknown)
            try Self.check(
                AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device), "set up call audio capture")
            aggregateID = device

            var proc: AudioDeviceIOProcID?
            try Self.check(
                AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { [weak self] _, input, time, _, _ in
                    self?.handle(input, time.pointee)
                }, "start call audio capture")
            procID = proc
            try Self.check(AudioDeviceStart(device, proc), "start call audio capture")
        } catch {
            close()
            throw error
        }
        let system = AudioObjectID(kAudioObjectSystemObject)
        listen(system, kAudioHardwarePropertyDefaultOutputDevice)
        listen(system, kAudioHardwarePropertyServiceRestarted)
        listen(tap, kAudioTapPropertyFormat)
        if let output = openedWith?.output { listen(output, kAudioDevicePropertyNominalSampleRate) }
    }

    func close() {
        listeners.forEach { $0.stop() }
        listeners = []
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        if let rest = speed?.rest(), !rest.isEmpty { onSamples?(rest) }
        speed = nil
        openedWith = nil
    }

    private func listen(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        if let listener = PropertyListener(id, Self.address(selector), { [weak self] in self?.onNotice?() }) { listeners.append(listener) }
    }

    // MARK: Audio

    private func handle(_ input: UnsafePointer<AudioBufferList>, _ time: AudioTimeStamp) {
        // The tap's audio is the last buffer: when the tap runs on the output
        // device's clock, that device's own inputs (a headset microphone) come first.
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let speed, let last = buffers.last, let data = last.mData else { return }
        let samples = speed.take(
            UnsafeRawBufferPointer(start: data, count: Int(last.mDataByteSize)),
            at: time.mFlags.contains(.hostTimeValid) ? AVAudioTime.seconds(forHostTime: time.mHostTime) : nil,
            frame: time.mFlags.contains(.sampleTimeValid) ? time.mSampleTime : nil)
        if !samples.isEmpty { onSamples?(samples) }
    }

    // MARK: Core Audio helpers

    private static func check(_ status: OSStatus, _ action: String) throws {
        guard status == noErr else {
            throw SottoError.message("Sotto could not \(action) (Core Audio error \(status)).")
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read<Value>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Value? {
        var address = address(selector)
        var size = UInt32(MemoryLayout<Value>.size)
        let value = UnsafeMutablePointer<Value>.allocate(capacity: 1)
        defer { value.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, value) == noErr else { return nil }
        return value.pointee
    }

    private static func processes() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// Sotto's own sounds are left out of the recording.
    private static func ownProcessObjects() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? [object] : []
    }

    private static func defaultOutput() -> AudioObjectID? {
        let device: AudioObjectID? = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice)
        return device == AudioObjectID(kAudioObjectUnknown) ? nil : device
    }

    private static func uid(_ device: AudioObjectID) -> String? {
        let uid: Unmanaged<CFString>? = read(device, kAudioDevicePropertyDeviceUID)
        return uid?.takeRetainedValue() as String?
    }
}

/// Hears when a property changes, until it is stopped. With the plain function
/// of Core Audio: a listener made from a Swift closure can never be removed.
/// Every call wraps the closure in a new block, so removing it finds nothing,
/// says that all went well, and the listener goes on.
final class PropertyListener {
    private let id: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let act: () -> Void
    private static let heard: AudioObjectPropertyListenerProc = { _, _, _, me in
        if let me { Unmanaged<PropertyListener>.fromOpaque(me).takeUnretainedValue().act() }
        return noErr
    }

    /// `act` runs on a thread of Core Audio. It must not wait.
    init?(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress, _ act: @escaping () -> Void) {
        (self.id, self.address, self.act) = (id, address, act)
        guard AudioObjectAddPropertyListener(id, &self.address, Self.heard, Unmanaged.passUnretained(self).toOpaque()) == noErr else { return nil }
    }

    func stop() {
        AudioObjectRemovePropertyListener(id, &address, Self.heard, Unmanaged.passUnretained(self).toOpaque())
        // A last notice may be on its way.
        HeldAWhile.hold(self)
    }
}

/// Turns sound of any format into 16 kHz mono, one piece after the other.
final class To16k {
    private let converter: AVAudioConverter
    private static let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(AudioJournal.sampleRate), channels: 1, interleaved: false)!

    init?(_ format: AVAudioFormat) {
        guard format.sampleRate > 0, format.channelCount > 0, let converter = AVAudioConverter(from: format, to: Self.target) else { return nil }
        self.converter = converter
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let ratio = Self.target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard buffer.frameLength > 0, let output = AVAudioPCMBuffer(pcmFormat: Self.target, frameCapacity: capacity) else { return [] }
        var consumed = false
        var problem: NSError?
        converter.convert(to: output, error: &problem) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        guard problem == nil, let channel = output.floatChannelData, output.frameLength > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength)))
    }
}

/// Never lets sound through at the wrong speed. The rate a tap names can be an
/// old one for a moment while a headset changes to call quality. So a tenth of
/// a second is held back at a time, and its frames are counted against the
/// clock of the device before it is converted.
final class RightSpeed {
    static let window = 0.1
    static let rates: [Double] = [8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000]

    private let named: AVAudioFormat
    private var format: AVAudioFormat
    private var converter: To16k
    private var held = Data()
    /// Frames since the window began, and when that was.
    private var counted = 0.0
    private var began: Double?
    private var next: Double?
    private var candidate: Double?
    var rate: Double { format.sampleRate }

    init?(_ format: AVAudioFormat) {
        guard let converter = To16k(format), format.streamDescription.pointee.mBytesPerFrame > 0 else { return nil }
        (named, self.format, self.converter) = (format, format, converter)
    }

    /// `time` is when the device took these frames, `frame` how many it had counted by then. Nil: not known, and the named rate counts.
    func take(_ bytes: UnsafeRawBufferPointer, at time: Double?, frame: Double? = nil) -> [Float] {
        let size = Int(named.streamDescription.pointee.mBytesPerFrame)
        let frames = Double(bytes.count / size)
        guard frames > 0 else { return [] }
        defer {
            held.append(contentsOf: bytes.prefix(Int(frames) * size))
            counted += frames
            next = frame.map { $0 + frames }
        }
        guard let time else {
            began = nil
            return rest()
        }
        // Frames that were left out in between would look like a lower rate.
        if let frame, let next, abs(frame - next) > 1 {
            let out = rest()
            began = time
            return out
        }
        guard let start = began else {
            let out = rest()
            began = time
            return out
        }
        let passed = time - start
        guard passed >= Self.window else { return [] }
        let real = Self.nearest(counted / passed)
        // Holding back on and on would be silence: after half a second the named rate has to do.
        if let real, abs(real - rate) > 1, passed < 0.5 {
            guard candidate == real, passed >= 2 * Self.window else {
                candidate = real
                return []
            }
            change(to: real)
        }
        candidate = nil
        let out = rest()
        began = time
        return out
    }

    /// What is held back still.
    func rest() -> [Float] {
        defer {
            held.removeAll(keepingCapacity: true)
            counted = 0
        }
        let size = Int(named.streamDescription.pointee.mBytesPerFrame), frames = held.count / size
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
            let to = buffer.audioBufferList.pointee.mBuffers.mData
        else { return [] }
        held.withUnsafeBytes { from in _ = memcpy(to, from.baseAddress!, frames * size) }
        buffer.frameLength = AVAudioFrameCount(frames)
        return converter.convert(buffer)
    }

    private func change(to rate: Double) {
        var description = named.streamDescription.pointee
        description.mSampleRate = rate
        guard let format = AVAudioFormat(streamDescription: &description), let converter = To16k(format) else { return }
        (self.format, self.converter) = (format, converter)
    }

    private static func nearest(_ rate: Double) -> Double? {
        rates.min { abs($0 - rate) < abs($1 - rate) }.flatMap { abs($0 - rate) / $0 < 0.03 ? $0 : nil }
    }
}
