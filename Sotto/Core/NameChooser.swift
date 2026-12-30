import Foundation

/// Decides whether a stretch of a transcript was a Directory word.
///
/// The weights were fitted on the tuning half of the dictation benchmark
/// (docs/dictation-evaluation.md): how alike the two are in letters and in
/// sound, how sure the speech model was of what it wrote, and whether that is
/// plain English. The result is a chance from 0 to 1. Measuring the audio
/// again with a second model added nothing to that, so it is not done.
enum NameChooser {
    /// From here on the word is put in without asking.
    static let clear = 0.7
    /// Below this it is not worth a question.
            // Places that were asked about before keep their question: it does better there.
    static let doubtful = 0.12
    /// Plain words never get past this on their own: only an answer changes them.
    static let unasked = 0.65
    /// Plain words are only asked about from here on.
    static let plainDoubtful = 0.3
    /// How much an ordinary word has to sound like a name the owner says all the time.
    static let boldSound = 0.8

    static func chance(
        spelling: Double, sound: Double, sure: Double, isPlain: Bool, isSame: Bool, isOneWord: Bool, letters: Int
    ) -> Double {
        var sum = -12.59 + 3.96 * spelling + 1.4 * sound + 10.85 * max(spelling, sound) - 4.23 * sure
        sum += 2.08 * Double(min(letters, 14)) / 10
        if isSame {
            // "Neon" and "neon" are written alike: only the sentence can tell.
            sum += isPlain ? (isOneWord ? -0.83 : 5.92) : 7.65
        } else if isPlain {
            sum += -1.12 + 0.57 * sure
        }
        return 1 / (1 + exp(-sum))
    }

    /// A word swapped for a Directory word, or one that may have to be.
    struct Spot: Equatable {
        /// Words of the transcript, counted as `WordTime.split` counts them.
        var words: Range<Int>
        var heard: String
        var term: VocabularyTerm
        var chance: Double
        /// What to write there, with the ending and the marks around it.
        var text: String
        /// Only plain English stands there. Without an answer it stays.
        var isPlain = false
        /// An ordinary word where a name the owner says all the time may have been said.
        var isBold = false
        /// How much alike the two are, in letters or in sound.
        var likeness = 0.0
    }

    /// What becomes of a chance, given what is written there. The numbers were
    /// fitted on sentences about tools. In ordinary talk the same likeness is
    /// mostly an accident (`--bench ordinary`), and the cleanup model is no help
    /// with capitals: asked about "the caddy carried both bags" it said the web
    /// server, like in 42 of 102 such sentences. So plain words need more, and a
    /// plain word with the very letters of a name is left to the cleanup.
    private static func limited(_ chance: Double, _ written: [String], _ term: VocabularyTerm, isPlain: Bool, isSame: Bool) -> Double {
        if written.allSatisfy(English.isCommon) { return 0 }
        let isKnown = isPlain || written.allSatisfy(English.isKnown)
        let isOnePiece = !term.text.contains { $0 == " " || $0 == "-" }
        if isSame, written.count == 1 {
            // Only its capitals differ. "UV" may not be the tool "uv", and "shortcuts" are not the app.
            if isPlain { return 0 }
            return !term.fixCase || term.text == term.text.lowercased() && term.text.count <= 3 ? min(chance, unasked) : chance
        }
        if isSame {
            // "Red is" is not "Redis". "PG Lite" is "PGlite".
            if isOnePiece, written.contains(where: { English.isCommon($0) || $0.count == 1 && isPlain }) { return 0 }
            // "Quiet hours" is no "QuietHours". "Cloud flare" may be "Cloudflare".
            if isOnePiece, isPlain { return term.text.dropFirst().contains(where: \.isUppercase) ? 0 : min(chance, unasked) }
            // The same words, written as one name: "react admin". Only capitals and hyphens change.
            return chance
        }
        let term = VocabularyText.key(term.text)
        if written.count == 1 {
            // "WhisperX" is not "Whisper". "Theagents.md" is "AGENTS.md" with a "the" in front.
            let heard = VocabularyText.key(written[0])
            // "Assembly" alone is not "AssemblyAI".
            if isKnown, term.count > heard.count, term.hasPrefix(heard) || term.hasSuffix(heard) { return 0 }
            if !isKnown, heard.count > term.count, heard.hasPrefix(term) || heard.hasSuffix(term) && !English.isCommon(String(heard.dropLast(term.count))) { return 0 }
        } else if let first = written.first, let last = written.last {
            // "So the assistant" is not "Home Assistant": a small word at the edge has to be a part of the name.
            if English.isCommon(first), !term.hasPrefix(VocabularyText.key(first)) { return 0 }
            if English.isCommon(last), !term.hasSuffix(VocabularyText.key(last)) { return 0 }
        }
        // "Cyprus" is no plain word, but one the dictionary knows.
        guard isKnown else { return chance }
        return chance < plainDoubtful ? 0 : min(chance, unasked)
    }

    /// A word with a file ending is a file, whatever it sounds like: "openindex.ts"
    /// is not OpenCode, and neither is "open list dot t s". Only a term that is
    /// such a name itself may be meant: "Nod.js" for "Node.js".
    private static func isFile(_ words: [String], _ place: NameFinder.Place, _ term: VocabularyTerm) -> Bool {
        if SpokenForms.saysFileEnding(words, place.words.upperBound) { return true }
        for index in place.words where SpokenForms.saysFileEnding(words, index) { return true }
        for word in words[place.words] {
            guard let ending = SpokenForms.fileEnding(word) else { continue }
            let heard = VocabularyText.key(word)
            guard SpokenForms.fileEnding(term.text) == ending, place.likeness >= 0.8 || heard.hasSuffix(VocabularyText.key(term.text)) else { return true }
        }
        return false
    }

    /// The best places for Directory words, at most one per word, surest first.
    static func spots(in words: [String], sure: [Float], finder: NameFinder) -> [Spot] {
        var spots: [Spot] = []
        for place in finder.places(in: words, floor: 0.55) {
            let entry = finder.entries[place.entry]
            let written = Array(words[place.words])
            if isFile(words, place, entry.term) { continue }
            let (last, ending) = NameFinder.ending(of: written.last ?? "")
            let bare = VocabularyText.key((written.dropLast() + [last]).joined())
            let isSame = bare == VocabularyText.key(entry.term.text)
            let isPlain = written.allSatisfy(English.isPlain)
            // Only its capitals differ and it is no plain word: the Directory step does that by itself,
            // except that it never takes capitals away ("DBT" for "dbt").
            let raw = chance(
                spelling: place.spelling, sound: place.sound, sure: Double(sure[place.words].min() ?? 1), isPlain: isPlain,
                isSame: isSame, isOneWord: written.count == 1, letters: bare.isEmpty ? 0 : VocabularyText.key(entry.term.text).count)
            var chance = limited(raw, written, entry.term, isPlain: isPlain, isSame: isSame)
            // "Ask cloud to fix it" with a Claude the owner talks to all day: worth a question.
            let isBold = chance < doubtful && written.count == 1 && !isSame && finder.often.contains(entry.term.key) && place.sound >= boldSound
                && English.isKnown(written[0]) && !English.isCommon(written[0]) && ending.isEmpty
            if isBold { chance = min(max(raw, doubtful), unasked) }
            guard chance >= doubtful else { continue }
            // Several plain words that sound like a name on screen ("harbor line", Harborline)
            // stay as they are. Sound cannot tell the two apart, and neither can the cleanup
            // model: asked about 30 such sentences that meant the plain words, it took the name
            // every time (`--bench screen-names`). The owner's own Directory is not held to this.
            if place.entry >= finder.firstExtra, written.count >= 2, written.allSatisfy(English.isPlainAnywhere) { continue }
            let marks = CharacterSet(charactersIn: ".,;:!?\"()\u{201C}\u{201D}")
            let first = written[0].prefix { $0.unicodeScalars.allSatisfy(marks.contains) }
            let after = String(written.last!.reversed().prefix { $0.unicodeScalars.allSatisfy(marks.contains) }.reversed())
            spots.append(Spot(
                words: place.words, heard: written.joined(separator: " ").trimmingCharacters(in: marks), term: entry.term,
                chance: chance, text: first + entry.term.text + ending + after, isPlain: isPlain || written.allSatisfy(English.isKnown),
                isBold: isBold, likeness: place.sound))
        }
        var taken: [Spot] = []
        for spot in spots.sorted(by: { ($0.chance, $1.words.lowerBound) > ($1.chance, $0.words.lowerBound) })
        where !taken.contains(where: { $0.words.overlaps(spot.words) }) { taken.append(spot) }
        return taken
    }

    /// Puts the spots into the text.
    static func apply(_ spots: [Spot], to words: [String]) -> String {
        var words: [String?] = words
        for spot in spots {
            for index in spot.words { words[index] = nil }
            words[spot.words.lowerBound] = spot.text
        }
        return words.compactMap { $0 }.joined(separator: " ")
    }
}

/// Asks the cleanup model which of two readings a sentence means. The model
/// writes nothing: what counts is how much it leans to one letter or the other.
///
/// It leans to the second answer whatever that is, so it is asked twice, the
/// other way round the second time, and the two are added up. Together with
/// how alike the words are that settled 80 of 90 doubtful places right, against
/// 66 without asking (docs/dictation-evaluation.md).
enum NameJudge {
    /// Below 0 for what was heard, above 0 for the term. `lean` is the sum of both askings.
    static func verdict(chance: Double, lean: Double) -> Double {
        -2.24 + 1.55 * log(chance / (1 - chance)) + 0.92 * lean
    }

    /// Whether the term is put in. Plain words need a clear answer: the model
    /// likes the name even where the sentence is about something else.
    static func isTerm(_ spot: NameChooser.Spot, lean: Double) -> Bool {
        if spot.isBold { return lean > boldLean }
        return verdict(chance: spot.chance, lean: lean) > (spot.isPlain ? 2 : 1)
    }

    /// From here on an ordinary word becomes the name. The highest ordinary sentence of the
    /// tuning half of `--bench sound-pairs` had 1.4.
    static let boldLean = 1.7

    static let boldInstructions = """
        Somebody who works with software dictated one sentence. Two versions differ in one word, and both sound the same. Choose the version that makes sense as a sentence: look at the grammar and at what the word does there. Answer with one letter.
        """

    /// Both versions of the whole sentence. Next to each other they are judged far better than
    /// a marked word: picked at random, a name leans further than a word in 98 of 100 cases, and in 86 the other way.
    static func boldQuestion(_ spot: NameChooser.Spot, words: [String], turned: Bool) -> String {
        func ends(_ word: String) -> Bool { word.last.map { ".?!".contains($0) } == true }
        let first = max(0, spot.words.lowerBound - around), last = min(words.count, spot.words.upperBound + around)
        let from = words[first..<spot.words.lowerBound].lastIndex(where: ends).map { $0 + 1 } ?? first
        let to = words[(spot.words.upperBound - 1)..<last].firstIndex(where: ends).map { $0 + 1 } ?? last
        let before = Array(words[from..<spot.words.lowerBound]), after = Array(words[spot.words.upperBound..<to])
        let heard = (before + words[spot.words] + after).joined(separator: " ")
        let named = (before + [spot.text] + after).joined(separator: " ")
        return """
            \(spot.term.text) is a name from the speaker's own list, for example a tool. The word "\(spot.heard.lowercased())" is an ordinary word.
            A: \(turned ? named : heard)
            B: \(turned ? heard : named)
            """
    }

    /// Words shown on both sides.
    static let around = 25

    static let instructions = instructions(heardFirst: true)
    static let turned = instructions(heardFirst: false)

    private static func instructions(heardFirst: Bool) -> String {
        let (heard, name) = heardFirst ? ("A", "B") : ("B", "A")
        let first = heardFirst
            ? "A is what the recognizer wrote. B is a name from the speaker's own list that sounds alike."
            : "A is a name from the speaker's own list. B is what the recognizer wrote, which sounds alike."
        return """
            Somebody dictated a text and a speech recognizer wrote it down. It often mishears names of tools, products and people, and writes ordinary words or nonsense in their place. One spot is marked with [[ ]]. Choose what was really said there.
            \(first)
            Choose \(name) when the marked words are not a real word, or make no sense in the sentence, or when the sentence speaks about a tool, product or person at that spot.
            Choose \(heard) when the marked words are ordinary words that fit the sentence.
            Answer with one letter.
            """
    }

    static func question(_ spot: NameChooser.Spot, words: [String], turned: Bool = false) -> String {
        if spot.isBold { return boldQuestion(spot, words: words, turned: turned) }
        // The sentence around it is enough, and long texts take longer to read.
        let from = max(0, spot.words.lowerBound - around)
        let to = min(words.count, spot.words.upperBound + around)
        let before = words[from..<spot.words.lowerBound].joined(separator: " ")
        let after = words[spot.words.upperBound..<to].joined(separator: " ")
        let marks = CharacterSet(charactersIn: ".,;:!?\"()\u{201C}\u{201D}")
        let tail = String(words[spot.words.upperBound - 1].reversed().prefix { $0.unicodeScalars.allSatisfy(marks.contains) }.reversed())
        let about = [spot.term.kind.hint, spot.term.note.isEmpty ? nil : spot.term.note].compactMap { $0 }.joined(separator: ", ")
        let heard = "\"\(spot.heard)\" (as the recognizer wrote it)"
        let name = "\"\(spot.term.text)\" (from the dictionary\(about.isEmpty ? "" : ": " + about))"
        return """
            Text: \(before) [[\(spot.heard)]]\(tail) \(after)
            A: \(turned ? name : heard)
            B: \(turned ? heard : name)
            """
    }

    /// How far the model leans to the term, or nil when it could not be asked in time.
    static func lean(_ spot: NameChooser.Spot, words: [String], cleaner: Cleaner, within seconds: Double) async -> Double? {
        let (answers, reply) = AsyncStream<Double?>.makeStream()
        let work = Task {
            guard let one = try? await cleaner.lean(instructions: spot.isBold ? boldInstructions : instructions, prompt: question(spot, words: words), from: "A", to: "B"),
                !Task.isCancelled,
                let other = try? await cleaner.lean(instructions: spot.isBold ? boldInstructions : turned, prompt: question(spot, words: words, turned: true), from: "B", to: "A")
            else { return _ = reply.yield(nil) }
            reply.yield(one + other)
        }
        // The model may be busy with a meeting's notes. Nobody waits for that.
        let clock = Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            reply.yield(nil)
        }
        defer {
            work.cancel()
            clock.cancel()
            reply.finish()
        }
        for await answer in answers { return answer }
        return nil
    }
}
