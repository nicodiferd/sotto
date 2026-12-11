import AVFoundation
import AudioToolbox
import CoreAudio

/// Listens to what the Mac is playing (the other side of a call) through a
/// Core Audio tap, and hands it on as 16 kHz mono. Nothing is muted or
/// changed for the user, and no screen recording permission is involved:
/// macOS asks once for "System Audio Recording Only".
///
/// macOS gives no way to ask whether that permission was granted. Without it
/// the tap runs and delivers silence.
final class SystemAudioTap {
    /// Called on a background queue with 16 kHz mono samples.
    var onSamples: (([Float]) -> Void)?

    private let queue = DispatchQueue(label: "app.sotto.systemaudio", qos: .userInitiated)
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var sourceFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var running = false
    /// Audio has arrived since the tap was last opened.
    private var received = false
    private var deviceListener: AudioObjectPropertyListenerBlock?

    private let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(AudioJournal.sampleRate), channels: 1,
        interleaved: false)!

    private static var defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    func start() throws {
        try queue.sync {
            try open(clockedByOutput: false)
            running = true
        }
        // The tap normally runs on its own. If nothing arrives at all, run it
        // on the output device's clock instead.
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.running, !self.received else { return }
            self.close()
            try? self.open(clockedByOutput: true)
        }
        // Switching to headphones mid call moves the audio to another device; follow it.
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.running else { return }
            let clocked = self.clockedByOutput
            self.close()
            try? self.open(clockedByOutput: clocked)
        }
        deviceListener = listener
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &Self.defaultOutputAddress, queue, listener)
    }

    func stop() {
        if let listener = deviceListener {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &Self.defaultOutputAddress, queue, listener)
            deviceListener = nil
        }
        queue.sync {
            running = false
            close()
        }
    }

    // MARK: Setup

    private var clockedByOutput = false

    private func open(clockedByOutput: Bool) throws {
        self.clockedByOutput = clockedByOutput
        received = false
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: Self.ownProcessObjects())
        description.uuid = UUID()
        description.name = "Sotto meeting"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        try Self.check(AudioHardwareCreateProcessTap(description, &tap), "listen to the call audio")
        tapID = tap

        do {
            var streamFormat = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioTapPropertyFormat,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            try Self.check(
                AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &streamFormat), "read the call audio format")
            guard let format = AVAudioFormat(streamDescription: &streamFormat),
                let converter = AVAudioConverter(from: format, to: target)
            else {
                throw SottoError.message("The call audio is in a format Sotto cannot read.")
            }
            sourceFormat = format
            self.converter = converter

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
            if clockedByOutput, let output = Self.defaultOutputUID() {
                aggregate[kAudioAggregateDeviceMainSubDeviceKey] = output
                aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: output]]
            }
            var device = AudioObjectID(kAudioObjectUnknown)
            try Self.check(
                AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device), "set up call audio capture")
            aggregateID = device

            var proc: AudioDeviceIOProcID?
            try Self.check(
                AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { [weak self] _, input, _, _, _ in
                    self?.handle(input)
                }, "start call audio capture")
            procID = proc
            try Self.check(AudioDeviceStart(device, proc), "start call audio capture")
        } catch {
            close()
            throw error
        }
    }

    private func close() {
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
        converter = nil
        sourceFormat = nil
    }

    // MARK: Audio

    private func handle(_ input: UnsafePointer<AudioBufferList>) {
        received = true
        // The tap's audio is the last buffer: when the tap runs on the output
        // device's clock, that device's own inputs (a headset microphone) come first.
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let bytesPerFrame = Int(sourceFormat?.streamDescription.pointee.mBytesPerFrame ?? 0)
        guard let sourceFormat, let converter, bytesPerFrame > 0, let last = buffers.last, let data = last.mData
        else { return }
        let frames = Int(last.mDataByteSize) / bytesPerFrame
        guard frames > 0,
            let buffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(frames)),
            let destination = buffer.audioBufferList.pointee.mBuffers.mData
        else { return }
        memcpy(destination, data, frames * bytesPerFrame)
        buffer.frameLength = AVAudioFrameCount(frames)
        let ratio = target.sampleRate / sourceFormat.sampleRate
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
        onSamples?(Array(UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength))))
    }

    // MARK: Core Audio helpers

    private static func check(_ status: OSStatus, _ action: String) throws {
        guard status == noErr else {
            throw SottoError.message("Sotto could not \(action) (Core Audio error \(status)).")
        }
    }

    /// Sotto's own sounds are left out of the recording.
    private static func ownProcessObjects() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? [object] : []
    }

    private static func defaultOutputUID() -> String? {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = defaultOutputAddress
        guard
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
                == noErr, device != kAudioObjectUnknown
        else { return nil }
        var uidAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var uid: Unmanaged<CFString>?
        var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &uidAddress, 0, nil, &uidSize, &uid) == noErr else { return nil }
        return uid?.takeRetainedValue() as String?
    }
}
