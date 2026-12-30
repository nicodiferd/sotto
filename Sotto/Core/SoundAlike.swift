import Foundation

/// How alike two words sound, from their spelling alone.
///
/// A rough English reading: letters become sounds, then the two rows of sounds
/// are compared with small costs for sounds that are easily confused (p and b,
/// s and z, any two vowels). Good enough to propose a name; the audio decides.
enum SoundAlike {
    /// The sounds of a word or phrase, one character each. Vowels are a, e, i, o, u;
    /// S is "sh", C is "ch", J is "j", T is "th", N is "ng".
    static func sounds(_ text: String) -> Sounds {
        var out: [Character] = []
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US")).lowercased()
        for word in folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            out += read(Array(word))
        }
        var result: [Character] = []
        for sound in out where result.last != sound { result.append(sound) }
        return Sounds(result)
    }

    private static let numbers = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
    private static let vowels = Set<Character>("aeiou")

    private static func read(_ word: [Character]) -> [Character] {
        var out: [Character] = []
        var i = 0
        func at(_ index: Int) -> Character { word.indices.contains(index) ? word[index] : " " }
        func has(_ text: String) -> Bool { i + text.count <= word.count && String(word[i..<i + text.count]) == text }
        while i < word.count {
            let letter = word[i]
            if let digit = letter.wholeNumberValue, (0...9).contains(digit) {
                out += read(Array(numbers[digit]))
                i += 1
                continue
            }
            let isStart = i == 0
            let soft = "eiy".contains(at(i + 1))
            // Groups of letters, longest first.
            if isStart, has("kn") || has("gn") || has("pn") { out.append("n"); i += 2; continue }
            if isStart, has("wr") { out.append("r"); i += 2; continue }
            if isStart, has("ps") { out.append("s"); i += 2; continue }
            if isStart, has("x") { out.append("z"); i += 1; continue }
            if has("tion") || has("sion") { out += ["S", "u", "n"]; i += 4; continue }
            if has("tch") { out.append("C"); i += 3; continue }
            if has("sch") { out += ["s", "k"]; i += 3; continue }
            if has("dge") { out.append("J"); i += 3; continue }
            if has("igh") { out.append("i"); i += 3; continue }
            if has("sh") { out.append("S"); i += 2; continue }
            if has("ch") { out.append("C"); i += 2; continue }
            if has("ph") { out.append("f"); i += 2; continue }
            if has("th") { out.append("T"); i += 2; continue }
            if has("wh") { out.append("w"); i += 2; continue }
            if has("ck") { out.append("k"); i += 2; continue }
            if has("qu") { out += ["k", "w"]; i += 2; continue }
            if has("ng"), i + 2 == word.count { out.append("N"); i += 2; continue }
            if has("gh") { if isStart { out.append("g") }; i += 2; continue }
            if has("ee") || has("ea") || has("ie") && i + 2 == word.count { out.append("i"); i += 2; continue }
            if has("oo") || has("ou") || has("ew") { out.append("u"); i += 2; continue }
            if has("ai") || has("ay") || has("ey") { out.append("e"); i += 2; continue }
            if has("au") || has("aw") || has("ow") || has("oa") { out.append("o"); i += 2; continue }
            switch letter {
            case "c": out.append(soft ? "s" : "k")
            case "q": out.append("k")
            case "x": out += ["k", "s"]
            case "g": out.append(soft && i > 0 ? "J" : "g")
            case "y": out.append(isStart && vowels.contains(at(1)) ? "y" : "i")
            case "e":
                // A silent e at the end, as in "bite", but not "the" or "me".
                if i == word.count - 1, i >= 2, !vowels.contains(at(i - 1)), word[..<(i - 1)].contains(where: vowels.contains) { break }
                out.append("e")
            case "h": if isStart || vowels.contains(at(i + 1)) { out.append("h") }
            default: out.append(letter)
            }
            i += 1
        }
        return out
    }

    private static let close: [Set<Character>] = [
        ["p", "b"], ["t", "d"], ["k", "g"], ["s", "z"], ["f", "v"], ["S", "C", "J"], ["m", "n", "N"], ["T", "t", "d", "f", "s"],
        ["w", "v"], ["l", "r", "w"], ["y", "i"], ["J", "g"], ["z", "S"], ["s", "S"],
    ]

    private static func swap(_ a: Character, _ b: Character) -> Float {
        if a == b { return 0 }
        let (x, y) = (vowels.contains(a), vowels.contains(b))
        if x && y { return 0.35 }
        return close.contains { $0.contains(a) && $0.contains(b) } ? 0.4 : 1
    }

    private static func drop(_ sound: Character) -> Float { vowels.contains(sound) ? 0.5 : sound == "h" ? 0.3 : 0.9 }

    /// The costs by letter code, 128 by 128: a long dictation is compared with a full Directory in milliseconds.
    private static let swaps: [Float] = (0..<128 * 128).map { swap(Character(UnicodeScalar(UInt8($0 / 128))), Character(UnicodeScalar(UInt8($0 % 128)))) }
    private static let drops: [Float] = (0..<128).map { drop(Character(UnicodeScalar(UInt8($0)))) }

    /// The least that `code` can cost next to these sounds: left out, or taken for the nearest of them.
    static func least(_ code: UInt8, among sounds: [UInt8]) -> Float {
        sounds.reduce(cost(leavingOut: code)) { min($0, cost(code, for: $1)) }
    }
    static func cost(leavingOut code: UInt8) -> Float { drops[Int(code)] }
    static func cost(_ code: UInt8, for other: UInt8) -> Float { swaps[Int(code) * 128 + Int(other)] }

    /// Sounds as letter codes, with what it costs to leave them all out.
    struct Sounds: Hashable {
        var codes: [UInt8] = []
        var weight: Float = 0

        init() {}
        init(_ sounds: [Character]) { for sound in sounds { append(sound.asciiValue ?? 0) } }

        mutating func append(_ code: UInt8) {
            guard code < 128, codes.last != code else { return }
            codes.append(code)
            weight += SoundAlike.drops[Int(code)]
        }

        mutating func append(_ other: Sounds) { for code in other.codes { append(code) } }
    }

    /// 1 for the same sounds, falling towards 0. Gives 0 early when `floor` is out of reach.
    static func similarity(_ a: Sounds, _ b: Sounds, floor: Double = 0) -> Double {
        let most = max(a.weight, b.weight)
        guard most > 0, min(a.weight, b.weight) > 0 else { return 0 }
        let limit = most * Float(1 - floor)
        guard abs(a.weight - b.weight) <= limit + 0.001 else { return 0 }
        // Plain loops over pointers: in a Debug build a range or an array access costs ten times the sum itself.
        let (rows, count) = (a.codes.count, b.codes.count)
        return withUnsafeTemporaryAllocation(of: Float.self, capacity: count + 1) { buffer -> Double in
            a.codes.withUnsafeBufferPointer { a in b.codes.withUnsafeBufferPointer { b in
                swaps.withUnsafeBufferPointer { swaps in drops.withUnsafeBufferPointer { drops in
                    guard let row = buffer.baseAddress, let a = a.baseAddress, let b = b.baseAddress, let swaps = swaps.baseAddress, let drops = drops.baseAddress else { return 0 }
                    row[0] = 0
                    var j = 0
                    while j < count {
                        row[j + 1] = row[j] + drops[Int(b[j])]
                        j += 1
                    }
                    var i = 0
                    while i < rows {
                        let out = drops[Int(a[i])]
                        let line = swaps + Int(a[i]) * 128
                        var diagonal = row[0]
                        var left = diagonal + out
                        row[0] = left
                        var least = left
                        j = 0
                        while j < count {
                            let y = Int(b[j])
                            let above = row[j + 1]
                            var value = diagonal + line[y]
                            if above + out < value { value = above + out }
                            if left + drops[y] < value { value = left + drops[y] }
                            diagonal = above
                            left = value
                            j += 1
                            row[j] = value
                            if value < least { least = value }
                        }
                        if least > limit { return 0 }
                        i += 1
                    }
                    return Double(max(0, 1 - row[count] / most))
                } }
            } }
        }
    }

    /// How alike two spellings are, letters and digits only, in lower case.
    static func spelling(_ a: [UInt8], _ b: [UInt8], floor: Double = 0) -> Double {
        let most = max(a.count, b.count)
        guard most > 0, Double(abs(a.count - b.count)) <= Double(most) * (1 - floor) else { return 0 }
        return 1 - Double(changes(a, b)) / Double(most)
    }

    /// The fewest letters to change, add or leave out. A whole column at a time, as
    /// the bits of a number (Myers 1999, Hyyro 2001), when the shorter one has 64 letters at most.
    static func changes(_ a: [UInt8], _ b: [UInt8]) -> Int {
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        guard !short.isEmpty else { return long.count }
        guard short.count <= 64 else { return manyChanges(a, b) }
        return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 256) { places -> Int in
            places.initialize(repeating: 0)
            return short.withUnsafeBufferPointer { short in long.withUnsafeBufferPointer { long in
                guard let places = places.baseAddress, let short = short.baseAddress, let letters = long.baseAddress else { return 0 }
                let (height, width) = (min(a.count, b.count), max(a.count, b.count))
                var index = 0
                var bit: UInt64 = 1
                while index < height {
                    places[Int(short[index])] |= bit
                    bit = bit &<< 1
                    index += 1
                }
                let last = UInt64(1) &<< UInt64(height - 1)
                var more = UInt64.max
                var fewer: UInt64 = 0
                var changes = height
                index = 0
                while index < width {
                    let same = places[Int(letters[index])]
                    let vertical = same | fewer
                    let across = (((same & more) &+ more) ^ more) | same
                    var up = fewer | ~(across | more)
                    var down = more & across
                    if up & last != 0 { changes += 1 }
                    if down & last != 0 { changes -= 1 }
                    up = (up &<< 1) | 1
                    down = down &<< 1
                    more = down | ~(vertical | up)
                    fewer = up & vertical
                    index += 1
                }
                return changes
            } }
        }
    }

    /// The same, letter by letter.
    static func manyChanges(_ a: [UInt8], _ b: [UInt8]) -> Int {
        var row = Array(0...b.count)
        for x in a {
            var diagonal = row[0]
            row[0] += 1
            for j in 0..<b.count {
                let value = min(diagonal + (x == b[j] ? 0 : 1), row[j + 1] + 1, row[j] + 1)
                diagonal = row[j + 1]
                row[j + 1] = value
            }
        }
        return row[b.count]
    }

    /// How many words a term is made of: 2 for "SoundFile" and "react-admin", 1 for "Cloudflare".
    static func parts(_ term: String) -> Int {
        let plain = spoken(term).dropFirst().first { !$0.contains("dot ") } ?? term
        return max(1, plain.split(separator: " ").count)
    }

    /// The ways a written term may be said: "index.ts" as "index dot ts",
    /// "SoundFile" as "sound file", "DBT" as "d b t".
    static func spoken(_ term: String) -> [String] {
        var ways = [term]
        // Split at capitals and digits, and read the marks between words as nothing or by name.
        var parts: [String] = []
        var current = ""
        let letters = Array(term)
        for (index, letter) in letters.enumerated() {
            let before = index > 0 ? letters[index - 1] : " "
            let after = index + 1 < letters.count ? letters[index + 1] : " "
            let isMark = !letter.isLetter && !letter.isNumber
            let isBreak = letter.isUppercase && (before.isLowercase || before.isNumber || before.isUppercase && after.isLowercase)
                || letter.isNumber != before.isNumber && !isMark && (before.isLetter || before.isNumber)
            if isMark || isBreak {
                if !current.isEmpty { parts.append(current) }
                current = ""
            }
            if isMark {
                if letter == "." { parts.append(".") } else if letter == "+" { parts.append("plus") } else if letter == "#" { parts.append("sharp") }
            } else {
                current.append(letter)
            }
        }
        if !current.isEmpty { parts.append(current) }
        let plain = parts.filter { $0 != "." }.joined(separator: " ")
        if plain != term { ways.append(plain) }
        if parts.contains(".") { ways.append(parts.map { $0 == "." ? "dot" : $0 }.joined(separator: " ")) }
        // Capitals only are often read letter by letter.
        let letterByLetter = parts.map { part in
            part.count <= 5 && part.count > 1 && (part == part.uppercased() || !part.lowercased().contains(where: { "aeiouy".contains($0) }))
                && part.contains(where: \.isLetter) ? part.uppercased().map(String.init).joined(separator: " ") : part
        }.filter { $0 != "." }.joined(separator: " ")
        if letterByLetter != plain { ways.append(letterByLetter) }
        var seen = Set<String>()
        return ways.filter { seen.insert($0.lowercased()).inserted }
    }
}
