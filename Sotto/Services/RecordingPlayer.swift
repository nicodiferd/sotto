import AVFoundation
import Foundation

/// Plays a kept recording. The sound is decrypted into memory and played from
/// there: nothing unencrypted is ever written to disk.
@MainActor
final class RecordingPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    /// The dictation being played.
    @Published private(set) var playing: String?
    @Published var fast = false { didSet { player?.rate = fast ? 1.5 : 1 } }
    private var player: AVAudioPlayer?

    func toggle(_ item: Dictation, vault: Vault) {
        if playing == item.id { return stop() }
        stop()
        guard let file = item.audioFile, let samples = try? AudioJournal.read(url: Paths.audioFile(file), vault: vault),
            let player = Self.player(for: samples)
        else { return }
        player.delegate = self
        player.rate = fast ? 1.5 : 1
        self.player = player
        playing = item.id
        player.play()
    }

    func stop() {
        player?.stop()
        player = nil
        playing = nil
    }

    static func player(for samples: [Float]) -> AVAudioPlayer? {
        guard !samples.isEmpty, let player = try? AVAudioPlayer(data: wave(samples), fileTypeHint: AVFileType.wav.rawValue) else { return nil }
        player.enableRate = true
        player.prepareToPlay()
        return player
    }

    /// 16 kHz mono, 16 bits, as one block of memory with the header a player expects.
    static func wave(_ samples: [Float], rate: Int = AudioJournal.sampleRate) -> Data {
        var data = Data(capacity: 44 + samples.count * 2)
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8))
        add(UInt32(36 + samples.count * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        add(UInt32(16))
        add(UInt16(1))
        add(UInt16(1))
        add(UInt32(rate))
        add(UInt32(rate * 2))
        add(UInt16(2))
        add(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        add(UInt32(samples.count * 2))
        for sample in samples { add(Int16(max(-1, min(1, sample)) * 32_767)) }
        return data
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}
