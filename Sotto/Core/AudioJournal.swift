import Accelerate
import Foundation

/// Append-only encrypted audio file for one dictation.
///
/// Layout: 4 byte magic, then repeated chunks of
/// `UInt32 length (little endian)` + `AES-GCM sealed box`.
/// Each chunk holds 16 kHz mono 16-bit PCM and is flushed to disk as it is
/// written, so a crash loses at most the chunk in progress. A file cut off
/// mid-chunk still reads back up to the last complete chunk.
enum AudioJournal {
    static let magic = Data("SJ01".utf8)
    static let sampleRate = 16_000

    static func context(chunk index: Int, file: String) -> String {
        "\(file):\(index)"
    }

    /// Reads every complete chunk and returns float samples in -1...1.
    static func read(url: URL, vault: Vault) throws -> [Float] {
        let data = try Data(contentsOf: url)
        guard data.count >= magic.count, data.prefix(magic.count) == magic else {
            throw SottoError.message("The audio file is not a Sotto recording.")
        }
        let name = url.lastPathComponent
        var samples: [Float] = []
        var offset = magic.count
        var index = 0
        while offset + 4 <= data.count {
            let length = data.subdata(in: offset..<offset + 4).withUnsafeBytes {
                Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)))
            }
            offset += 4
            guard length > 0, offset + length <= data.count else { break }
            let blob = data.subdata(in: offset..<offset + length)
            offset += length
            guard let pcm = try? vault.open(blob, context: context(chunk: index, file: name)) else { break }
            samples += Self.samples(pcm)
            index += 1
        }
        return samples
    }

    /// Only the samples between two times, without decrypting the rest. The
    /// parts left out are skipped by their size: each chunk is 16-bit samples
    /// plus what AES-GCM adds.
    static func read(url: URL, vault: Vault, seconds: Range<Double>) throws -> [Float] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard try handle.read(upToCount: magic.count) == magic else {
            throw SottoError.message("The audio file is not a Sotto recording.")
        }
        let wanted = max(0, Int((seconds.lowerBound * Double(sampleRate)).rounded()))..<max(0, Int((seconds.upperBound * Double(sampleRate)).rounded()))
        let name = url.lastPathComponent
        var samples: [Float] = []
        var offset = UInt64(magic.count)
        var position = 0
        var index = 0
        while position < wanted.upperBound {
            try handle.seek(toOffset: offset)
            guard let head = try handle.read(upToCount: 4), head.count == 4 else { break }
            let length = head.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
            let count = (length - Vault.overhead) / 2
            guard count > 0 else { break }
            if position + count > wanted.lowerBound {
                guard let blob = try handle.read(upToCount: length), blob.count == length else { break }
                let chunk = Self.samples(try vault.open(blob, context: context(chunk: index, file: name)))
                samples += chunk[max(0, wanted.lowerBound - position)..<min(chunk.count, wanted.upperBound - position)]
            }
            position += count
            offset += UInt64(4 + length)
            index += 1
        }
        return samples
    }

    /// 16-bit little endian PCM as -1...1.
    fileprivate static func samples(_ pcm: Data) -> [Float] {
        let whole = pcm.withUnsafeBytes { raw in
            (0..<pcm.count / 2).map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
        }
        return vDSP.multiply(1 / 32768, vDSP.integerToFloatingPoint(whole, floatingPointType: Float.self))
    }
}

final class AudioJournalWriter {
    private let handle: FileHandle
    private let vault: Vault
    private let name: String
    private var index = 0
    private var closed = false
    /// Where the last whole chunk ends.
    private var end = UInt64(AudioJournal.magic.count)

    init(url: URL, vault: Vault) throws {
        self.vault = vault
        self.name = url.lastPathComponent
        guard FileManager.default.createFile(
            atPath: url.path, contents: AudioJournal.magic, attributes: [.posixPermissions: 0o600])
        else {
            throw SottoError.message("Could not create the audio file.")
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.synchronize()
    }

    /// Encrypts one chunk and forces it to disk before returning. When that
    /// fails, on a full disk, nothing of it stays: half a chunk would hide
    /// everything that is written after it.
    func append(_ samples: [Float]) throws {
        guard !closed, !samples.isEmpty else { return }
        var pcm = Data(capacity: samples.count * 2)
        for sample in samples {
            let clamped = max(-1, min(1, sample))
            var value = Int16(clamped * 32767).littleEndian
            withUnsafeBytes(of: &value) { pcm.append(contentsOf: $0) }
        }
        let blob = try vault.seal(pcm, context: AudioJournal.context(chunk: index, file: name))
        var length = UInt32(blob.count).littleEndian
        var record = Data()
        withUnsafeBytes(of: &length) { record.append(contentsOf: $0) }
        record.append(blob)
        do {
            try writeRecord?(record) ?? handle.write(contentsOf: record)
            try handle.synchronize()
        } catch {
            try? handle.truncate(atOffset: end)
            _ = try? handle.seek(toOffset: end)
            throw error
        }
        end += UInt64(record.count)
        index += 1
    }

    /// The self test makes the disk full with it.
    var writeRecord: ((Data) throws -> Void)?
    func writeForTest(_ data: Data) throws { try handle.write(contentsOf: data) }

    func close() {
        guard !closed else { return }
        closed = true
        try? handle.synchronize()
        try? handle.close()
    }
}

/// Follows a journal while it is still being written, from its own open file.
/// The recording knows nothing of it, so whatever reads here can be slow,
/// pause or fail without costing a sample.
final class AudioJournalReader {
    private let handle: FileHandle
    private let vault: Vault
    private let name: String
    private var offset: UInt64
    private var index = 0
    /// Samples handed out so far.
    private(set) var samplesRead = 0

    init(url: URL, vault: Vault) throws {
        self.vault = vault
        name = url.lastPathComponent
        handle = try FileHandle(forReadingFrom: url)
        guard try handle.read(upToCount: AudioJournal.magic.count) == AudioJournal.magic else {
            throw SottoError.message("The audio file is not a Sotto recording.")
        }
        offset = UInt64(AudioJournal.magic.count)
    }

    deinit { try? handle.close() }

    /// The next complete chunks, about `seconds` of audio at most. Empty when
    /// nothing new is on disk. A chunk still being written is left for later.
    func next(_ seconds: Double) throws -> [Float] {
        var samples: [Float] = []
        let wanted = Int(seconds * Double(AudioJournal.sampleRate))
        while samples.count < wanted {
            try handle.seek(toOffset: offset)
            guard let head = try handle.read(upToCount: 4), head.count == 4 else { break }
            let length = head.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
            guard length > 0, let blob = try handle.read(upToCount: length), blob.count == length else { break }
            let pcm = try vault.open(blob, context: AudioJournal.context(chunk: index, file: name))
            samples += AudioJournal.samples(pcm)
            offset += UInt64(4 + length)
            index += 1
        }
        samplesRead += samples.count
        return samples
    }
}
