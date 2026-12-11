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
            pcm.withUnsafeBytes { raw in
                let count = pcm.count / 2
                samples.reserveCapacity(samples.count + count)
                for i in 0..<count {
                    let value = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
                    samples.append(Float(value) / 32768.0)
                }
            }
            index += 1
        }
        return samples
    }
}

final class AudioJournalWriter {
    private let handle: FileHandle
    private let vault: Vault
    private let name: String
    private var index = 0
    private var closed = false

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

    /// Encrypts one chunk and forces it to disk before returning.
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
        try handle.write(contentsOf: record)
        try handle.synchronize()
        index += 1
    }

    func close() {
        guard !closed else { return }
        closed = true
        try? handle.synchronize()
        try? handle.close()
    }
}
