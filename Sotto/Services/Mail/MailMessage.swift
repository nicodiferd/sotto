import Foundation

/// One mail, as far as Sotto needs it: who, when, and the text. Parts that
/// are attached are skipped by their heading and never decoded.
struct MailMessage {
    struct Address: Hashable, Sendable {
        var name: String
        var email: String
    }

    let headers: [String: [String]]
    private let body: Data

    init(_ data: Data) {
        let (head, body) = Self.split(data)
        headers = Self.headers(head)
        self.body = body
    }

    func header(_ name: String) -> String? { headers[name]?.first }
    var from: Address? { Self.addresses(header("from") ?? "").first }
    var to: [Address] { (headers["to"] ?? []).flatMap(Self.addresses) }
    var copied: [Address] { ["cc", "bcc"].flatMap { headers[$0] ?? [] }.flatMap(Self.addresses) }
    var subject: String { Self.decoded(header("subject") ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Gmail's labels say "Sent" for what the owner sent.
    var isLabelledSent: Bool { Self.decoded(header("x-gmail-labels") ?? "").lowercased().split(separator: ",").contains { ["sent", "gesendet"].contains($0.trimmingCharacters(in: .whitespaces)) } }
    /// Mail that came in went through other servers. What was sent from here did not yet.
    var hasArrived: Bool { headers["delivered-to"] != nil || headers["return-path"] != nil || (headers["received"]?.count ?? 0) > 1 }

    var date: Date? { header("date").flatMap(Self.date) }

    /// Sent by a program, or by a program for the owner: answers while away, invitations, newsletters.
    var isAutomatic: Bool {
        if let auto = header("auto-submitted")?.lowercased(), !auto.hasPrefix("no") { return true }
        if let kind = header("precedence")?.lowercased(), ["bulk", "junk", "list", "auto_reply", "auto-reply"].contains(where: kind.contains) { return true }
        if ["x-autoreply", "x-autorespond", "list-unsubscribe", "list-id", "x-campaign", "x-mailgun-sid", "feedback-id"].contains(where: { headers[$0] != nil }) { return true }
        if header("content-class")?.lowercased().contains("calendar") == true { return true }
        if hasCalendar(body, header("content-type") ?? "", 0) { return true }
        return subject.range(of: Self.automaticSubject, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let automaticSubject =
        #"^(?:accepted|declined|tentative(?:ly accepted)?|canceled(?: event)?|cancelled|invitation|updated invitation|automatic reply|auto(?:matische)?[- ]?(?:reply|antwort)|out of office|"#
        + #"abwesenheitsnotiz|abwesend|zugesagt|abgesagt|angenommen|abgelehnt|einladung|r[ée]ponse automatique|accept[ée]|refus[ée]|invitation|respuesta autom[áa]tica|aceptado|aceptada|rechazado|risposta automatica|accettato|read|gelesen)\s*:"#

    // MARK: Headers

    private static func split(_ data: Data) -> (Data, Data) {
        let data = Data(data)
        let ends = [Data("\r\n\r\n".utf8), Data("\n\n".utf8)].compactMap { data.range(of: $0) }
        guard let end = ends.min(by: { $0.lowerBound < $1.lowerBound }) else { return (data, Data()) }
        return (Data(data[..<end.lowerBound]), Data(data[end.upperBound...]))
    }

    private static func headers(_ data: Data) -> [String: [String]] {
        // Headers are ASCII. Those that are not are mostly UTF-8, else Latin.
        let text = (String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? "").replacingOccurrences(of: "\r\n", with: "\n")
        var result: [String: [String]] = [:]
        var name = "", value = ""
        func close() { if !name.isEmpty { result[name, default: []].append(value.trimmingCharacters(in: .whitespaces)) } }
        for line in text.split(separator: "\n") {
            if let first = line.first, first == " " || first == "\t" {
                value += " " + line.trimmingCharacters(in: .whitespaces)
            } else if let colon = line.firstIndex(of: ":") {
                close()
                name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                value = String(line[line.index(after: colon)...])
            }
        }
        close()
        return result
    }

    private static let encodedWord = try! NSRegularExpression(pattern: #"=\?([^?\s]+)\?([bBqQ])\?([^?]*)\?=(?:\s+(?==\?))?"#)

    /// "=?utf-8?Q?J=C3=B6rg?=" is "Jörg".
    static func decoded(_ text: String) -> String {
        guard text.contains("=?") else { return text }
        let whole = text as NSString
        var result = ""
        var from = 0
        // A letter may be cut in two between two encoded words of the same kind.
        var pending: (charset: String, data: Data)?
        func close() {
            if let one = pending { result += string(one.data, one.charset) }
            pending = nil
        }
        for match in encodedWord.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            if match.range.location > from {
                close()
                result += whole.substring(with: NSRange(location: from, length: match.range.location - from))
            }
            let charset = whole.substring(with: match.range(at: 1)).lowercased(), written = whole.substring(with: match.range(at: 3))
            let data = whole.substring(with: match.range(at: 2)).lowercased() == "b"
                ? Data(base64Encoded: written, options: .ignoreUnknownCharacters) ?? Data()
                : unquoted(Data(written.replacingOccurrences(of: "_", with: " ").utf8))
            if pending?.charset != charset { close() }
            pending = (charset, (pending?.data ?? Data()) + data)
            from = match.range.location + match.range.length
        }
        close()
        return result + whole.substring(from: from)
    }

    /// "Nowak, Kasia" <kasia@example.com>, tom@example.com (Tom)
    static func addresses(_ header: String) -> [Address] {
        var parts: [String] = []
        var current = ""
        var isQuoted = false, depth = 0
        var isEscaped = false
        for character in header {
            if isEscaped { current.append(character); isEscaped = false; continue }
            switch character {
            case "\\": isEscaped = true; continue
            case "\"": isQuoted.toggle()
            case "<", "(": if !isQuoted { depth += 1 }
            case ">", ")": if !isQuoted { depth = max(0, depth - 1) }
            // A group: "Friends: a@b.com, c@d.com;"
            case ":" where !isQuoted && depth == 0: current = ""; continue
            case ",", ";":
                if !isQuoted, depth == 0 {
                    parts.append(current)
                    current = ""
                    continue
                }
            default: break
            }
            current.append(character)
        }
        parts.append(current)
        return parts.compactMap { part in
            var name = "", email = ""
            if let open = part.lastIndex(of: "<"), let close = part[open...].firstIndex(of: ">") {
                name = String(part[..<open])
                email = String(part[part.index(after: open)..<close])
            } else if let open = part.firstIndex(of: "("), let close = part.lastIndex(of: ")"), open < close {
                name = String(part[part.index(after: open)..<close])
                email = String(part[..<open])
            } else {
                email = part
            }
            email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard email.contains("@"), !email.contains(" ") else { return nil }
            name = decoded(name).replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " '\t"))
            return Address(name: name.precomposedStringWithCanonicalMapping, email: email)
        }
    }

    private static let dateFormats: [DateFormatter] = ["d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm Z", "d MMM yy HH:mm:ss Z", "d MMM yyyy HH:mm:ss zzz"].map {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = $0
        return formatter
    }

    static func date(_ header: String) -> Date? {
        var text = header.replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^\s*[A-Za-z]{3,9},?\s+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return dateFormats.lazy.compactMap { $0.date(from: text) }.first
    }

    // MARK: The text

    struct Text {
        var text: String
        var isHTML = false
    }

    /// The text the sender wrote. Of two forms of the same text the formatted
    /// one says better where a quote or a signature begins.
    func text() -> Text? { text(body, header("content-type") ?? "text/plain", header("content-transfer-encoding") ?? "", header("content-disposition") ?? "", 0) }

    private static let mostText = 400_000

    private func text(_ data: Data, _ type: String, _ encoding: String, _ disposition: String, _ depth: Int) -> Text? {
        let kind = type.lowercased()
        guard depth < 8, !disposition.lowercased().hasPrefix("attachment"), Self.parameter("name", type) == nil, Self.parameter("filename", disposition) == nil else { return nil }
        if kind.hasPrefix("multipart/") {
            guard let boundary = Self.parameter("boundary", type) else { return nil }
            var plain: Text?, html: Text?
            for part in Self.parts(data, boundary) {
                let (head, body) = Self.split(part)
                let headers = Self.headers(head)
                guard let found = text(
                    body, headers["content-type"]?.first ?? "text/plain", headers["content-transfer-encoding"]?.first ?? "", headers["content-disposition"]?.first ?? "", depth + 1)
                else { continue }
                if found.isHTML { html = html ?? found } else { plain = plain ?? found }
                // Behind the text of a mixed mail come files.
                if !kind.hasPrefix("multipart/alternative") { break }
            }
            if let html, !html.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return html }
            return plain ?? html
        }
        guard kind.hasPrefix("text/plain") || kind.hasPrefix("text/html") || kind.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        var bytes = data
        switch encoding.lowercased().trimmingCharacters(in: .whitespaces) {
        case "base64": bytes = Self.unpacked(data)
        case "quoted-printable": bytes = Self.unquoted(data.prefix(Self.mostText * 2))
        default: break
        }
        var text = Self.string(Data(bytes.prefix(Self.mostText)), Self.parameter("charset", type) ?? "utf-8")
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if kind.hasPrefix("text/html") { return Text(text: MailHTML.text(text), isHTML: true) }
        // An mbox writes ">From" where a line began with "From".
        text = text.replacingOccurrences(of: #"(?m)^>(>*From )"#, with: "$1", options: .regularExpression)
        return Text(text: Self.unwrapped(text, isFlowed: Self.parameter("format", type)?.lowercased() == "flowed", dropsSpace: Self.parameter("delsp", type)?.lowercased() == "yes"))
    }

    private func hasCalendar(_ data: Data, _ type: String, _ depth: Int) -> Bool {
        let kind = type.lowercased()
        if kind.hasPrefix("text/calendar") { return true }
        guard kind.hasPrefix("multipart/"), depth < 4, let boundary = Self.parameter("boundary", type) else { return false }
        return Self.parts(data, boundary).contains { part in
            let headers = Self.headers(Self.split(part).0)
            // A calendar file somebody attached is a file.
            return headers["content-disposition"]?.first?.lowercased().hasPrefix("attachment") != true && hasCalendar(Self.split(part).1, headers["content-type"]?.first ?? "", depth + 1)
        }
    }

    private static func parts(_ data: Data, _ boundary: String) -> [Data] {
        let mark = Data(("--" + boundary).utf8)
        var parts: [Data] = []
        var from: Int?
        var look = 0
        while look < data.count, let hit = data.range(of: mark, in: look..<data.count) {
            look = hit.upperBound
            guard hit.lowerBound == 0 || data[hit.lowerBound - 1] == 0x0A else { continue }
            if let from, hit.lowerBound > from { parts.append(Data(data[from..<hit.lowerBound])) }
            // Two more dashes: that was the last one.
            if data[hit.upperBound...].prefix(2) == Data("--".utf8) { return parts }
            guard let end = data[hit.upperBound...].firstIndex(of: 0x0A) else { return parts }
            (from, look) = (end + 1, end + 1)
        }
        if let from, from < data.count { parts.append(Data(data[from...])) }
        return parts
    }

    private static func parameter(_ name: String, _ header: String) -> String? {
        guard let range = header.range(of: #"(?i)(?:^|[;\s])"# + name + #"\*?\d*\*?\s*=\s*("[^"]*"|[^;\s]+)"#, options: .regularExpression) else { return nil }
        let value = header[range].split(separator: "=", maxSplits: 1).last.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"")) }
        return value?.isEmpty == false ? value : nil
    }

    /// Cut at four letters, or none of a long one could be read.
    private static func unpacked(_ data: Data) -> Data {
        var data = data
        if data.count > mostText * 4 / 3 {
            let letters = data.prefix(mostText * 4 / 3).filter { $0 > 0x20 }
            data = Data(letters.prefix(letters.count / 4 * 4))
        }
        return Data(base64Encoded: data, options: .ignoreUnknownCharacters) ?? Data()
    }

    static func unquoted(_ data: Data) -> Data {
        guard data.contains(0x3D) else { return data }
        let bytes = [UInt8](data)
        var result = [UInt8]()
        result.reserveCapacity(bytes.count)
        func digit(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 0x30...0x39: return byte - 0x30
            case 0x41...0x46: return byte - 0x37
            case 0x61...0x66: return byte - 0x57
            default: return nil
            }
        }
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x3D {
                if i + 2 < bytes.count, let high = digit(bytes[i + 1]), let low = digit(bytes[i + 2]) {
                    result.append(high << 4 | low)
                    i += 3
                    continue
                }
                // A line that goes on.
                var end = i + 1
                while end < bytes.count, bytes[end] == 0x20 || bytes[end] == 0x09 || bytes[end] == 0x0D { end += 1 }
                if end < bytes.count, bytes[end] == 0x0A { i = end + 1; continue }
            }
            result.append(bytes[i])
            i += 1
        }
        return Data(result)
    }

    /// What the mail says it is written in, and what is likely when that is wrong.
    static func string(_ data: Data, _ charset: String) -> String {
        let name = charset.lowercased()
        if name.isEmpty || name.contains("utf-8") || name.contains("ascii") {
            // The last letter may be cut in two.
            for less in 0...3 { if let text = String(data: data.dropLast(less), encoding: .utf8) { return text } }
        }
        let known = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        if known != kCFStringEncodingInvalidId, !name.contains("utf-8"), !name.contains("ascii") {
            // Mail that calls itself Latin 1 has Windows quotes in it.
            let encoding = name == "iso-8859-1" ? String.Encoding.windowsCP1252 : String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(known))
            if let text = String(data: data, encoding: encoding) { return text }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }

    /// Signatures, quoted mail, headings and bullets begin a line of their own, however long the one before is.
    private static let startsAnew = #"^\s*(?:--|__|\x{2014}|[-*\x{2022}] |\d{1,2}[.)] |[\p{L}*]{2,12}\*?: |(?:On|Am|Le|El|Il|Op|Em|Den) .*\d|Begin forwarded)"#

    /// Plain mail is cut into lines of about 75 letters. This makes paragraphs of them again.
    static func unwrapped(_ text: String, isFlowed: Bool, dropsSpace: Bool = false) -> String {
        var result: [String] = []
        var goesOn = false
        for line in text.components(separatedBy: "\n") {
            var line = line
            if isFlowed, line.hasPrefix(" ") { line.removeFirst() }
            if goesOn, var last = result.last, !line.isEmpty, !line.hasPrefix(">"), !last.hasPrefix(">"),
                line.range(of: startsAnew, options: .regularExpression) == nil {
                if isFlowed, dropsSpace, last.hasSuffix(" ") { last.removeLast() }
                result[result.count - 1] = last + (last.hasSuffix(" ") || dropsSpace ? "" : " ") + line
            } else {
                result.append(line)
            }
            // "-- " starts a signature and is no line that goes on.
            goesOn = isFlowed && line.hasSuffix(" ") && line != "-- "
                || !isFlowed && (62...80).contains(line.count) && !line.hasPrefix(">") && line.contains(" ")
        }
        return result.joined(separator: "\n")
    }
}

/// The text of a formatted mail, without quotes and signatures that are marked
/// as such. Nothing in it is loaded or run, pictures least of all.
enum MailHTML {
    private static let hidden: Set<String> = ["head", "style", "script", "title", "blockquote", "noscript", "svg"]
    private static let single: Set<String> = ["br", "img", "hr", "input", "meta", "link", "col", "area", "base", "wbr"]
    /// Classes and ids that mail programs put on what is not the text itself.
    private static let notTheText = [
        "gmail_quote", "gmail_attr", "gmail_signature", "gmail_extra", "moz-cite-prefix", "moz-signature", "moz-forward-container", "yahoo_quoted",
        "protonmail_quote", "protonmail_signature", "outlookmessageheader", "divrplyfwdmsg", "applemailsignature", "lineBreakAtBeginningOfSignature".lowercased(), "ms-outlook-mobile-signature",
    ]
    /// Everything behind these was there before.
    private static let ends = ["appendonsend", "divrplyfwdmsg", "stopspelling", "outlookmessageheader", "mail-editor-reference-message-container"]
    private static let blocks: Set<String> = ["div", "p", "tr", "table", "ul", "ol", "li", "h1", "h2", "h3", "h4", "h5", "h6", "section", "article", "header", "footer", "pre", "center"]

    static func text(_ html: String) -> String {
        let bytes = Array(html.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count / 2)
        /// Inside something that is left out: its tag, and how many of these are open.
        var skipping: (tag: String, depth: Int)?
        var lists: [(isOrdered: Bool, count: Int)] = []
        var i = 0

        /// Where the last bullet ended: what comes next stands beside it.
        var bullet = -1
        func newline() {
            guard output.count != bullet else { return }
            while output.last == 0x20 { output.removeLast() }
            if let last = output.last, last != 0x0A { output.append(0x0A) }
        }
        func blank() {
            guard output.count != bullet else { return }
            newline()
            if !output.isEmpty, output.suffix(2) != [0x0A, 0x0A] { output.append(0x0A) }
        }
        while i < bytes.count {
            if bytes[i] == 0x3C {
                if bytes[i...].starts(with: Array("<!--".utf8)) {
                    var end = i + 4
                    while end + 2 < bytes.count, !(bytes[end] == 0x2D && bytes[end + 1] == 0x2D && bytes[end + 2] == 0x3E) { end += 1 }
                    i = min(end + 3, bytes.count)
                    continue
                }
                var end = i + 1
                var quote: UInt8?
                while end < bytes.count, quote != nil || bytes[end] != 0x3E {
                    if let open = quote { if bytes[end] == open { quote = nil } } else if (bytes[end] == 0x22 || bytes[end] == 0x27), bytes[end - 1] == 0x3D { quote = bytes[end] }
                    end += 1
                }
                let tag = String(decoding: bytes[(i + 1)..<min(end, bytes.count)], as: UTF8.self)
                i = min(end + 1, bytes.count)
                let isClosing = tag.hasPrefix("/")
                let name = String(tag.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }).lowercased()
                guard !name.isEmpty else { continue }
                if var skip = skipping {
                    if name == skip.tag, !tag.hasSuffix("/") { skip.depth += isClosing ? -1 : 1 }
                    skipping = skip.depth <= 0 ? nil : skip
                    continue
                }
                if !isClosing {
                    let marks = marks(tag)
                    if !marks.isEmpty {
                        if ends.contains(where: marks.contains) { break }
                        if !single.contains(name), notTheText.contains(where: marks.contains) { skipping = (name, 1); newline(); continue }
                    }
                    if hidden.contains(name), !tag.hasSuffix("/") { skipping = (name, 1); newline(); continue }
                }
                switch name {
                case "br":
                    while output.last == 0x20 { output.removeLast() }
                    output.append(0x0A)
                case "hr": newline()
                case "td", "th": if output.last != 0x20, output.last != 0x0A { output.append(0x20) }
                case "ul", "ol":
                    newline()
                    if isClosing { _ = lists.popLast() } else { lists.append((name == "ol", 0)) }
                case "li" where !isClosing:
                    newline()
                    if let last = lists.indices.last, lists[last].isOrdered {
                        lists[last].count += 1
                        output += Array("\(lists[last].count). ".utf8)
                    } else {
                        output += Array("- ".utf8)
                    }
                    bullet = output.count
                // Word and Outlook set paragraphs without any space between them.
                case "p": if tag.lowercased().contains("msonormal") || tag.lowercased().contains("margin:0") || tag.lowercased().contains("margin: 0") { newline() } else { blank() }
                default: if blocks.contains(name) { newline() }
                }
                continue
            }
            if skipping != nil { i += 1; continue }
            if bytes[i] == 0x26, let (text, length) = entity(bytes, i) {
                output += Array(text.utf8)
                i += length
                continue
            }
            let byte = bytes[i] == 0x0A || bytes[i] == 0x09 || bytes[i] == 0x0D ? 0x20 : bytes[i]
            // A run of spaces is one, and none starts a line.
            if byte != 0x20 || (output.last.map { $0 != 0x20 && $0 != 0x0A } ?? false) { output.append(byte) }
            i += 1
        }
        return String(decoding: output, as: UTF8.self).replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{200B}", with: "")
            .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
    }

    private static func marks(_ tag: String) -> String {
        guard tag.contains("class") || tag.contains("id") || tag.contains("CLASS") else { return "" }
        let low = tag.lowercased()
        return ["class", "id"].compactMap { name -> String? in
            guard let at = low.range(of: #"(?:^|\s)"# + name + #"\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#, options: .regularExpression) else { return nil }
            return String(low[at])
        }.joined(separator: " ")
    }

    private static let names: [String: String] = [
        "nbsp": "\u{00A0}", "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "rsquo": "\u{2019}", "lsquo": "\u{2018}", "rdquo": "\u{201D}", "ldquo": "\u{201C}",
        "bdquo": "\u{201E}", "ndash": "\u{2013}", "mdash": "\u{2014}", "hellip": "\u{2026}", "euro": "\u{20AC}", "pound": "£", "copy": "©", "auml": "ä", "ouml": "ö", "uuml": "ü",
        "Auml": "Ä", "Ouml": "Ö", "Uuml": "Ü", "szlig": "ß", "eacute": "é", "egrave": "è", "ecirc": "ê", "agrave": "à", "acirc": "â", "aacute": "á", "ccedil": "ç", "ntilde": "ñ",
        "oacute": "ó", "iacute": "í", "uacute": "ú", "ocirc": "ô", "icirc": "î", "oslash": "ø", "aring": "å", "aelig": "æ", "Eacute": "É", "bull": "\u{2022}", "middot": "·", "laquo": "«",
        "raquo": "»", "zwnj": "", "shy": "",
    ]

    private static func entity(_ bytes: [UInt8], _ at: Int) -> (String, Int)? {
        var end = at + 1
        while end < bytes.count, end - at < 12, bytes[end] != 0x3B { end += 1 }
        guard end < bytes.count, bytes[end] == 0x3B else { return nil }
        let name = String(decoding: bytes[(at + 1)..<end], as: UTF8.self)
        if name.hasPrefix("#") {
            let code = name.dropFirst().first.map { $0 == "x" || $0 == "X" } == true ? UInt32(name.dropFirst(2), radix: 16) : UInt32(name.dropFirst())
            return code.flatMap(UnicodeScalar.init).map { (String(Character($0)), end - at + 1) }
        }
        return names[name].map { ($0, end - at + 1) }
    }
}
