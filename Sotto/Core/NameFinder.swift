import Foundation

/// Finds the places in a transcript that may be a Directory word heard wrong.
///
/// It only proposes. A place is worth a look when the words written there are
/// spelled like the term or sound like it; how well the term fits the sound is
/// measured afterwards (`SoundScores`).
struct NameFinder {
    struct Entry {
        let term: VocabularyTerm
        /// Every way it may be said, with its letters and its sounds.
        let forms: [(text: String, key: [UInt8], sounds: SoundAlike.Sounds)]
        let key: [UInt8]
    }

    struct Place: Hashable {
        /// Words of the transcript, counted as `WordTime.split` counts them.
        let words: Range<Int>
        /// Index into `entries`.
        let entry: Int
        let spelling: Double
        let sound: Double
        var likeness: Double { max(spelling, sound) }
    }

    /// Read the first time they are needed, which is where the names are looked
    /// for and not on the main thread.
    private let list: List
    var entries: [Entry] { list.content.entries }
    /// Entries from here on are for this one time, such as names on screen.
    let firstExtra: Int
    /// Keys of Directory words the owner says all the time, where tools are what is
    /// talked about. An ordinary word that sounds like one of them is asked about too.
    let often: Set<String>
    static let mostWords = 5
    static let mostPerSpot = 10
    /// Forty names on screen, forty of the people of a meeting and the eighty words of a project.
    static let mostExtra = 160

    /// `extra` are names for this one time, for example from the screen.
    init(terms: [VocabularyTerm], extra: [String] = [], often: Set<String> = []) {
        self.often = often
        firstExtra = terms.count
        list = List { Self.entries(terms, extra) }
    }

    private static func entries(_ terms: [VocabularyTerm], _ extra: [String]) -> [Entry] {
        let known = Set(terms.map(\.key))
        var seen = known
        // What takes no part takes no place either.
        var more: [String] = []
        for name in extra where more.count < Self.mostExtra {
            let key = VocabularyText.key(name)
            // A plain word on screen would only pull at plain words that were said.
            guard key.count >= 3, !name.split(separator: " ").allSatisfy({ English.isPlain(String($0)) }), seen.insert(key).inserted else { continue }
            more.append(name)
        }
        return (terms + more.map { VocabularyTerm(text: $0) }).map(Self.entry)
    }

    private final class List: @unchecked Sendable {
        private let lock = NSLock()
        private var made: (entries: [Entry], sieve: NameSieve)?
        private let make: () -> [Entry]
        init(_ make: @escaping () -> [Entry]) { self.make = make }

        var content: (entries: [Entry], sieve: NameSieve) {
            lock.withLock {
                if let made { return made }
                let entries = make()
                let new = (entries, NameSieve(entries.map { $0.forms.map { ($0.key, $0.sounds) } }))
                made = new
                return new
            }
        }
    }

    /// Reading a term takes a moment, and it is the same one next time.
    private static let read = NSCache<NSString, Read>()
    private final class Read {
        let entry: Entry
        init(_ entry: Entry) { self.entry = entry }
    }

    private static func entry(_ term: VocabularyTerm) -> Entry {
        let name = ([term.text] + term.aliases).joined(separator: "\u{1F}") as NSString
        if let known = read.object(forKey: name)?.entry { return Entry(term: term, forms: known.forms, key: known.key) }
        let new: Entry = {
            var seen = Set<String>()
            let ways = ([term.text] + term.aliases).flatMap(SoundAlike.spoken).filter { seen.insert($0.lowercased()).inserted }
            return Entry(
                term: term, forms: ways.map { ($0, Array(VocabularyText.key($0).utf8), SoundAlike.sounds($0)) },
                key: Array(VocabularyText.key(term.text).utf8))
        }()
        read.setObject(Read(new), forKey: name)
        return new
    }

    /// Places where `floor` or more is alike, best first per spot, at most ten terms each.
    func places(in words: [String], floor: Double) -> [Place] { search(in: words, floor: floor).places }

    /// The places, and how many ways of saying a term were compared letter by letter to find them.
    /// The sieve only leaves out what cannot reach `floor`: without it the places are the same.
    func search(in words: [String], floor: Double, isSieved: Bool = true) -> (places: [Place], compared: Int) {
        let (entries, sieve) = list.content
        guard !entries.isEmpty else { return ([], 0) }
        var compared = 0
        let all = isSieved ? [] : entries.indices.flatMap { index in
            entries[index].forms.indices.map { NameSieve.Near(entry: index, form: $0, mayLook: true, maySound: true) }
        }
        let bounds = sieve.bounds(floor: floor)
        // "Zadarma's" is looked up without its ending, which comes back afterwards.
        let bare = words.map { Self.ending(of: $0).bare }
        var read: [String: (key: [UInt8], sounds: SoundAlike.Sounds)] = [:]
        for word in bare where read[word] == nil { read[word] = (Array(VocabularyText.key(word).utf8), SoundAlike.sounds(word)) }
        let keys = bare.map { read[$0]!.key }
        let sounds = bare.map { read[$0]!.sounds }
        var found: [Range<Int>: [Place]] = [:]
        for start in words.indices where !keys[start].isEmpty {
            var key: [UInt8] = []
            var sound = SoundAlike.Sounds()
            bounds.restart()
            for end in start..<min(words.count, start + Self.mostWords) {
                // A sentence ends here: a name does not run across it.
                if end > start, let last = words[end - 1].last, ".!?".contains(last) { break }
                key += keys[end]
                let heard = sound.codes.count
                sound.append(sounds[end])
                if isSieved { bounds.add(letters: keys[end], sounds: sound.codes[heard...]) }
                guard !keys[end].isEmpty else { continue }
                let near = isSieved ? bounds.near(letters: key.count, weight: sound.weight) : all
                compared += near.count
                var last = -1
                for one in near where one.entry != last {
                    let (index, entry) = (one.entry, entries[one.entry])
                    let form = entry.forms[one.form]
                    guard one.mayLook && SoundAlike.spelling(key, form.key, floor: floor) >= floor
                        || one.maySound && SoundAlike.similarity(sound, form.sounds, floor: floor) >= floor else { continue }
                    last = index
                    // "Claude.md" is not "Claude" with something behind it.
                    if end == start, key.count > entry.key.count + 1, key.starts(with: entry.key), bare[end].contains(where: { "./@_".contains($0) }) { continue }
                    var spelled = 0.0
                    var sounded = 0.0
                    for form in entry.forms {
                        spelled = max(spelled, SoundAlike.spelling(key, form.key, floor: floor))
                        sounded = max(sounded, SoundAlike.similarity(sound, form.sounds, floor: floor))
                    }
                    found[start..<end + 1, default: []].append(
                        Place(words: start..<end + 1, entry: index, spelling: spelled, sound: sounded))
                }
            }
        }
        // Every term gets the stretch it is most like, not that stretch with a neighbour or
        // two, and none where it already stands.
        var best: [Int: [Place]] = [:]
        for place in found.values.flatMap({ $0 }).sorted(by: Self.isBetter) {
            if best[place.entry, default: []].contains(where: { $0.words.overlaps(place.words) }) { continue }
            best[place.entry, default: []].append(place)
        }
        found = [:]
        for place in best.values.flatMap({ $0 }) where !isWritten(entries[place.entry].term.text, words[place.words]) {
            found[place.words, default: []].append(place)
        }
        let places = found.values.flatMap { $0.sorted(by: Self.isBetter).prefix(Self.mostPerSpot) }
            .sorted { $0.words.lowerBound == $1.words.lowerBound ? Self.isBetter($0, $1) : $0.words.lowerBound < $1.words.lowerBound }
        return (places, compared)
    }

    /// More alike first, then fewer words. The rest only settles ties, so that the
    /// same words always give the same places.
    private static func isBetter(_ a: Place, _ b: Place) -> Bool {
        if a.likeness != b.likeness { return a.likeness > b.likeness }
        return (a.words.count, a.words.lowerBound, a.entry) < (b.words.count, b.words.lowerBound, b.entry)
    }

    /// Splits off an English ending that belongs to the sentence, not to the name.
    static func ending(of word: String) -> (bare: String, ending: String) {
        let core = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"()"))
        for ending in ["'s", "\u{2019}s"] where core.lowercased().hasSuffix(ending) && core.count > 4 {
            return (String(core.dropLast(2)), String(core.suffix(2)))
        }
        return (word, "")
    }

    /// The words are the term as it is to be written, give or take the marks around them.
    private func isWritten(_ term: String, _ words: ArraySlice<String>) -> Bool {
        let last = Self.ending(of: words.last ?? "").bare
        return (words.dropLast() + [last]).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .,;:!?\"()")) == term
    }
}
