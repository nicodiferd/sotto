import Compression
import Foundation

/// Reads files inside a .zip as a stream, without unpacking anything to the
/// disk. Only what a Google Takeout archive needs: stored and deflated
/// entries, also in archives over 4 GB.
struct MailZip {
    struct Entry {
        var name: String
        var method: UInt16
        var packed: UInt64
        var size: UInt64
        var offset: UInt64
        var isLocked: Bool
    }

    let url: URL
    let entries: [Entry]

    static let broken = "This .zip cannot be read. It may not be complete: download it again."

    init(_ url: URL) throws {
        self.url = url
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let length = try file.seekToEnd()
        // The list of files is at the end, in front of a comment of up to 64 KB.
        let tail = min(length, 65_557 + 20)
        try file.seek(toOffset: length - tail)
        let end = [UInt8](try file.read(upToCount: Int(tail)) ?? Data())
        guard end.count >= 22, let at = stride(from: end.count - 22, through: 0, by: -1).first(where: { Self.number(end, $0, 4) == 0x0605_4b50 }) else {
            throw SottoError.message(Self.broken)
        }
        var size = Self.number(end, at + 12, 4), start = Self.number(end, at + 16, 4)
        if at >= 20, Self.number(end, at - 20, 4) == 0x0706_4b50 {
            // Over 4 GB: the real numbers are in a record of their own.
            let place = Self.number(end, at - 20 + 8, 8)
            guard place < length else { throw SottoError.message(Self.broken) }
            try file.seek(toOffset: place)
            let big = [UInt8](try file.read(upToCount: 56) ?? Data())
            guard big.count == 56, Self.number(big, 0, 4) == 0x0606_4b50 else { throw SottoError.message(Self.broken) }
            (size, start) = (Self.number(big, 40, 8), Self.number(big, 48, 8))
        }
        guard start <= length, size < 200_000_000, size <= length - start else { throw SottoError.message(Self.broken) }
        try file.seek(toOffset: start)
        let list = [UInt8](try file.read(upToCount: Int(size)) ?? Data())
        var found: [Entry] = []
        var i = 0
        while i + 46 <= list.count, Self.number(list, i, 4) == 0x0201_4b50 {
            let (nameLength, extraLength, noteLength) = (Int(Self.number(list, i + 28, 2)), Int(Self.number(list, i + 30, 2)), Int(Self.number(list, i + 32, 2)))
            guard i + 46 + nameLength + extraLength <= list.count else { break }
            var entry = Entry(
                name: String(decoding: list[(i + 46)..<(i + 46 + nameLength)], as: UTF8.self), method: UInt16(Self.number(list, i + 10, 2)),
                packed: Self.number(list, i + 20, 4), size: Self.number(list, i + 24, 4), offset: Self.number(list, i + 42, 4),
                isLocked: Self.number(list, i + 8, 2) & 1 == 1)
            // Numbers that did not fit stand in an extra field, in this order.
            var extra = i + 46 + nameLength
            let extraEnd = extra + extraLength
            while extra + 4 <= extraEnd {
                let (id, length) = (Self.number(list, extra, 2), Int(Self.number(list, extra + 2, 2)))
                if id == 1 {
                    var place = extra + 4
                    func next() -> UInt64? {
                        guard place + 8 <= min(extra + 4 + length, extraEnd) else { return nil }
                        defer { place += 8 }
                        return Self.number(list, place, 8)
                    }
                    if entry.size == 0xFFFF_FFFF, let real = next() { entry.size = real }
                    if entry.packed == 0xFFFF_FFFF, let real = next() { entry.packed = real }
                    if entry.offset == 0xFFFF_FFFF, let real = next() { entry.offset = real }
                }
                extra += 4 + length
            }
            guard entry.offset < length, entry.packed <= length else { throw SottoError.message(Self.broken) }
            found.append(entry)
            i += 46 + nameLength + extraLength + noteLength
        }
        entries = found
    }

    private static func number(_ bytes: [UInt8], _ at: Int, _ count: Int) -> UInt64 {
        guard at >= 0, at + count <= bytes.count else { return 0 }
        return (0..<count).reduce(0) { $0 | UInt64(bytes[at + $1]) << UInt64(8 * $1) }
    }

    /// Hands over what the file holds, piece by piece. `body` says whether to go on.
    func read(_ entry: Entry, _ body: (Data) throws -> Bool) throws {
        guard !entry.isLocked else { throw SottoError.message("This .zip has a password. Unpack it first, then choose the folder.") }
        guard entry.method == 0 || entry.method == 8 else { throw SottoError.message("This .zip is packed in a way Sotto cannot read. Unpack it first, then choose the folder.") }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try file.seek(toOffset: entry.offset)
        let head = [UInt8](try file.read(upToCount: 30) ?? Data())
        guard head.count == 30, Self.number(head, 0, 4) == 0x0403_4b50 else { throw SottoError.message(Self.broken) }
        try file.seek(toOffset: entry.offset + 30 + Self.number(head, 26, 2) + Self.number(head, 28, 2))
        var left = entry.packed
        let piece = 1 << 20
        func next() throws -> Data? {
            guard left > 0 else { return nil }
            guard let data = try file.read(upToCount: Int(min(UInt64(piece), left))), !data.isEmpty else { throw SottoError.message(Self.broken) }
            left -= UInt64(data.count)
            return data
        }
        if entry.method == 0 {
            while let data = try autoreleasepool(invoking: next) { guard try body(data) else { return } }
            return
        }

        let room = 1 << 20
        let output = UnsafeMutablePointer<UInt8>.allocate(capacity: room)
        defer { output.deallocate() }
        var stream = compression_stream(dst_ptr: output, dst_size: room, src_ptr: UnsafePointer(output), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw SottoError.message(Self.broken) }
        defer { compression_stream_destroy(&stream) }
        var isOver = false
        while !isOver, let packed = try next() {
            let goesOn = try packed.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
                stream.src_ptr = bytes.bindMemory(to: UInt8.self).baseAddress!
                stream.src_size = packed.count
                while true {
                    stream.dst_ptr = output
                    stream.dst_size = room
                    let status = compression_stream_process(&stream, left == 0 ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                    guard status != COMPRESSION_STATUS_ERROR else { throw SottoError.message(Self.broken) }
                    let count = room - stream.dst_size
                    if count > 0, try !autoreleasepool(invoking: { try body(Data(bytes: output, count: count)) }) { return false }
                    if status == COMPRESSION_STATUS_END { isOver = true; return true }
                    if stream.src_size == 0, stream.dst_size > 0 { return true }
                }
            }
            guard goesOn else { return }
        }
        guard isOver else { throw SottoError.message(Self.broken) }
    }
}
