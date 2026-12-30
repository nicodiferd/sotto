import Foundation

/// Finds the mail in what the owner chose, and hands it over one message at a
/// time. Everything is only read. Nothing is unpacked or copied to the disk.
enum MailFile {
    enum Place {
        case mbox(URL)
        case zipped(MailZip, MailZip.Entry)
        /// One message in a file of its own.
        case single(URL)
    }

    /// Where the mail is, and how much of it.
    struct Found {
        var places: [Place] = []
        var bytes: UInt64 = 0
        /// Another label or folder than the one with sent mail was there and is left out.
        var isOnlySent = false
        /// Mailboxes in a chosen folder or .zip that are not read, by name.
        var leftOut: [String] = []
    }

    /// A message is read up to here. Texts come first, attachments behind them.
    static let mostBytes = 1_500_000

    /// Mailboxes that hold sent mail, as Gmail, Apple Mail and others call them.
    private static let sentNames: Set<String> = [
        "sent", "sent mail", "sent messages", "sent items", "gesendet", "gesendete objekte", "gesendete elemente", "envoyés", "messages envoyés",
        "enviados", "elementos enviados", "posta inviata", "inviati", "verzonden", "verzonden items", "enviadas", "itens enviados", "skickat", "sendt", "wysłane",
    ]

    private static func isSent(_ name: String) -> Bool {
        let bare = name.lowercased().precomposedStringWithCanonicalMapping.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: #"\.mbo?x$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[ -]*\(?\d+\)?$"#, with: "", options: .regularExpression)
        // "Old sent mail" too.
        return sentNames.contains(bare) || bare.range(of: #"\b(?:sent|gesendet\w*|envoyés|enviados|inviata|verzonden)\b"#, options: .regularExpression) != nil
    }

    static func find(_ urls: [URL]) throws -> Found {
        var all: [(place: Place, name: String, bytes: UInt64, isChosen: Bool)] = []
        func size(_ url: URL) -> UInt64 { UInt64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        func add(_ url: URL, isChosen: Bool) throws {
            let kind = url.pathExtension.lowercased()
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return }
            if isFolder.boolValue {
                // Apple Mail's export: a folder called Sent.mbox with the mail in a file called mbox.
                let inner = url.appendingPathComponent("mbox")
                if kind == "mbox", FileManager.default.fileExists(atPath: inner.path) {
                    all.append((.mbox(inner), url.lastPathComponent, size(inner), isChosen))
                    return
                }
                let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isSymbolicLinkKey, .fileSizeKey], options: [.skipsHiddenFiles])
                for child in children.sorted(by: { $0.path < $1.path }) where (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true {
                    try Task.checkCancellation()
                    try add(child, isChosen: false)
                }
                return
            }
            switch kind {
            case "mbox", "mbx": all.append((.mbox(url), url.lastPathComponent, size(url), isChosen))
            case "eml", "emlx": all.append((.single(url), "", size(url), isChosen))
            case "zip":
                let zip: MailZip
                // Any other archive in a chosen folder is not the owner's problem.
                do { zip = try MailZip(url) } catch { if isChosen { throw error } else { return } }
                for entry in zip.entries where !entry.name.hasPrefix("__MACOSX/") {
                    let path = entry.name as NSString
                    let name = path.lastPathComponent
                    if ["mbox", "eml"].contains(path.pathExtension.lowercased()) || name == "mbox" {
                        let label = name == "mbox" ? (path.deletingLastPathComponent as NSString).lastPathComponent : path.pathExtension.lowercased() == "eml" ? "" : name
                        all.append((.zipped(zip, entry), label, entry.size, false))
                    }
                }
            default:
                // A file without an ending, as Thunderbird keeps them.
                if isChosen || url.lastPathComponent == "mbox", isMailbox(url) { all.append((.mbox(url), url.lastPathComponent, size(url), isChosen)) }
            }
        }
        var found = Found()
        var kept = all
        for url in urls {
            all = []
            try add(url, isChosen: true)
            // Next to an inbox only the sent mail matters. What was chosen by hand is read, whatever it is called.
            if all.contains(where: { isSent($0.name) }) {
                found.leftOut += all.filter { !$0.isChosen && !isSent($0.name) }.map { $0.name.isEmpty ? "single emails" : $0.name }
                all = all.filter { $0.isChosen || isSent($0.name) }
            }
            kept += all
        }
        all = kept
        found.isOnlySent = !found.leftOut.isEmpty && all.allSatisfy { isSent($0.name) }
        found.places = all.map(\.place)
        found.bytes = all.reduce(0) { $0 + min($1.bytes, 1 << 50) }
        return found
    }

    private static func isMailbox(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url), let start = try? file.read(upToCount: 5) else { return false }
        return start == Data("From ".utf8)
    }

    /// Hands over every message, at most `mostBytes` of each. `progress` goes from 0 to 1.
    static func read(_ found: Found, progress: (Double) -> Void = { _ in }, _ message: (Data) throws -> Void) throws {
        var done: UInt64 = 0
        func step(_ bytes: Int) throws {
            try Task.checkCancellation()
            done += UInt64(bytes)
            progress(min(1, Double(done) / Double(max(found.bytes, 1))))
        }
        for place in found.places {
            switch place {
            case .mbox(let url):
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                var splitter = Splitter()
                while let data = try autoreleasepool(invoking: { try file.read(upToCount: 1 << 21) }), !data.isEmpty {
                    try step(data.count)
                    try autoreleasepool { try splitter.add(data, message) }
                }
                try splitter.finish(message)
            case .zipped(let zip, let entry):
                if entry.name.lowercased().hasSuffix(".eml") {
                    var whole = Data()
                    try zip.read(entry) { data in
                        try step(data.count)
                        whole.append(data)
                        return whole.count < mostBytes
                    }
                    try message(whole.prefix(mostBytes))
                } else {
                    var splitter = Splitter()
                    try zip.read(entry) { data in
                        try step(data.count)
                        try splitter.add(data, message)
                        return true
                    }
                    try splitter.finish(message)
                }
            case .single(let url):
                try autoreleasepool {
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    var data = try file.read(upToCount: mostBytes) ?? Data()
                    try step(data.count)
                    // Apple Mail's own files start with their length.
                    if url.pathExtension.lowercased() == "emlx", let end = data.firstIndex(of: 0x0A) { data = Data(data[data.index(after: end)...]) }
                    try message(data)
                }
            }
        }
    }

    /// Cuts an mbox at the lines that start a message:
    /// "From someone@example.com Thu Jan  2 10:11:12 2025".
    struct Splitter {
        private var waiting = Data()
        private var current = Data()
        private var hasStarted = false

        private static let start = Data("From ".utf8)
        private static let marker = Data("\nFrom ".utf8)

        mutating func add(_ data: Data, _ message: (Data) throws -> Void) throws {
            waiting.append(data)
            try work(isLast: false, message)
        }

        mutating func finish(_ message: (Data) throws -> Void) throws {
            try work(isLast: true, message)
            if hasStarted, !current.isEmpty { try message(current) }
            (waiting, current, hasStarted) = (Data(), Data(), false)
        }

        private mutating func keep(_ piece: Data) {
            guard hasStarted, current.count < mostBytes else { return }
            current.append(piece.prefix(mostBytes - current.count))
        }

        private mutating func work(isLast: Bool, _ message: (Data) throws -> Void) throws {
            // Indices from zero.
            let buffer = Data(waiting)
            var from = 0
            if !hasStarted {
                guard buffer.count >= 5 || isLast else { return }
                if buffer.starts(with: Self.start) {
                    let end = buffer.firstIndex(of: 0x0A)
                    if end == nil, buffer.count < 2_000 { return }
                    (hasStarted, from) = (true, end.map { $0 + 1 } ?? 0)
                } else if let first = buffer.first, first != 0x0A, first != 0x0D {
                    // A single message without that line.
                    hasStarted = true
                } else if !buffer.isEmpty {
                    waiting = Data(buffer.drop { $0 == 0x0A || $0 == 0x0D })
                    if !waiting.isEmpty { try work(isLast: isLast, message) }
                    return
                }
            }
            var look = from
            while let hit = buffer.range(of: Self.marker, in: look..<buffer.count) {
                let line = hit.lowerBound + 1
                let near = buffer[line..<min(line + 400, buffer.count)].firstIndex(of: 0x0A)
                // No such line is that long, and nobody waits for its end.
                if near == nil, buffer.count - line >= 400 { look = line; continue }
                guard let end = near, let next = buffer[(end + 1)..<min(end + 1_000, buffer.count)].firstIndex(of: 0x0A) ?? (isLast || buffer.count - end >= 1_000 ? min(end + 1_000, buffer.count) : nil) else {
                    // The line, or the one after it, is not here yet.
                    if isLast { break }
                    keep(Data(buffer[from..<hit.lowerBound]))
                    waiting = Data(buffer[hit.lowerBound...])
                    return
                }
                guard Self.isStart(buffer[line..<end], next: buffer[(end + 1)..<next]) else {
                    look = line
                    continue
                }
                keep(Data(buffer[from..<line]))
                if !current.isEmpty { try message(current) }
                current = Data()
                (from, look) = (end + 1, end)
            }
            // The mark may be cut in two.
            let rest = isLast ? buffer.count : max(from, buffer.count - Self.marker.count)
            keep(Data(buffer[from..<rest]))
            waiting = Data(buffer[rest...])
        }

        /// A time and a year in the line, and a header behind it. "From Monday on" in a text is neither.
        private static func isStart(_ line: Data, next: Data) -> Bool {
            guard line.count < 400 else { return false }
            let text = String(decoding: line, as: UTF8.self)
            guard text.range(of: #"\d{1,2}:\d{2}.*\d{4}"#, options: .regularExpression) != nil else { return false }
            return String(decoding: next.prefix(200), as: UTF8.self).range(of: #"^>?[A-Za-z][A-Za-z0-9-]*:"#, options: .regularExpression) != nil
        }
    }
}
