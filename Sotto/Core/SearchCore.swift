import Foundation

/// One dictation, meeting or Directory entry, as the index sees it.
struct SearchItem {
    enum Source: UInt8 { case dictation, meeting, entry, quickNote, todo }

    struct Line {
        enum Field: UInt8 {
            /// What was delivered, or the original when nothing was corrected.
            case text
            /// What was first heard, when a corrected version exists.
            case original
            case spoken, title, people, note
            case entry, aliases, about
        }

        /// Unique within the item, and what the screens scroll to.
        var id: String
        var field: Field
        var text: String
        /// Seconds from the start of a meeting.
        var start: Double = 0
        /// Key into `speakers`.
        var speaker: String?
    }

    /// Unique across the index: "d:", "m:", "t:" or "q:" (a quick note) and the row's id.
    var key: String
    var source: Source
    var date: Date
    var title: String
    var lines: [Line]
    /// Names shown for the speaker keys in `lines`.
    var speakers: [String: String] = [:]
    /// Names that are only suspected, by speaker key. Never searched as if they were sure.
    var guesses: [String: String] = [:]
    /// Words that describe the whole item: the app dictated into, a meeting's
    /// title and people. They narrow a search. Only the app finds anything alone.
    var context: String = ""
    /// What a result shows of `context` besides the title: a meeting's people,
    /// or what kind of Directory entry it is.
    var with: String = ""

    var id: String { String(key.dropFirst(2)) }
    static let me = "Me"
    /// Ends the id of the line that holds what a meeting line was first heard as.
    static let firstHeard = "/heard"
}

/// One matching line.
struct SearchHit: Identifiable, Hashable {
    enum Reach: Hashable {
        /// Every word is on the line itself.
        case line
        /// Some words are in the speaker's name, the title or the app.
        case context
        /// The words are spread over nearby lines.
        case spread
    }

    var id: String { "\(item)/\(line)" }
    var item: String
    var source: SearchItem.Source
    var line: String
    var field: SearchItem.Line.Field
    var date: Date
    var title: String
    var speaker: String?
    /// Who Sotto thinks this voice may be, while nobody has said so.
    var guess: String?
    var start: Double
    var score: Int
    var reach: Reach
    /// Needed a close spelling. Always listed after exact results.
    var near: Bool
    /// Other lines with words of the query, when they are spread out.
    var nearby: [String] = []
    /// The part of the line around the match, ready to show.
    var snippet = ""
    var highlights: [SearchHighlight] = []
    /// The text goes on, with words of the query past the part shown.
    var goesOn = false
    /// The whole line, to tell whether it is still the same.
    var text = ""
    /// Words of the query found in the title and in who said it.
    var titleHighlights: [SearchHighlight] = []
    var speakerHighlights: [SearchHighlight] = []
    /// The people on the call, set when that is where a word was found.
    var with: String?
    var withHighlights: [SearchHighlight] = []

    var itemID: String { String(item.dropFirst(2)) }
}

struct SearchResults {
    /// What was typed, so a screen can tell a new answer from the last one.
    var typed = ""
    var hits: [SearchHit] = []
    /// All matching lines, also the ones past the limit.
    var total = 0
    /// How many of `total` are exact.
    var exact = 0
    /// The query with the close spellings that were accepted, for highlighting.
    var query = SearchQuery()
    /// Increases with every change to the index.
    var revision = 0
}

/// The index itself: for every word, the lines it is on. Lives in memory only,
/// because guarantee 5 leaves no room for readable text on disk. Not thread
/// safe: `SearchIndex` runs it on one queue.
final class SearchCore {
    private struct Doc {
        var id: String
        var text: String
        /// The words in order.
        var words: [UInt32]
        /// Joined readings ("dont" for "don't").
        var joined: [UInt32]
        /// Which words each joined reading covers.
        var joints: [SearchText.Joint]
    }

    private struct Name {
        var text: String
        var key: String
        var words: Doc
        var guess: String?
        var guessKey: String?
        /// "me", "s1": what the meeting calls the voice.
        var speaker = ""
    }

    private final class Entry {
        var item: SearchItem
        /// Line id to document.
        var docs: [String: UInt32]
        /// Each document's `docSpeaker` points in here.
        var speakers: [Name]
        var context: Doc
        /// Documents for spoken lines in time order.
        var order: [UInt32]

        init(item: SearchItem, docs: [String: UInt32], speakers: [Name], context: Doc, order: [UInt32]) {
            self.item = item
            self.docs = docs
            self.speakers = speakers
            self.context = context
            self.order = order
        }
    }

    private var docs: [Doc?] = []
    // What a query asks of every candidate line, apart from its text.
    private var docItem: [Int32] = []
    private var docField: [SearchItem.Line.Field] = []
    private var docStart: [Double] = []
    private var docSpeaker: [Int32] = []
    /// Position within its item, which settles ties the same way every time.
    private var docPlace: [Int32] = []
    private var freeDocs: [UInt32] = []
    private var entries: [Entry?] = []
    private var freeEntries: [Int32] = []
    private var entryIndex: [String: Int32] = [:]

    // The vocabulary. Spellings sit back to back in one byte pool, which keeps
    // a scan over every word cheap.
    private var wordIndex: [String: UInt32] = [:]
    private var postings: [[UInt32]] = []
    /// Uses in names and titles, which have no postings.
    private var held: [Int32] = []
    private var wordStart: [Int32] = []
    private var wordLength: [Int32] = []
    private var sounds: [UInt64] = []
    private var freeWords: [UInt32] = []
    private var pool: [UInt8] = []
    private var wasted = 0

    /// Directory spellings by folded text: the ways one name was heard.
    private var spellings: [String: Set<String>] = [:]

    private(set) var revision = 0
    private var expansions: [SearchQuery.Part: Expansion] = [:]

    // Reused between queries.
    private var mask: [UInt32] = []
    private var points: [Int32] = []
    private var nearMask: [UInt32] = []
    /// By word: the query words it can stand for, and the ones it stands for well.
    private var helps: [UInt32] = []
    private var answers: [UInt32] = []
    /// Stood for by the beginning of a much longer word: "chris" for "Christopher".
    private var hints: [UInt32] = []

    // MARK: Size

    var lineCount: Int { docs.count - freeDocs.count }
    var itemCount: Int { entryIndex.count }
    var wordTotal: Int { wordIndex.count }
    var isEmpty: Bool { lineCount == 0 && itemCount == 0 && wordTotal == 0 && pool.isEmpty }

    /// Whether this exact word is anywhere in the index, spelled as folded.
    func knows(_ word: String) -> Bool { wordIndex[SearchText.fold(word)] != nil }

    // MARK: Changes

    func removeAll() {
        docs = []
        docItem = []
        docField = []
        docStart = []
        docSpeaker = []
        docPlace = []
        freeDocs = []
        entries = []
        freeEntries = []
        entryIndex = [:]
        wordIndex = [:]
        postings = []
        held = []
        wordStart = []
        wordLength = []
        sounds = []
        freeWords = []
        pool = []
        wasted = 0
        spellings = [:]
        mask = []
        points = []
        nearMask = []
        helps = []
        answers = []
        hints = []
        changed()
    }

    private func changed() {
        revision += 1
        expansions.removeAll(keepingCapacity: true)
    }

    func setSpellings(_ groups: [[String]]) {
        var result: [String: Set<String>] = [:]
        for group in groups where group.count > 1 {
            for spelling in group {
                let key = SearchText.tokens(spelling).filter { !$0.joined }.map(\.text).joined()
                guard !key.isEmpty else { continue }
                result[key, default: []].formUnion(group.filter { $0 != spelling })
            }
        }
        spellings = result
        changed()
    }

    /// Adds an item, or brings it up to date. Lines that did not change are left alone.
    func upsert(_ item: SearchItem) {
        changed()
        let index: Int32
        var old: Entry?
        if let known = entryIndex[item.key] {
            index = known
            old = entries[Int(known)]
        } else if let free = freeEntries.popLast() {
            index = free
            entryIndex[item.key] = index
        } else {
            index = Int32(entries.count)
            entries.append(nil)
            entryIndex[item.key] = index
        }

        // Names and context are looked up like any word, so a rename touches no lines.
        var slots: [String: Int32] = [:]
        var speakers: [Name] = []
        for (key, name) in item.speakers.sorted(by: { $0.key < $1.key }) {
            slots[key] = Int32(speakers.count)
            speakers.append(Name(text: name, key: SearchText.nameKey(name), words: hold(name), guess: item.guesses[key],
                guessKey: item.guesses[key].map(SearchText.nameKey), speaker: key))
        }

        var kept = old?.docs ?? [:]
        var byLine: [String: UInt32] = [:]
        byLine.reserveCapacity(item.lines.count)
        var added: [SearchItem.Line] = []
        for line in item.lines {
            if let doc = kept[line.id], docField[Int(doc)] == line.field, docs[Int(doc)]?.text == line.text {
                docStart[Int(doc)] = line.start
                docSpeaker[Int(doc)] = line.speaker.flatMap { slots[$0] } ?? -1
                byLine[line.id] = doc
                kept[line.id] = nil
            } else {
                added.append(line)
            }
        }
        remove(Array(kept.values))
        for line in added where byLine[line.id] == nil {
            byLine[line.id] = add(line, to: index, speaker: line.speaker.flatMap { slots[$0] } ?? -1)
        }

        let context = hold(item.context)
        if let old {
            old.speakers.forEach { release($0.words) }
            release(old.context)
        }
        for (place, line) in item.lines.enumerated() {
            if let doc = byLine[line.id] { docPlace[Int(doc)] = Int32(place) }
        }
        var slim = item
        slim.lines = []
        let order = item.lines.filter { $0.field == .spoken }.compactMap { byLine[$0.id] }
        entries[Int(index)] = Entry(item: slim, docs: byLine, speakers: speakers, context: context, order: order)
        compact()
    }

    func remove(_ key: String) { remove([key]) }

    /// All at once: each word's list is gone through one time, however many go.
    func remove(_ keys: [String]) {
        var gone: [UInt32] = []
        let before = entryIndex.count
        for key in keys {
            guard let index = entryIndex.removeValue(forKey: key), let entry = entries[Int(index)] else { continue }
            gone.append(contentsOf: entry.docs.values)
            entry.speakers.forEach { release($0.words) }
            release(entry.context)
            entries[Int(index)] = nil
            freeEntries.append(index)
        }
        guard entryIndex.count < before else { return }
        changed()
        remove(gone)
        compact()
    }

    private func add(_ line: SearchItem.Line, to item: Int32, speaker: Int32) -> UInt32 {
        let layout = SearchText.layout(SearchText.tokens(line.text))
        let words = layout.words.map { intern($0.text) }
        let joined = layout.joined.map { intern($0.text) }
        let doc = Doc(id: line.id, text: line.text, words: words, joined: joined, joints: layout.joints)
        let id: UInt32
        if let free = freeDocs.popLast() {
            id = free
            docs[Int(id)] = doc
            docItem[Int(id)] = item
            docField[Int(id)] = line.field
            docStart[Int(id)] = line.start
            docSpeaker[Int(id)] = speaker
        } else {
            id = UInt32(docs.count)
            docs.append(doc)
            docItem.append(item)
            docField.append(line.field)
            docStart.append(line.start)
            docSpeaker.append(speaker)
            docPlace.append(0)
        }
        for list in [words, joined] {
            for word in list where postings[Int(word)].last != id { postings[Int(word)].append(id) }
        }
        return id
    }

    private func remove(_ ids: [UInt32]) {
        guard !ids.isEmpty else { return }
        var touched = Set<UInt32>()
        for id in ids {
            guard let doc = docs[Int(id)] else { continue }
            touched.formUnion(doc.words)
            touched.formUnion(doc.joined)
            docs[Int(id)] = nil
        }
        // The documents are gone from `docs`, so what is left to do is drop them from each list.
        for word in touched {
            postings[Int(word)].removeAll { docs[Int($0)] == nil }
            dropIfUnused(word)
        }
        freeDocs.append(contentsOf: ids)
    }

    // MARK: Vocabulary

    private func intern(_ word: String) -> UInt32 {
        if let known = wordIndex[word] { return known }
        var word = word
        let start = Int32(pool.count)
        let (length, sound) = word.withUTF8 { bytes -> (Int32, UInt64) in
            pool.append(contentsOf: bytes)
            return (Int32(bytes.count), SearchText.sound(bytes))
        }
        let id: UInt32
        if let free = freeWords.popLast() {
            id = free
            wordStart[Int(id)] = start
            wordLength[Int(id)] = length
            sounds[Int(id)] = sound
        } else {
            id = UInt32(postings.count)
            postings.append([])
            held.append(0)
            wordStart.append(start)
            wordLength.append(length)
            sounds.append(sound)
        }
        wordIndex[word] = id
        return id
    }

    private func hold(_ text: String) -> Doc {
        let layout = SearchText.layout(SearchText.tokens(text))
        let line = Doc(
            id: "", text: text, words: layout.words.map { intern($0.text) }, joined: layout.joined.map { intern($0.text) },
            joints: layout.joints)
        for word in line.words + line.joined { held[Int(word)] += 1 }
        return line
    }

    private func release(_ line: Doc) {
        for word in line.words + line.joined {
            held[Int(word)] -= 1
            dropIfUnused(word)
        }
    }

    /// A word nobody uses any more is wiped, not just unlinked.
    private func dropIfUnused(_ word: UInt32) {
        let index = Int(word)
        guard postings[index].isEmpty, held[index] == 0, wordLength[index] > 0 else { return }
        let (start, length) = (Int(wordStart[index]), Int(wordLength[index]))
        wordIndex[spelling(word)] = nil
        for offset in start..<start + length { pool[offset] = 0 }
        wordLength[index] = 0
        sounds[index] = 0
        postings[index] = []
        wasted += length
        freeWords.append(word)
    }

    private func spelling(_ word: UInt32) -> String {
        let start = Int(wordStart[Int(word)])
        return String(decoding: pool[start..<start + Int(wordLength[Int(word)])], as: UTF8.self)
    }

    private func compact() {
        if entryIndex.isEmpty, lineCount == 0 {
            let groups = spellings
            removeAll()
            spellings = groups
            return
        }
        guard wasted > 65_536, wasted > pool.count / 2 else { return }
        var packed: [UInt8] = []
        packed.reserveCapacity(pool.count - wasted)
        for index in wordStart.indices where wordLength[index] > 0 {
            let start = Int(wordStart[index])
            wordStart[index] = Int32(packed.count)
            packed.append(contentsOf: pool[start..<start + Int(wordLength[index])])
        }
        pool = packed
        wasted = 0
    }

    // MARK: Looking words up

    /// The words in the index that satisfy one word of the query.
    private struct Expansion {
        var words: [(word: UInt32, quality: Int32)] = []
        var near: [(word: UInt32, quality: Int32, spelling: String)] = []
    }

    private func expand(_ part: SearchQuery.Part, spelledClose: Bool) -> Expansion {
        if let known = expansions[part] { return known }
        var result = Expansion()
        var typed = part.text
        // Close spellings are for whole words of some length: "an" is close to everything.
        let letters = part.text.unicodeScalars.map(\.value)
        let wantsNear = spelledClose && letters.count >= 3
        typed.withUTF8 { typed in
            let sound = wantsNear ? SearchText.sound(typed) : 0
            var alike: [UInt32] = []
            pool.withUnsafeBufferPointer { pool in
                for index in wordLength.indices {
                    let length = Int(wordLength[index])
                    guard length > 0 else { continue }
                    if sound != 0, sounds[index] == sound { alike.append(UInt32(index)) }
                    guard length >= typed.count else { continue }
                    let start = Int(wordStart[index])
                    let word = UnsafeBufferPointer(rebasing: pool[start..<start + length])
                    let quality = part.quality(of: word, typed: typed)
                    if quality > 0 { result.words.append((UInt32(index), Int32(quality))) }
                }
            }
            result.words.sort { $0.quality > $1.quality }
            guard wantsNear else { return }
            // A word that is in the index was probably typed as meant, so only
            // words that sound the same are offered. One that is not in it is
            // probably misspelled.
            let known = result.words.contains { $0.quality >= 40 }
            let taken = Set(result.words.map(\.word))
            let limit = letters.count >= 8 ? 2 : letters.count >= 4 ? 1 : 0
            var candidates: [(word: UInt32, cost: Int)] = []
            for word in alike where !taken.contains(word) {
                let reach = letters.count >= 8 ? 3 : 2
                let cost = SearchText.distance(letters, scalars(word), limit: reach)
                if cost <= reach { candidates.append((word, max(cost - 1, 0) * 2)) }
            }
            if !known, limit > 0 {
                let seen = taken.union(candidates.map(\.word))
                for index in wordLength.indices {
                    let length = Int(wordLength[index])
                    // Two byte letters: the length check only rules out what cannot match.
                    guard length > 0, length + limit >= letters.count, length <= typed.count + limit * 2 else { continue }
                    let word = UInt32(index)
                    if seen.contains(word) { continue }
                    let cost = SearchText.distance(letters, scalars(word), limit: limit)
                    if cost <= limit { candidates.append((word, cost * 2 + 1)) }
                }
            }
            // Two letters off only when nothing is closer.
            if candidates.contains(where: { $0.cost <= 3 }) { candidates.removeAll { $0.cost > 4 } }
            candidates.sort {
                ($0.cost, -postings[Int($0.word)].count, $0.word) < ($1.cost, -postings[Int($1.word)].count, $1.word)
            }
            result.near = candidates.prefix(12).map { ($0.word, Int32(max(12, 34 - $0.cost * 4)), spelling($0.word)) }
        }
        if expansions.count > 200 { expansions.removeAll(keepingCapacity: true) }
        expansions[part] = result
        return result
    }

    private func scalars(_ word: UInt32) -> [UInt32] {
        let start = Int(wordStart[Int(word)])
        let bytes = pool[start..<start + Int(wordLength[Int(word)])]
        if bytes.allSatisfy({ $0 < 0x80 }) { return bytes.map(UInt32.init) }
        return String(decoding: bytes, as: UTF8.self).unicodeScalars.map(\.value)
    }

    // MARK: Searching

    /// A query word, resolved to the words of this index.
    private struct Resolved {
        /// Per alternative: what each word is worth, by word.
        struct Way {
            var parts: [[UInt32: Int32]]
            var near: Set<UInt32>
            var weight: Int32
            var isNear: Bool
        }
        var ways: [Way]
    }

    /// Finds the lines that have every word of the query, best first.
    func search(_ query: SearchQuery, filter: SearchFilter = SearchFilter(), limit: Int = 200) -> SearchResults {
        var results = SearchResults(query: query, revision: revision)
        guard !query.isEmpty else {
            if !filter.isEmpty { browse(filter, limit: limit, into: &results) }
            return results
        }
        var query = query
        let resolved = resolve(&query)
        results.query = query

        if mask.count < docs.count {
            mask = [UInt32](repeating: 0, count: docs.count)
            points = [Int32](repeating: 0, count: docs.count)
            nearMask = [UInt32](repeating: 0, count: docs.count)
        }
        if helps.count < postings.count {
            helps = [UInt32](repeating: 0, count: postings.count)
            answers = helps
            hints = helps
        }
        for (unit, meaning) in resolved.enumerated() {
            let bit = UInt32(1) << UInt32(unit)
            for way in meaning.ways {
                for part in way.parts {
                    for (word, quality) in part {
                        helps[Int(word)] |= bit
                        guard way.parts.count == 1, !way.isNear else { continue }
                        if quality >= 70 { answers[Int(word)] |= bit } else if quality >= 40 { hints[Int(word)] |= bit }
                    }
                }
            }
        }
        var touched: [UInt32] = []
        defer {
            for way in resolved.flatMap(\.ways) {
                for part in way.parts {
                    for word in part.keys { (helps[Int(word)], answers[Int(word)], hints[Int(word)]) = (0, 0, 0) }
                }
            }
            for doc in touched {
                mask[Int(doc)] = 0
                points[Int(doc)] = 0
                nearMask[Int(doc)] = 0
            }
        }
        /// Lines whose phrase runs on into the next lines of the same speaker.
        var runsOn: [UInt32: [UInt32]] = [:]
        let allowed = allowedItems(filter)

        func mark(_ doc: UInt32, unit: Int, quality: Int32, near: Bool) {
            let index = Int(doc)
            let bit = UInt32(1) << UInt32(unit)
            if mask[index] & bit != 0 { return }
            if mask[index] == 0 { touched.append(doc) }
            mask[index] |= bit
            points[index] += quality
            if near { nearMask[index] |= bit }
        }

        enum Place { case word(UInt32), line(UInt32) }
        for (unit, meaning) in resolved.enumerated() {
            var places: [(place: Place, quality: Int32, near: Bool)] = []
            for way in meaning.ways {
                if way.parts.count == 1 {
                    for (word, quality) in way.parts[0] {
                        places.append((.word(word), quality * way.weight / 100, way.isNear || way.near.contains(word)))
                    }
                } else {
                    for (doc, quality, next) in sequences(way) {
                        if !next.isEmpty { runsOn[doc] = next }
                        places.append((.line(doc), quality * way.weight / 100, way.isNear))
                    }
                }
            }
            // The first match of a line counts, so the best reading of the word goes first.
            places.sort { $0.near != $1.near ? !$0.near : $0.quality > $1.quality }
            for (place, quality, near) in places {
                switch place {
                case .word(let word): for doc in postings[Int(word)] { mark(doc, unit: unit, quality: quality, near: near) }
                case .line(let doc): mark(doc, unit: unit, quality: quality, near: near)
                }
            }
        }

        let full = query.units.count >= 32 ? UInt32.max : (UInt32(1) << UInt32(query.units.count)) - 1
        struct Found {
            var doc: UInt32
            var score: Int32
            var date: Date
            var start: Double
            var near: Bool
            var reach: SearchHit.Reach
        }
        var found: [Found] = []
        /// Lines of items that have some of the words, until the whole item is known.
        var partial: [Int32: [UInt32]] = [:]
        var satisfied = Set<Int32>()
        var contextCache: [Int32: [Context]] = [:]
        let several = query.units.count > 1

        for doc in touched {
            let index = Int(doc)
            let item = docItem[index]
            guard let entry = entries[Int(item)], admits(index, entry, filter: filter, allowed: allowed)
            else { continue }
            var have = mask[index]
            var score = points[index]
            var reach = SearchHit.Reach.line
            if have != full, several {
                let inherited = context(of: index, in: entry, resolved, cache: &contextCache)
                if have | inherited.all == full {
                    // Said by the person asked for is as good as naming them.
                    let speaker = inherited.speaker.sure & ~have
                    score += Int32(speaker.nonzeroBitCount) * 95 + (speaker != 0 ? 25 : 0)
                    score += Int32((inherited.all & ~have & ~speaker).nonzeroBitCount) * 45
                    have = full
                    reach = .context
                }
            }
            guard have == full else {
                if several { partial[item, default: []].append(doc) }
                continue
            }
            var close = nearMask[index]
            if close != 0, several {
                // The speaker's own name is an exact match, however close the word on the line.
                let inherited = context(of: index, in: entry, resolved, cache: &contextCache)
                let answered = close & (inherited.speaker.sure | inherited.item.sure)
                if answered != 0 {
                    close &= ~answered
                    score += Int32(answered.nonzeroBitCount) * 50
                    reach = .context
                }
            }
            let near = close != 0
            if !near { satisfied.insert(item) }
            score = score / Int32(query.units.count) + bonus(docField[index])
            if several { score += closeness(index, units: query.units.count) }
            // Scores in steps of five, so that near ties go to the most recent.
            found.append(
                Found(doc: doc, score: score / 5, date: entry.item.date, start: docStart[index], near: near, reach: reach))
        }

        let together = found.count
        var windows: [UInt32: [UInt32]] = [:]
        // The app alone finds the dictations made in it.
        for index in entries.indices {
            guard let entry = entries[index], entry.item.source == .dictation, !entry.context.words.isEmpty,
                !satisfied.contains(Int32(index)), let doc = entry.docs["text"] ?? entry.docs["original"],
                admits(Int(doc), entry, filter: filter, allowed: allowed),
                context(of: Int(doc), in: entry, resolved, cache: &contextCache).item.sure == full
            else { continue }
            satisfied.insert(Int32(index))
            found.append(Found(doc: doc, score: 8, date: entry.item.date, start: 0, near: false, reach: .context))
        }

        for (item, lines) in partial where !satisfied.contains(item) {
            guard let entry = entries[Int(item)] else { continue }
            var inherited: UInt32 = 0
            for doc in lines {
                inherited |= context(of: Int(doc), in: entry, resolved, cache: &contextCache).all
            }
            guard let window = smallestWindow(lines, full: full, inherited: inherited) else { continue }
            // Words minutes apart only matter when no line has them together.
            if together > 0, window.near || window.span > 30 { continue }
            windows[window.doc] = window.lines
            found.append(
                Found(
                    doc: window.doc,
                    score: (Int32(points[Int(window.doc)]) / Int32(query.units.count) + bonus(docField[Int(window.doc)])
                        - (window.span < 60 ? 30 : 50)) / 5,
                    date: entry.item.date, start: docStart[Int(window.doc)], near: window.near, reach: .spread))
        }

        // A dictation or Directory entry is one result, whatever number of its texts match.
        var best: [Int32: Int] = [:]
        var kept: [Found] = []
        kept.reserveCapacity(found.count)
        // Nor is what a meeting line was first heard as, when the line itself matches.
        let firstHeard = found.filter { isFirstHeard(Int($0.doc)) }
        if !firstHeard.isEmpty {
            let matching = Set(found.map(\.doc))
            let twice = Set(firstHeard.map(\.doc).filter { doc in
                entries[Int(docItem[Int(doc)])]?.docs[lineID(Int(doc))].map(matching.contains) ?? false
            })
            found.removeAll { twice.contains($0.doc) }
        }
        func ranksBefore(_ a: Found, _ b: Found) -> Bool {
            if a.near != b.near { return !a.near }
            if a.score != b.score { return a.score > b.score }
            if a.date != b.date { return a.date > b.date }
            if a.start != b.start { return a.start < b.start }
            let (x, y) = (docField[Int(a.doc)].rawValue, docField[Int(b.doc)].rawValue)
            if x != y { return x < y }
            let (p, q) = (docPlace[Int(a.doc)], docPlace[Int(b.doc)])
            if p != q { return p < q }
            return entries[Int(docItem[Int(a.doc)])]!.item.key < entries[Int(docItem[Int(b.doc)])]!.item.key
        }
        for one in found {
            let item = docItem[Int(one.doc)]
            guard filter.onePerItem || entries[Int(item)]!.item.source != .meeting else {
                kept.append(one)
                continue
            }
            if let index = best[item] {
                if ranksBefore(one, kept[index]) { kept[index] = one }
            } else {
                best[item] = kept.count
                kept.append(one)
            }
        }
        results.total = kept.count
        results.exact = kept.reduce(0) { $0 + ($1.near ? 0 : 1) }
        kept.sort(by: ranksBefore)
        results.hits = kept.prefix(limit).map { one in
            var hit = hit(
                one.doc, score: Int(one.score), near: one.near, reach: one.reach, query: query, next: runsOn[one.doc] ?? [])
            hit.nearby = (windows[one.doc] ?? runsOn[one.doc] ?? []).map { lineID(Int($0)) }
            return hit
        }
        return results
    }

    /// A line for answering a question: what a result shows, and all of its text.
    struct RankedLine {
        var hit: SearchHit
        var text: String
        var score: Double
        /// Which of the wanted words the line itself has.
        var matched: Set<Int>
    }

    /// The lines that have the most telling of the wanted words, best first.
    /// Unlike a search, a line does not need all of them.
    func rank(_ wanted: [(unit: SearchQuery.Unit, weight: Double)], filter: SearchFilter, limit: Int) -> [RankedLine] {
        guard !wanted.isEmpty, lineCount > 0 else { return [] }
        var query = SearchQuery()
        query.units = wanted.map(\.unit)
        let resolved = resolve(&query)
        let allowed = allowedItems(filter)
        var scores: [UInt32: Double] = [:]
        var matched: [UInt32: Set<Int>] = [:]
        var parts: [(sure: Set<UInt32>, worth: Double)] = []
        for (unit, meaning) in resolved.enumerated() {
            var best: [UInt32: Double] = [:]
            var sure = Set<UInt32>()
            for way in meaning.ways {
                if way.parts.count == 1 {
                    for (word, quality) in way.parts[0] {
                        if quality >= 70, !way.isNear { sure.insert(word) }
                        let quality = Double(quality * way.weight) / 10_000
                        for doc in postings[Int(word)] { best[doc] = max(best[doc] ?? 0, quality) }
                    }
                } else {
                    for place in sequences(way) {
                        let quality = Double(place.quality * way.weight) / 10_000
                        best[place.doc] = max(best[place.doc] ?? 0, quality)
                    }
                }
            }
            // A word on few lines says more about the question than one on many.
            let rarity = Double(lineCount) / Double(1 + best.count)
            let worth: Double = log(1 + rarity) * wanted[unit].weight
            parts.append((sure, worth))
            for (doc, quality) in best {
                scores[doc, default: 0] += quality * worth
                matched[doc, default: []].insert(unit)
            }
        }
        var found: [(doc: UInt32, score: Double)] = []
        for (doc, score) in scores {
            guard let entry = entries[Int(docItem[Int(doc)])], admits(Int(doc), entry, filter: filter, allowed: allowed),
                !isFirstHeard(Int(doc))
            else { continue }
            // The title and the people say what the whole meeting is about.
            var about = 0.0
            for part in parts where entry.context.words.contains(where: part.sure.contains) { about += part.worth * 0.35 }
            found.append((doc, score + about))
        }
        found.sort { (a: (doc: UInt32, score: Double), b: (doc: UInt32, score: Double)) -> Bool in
            if a.score != b.score { return a.score > b.score }
            let first: Entry = entries[Int(docItem[Int(a.doc)])]!
            let second: Entry = entries[Int(docItem[Int(b.doc)])]!
            if first.item.date != second.item.date { return first.item.date > second.item.date }
            if first.item.key != second.item.key { return first.item.key < second.item.key }
            return docPlace[Int(a.doc)] < docPlace[Int(b.doc)]
        }
        return found.prefix(limit).map { one -> RankedLine in
            let shown = hit(one.doc, score: Int(one.score * 10), near: false, reach: .line, query: query, next: [])
            return RankedLine(hit: shown, text: docs[Int(one.doc)]!.text, score: one.score, matched: matched[one.doc] ?? [])
        }
    }

    /// What a meeting line was first heard as: a way to find that line, not a line.
    private func isFirstHeard(_ doc: Int) -> Bool {
        docField[doc] == .original && entries[Int(docItem[doc])]?.item.source == .meeting
    }

    private func lineID(_ doc: Int) -> String {
        let id = docs[doc]!.id
        return isFirstHeard(doc) ? String(id.dropLast(SearchItem.firstHeard.count)) : id
    }

    /// Every line of one dictation or meeting, in reading order.
    func lines(of item: String) -> [RankedLine] {
        guard let index = entryIndex[item], let entry = entries[Int(index)] else { return [] }
        return entry.docs.values.filter { !isFirstHeard(Int($0)) }.sorted { docPlace[Int($0)] < docPlace[Int($1)] }.map {
            RankedLine(
                hit: hit($0, score: 0, near: false, reach: .line, query: SearchQuery(), next: []), text: docs[Int($0)]!.text,
                score: 0, matched: [])
        }
    }

    /// One voice of a meeting: the name shown, how much it says and where it starts.
    struct Voice {
        /// "me", "s1": what the meeting calls it.
        var speaker: String
        var name: String
        var key: String
        var guess: String?
        var lines = 0
        var first: (line: String, start: Double)?
    }

    /// The voices of every meeting, by index key.
    func voices() -> [String: [Voice]] {
        var found: [String: [Voice]] = [:]
        found.reserveCapacity(entryIndex.count)
        for entry in entries {
            guard let entry, entry.item.source == .meeting else { continue }
            var voices = entry.speakers.map { Voice(speaker: $0.speaker, name: $0.text, key: $0.key, guess: $0.guess) }
            for doc in entry.order {
                let speaker = Int(docSpeaker[Int(doc)])
                guard speaker >= 0 else { continue }
                if voices[speaker].lines == 0 { voices[speaker].first = (docs[Int(doc)]?.id ?? "", docStart[Int(doc)]) }
                voices[speaker].lines += 1
            }
            found[entry.item.key] = voices
        }
        return found
    }

    /// One line as a result, without anything to highlight.
    func hit(item: String, line: String) -> SearchHit? {
        guard let index = entryIndex[item], let doc = entries[Int(index)]?.docs[line] else { return nil }
        return hit(doc, score: 0, near: false, reach: .line, query: SearchQuery(), next: [])
    }

    /// The notes of a meeting, line by line.
    func notes(of item: String) -> [(line: String, text: String)] {
        guard let index = entryIndex[item], let entry = entries[Int(index)] else { return [] }
        return entry.docs.values.filter { docField[Int($0)] == .note }.sorted { docPlace[Int($0)] < docPlace[Int($1)] }
            .compactMap { doc in docs[Int(doc)].map { ($0.id, $0.text) } }
    }

    /// What one voice says in a meeting, in order.
    func spoken(in item: String, by name: String) -> [(line: String, text: String)] {
        guard let index = entryIndex[item], let entry = entries[Int(index)] else { return [] }
        let speakers = Set(entry.speakers.indices.filter { entry.speakers[$0].text == name }.map(Int32.init))
        return entry.order.filter { speakers.contains(docSpeaker[Int($0)]) }.compactMap { doc in docs[Int(doc)].map { ($0.id, $0.text) } }
    }

    /// The keys of all meetings the filter lets through, newest first.
    func meetings(_ filter: SearchFilter) -> [String] {
        var found: [(key: String, date: Date)] = []
        for entry in entries {
            guard let item = entry?.item, item.source == .meeting else { continue }
            if let from = filter.from, item.date < from { continue }
            if let to = filter.to, item.date >= to { continue }
            found.append((item.key, item.date))
        }
        found.sort { $0.date != $1.date ? $0.date > $1.date : $0.key < $1.key }
        return found.map(\.key)
    }

    /// Fills in the words of this index that each query word stands for.
    private func resolve(_ query: inout SearchQuery) -> [Resolved] {
        var resolved: [Resolved] = []
        for unit in query.units.indices {
            // Other spellings the Directory lists for this name.
            if !query.units[unit].quoted, let others = spellings[query.units[unit].key] {
                for other in others.sorted() {
                    let words = SearchText.tokens(other).filter { !$0.joined }.map { SearchQuery.Part(text: $0.text) }
                    if !words.isEmpty {
                        query.units[unit].alternatives.append(.init(parts: words, weight: 34, near: true))
                    }
                }
            }
            var ways: [Resolved.Way] = []
            for alternative in query.units[unit].alternatives.indices {
                var way = query.units[unit].alternatives[alternative]
                var parts: [[UInt32: Int32]] = []
                var nearWords = Set<UInt32>()
                let single = way.parts.count == 1
                for part in way.parts.indices {
                    let plain = way.parts[part]
                    let expansion = expand(plain, spelledClose: single && !query.units[unit].quoted && !way.near)
                    var worth = Dictionary(expansion.words.map { ($0.word, $0.quality) }, uniquingKeysWith: max)
                    for near in expansion.near where worth[near.word] == nil {
                        worth[near.word] = near.quality
                        nearWords.insert(near.word)
                        way.parts[part].near[near.spelling] = Int(near.quality)
                    }
                    parts.append(worth)
                }
                query.units[unit].alternatives[alternative] = way
                ways.append(.init(parts: parts, near: nearWords, weight: Int32(way.weight), isNear: way.near))
            }
            resolved.append(Resolved(ways: ways))
        }
        return resolved
    }

    /// Lines where the words follow each other, also when pauses cut the phrase
    /// and the same person went on in the next lines. `next` lists those.
    private func sequences(_ way: Resolved.Way) -> [(doc: UInt32, quality: Int32, next: [UInt32])] {
        let parts = way.parts
        guard parts.allSatisfy({ !$0.isEmpty }) else { return [] }
        func uses(_ part: [UInt32: Int32]) -> Int { part.keys.reduce(0) { $0 + postings[Int($1)].count } }
        let rarest = parts.indices.min { uses(parts[$0]) < uses(parts[$1]) }!
        var candidates = Set<UInt32>()
        for word in parts[rarest].keys { candidates.formUnion(postings[Int(word)]) }
        var out: [(doc: UInt32, quality: Int32, next: [UInt32])] = []
        var crossing = Set<UInt32>()
        for doc in candidates {
            guard let line = docs[Int(doc)] else { continue }
            if let best = Self.runs(parts, in: line).map(\.quality).max() {
                out.append((doc, Int32(best), []))
                continue
            }
            guard docField[Int(doc)] == .spoken else { continue }
            let chain = chain(around: doc, words: parts.count - 1)
            guard chain.count > 1 else { continue }
            var joined = Doc(id: "", text: "", words: [], joined: [], joints: [])
            var owners: [UInt32] = []
            for id in chain {
                guard let piece = docs[Int(id)] else { continue }
                let shift = joined.words.count
                joined.words += piece.words
                joined.joined += piece.joined
                joined.joints += piece.joints.map { .init(at: $0.at + shift, count: $0.count) }
                owners += Array(repeating: id, count: piece.words.count)
            }
            for run in Self.runs(parts, in: joined) {
                let first = owners[run.range.lowerBound]
                var next: [UInt32] = []
                for id in owners[run.range] where id != first && next.last != id { next.append(id) }
                if !next.isEmpty, crossing.insert(first).inserted { out.append((first, Int32(run.quality), next)) }
            }
        }
        return out
    }

    private static func runs(_ parts: [[UInt32: Int32]], in line: Doc) -> [(range: Range<Int>, quality: Int)] {
        SearchText.runs(
            parts: parts.count, words: line.words.count, joints: line.joints,
            word: { Int(parts[$0][line.words[$1]] ?? 0) }, joint: { Int(parts[$0][line.joined[$1]] ?? 0) })
    }

    /// The line with the ones the same person said right before and after it,
    /// as far as a phrase with `words` more words can reach.
    private func chain(around doc: UInt32, words: Int) -> [UInt32] {
        guard let order = entries[Int(docItem[Int(doc)])]?.order else { return [doc] }
        // `order` is sorted by start time; several lines may share one.
        var low = 0
        var high = order.count
        while low < high {
            let middle = (low + high) / 2
            if docStart[Int(order[middle])] < docStart[Int(doc)] { low = middle + 1 } else { high = middle }
        }
        while low < order.count, order[low] != doc { low += 1 }
        guard low < order.count else { return [doc] }
        var chain = [doc]
        for step in [-1, 1] {
            var missing = words
            var at = low + step
            while missing > 0, order.indices.contains(at), docSpeaker[Int(order[at])] == docSpeaker[Int(doc)] {
                if step < 0 { chain.insert(order[at], at: 0) } else { chain.append(order[at]) }
                // A joined word can use up several words for one part of the phrase.
                if let line = docs[Int(order[at])] {
                    missing -= line.words.isEmpty ? 0 : max(1, line.words.count - line.joints.reduce(0) { $0 + max(0, $1.count - 1) })
                }
                at += step
            }
        }
        return chain
    }

    /// Query words answered by a name, a title or an app.
    private struct Context {
        var sure: UInt32 = 0
        /// Only by the beginning of a longer word.
        var loose: UInt32 = 0
    }

    /// Which query words the speaker's name, the title or the app answer.
    private func context(of doc: Int, in entry: Entry, _ resolved: [Resolved], cache: inout [Int32: [Context]])
        -> (item: Context, speaker: Context, all: UInt32)
    {
        func bits(_ line: Doc) -> Context {
            var result = Context()
            for word in line.words + line.joined {
                result.sure |= answers[Int(word)]
                result.loose |= hints[Int(word)]
            }
            for (unit, meaning) in resolved.enumerated() where result.sure & (1 << UInt32(unit)) == 0 {
                if meaning.ways.contains(where: { !$0.isNear && $0.parts.count > 1 && !Self.runs($0.parts, in: line).isEmpty }) {
                    result.sure |= 1 << UInt32(unit)
                }
            }
            return result
        }
        // The item first, then each of its speakers.
        let known = cache[docItem[doc]] ?? {
            let made = [bits(entry.context)] + entry.speakers.map { bits($0.words) }
            cache[docItem[doc]] = made
            return made
        }()
        let speaker = docSpeaker[doc] >= 0 ? known[Int(docSpeaker[doc]) + 1] : Context()
        return (known[0], speaker, known[0].sure | known[0].loose | speaker.sure | speaker.loose)
    }

    /// The shortest stretch of lines that has every word, and the line in it to show.
    private func smallestWindow(_ lines: [UInt32], full: UInt32, inherited: UInt32)
        -> (doc: UInt32, span: Double, near: Bool, lines: [UInt32])?
    {
        let reachable = lines.reduce(inherited) { $0 | mask[Int($1)] }
        guard reachable == full else { return nil }
        let sorted = lines.sorted { (docStart[Int($0)], docPlace[Int($0)]) < (docStart[Int($1)], docPlace[Int($1)]) }
        var counts = [Int](repeating: 0, count: 32)
        var have = inherited
        func change(_ doc: UInt32, by step: Int) {
            for bit in 0..<32 where mask[Int(doc)] & (1 << UInt32(bit)) != 0 {
                counts[bit] += step
                if counts[bit] == 0, inherited & (1 << UInt32(bit)) == 0 { have &= ~(1 << UInt32(bit)) }
                if counts[bit] > 0 { have |= 1 << UInt32(bit) }
            }
        }
        var left = 0
        var best: (range: ClosedRange<Int>, span: Double)?
        for right in sorted.indices {
            change(sorted[right], by: 1)
            while have == full, left <= right {
                let span = docStart[Int(sorted[right])] - docStart[Int(sorted[left])]
                if best == nil || span < best!.span { best = (left...right, span) }
                change(sorted[left], by: -1)
                left += 1
            }
        }
        guard let best else { return nil }
        let window = sorted[best.range]
        let doc = window.max {
            let (a, b) = (mask[Int($0)].nonzeroBitCount, mask[Int($1)].nonzeroBitCount)
            if a != b { return a < b }
            let (x, y) = (points[Int($0)], points[Int($1)])
            return x != y ? x < y : docPlace[Int($0)] > docPlace[Int($1)]
        }!
        return (doc, best.span, window.contains { nearMask[Int($0)] != 0 }, Array(window))
    }

    private func bonus(_ field: SearchItem.Line.Field) -> Int32 {
        switch field {
        case .title, .entry: return 12
        case .people: return 8
        case .original: return -5
        default: return 0
        }
    }

    /// Up to 30 points for words that are together and in the order typed.
    private func closeness(_ doc: Int, units: Int) -> Int32 {
        guard let line = docs[doc] else { return 0 }
        return withUnsafeTemporaryAllocation(of: Int.self, capacity: units) { last -> Int32 in
            last.initialize(repeating: -1)
            var best = Int.max
            var inOrder = false
            var joint = 0
            for (position, word) in line.words.enumerated() {
                var bits = helps[Int(word)]
                while joint < line.joints.count, line.joints[joint].at <= position {
                    bits |= helps[Int(line.joined[joint])]
                    joint += 1
                }
                guard bits != 0 else { continue }
                while bits != 0 {
                    last[bits.trailingZeroBitCount] = position
                    bits &= bits - 1
                }
                var first = Int.max
                var ascending = true
                for unit in 0..<units {
                    first = min(first, last[unit])
                    if unit > 0, last[unit] < last[unit - 1] { ascending = false }
                }
                let span = position - first + 1
                guard first >= 0, span < best || (span == best && ascending) else { continue }
                best = span
                inOrder = ascending
            }
            guard best != Int.max else { return 0 }
            let gap = max(0, best - units)
            return max(0, 20 - Int32(min(gap, 20)) * 2) + (inOrder && gap == 0 ? 10 : 0)
        }
    }

    // MARK: Filters

    private func allowedItems(_ filter: SearchFilter) -> Int32? {
        guard let item = filter.item else { return nil }
        return entryIndex[item] ?? -1
    }

    private func admits(_ doc: Int, _ entry: Entry, filter: SearchFilter, allowed: Int32?) -> Bool {
        if let allowed, docItem[doc] != allowed { return false }
        if let source = filter.source, entry.item.source != source { return false }
        if let kind = filter.kind {
            switch kind {
            case .dictations: guard entry.item.source == .dictation else { return false }
            case .meetings: guard entry.item.source == .meeting, docField[doc] != .note else { return false }
            case .notes: guard docField[doc] == .note || entry.item.source == .quickNote || entry.item.source == .todo else { return false }
            case .directory: guard entry.item.source == .entry else { return false }
            }
        }
        if let from = filter.from, entry.item.date < from { return false }
        if let to = filter.to, entry.item.date >= to { return false }
        if let person = filter.person {
            guard docSpeaker[doc] >= 0, entry.speakers[Int(docSpeaker[doc])].key == person else { return false }
        }
        if let people = filter.people {
            guard docSpeaker[doc] >= 0 else { return false }
            let name = entry.speakers[Int(docSpeaker[doc])]
            guard people.contains(name.key) || (filter.includesGuesses && name.guessKey.map(people.contains) ?? false) else { return false }
        }
        return true
    }

    /// No words typed, only filters: the newest lines that pass them.
    private func browse(_ filter: SearchFilter, limit: Int, into results: inout SearchResults) {
        let allowed = allowedItems(filter)
        for entry in entries.compactMap({ $0 }).sorted(by: { $0.item.date > $1.item.date }) {
            var lines = entry.docs.values.filter { doc in
                docField[Int(doc)] != .original && admits(Int(doc), entry, filter: filter, allowed: allowed)
            }
            lines.sort {
                let (a, b) = (Int($0), Int($1))
                return (docStart[a], docField[a].rawValue, $0) < (docStart[b], docField[b].rawValue, $1)
            }
            if entry.item.source != .meeting { lines = Array(lines.prefix(1)) }
            results.total += lines.count
            for doc in lines.prefix(max(0, limit - results.hits.count)) {
                results.hits.append(hit(doc, score: 0, near: false, reach: .line, query: SearchQuery(), next: []))
            }
        }
        results.exact = results.total
    }

    /// Everyone who said something, by the name shown for them, with their
    /// number of lines. "Me" comes first, then who spoke most.
    func people() -> [(key: String, name: String, lines: Int)] {
        var found: [String: (name: String, lines: Int)] = [:]
        for entry in entries.compactMap({ $0 }) {
            for doc in entry.docs.values {
                guard docSpeaker[Int(doc)] >= 0, !isFirstHeard(Int(doc)) else { continue }
                let name = entry.speakers[Int(docSpeaker[Int(doc)])]
                found[name.key, default: (name.text, 0)].lines += 1
            }
        }
        let me = SearchText.nameKey(SearchItem.me)
        return found.map { (key: $0.key, name: $0.value.name, lines: $0.value.lines) }
            .sorted { ($0.key == me ? 0 : 1, -$0.lines, $0.name) < ($1.key == me ? 0 : 1, -$1.lines, $1.name) }
    }

    // MARK: Results

    private func hit(
        _ doc: UInt32, score: Int, near: Bool, reach: SearchHit.Reach, query: SearchQuery, next: [UInt32]
    ) -> SearchHit {
        let line = docs[Int(doc)]!
        let entry = entries[Int(docItem[Int(doc)])]!
        var text = line.text
        for more in next { text += " " + (docs[Int(more)]?.text ?? "") }
        var hit = SearchHit(
            item: entry.item.key, source: entry.item.source, line: lineID(Int(doc)), field: docField[Int(doc)],
            date: entry.item.date, title: entry.item.title,
            speaker: docSpeaker[Int(doc)] >= 0 ? entry.speakers[Int(docSpeaker[Int(doc)])].text : nil,
            start: docStart[Int(doc)],
            score: score, reach: reach, near: near)
        (hit.snippet, hit.highlights) = Self.snippet(text, query: query)
        hit.text = line.text
        if docSpeaker[Int(doc)] >= 0 { hit.guess = entry.speakers[Int(docSpeaker[Int(doc)])].guess }
        guard !query.isEmpty else { return hit }
        hit.goesOn = !query.answered(by: text).isSubset(of: query.answered(by: hit.snippet))
        hit.titleHighlights = query.highlights(in: hit.title)
        hit.speakerHighlights = query.highlights(in: hit.speaker ?? "")
        let shown = query.answered(by: text).union(query.answered(by: hit.title)).union(query.answered(by: hit.speaker ?? ""))
        if shown.count < query.units.count, !query.answered(by: entry.item.with).subtracting(shown).isEmpty {
            hit.with = entry.item.with
            hit.withHighlights = query.highlights(in: entry.item.with)
        }
        return hit
    }

    /// About two rows of text, starting a little before the first match.
    static func snippet(_ text: String, query: SearchQuery, length: Int = 180) -> (String, [SearchHighlight]) {
        let flat = text.contains("\n") ? text.split(whereSeparator: \.isNewline).joined(separator: " ") : text
        let all = query.highlights(in: flat)
        guard flat.count > length else { return (flat, all) }
        // Start where the most different matches fall within reach.
        let first = all.max { a, b in
            func reached(_ from: SearchHighlight) -> Int {
                guard let end = flat.index(from.range.lowerBound, offsetBy: length - 50, limitedBy: flat.endIndex)
                else { return all.filter { $0.range.lowerBound >= from.range.lowerBound }.count }
                return Set(
                    all.filter { $0.range.lowerBound >= from.range.lowerBound && $0.range.upperBound <= end }
                        .map { flat[$0.range].lowercased() }).count
            }
            let (x, y) = (reached(a), reached(b))
            return x != y ? x < y : a.range.lowerBound > b.range.lowerBound
        }
        var start = first.flatMap { flat.index($0.range.lowerBound, offsetBy: -50, limitedBy: flat.startIndex) }
            ?? flat.startIndex
        if start > flat.startIndex {
            // Begin at a word.
            let space = flat[start...].firstIndex { $0 == " " }.map { flat.index(after: $0) } ?? start
            if let first, space <= first.range.lowerBound { start = space }
        }
        let end = flat.index(start, offsetBy: length, limitedBy: flat.endIndex) ?? flat.endIndex
        let piece = (start > flat.startIndex ? "\u{2026}" : "") + flat[start..<end] + (end < flat.endIndex ? "\u{2026}" : "")
        return (piece, query.highlights(in: piece))
    }
}
