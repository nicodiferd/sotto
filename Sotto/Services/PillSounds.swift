import AppKit

/// The four sounds of a dictation. They can be told apart with eyes closed:
/// start rises, finished falls, failed is low and twice, cancelled is one
/// short low note.
enum PillSound: String, CaseIterable {
    case start, finished, failed, cancelled
}

enum PillSoundSet: String, Codable, CaseIterable, Identifiable {
    /// Short tones made here, quieter than the system's.
    case soft
    /// The macOS sounds 3.0 used, plus two more.
    case classic
    case none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .soft: return "Soft"
        case .classic: return "Classic"
        case .none: return "None"
        }
    }
}

extension SettingKey where Value == PillSoundSet {
    static let soundSet = SettingKey("pill.soundSet", .classic)
}

extension SettingKey where Value == Double {
    /// 0...1.
    static let soundVolume = SettingKey("pill.soundVolume", 1.0)
}

@MainActor
enum PillSounds {
    /// What was played, for the self test. Nothing sounds there.
    static var played: [PillSound] = []
    static var isSilent = AppModel.isSelfTest || Practice.isOn

    /// Until when a sound of Sotto's own may still reach the microphone, over
    /// speakers and with the echo of the room. It is nobody's voice.
    private(set) static var inTheAir = Date.distantPast
    private static let echo = 0.3

    static func isSounding(at time: Date) -> Bool { time < inTheAir }

    private static func sounds(for seconds: Double) { inTheAir = max(inTheAir, Date().addingTimeInterval(seconds + echo)) }

    /// With the feature off this is 3.0: Tink at the start, Pop at the end, nothing else.
    static func play(_ sound: PillSound, _ settings: AppSettings) {
        guard settings.soundsOn else { return }
        guard settings.isOn(.pillSounds) else {
            switch sound {
            case .start: system("Tink", volume: 1)
            case .finished: system("Pop", volume: 1)
            case .failed, .cancelled: break
            }
            return
        }
        let volume = Float(max(0, min(1, settings[.soundVolume])))
        switch settings[.soundSet] {
        case .none: return
        case .classic: system(classic(sound), volume: volume, sound)
        case .soft: tone(sound, volume: volume)
        }
    }

    /// From Settings, to hear one.
    static func audition(_ sound: PillSound, _ settings: AppSettings) {
        let silent = isSilent
        isSilent = AppModel.isSelfTest
        play(sound, settings)
        isSilent = silent
    }

    static func classic(_ sound: PillSound) -> String {
        switch sound {
        case .start: return "Tink"
        case .finished: return "Pop"
        case .failed: return "Basso"
        case .cancelled: return "Bottle"
        }
    }

    private static func system(_ name: String, volume: Float, _ sound: PillSound? = nil) {
        if let sound { played.append(sound) }
        guard let player = NSSound(named: name) else { return }
        if volume > 0 { sounds(for: player.duration) }
        guard !isSilent else { return }
        player.volume = volume
        player.play()
    }

    private static var tones: [PillSound: NSSound] = [:]

    private static func tone(_ sound: PillSound, volume: Float) {
        played.append(sound)
        if volume > 0 { sounds(for: notes(sound).reduce(0) { $0 + $1.seconds }) }
        guard !isSilent else { return }
        let player = tones[sound] ?? NSSound(data: wave(notes(sound)))
        tones[sound] = player
        player?.stop()
        player?.volume = volume
        player?.play()
    }

    /// Frequency in hertz and length in seconds of each note.
    static func notes(_ sound: PillSound) -> [(hertz: Double, seconds: Double)] {
        switch sound {
        case .start: return [(659, 0.07), (880, 0.10)]
        case .finished: return [(880, 0.07), (659, 0.12)]
        case .failed: return [(220, 0.11), (0, 0.05), (220, 0.14)]
        case .cancelled: return [(330, 0.16)]
        }
    }

    /// A small WAV file in memory: sine notes with a soft start and end.
    static func wave(_ notes: [(hertz: Double, seconds: Double)], rate: Double = 44_100) -> Data {
        var samples: [Int16] = []
        for note in notes {
            let count = Int(note.seconds * rate)
            for index in 0..<count {
                let time = Double(index) / rate
                let fade = min(1, time / 0.008, (note.seconds - time) / 0.03)
                let value = note.hertz == 0 ? 0 : sin(2 * .pi * note.hertz * time) * 0.22 * max(0, fade)
                samples.append(Int16(value * Double(Int16.max)))
            }
        }
        var data = Data()
        func put<Value>(_ value: Value) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        put(UInt32(36 + bytes).littleEndian)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        put(UInt32(16).littleEndian)
        put(UInt16(1).littleEndian)
        put(UInt16(1).littleEndian)
        put(UInt32(rate).littleEndian)
        put(UInt32(rate * 2).littleEndian)
        put(UInt16(2).littleEndian)
        put(UInt16(16).littleEndian)
        data.append(contentsOf: Array("data".utf8))
        put(bytes.littleEndian)
        for sample in samples { put(sample.littleEndian) }
        return data
    }
}

extension AppSettings {
    /// Whether Sotto makes a sound at all: the one question for dictations,
    /// meetings and the row in Settings. 4.0 had a switch and, beside it, a
    /// set that could be "None": either one means off.
    var soundsOn: Bool { playSounds && !(isOn(.pillSounds) && self[.soundSet] == .none) }
}
