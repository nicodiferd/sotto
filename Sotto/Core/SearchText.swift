import Foundation

/// How search reads text: which stretches count as words, and when two
/// spellings count as the same word. Pure functions, no state. The index, the
/// query and the highlighter all use these, so they can never disagree.
enum SearchText {
    struct Token {
        /// Lowercase, without accents: "Café" is "cafe".
        var text: String
        /// UTF-8 offsets in the original text.
        var start: Int
        var end: Int
        /// Words typed without a space between them share a chunk.
        var chunk: Int
        /// A second reading of words already listed: "don't" is the words
        /// "don" and "t", and also "dont". Not part of the word order.
        var joined: Bool
    }

    // MARK: Words

    private enum Class { case word, single, space, joiner, comma, period, symbol, other }

    /// Every word in the text, in order. Punctuation ends a word, but a chunk
    /// with nothing else in it ("&", an emoji) is kept as a word of its own.
    static func tokens(_ text: String) -> [Token] {
        var text = text
        return text.withUTF8 { tokens(utf8: $0) }
    }

    static func tokens(utf8 bytes: UnsafeBufferPointer<UInt8>) -> [Token] {
        var out: [Token] = []
        out.reserveCapacity(bytes.count / 5 + 1)
        let count = bytes.count
        var chunk = 0
        var chunkStart = 0
        /// Tokens of the current chunk start here in `out`.
        var chunkFirst = 0
        /// Words that read as one when their punctuation is dropped.
        var run: [Int] = []
        var runJoins = false

        func endRun() {
            if runJoins, run.count > 1, let first = run.first, let last = run.last {
                let whole = run.map { out[$0].text }.joined()
                out.append(Token(text: whole, start: out[first].start, end: out[last].end, chunk: chunk, joined: true))
            }
            run.removeAll(keepingCapacity: true)
            runJoins = false
        }

        func endChunk(at end: Int) {
            endRun()
            if out.count == chunkFirst, end > chunkStart {
                let raw = String(decoding: bytes[chunkStart..<end], as: UTF8.self)
                // Quotation marks and dashes on their own are not words.
                if raw.unicodeScalars.contains(where: { !quotes.contains($0) && !filler.contains($0) }) {
                    out.append(Token(text: fold(raw), start: chunkStart, end: end, chunk: chunk, joined: false))
                }
            }
            chunk += 1
            chunkFirst = out.count
        }

        var i = 0
        while i < count {
            let (kind, length) = classify(bytes, i)
            switch kind {
            case .space:
                if i > chunkStart { endChunk(at: i) }
                i += length
                chunkStart = i
            case .word:
                let start = i
                var ascii = bytes[i] < 0x80
                i += length
                while i < count {
                    let (next, size) = classify(bytes, i)
                    guard next == .word else { break }
                    if bytes[i] >= 0x80 { ascii = false }
                    i += size
                }
                let word = ascii
                    ? lowercased(bytes, start, i)
                    : fold(String(decoding: bytes[start..<i], as: UTF8.self))
                out.append(Token(text: word, start: start, end: i, chunk: chunk, joined: false))
                run.append(out.count - 1)
                // "C++" and "C#" are not the word "C".
                var tail = i
                while tail < count, bytes[tail] == 0x2B || bytes[tail] == 0x23 { tail += 1 }
                if tail > i, tail == count || classify(bytes, tail).0 != .word {
                    let marks = String(decoding: bytes[i..<tail], as: UTF8.self)
                    out.append(Token(text: word + marks, start: start, end: tail, chunk: chunk, joined: true))
                    i = tail
                    endRun()
                }
            case .single:
                // Scripts written without spaces: each character is a word.
                endRun()
                let raw = String(decoding: bytes[i..<i + length], as: UTF8.self)
                out.append(Token(text: fold(raw), start: i, end: i + length, chunk: chunk, joined: false))
                i += length
            case .symbol:
                endRun()
                let start = i
                i = symbolEnd(bytes, i)
                out.append(
                    Token(
                        text: String(decoding: bytes[start..<i], as: UTF8.self), start: start, end: i, chunk: chunk,
                        joined: false))
            case .joiner, .comma, .period, .other:
                let next = i + length < count ? classify(bytes, i + length).0 : .space
                if let last = run.last, out[last].end == i, next == .word {
                    let before = bytes[i - 1]
                    let after = bytes[i + length]
                    let digits = isDigit(before) && isDigit(after)
                    switch kind {
                    // "3-4" and "3.5" are not 34 and 35, but "1,000" is 1000.
                    case .joiner, .period:
                        if digits { endRun() } else { runJoins = true }
                    case .comma:
                        if digits, isThousands(bytes, i + length) { runJoins = true } else { endRun() }
                    default: endRun()
                    }
                } else {
                    endRun()
                }
                i += length
            }
        }
        if count > chunkStart { endChunk(at: count) }
        return out
    }

    private static let quotes = Set("\"'\u{201C}\u{201D}\u{201E}\u{2018}\u{2019}\u{00AB}\u{00BB}".unicodeScalars)
    private static let filler = Set("-\u{2013}\u{2014}.,;:!?\u{2026}()[]{}*_#|\u{2022}\u{00B7}\u{00A1}\u{00BF}/\\".unicodeScalars)

    private static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }

    private static func isThousands(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int) -> Bool {
        guard start + 3 <= bytes.count, isDigit(bytes[start]), isDigit(bytes[start + 1]), isDigit(bytes[start + 2])
        else { return false }
        return start + 3 == bytes.count || !isDigit(bytes[start + 3])
    }

    private static func lowercased(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int) -> String {
        String(unsafeUninitializedCapacity: end - start) { buffer in
            for index in start..<end {
                let byte = bytes[index]
                buffer[index - start] = byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte
            }
            return end - start
        }
    }

    /// What the character starting at `i` is, and its length in bytes.
    private static func classify(_ bytes: UnsafeBufferPointer<UInt8>, _ i: Int) -> (Class, Int) {
        let byte = bytes[i]
        if byte < 0x80 {
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return (.word, 1)
            case 0...0x20, 0x7F: return (.space, 1)
            case 0x27, 0x2D, 0x5F, 0x26, 0x40: return (.joiner, 1)
            case 0x2C: return (.comma, 1)
            case 0x2E: return (.period, 1)
            default: return (.other, 1)
            }
        }
        let (scalar, length) = decode(bytes, i)
        switch scalar.value {
        case 0x2019, 0x02BC, 0x2010, 0x2011, 0x00B7: return (.joiner, length)
        // Soft hyphens and zero width characters are invisible inside a word.
        case 0x00AD, 0x200B...0x200D, 0x2060, 0xFEFF: return (.word, length)
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x0E00...0x0EFF, 0x20000...0x3FFFF:
            return (.single, length)
        default: break
        }
        let properties = scalar.properties
        if properties.isWhitespace { return (.space, length) }
        switch properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
            .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .letterNumber, .otherNumber:
            return (.word, length)
        case .otherSymbol, .modifierSymbol, .currencySymbol, .mathSymbol: return (.symbol, length)
        default: return (.other, length)
        }
    }

    /// The end of one symbol. An emoji can be several characters: with a skin
    /// tone, joined to another one, or two letters that make a flag. Emoji
    /// typed next to each other are separate words.
    private static func symbolEnd(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int) -> Int {
        func isFlagLetter(_ value: UInt32) -> Bool { (0x1F1E6...0x1F1FF).contains(value) }
        let (first, length) = decode(bytes, start)
        var i = start + length
        var flag = isFlagLetter(first.value)
        var afterJoiner = false
        while i < bytes.count, bytes[i] >= 0x80 {
            let (scalar, size) = decode(bytes, i)
            switch scalar.value {
            case 0x200D: afterJoiner = true
            case 0xFE00...0xFE0F, 0x1F3FB...0x1F3FF, 0x20E3, 0xE0020...0xE007F: afterJoiner = false
            default:
                if afterJoiner, classify(bytes, i).0 == .symbol {
                    afterJoiner = false
                } else if flag, isFlagLetter(scalar.value) {
                    flag = false
                } else {
                    return i
                }
            }
            i += size
        }
        return i
    }

    private static func decode(_ bytes: UnsafeBufferPointer<UInt8>, _ i: Int) -> (Unicode.Scalar, Int) {
        let first = UInt32(bytes[i])
        let length = first >= 0xF0 ? 4 : first >= 0xE0 ? 3 : first >= 0xC0 ? 2 : 1
        guard i + length <= bytes.count else { return ("\u{FFFD}", 1) }
        var value: UInt32
        switch length {
        case 4: value = first & 0x07
        case 3: value = first & 0x0F
        case 2: value = first & 0x1F
        default: value = first
        }
        for offset in 1..<max(length, 1) { value = value << 6 | UInt32(bytes[i + offset] & 0x3F) }
        return (Unicode.Scalar(value) ?? "\u{FFFD}", length)
    }

    // MARK: Folding

    /// Letters that carry their difference in the letter itself, not in an accent.
    private static let letters: [Unicode.Scalar: String] = [
        "\u{0142}": "l", "\u{00F8}": "o", "\u{0111}": "d", "\u{00F0}": "d", "\u{00FE}": "th", "\u{00DF}": "ss",
        "\u{00E6}": "ae", "\u{0153}": "oe", "\u{0131}": "i", "\u{0127}": "h", "\u{014B}": "n", "\u{03C2}": "\u{03C3}",
    ]

    /// Lowercase, without accents, so "Łódź" and "lodz" are the same word.
    static func fold(_ word: String) -> String {
        let plain = word.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
        var out = String.UnicodeScalarView()
        var changed = false
        for scalar in plain.unicodeScalars {
            if let replacement = letters[scalar] {
                out.append(contentsOf: replacement.unicodeScalars)
                changed = true
            } else if scalar.value == 0x00AD || (0x200B...0x200D).contains(scalar.value) || scalar.value == 0x2060
                || scalar.value == 0xFEFF
            {
                changed = true
            } else {
                out.append(scalar)
            }
        }
        // A word made of nothing but invisible characters keeps them.
        // One form for letters that can be written in one piece or in several, such as Korean.
        return (changed && !out.isEmpty ? String(out) : plain).precomposedStringWithCanonicalMapping
    }

    /// A name without case, accents, spaces or punctuation, for comparing people.
    static func nameKey(_ name: String) -> String {
        let key = tokens(name).filter { !$0.joined }.map(\.text).joined()
        return key.isEmpty ? name : key
    }

    // MARK: Phrases

    /// A second reading of the words from `at` on: "dont" for "don", "t".
    struct Joint: Hashable {
        var at: Int
        var count: Int
    }

    /// The words in order, and the second readings with the words they cover.
    static func layout(_ tokens: [Token]) -> (words: [Token], joined: [Token], joints: [Joint]) {
        var words: [Token] = []
        var joined: [Token] = []
        var joints: [Joint] = []
        for token in tokens {
            guard token.joined else {
                words.append(token)
                continue
            }
            // A second reading comes right after the words it covers.
            var at = words.count
            while at > 0, words[at - 1].start >= token.start { at -= 1 }
            joined.append(token)
            joints.append(Joint(at: at, count: words.count - at))
        }
        return (words, joined, joints)
    }

    /// Every place where the parts of a phrase follow each other. A second
    /// reading stands in for the words it covers, so "dont worry" is found in
    /// "don't worry". `word` and `joint` say how well a part fits, 0 for not.
    static func runs(
        parts: Int, words: Int, joints: [Joint], word: (_ part: Int, _ position: Int) -> Int,
        joint: (_ part: Int, _ joint: Int) -> Int
    ) -> [(range: Range<Int>, quality: Int)] {
        func follow(_ part: Int, _ position: Int) -> (end: Int, quality: Int)? {
            if part == parts { return (position, 0) }
            guard position < words else { return nil }
            let quality = word(part, position)
            if quality > 0, let rest = follow(part + 1, position + 1) { return (rest.end, rest.quality + quality) }
            for index in joints.indices where joints[index].at == position && joints[index].count > 0 {
                let quality = joint(part, index)
                if quality > 0, let rest = follow(part + 1, position + joints[index].count) {
                    return (rest.end, rest.quality + quality)
                }
            }
            return nil
        }
        guard parts > 0 else { return [] }
        return (0..<words).compactMap { start in follow(0, start).map { (start..<$0.end, $0.quality / parts) } }
    }

    // MARK: Near spellings

    /// Letters inserted, dropped, replaced or swapped with a neighbour to get
    /// from one word to the other. Stops counting above `limit`.
    static func distance(_ a: [UInt32], _ b: [UInt32], limit: Int) -> Int {
        if abs(a.count - b.count) > limit { return limit + 1 }
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        let width = b.count + 1
        var before = [Int](repeating: 0, count: width)
        var previous = Array(0..<width)
        var current = [Int](repeating: 0, count: width)
        for i in 1...a.count {
            current[0] = i
            var best = i
            for j in 1...b.count {
                var value = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { value = min(value, before[j - 2] + 1) }
                current[j] = value
                best = min(best, value)
            }
            if best > limit { return limit + 1 }
            (before, previous, current) = (previous, current, before)
        }
        return previous[b.count]
    }

    /// How a word sounds, packed into a number: consonants that sound alike
    /// share a code, all vowels share one. 0 when the word is not in Latin
    /// letters. "Kristen" and "Christen" are equal, "Dana" and "Done" are not.
    static func sound(_ word: UnsafeBufferPointer<UInt8>) -> UInt64 {
        let count = word.count
        guard count >= 3, count <= 24 else { return 0 }
        for byte in word where byte < 0x61 || byte > 0x7A { return 0 }
        func at(_ index: Int) -> UInt8 { index >= 0 && index < count ? word[index] : 0 }
        func isVowel(_ byte: UInt8) -> Bool {
            byte == 0x61 || byte == 0x65 || byte == 0x69 || byte == 0x6F || byte == 0x75 || byte == 0x79
        }
        func isFront(_ byte: UInt8) -> Bool { byte == 0x65 || byte == 0x69 || byte == 0x79 }
        let vowel: UInt64 = 1
        let (b, d, f, g, j, k, l, m, n, p, r, s, sh, t, th, v, w) = (
            UInt64(2), UInt64(3), UInt64(4), UInt64(5), UInt64(6), UInt64(7), UInt64(8), UInt64(9), UInt64(10),
            UInt64(11), UInt64(12), UInt64(13), UInt64(14), UInt64(15), UInt64(16), UInt64(17), UInt64(18)
        )
        var packed: UInt64 = 0
        var last: UInt64 = 0
        var codes = 0
        func add(_ code: UInt64) {
            // Doubled letters and vowel pairs are one sound.
            guard code != last, codes < 12 else { return }
            packed = packed << 5 | code
            last = code
            codes += 1
        }
        var i = 0
        let next = at(1)
        switch word[0] {
        case 0x6B where next == 0x6E, 0x67 where next == 0x6E, 0x70 where next == 0x6E, 0x77 where next == 0x72,
            0x70 where next == 0x73: i = 1
        case 0x78: add(s); i = 1
        default: break
        }
        while i < count {
            let byte = word[i]
            let next = at(i + 1)
            switch byte {
            case 0x61, 0x6F, 0x75, 0x69: add(vowel)
            case 0x65: if i == count - 1, codes > 1, !isVowel(at(i - 1)) { break } else { add(vowel) }
            case 0x79: if i == 0, isVowel(next) { add(19) } else { add(vowel) }
            case 0x62: if i == count - 1, at(i - 1) == 0x6D { break } else { add(b) }
            case 0x63:
                if next == 0x68 {
                    let after = at(i + 2)
                    add(after == 0x72 || after == 0x6C ? k : 20)
                    i += 1
                } else {
                    add(isFront(next) ? s : k)
                }
            case 0x64: if next == 0x67, isFront(at(i + 2)) { add(j); i += 1 } else { add(d) }
            case 0x66: add(f)
            case 0x67:
                if next == 0x68 {
                    if i == 0 { add(g) }
                    i += 1
                } else {
                    add(isFront(next) ? j : g)
                }
            case 0x68: if i == 0 { add(21) }
            case 0x6A: add(j)
            case 0x71 where next == 0x75 && isVowel(at(i + 2)): add(k); add(w); i += 1
            case 0x6B, 0x71: add(k)
            case 0x6C: add(l)
            case 0x6D: add(m)
            case 0x6E: add(n)
            case 0x70: if next == 0x68 { add(f); i += 1 } else { add(p) }
            case 0x72: add(r)
            case 0x73:
                if next == 0x68 { add(sh); i += 1 }
                else if next == 0x63, at(i + 2) == 0x68 { add(s); add(k); i += 2 }
                else { add(s) }
            case 0x7A: add(s)
            case 0x74:
                if next == 0x68 { add(th); i += 1 }
                else if next == 0x69, at(i + 2) == 0x6F { add(sh) }
                else { add(t) }
            case 0x76: add(v)
            case 0x77: if isVowel(next) || i == 0 { add(w) }
            case 0x78: add(k); add(s)
            default: break
            }
            i += 1
        }
        return codes >= 2 ? packed : 0
    }
}
