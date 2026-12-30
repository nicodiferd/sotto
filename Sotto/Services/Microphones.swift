import AVFoundation
import CoreAudio

/// Which microphone a dictation uses: the owner's order when there is one,
/// otherwise the one chosen in Settings, otherwise what macOS uses.
enum Microphones {
    /// A microphone the owner ranked. The name is kept to show one that is not connected.
    struct Ranked: Codable, Hashable, Identifiable {
        var uid: String
        var name: String
        var id: String { uid }
    }

    /// What is connected right now. The self test has microphones of its own.
    struct Connected {
        var inputs: [AudioDevices.Input]
        /// The uid of the system default.
        var standard: String?
        /// The uid of the one in the Mac.
        var builtIn: String?

        static var now: Connected {
            Connected(
                inputs: AudioDevices.inputs(), standard: defaultInput().flatMap { string($0, kAudioDevicePropertyDeviceUID) },
                builtIn: AudioDevices.inputs().first { isBuiltIn(uid: $0.uid) }?.uid)
        }
        func has(_ uid: String) -> Bool { inputs.contains { $0.uid == uid } }
    }

    /// The uid to record from. Empty means the system default. With the order
    /// on it is the first connected one of the list on screen, so what is
    /// shown is always what is used.
    @MainActor
    static func wanted(_ settings: AppSettings, connected: Connected? = nil) -> String {
        guard settings.isOn(.pillMicOrder) else { return settings.microphoneUID }
        let connected = connected ?? .now
        return first(of: listed(settings, connected), in: connected.inputs) ?? settings.microphoneUID
    }

    /// The first of the order that is connected.
    static func first(of order: [Ranked], in connected: [AudioDevices.Input]) -> String? {
        let there = Set(connected.map(\.uid))
        return order.first { there.contains($0.uid) }?.uid
    }

    /// The order with every connected microphone in it: ranked ones first, as
    /// ranked, then the ones the owner has not placed yet. Of those, the one
    /// chosen in Settings and the system default come first: with nothing
    /// ranked, switching the order on changes nothing.
    @MainActor
    static func listed(_ settings: AppSettings, _ connected: Connected) -> [Ranked] {
        listed(settings[.micOrder], connected: connected.inputs, first: [settings.microphoneUID, connected.standard ?? ""])
    }

    static func listed(_ order: [Ranked], connected: [AudioDevices.Input], first: [String] = []) -> [Ranked] {
        var seen = Set(order.map(\.uid))
        var list = order
        let preferred = first.compactMap { uid in connected.first { $0.uid == uid } }
        for input in preferred + connected where seen.insert(input.uid).inserted { list.append(Ranked(uid: input.uid, name: input.name)) }
        return list
    }

    /// The owner wants this one: first in the order when that is used, otherwise the one that is chosen.
    @MainActor
    static func use(uid: String, name: String, _ settings: AppSettings, _ connected: Connected) {
        guard settings.isOn(.pillMicOrder) else { return settings.microphoneUID = uid }
        var order = listed(settings, connected)
        order.removeAll { $0.uid == uid }
        settings[.micOrder] = [Ranked(uid: uid, name: name)] + order
    }

    /// The one to go on with: the wanted one, the rest of the order, the
    /// system default, the one in the Mac. Never one that delivered nothing,
    /// unless it was unplugged since. Nil when none is left.
    @MainActor
    static func next(_ settings: AppSettings, leavingOut failed: inout Set<String>, connected: Connected? = nil) -> String? {
        let connected = connected ?? .now
        failed.formIntersection(connected.inputs.map(\.uid))
        let order = settings.isOn(.pillMicOrder) ? settings[.micOrder].map(\.uid) : []
        return ([wanted(settings, connected: connected)] + order + ["", connected.builtIn ?? ""]).first { uid in
            let real = uid.isEmpty ? connected.standard ?? "" : uid
            return connected.has(real) && !failed.contains(real)
        }
    }

    /// The uid behind a choice: an empty one, or one that is not connected, is the system default.
    static func actual(_ uid: String) -> String {
        if !uid.isEmpty, deviceID(uid: uid) != nil { return uid }
        return defaultInput().flatMap { string($0, kAudioDevicePropertyDeviceUID) } ?? uid
    }

    private static func isBuiltIn(uid: String) -> Bool {
        guard let device = deviceID(uid: uid) else { return false }
        let transport: UInt32 = number(device, kAudioDevicePropertyTransportType) ?? 0
        return transport == kAudioDeviceTransportTypeBuiltIn
    }

    /// The name of the microphone in use: the given one, or the system default.
    static func name(uid: String) -> String? {
        guard !Practice.isOn else { return "MacBook Pro Microphone" }
        if !uid.isEmpty, let found = AudioDevices.inputs().first(where: { $0.uid == uid }) { return found.name }
        guard let device = defaultInput() else { return nil }
        return string(device, kAudioObjectPropertyName)
    }

    /// A wireless microphone that has dropped to call quality: macOS gives a
    /// headset 16 kHz or less while its microphone is open.
    static func isCallQuality(uid: String) -> Bool {
        guard !Practice.isOn, let device = uid.isEmpty ? defaultInput() : deviceID(uid: uid) else { return false }
        let transport: UInt32 = number(device, kAudioDevicePropertyTransportType) ?? 0
        guard transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE else { return false }
        let rate: Float64 = number(device, kAudioDevicePropertyNominalSampleRate) ?? 0
        return isCallQuality(bluetooth: true, sampleRate: rate)
    }

    static func isCallQuality(bluetooth: Bool, sampleRate: Double) -> Bool { bluetooth && sampleRate > 0 && sampleRate <= 24_000 }

    private static func defaultInput() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
            device != kAudioObjectUnknown
        else { return nil }
        return device
    }

    private static func deviceID(uid: String) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var name = uid as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &name) { pointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), pointer, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func number<Value>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Value? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<Value>.size)
        let value = UnsafeMutablePointer<Value>.allocate(capacity: 1)
        defer { value.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, value) == noErr else { return nil }
        return value.pointee
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}

extension SettingKey where Value == [Microphones.Ranked] {
    /// Microphones in the order the owner likes. The first one connected is used.
    static let micOrder = SettingKey("pill.micOrder", [])
}

/// What a microphone can tell beyond its level. The self test's microphone does not.
protocol MicrophoneReporting: AnyObject {
    /// The name of the microphone in use.
    var microphoneName: String? { get }
    /// Called on the main queue when the microphone is lost and when another took over.
    var onChange: ((MicrophoneChange) -> Void)? { get set }
    /// Go on with another microphone when this one changes or dies. Off is 3.0.
    var followsChanges: Bool { get set }
    /// The uid to go on with, leaving out those that failed. Empty means the
    /// system default, nil that there is none left.
    var nextMicrophone: (inout Set<String>) -> String? { get set }
    /// When the microphone in use last delivered, known without the main thread.
    var lastSampleAt: Date? { get }
    /// What was recorded from sample `first` on, and how many samples there
    /// are in all. For the words shown while talking.
    func soFar(from first: Int) -> (part: [Float], count: Int)
}

extension MicrophoneReporting {
    var lastSampleAt: Date? { nil }
}

enum MicrophoneChange: Equatable {
    /// It went away or delivers nothing any more. Another one is being opened.
    case lost
    /// There is no other one: nothing is being recorded.
    case gone
    /// Recording goes on: this microphone delivers.
    case switched(to: String?)
}
