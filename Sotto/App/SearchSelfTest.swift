import AppKit
import SwiftUI

/// Checks for search: reading words, finding them, staying current, and
/// leaving nothing readable on disk. All names and sentences are made up.
extension SelfTest {
    static func searchChecks(_ model: AppModel) async {
        wordChecks()
        findChecks()
        everyWordChecks()
        choiceChecks()
        await storeSearchChecks(model)
        await responsivenessChecks()
    }

    // MARK: Reading text

    private static func wordChecks() {
        func words(_ text: String) -> [String] { SearchText.tokens(text).map(\.text) }
        check("words are read without case, accents or punctuation",
            words("Ask Zo\u{EB} (in \u{141}\u{F3}d\u{17A}), a stra\u{DF}e!") == ["ask", "zoe", "in", "lodz", "a", "strasse"],
            "\(words("Ask Zo\u{EB} (in \u{141}\u{F3}d\u{17A}), a stra\u{DF}e!"))")
        check("decomposed accents are the same word", words("Zoe\u{308}") == words("Zo\u{EB}"))
        check("words with punctuation inside are found both ways",
            words("O\u{2019}Brien don't") == ["o", "brien", "obrien", "don", "t", "dont"])
        check("numbers keep their value",
            words("1,000 at 3.5") == ["1", "000", "1000", "at", "3", "5"], "\(words("1,000 at 3.5"))")
        check("C++ and C# are not C", words("C++ C# C") == ["c", "c++", "c", "c#", "c"])
        check("other alphabets and symbols are words too",
            words("\u{41C}\u{43E}\u{441}\u{43A}\u{432}\u{430} \u{65E5}\u{672C} \u{1F44D}\u{1F3FD} &").count == 5,
            "\(words("\u{41C}\u{43E}\u{441}\u{43A}\u{432}\u{430} \u{65E5}\u{672C} \u{1F44D}\u{1F3FD} &"))")
        func sound(_ word: String) -> UInt64 {
            var word = word
            return word.withUTF8 { SearchText.sound($0) }
        }
        check("names that sound alike are recognized",
            sound("kristen") == sound("christen") && sound("philip") == sound("filip") && sound("dana") == sound("dayna")
                && sound("dana") != sound("done"))
    }

    // MARK: Finding

    private static func line(_ id: String, _ text: String, _ start: Double, _ speaker: String) -> SearchItem.Line {
        .init(id: id, field: .spoken, text: text, start: start, speaker: speaker)
    }

    private static func findChecks() {
        let core = SearchCore()
        let day = Date(timeIntervalSince1970: 1_780_000_000)
        core.upsert(
            SearchItem(
                key: "m:1", source: .meeting, date: day, title: "Harbor planning",
                lines: [
                    .init(id: "title", field: .title, text: "Harbor planning"),
                    .init(id: "people", field: .people, text: "Dana, Marek"),
                    .init(id: "note:0", field: .note, text: "Dana owns the crane permit"),
                    line("a", "The budget for the new crane goes to Dana on Friday", 0, "me"),
                    line("b", "I can sign off on the budget", 10, "s1"),
                    line("c", "we should paint the", 20, "s2"),
                    line("d", "old lighthouse first", 24, "s2"),
                    line("e", "Somebody fucked up the invoice", 400, "s1"),
                    line("f", "turbines are late", 900, "s1"),
                ], speakers: ["me": "Me", "s1": "Dana", "s2": "Marek"], context: "Harbor planning Dana, Marek"))
        core.upsert(
            SearchItem(
                key: "d:1", source: .dictation, date: day + 86_400, title: "Mail",
                lines: [
                    .init(id: "text", field: .text, text: "Tell Priya the cafe closes at 5.", speaker: "me"),
                    .init(id: "original", field: .original, text: "um tell preeya the caf\u{E9} closes at five", speaker: "me"),
                ], speakers: ["me": "Me"], context: "Mail"))
        core.upsert(
            SearchItem(
                key: "t:1", source: .entry, date: day, title: "Kedi",
                lines: [
                    .init(id: "entry", field: .entry, text: "Kedi"), .init(id: "aliases", field: .aliases, text: "Keti, ket ee"),
                    .init(id: "note", field: .about, text: "the savings app"),
                ]))
        core.upsert(
            SearchItem(
                key: "d:2", source: .dictation, date: day, title: "Notes",
                lines: [.init(id: "text", field: .text, text: "Open keti and check the ket ee page", speaker: "me")],
                speakers: ["me": "Me"]))
        core.setSpellings([["Kedi", "Keti", "ket ee"]])
        func find(_ text: String, _ filter: SearchFilter = SearchFilter()) -> [String] {
            core.search(SearchQuery(text), filter: filter).hits.map(\.id)
        }
        func first(_ text: String) -> SearchHit? { core.search(SearchQuery(text)).hits.first }

        check("words are found in any order", first("dana crane budget")?.id == "m:1/a" && first("budget dana")?.near == false)
        check("a phrase in quotes has to be said that way",
            find("\"new crane goes\"") == ["m:1/a"] && find("\"crane new goes\"").isEmpty)
        check("a phrase cut by a pause is still found", first("\"paint the old lighthouse\"")?.line == "c",
            "\(find("\"paint the old lighthouse\""))")
        check("results appear while typing", find("budg").contains("m:1/b") && find("lighth").contains("m:1/d"))
        check("the middle of a word is found", find("house").contains("m:1/d"))
        check("accents and case do not matter", find("CAF\u{C9}").contains("d:1/text") && find("cafe").contains("d:1/text"))
        let misspelled = first("lihgthouse")
        check("a misspelled word is found and marked", misspelled?.line == "d" && misspelled?.near == true)
        let alike = first("Danna permit")
        check("a sound-alike name is found and marked", alike?.line == "note:0" && alike?.near == true)
        let known = core.search(SearchQuery("kedi")).hits
        check("misheard spellings from the Directory are found below exact ones",
            known.first?.item == "t:1" && known.first?.near == false && known.contains { $0.item == "d:2" && $0.near },
            "\(known.map(\.id))")
        check("exact results always come before close ones", {
            for query in ["dana", "budget", "crane", "kedi", "line", "the"] {
                let near = core.search(SearchQuery(query)).hits.map(\.near)
                if near != near.sorted(by: { !$0 && $1 }) { return false }
            }
            return true
        }())
        let said = first("dana sign")
        check("who said it counts as a word", said?.line == "b" && said?.reach == .context && said?.speaker == "Dana")
        check("words on nearby lines find the place", core.search(SearchQuery("paint lighthouse")).hits.first?.reach == .spread
                && core.search(SearchQuery("paint lighthouse")).hits.first?.nearby == ["c", "d"])
        check("swearing is found and shown as said", first("fucked")?.snippet == "Somebody fucked up the invoice")
        check("words that are nowhere find nothing", find("xylophone").isEmpty && find("budget xylophone").isEmpty)
        check("only the original has the word, and says so", first("preeya")?.field == .original)

        check("filter by who said it", find("budget", SearchFilter(person: "dana")) == ["m:1/b"])
        check("filter by kind",
            find("crane", SearchFilter(kind: .notes)) == ["m:1/note:0"] && find("crane", SearchFilter(kind: .meetings)) == ["m:1/a"]
                && find("kedi", SearchFilter(kind: .directory)) == ["t:1/entry"] && find("closes", SearchFilter(kind: .dictations)) == ["d:1/text"])
        check("filter by date",
            find("closes", SearchFilter(from: day + 3_600)) == ["d:1/text"] && find("crane", SearchFilter(from: day + 3_600)).isEmpty
                && find("closes", SearchFilter(to: day + 3_600)).isEmpty)
        check("filters work without words", find("", SearchFilter(person: "marek")) == ["m:1/c", "m:1/d"])
        check("people to filter by", core.people().map(\.name) == ["Me", "Dana", "Marek"], "\(core.people().map(\.name))")

        let text = "The caf\u{E9} on Main: caf\u{E9}s"
        check("matching words are highlighted", SearchQuery("cafe").highlights(in: text).map { String(text[$0.range]) } == ["caf\u{E9}", "caf\u{E9}s"])
        let long = String(repeating: "filler words here ", count: 40) + "then the needle appears " + String(repeating: "and more ", count: 30)
        let (snippet, marks) = SearchCore.snippet(long, query: SearchQuery("needle"))
        check("a long text is shown around its match", snippet.count < 200 && marks.count == 1 && String(snippet[marks[0].range]) == "needle")

        // One dictation per line, newest last, for the reading of words.
        func finds(_ query: String, _ texts: [String]) -> [Int] {
            let core = SearchCore()
            for (index, text) in texts.enumerated() {
                core.upsert(
                    SearchItem(
                        key: "d:\(index)", source: .dictation, date: day + Double(index), title: "",
                        lines: [.init(id: "text", field: .text, text: text, speaker: "s")],
                        speakers: ["s": index == 0 ? "Christopher" : "Ingrid"], context: index == 0 ? "Slack" : ""))
            }
            return core.search(SearchQuery(query)).hits.map { Int($0.itemID)! * ($0.near ? -1 : 1) }
        }
        check("an exact reading beats a close one", finds("e-mail", ["please e mail them", "please emal them"]) == [0, -1])
        check("half a speaker's name is enough", finds("budget chris", ["the budget", "the budget"]) == [0])
        check("phrases read joined words both ways",
            finds("\"dont worry\"", ["don't worry", "worry dont"]) == [0] && finds("\"don't worry\"", ["dont worry"]) == [0]
                && finds("\"1000 dollars\"", ["1,000 dollars"]) == [0] && finds("\"C++ code\"", ["C++ code", "C code"]) == [0])
        check("phrases mix joined and split words",
            finds("\"don't e-mail him\"", ["dont e mail him"]) == [0] && finds("\"C++ follow-up\"", ["the C++ follow up", "the C follow up"]) == [0]
                && finds("\"Objective-C++\"", ["Objective C++", "Objective C"]) == [0]
                && finds("\"over 1,000+\"", ["over 1,000 people"]) == [0])
        check("joined words count as close together", finds("dont worry", ["please don't worry", "dont ask if they worry"]).first == 0)
        check("the speaker's name is exact, whatever the line says", finds("ingrid budget", ["", "Ingred budget"]) == [1])
        check("one letter written in pieces is the same letter",
            finds("\u{D55C}\u{AD6D}", ["\u{D55C}\u{AD6D}\u{C5B4}".decomposedStringWithCanonicalMapping]) == [0])
        check("emoji next to each other are separate words",
            finds("\u{1F44D}", ["great \u{1F600}\u{1F44D} yes"]) == [0] && finds("\u{1F600}", ["great \u{1F600}\u{1F44D} yes"]) == [0])
        check("the app finds its dictations", finds("slack", ["lunch at noon", "lunch"]) == [0])
        check("the order typed wins a tie", finds("budget review", ["budget review", "review budget review budget", "review the budget"]).first != 2)
        let pauses = SearchCore()
        pauses.upsert(
            SearchItem(
                key: "m:p", source: .meeting, date: day, title: "",
                lines: [line("1", "we should go", 0, "s1"), line("2", "right", 4, "s1"), line("3", "now please", 6, "s1"), line("4", "no", 8, "s2")],
                speakers: ["s1": "Dana", "s2": "Marek"]))
        let cut = pauses.search(SearchQuery("\"go right now\"")).hits
        check("a phrase over three lines is found", cut.map(\.line) == ["1"] && cut.first?.nearby == ["2", "3"] && cut.first?.highlights.count == 1)
        pauses.upsert(
            SearchItem(
                key: "m:q", source: .meeting, date: day, title: "Jean-Luc sync",
                lines: [line("5", "yes", 0, "s1"), line("6", "I don't", 4, "s1"), line("7", "know the budget", 6, "s1")],
                speakers: ["s1": "Jean-Luc Picard"]))
        check("a contraction does not cut the phrase short", pauses.search(SearchQuery("\"yes I dont know\"")).hits.map(\.line) == ["5"])
        check("a hyphenated name can be quoted", pauses.search(SearchQuery("\"jean luc picard\" budget")).hits.first?.line == "7")
        let settled = pauses.revision
        pauses.remove([String]())
        check("no change, no new search", pauses.revision == settled)
        let many = SearchCore()
        for index in 0..<8_000 {
            many.upsert(
                SearchItem(
                    key: "d:\(index)", source: .dictation, date: day, title: "",
                    lines: [.init(id: "text", field: .text, text: "the same common words in every line number \(index)")]))
        }
        let time = SearchBench.milliseconds { many.remove((0..<8_000).map { "d:\($0)" }) }
        check("deleting thousands is quick", many.isEmpty && time < 1_000, String(format: "%.0f ms", time))

        var recent: [SearchItem] = []
        for age in 0..<5 {
            recent.append(
                SearchItem(
                    key: "d:r\(age)", source: .dictation, date: day - Double(age) * 1_000, title: "",
                    lines: [.init(id: "text", field: .text, text: "ferry \(age)")]))
        }
        for item in recent.shuffled() { core.upsert(item) }
        check("equal matches are listed newest first", find("ferry") == (0..<5).map { "d:r\($0)/text" })
    }

    private static func everyWordChecks() {
        let sample = SearchSample(lines: 600)
        let core = SearchCore()
        sample.items.forEach(core.upsert)
        let result = SearchBench.everyWord(sample.items, in: core)
        check("every word finds the line it came from", result.missed.isEmpty && result.tried > 5_000,
            "\(result.tried) words, \(result.missed.count) missed \(result.missed.prefix(8))")

        // A result without all the words has to say why it is there.
        var silent: [String] = []
        for question in SearchBench.questions(sample, each: 30) {
            for hit in core.search(SearchQuery(question.typed)).hits where !hit.near && hit.reach != .spread {
                let query = SearchQuery(question.typed)
                let shown = [hit.snippet, hit.title, hit.speaker ?? "", hit.with ?? ""].reduce(into: Set<Int>()) {
                    $0.formUnion(query.answered(by: $1))
                }
                if shown.count < query.units.count, hit.remark == nil { silent.append("\(question.typed): \(hit.id)") }
            }
        }
        check("every result shows all the words or why it is there", silent.isEmpty, "\(silent.prefix(4))")

        // Unusual words, the kind real speech and notes have.
        let odd = """
            O'Brien's co-founder e.g. re:invent 24/7 $1,299.99 50% #42 a I \u{E9}t\u{E9} \u{D8}yvind \u{141}ukasz na\u{EF}ve \
            \u{39A}\u{3B1}\u{3BB}\u{3B7}\u{3BC}\u{3AD}\u{3C1}\u{3B1} \u{44F} \u{457}\u{436}\u{430}\u{43A} \u{130}stanbul C++ F# .NET \
            user@example.com x86_64 \u{1F680} & rock\u{2019}n\u{2019}roll (well) "quoted" \u{201C}curly\u{201D} yes/no \u{1100}\u{1161} \
            \u{BC88}\u{C5ED} \u{6771}\u{4EAC}\u{30BF}\u{30EF}\u{30FC} e\u{301}cole v2.0.1 10:30 \u{BD} 5\u{20AC} \u{FF21}\u{FF22}\u{FF23}
            """
        let items = [SearchItem(key: "d:odd", source: .dictation, date: Date(), title: "", lines: [.init(id: "text", field: .text, text: odd)])]
        let other = SearchCore()
        items.forEach(other.upsert)
        let oddResult = SearchBench.everyWord(items, in: other)
        check("unusual words are found too", oddResult.missed.isEmpty, "\(oddResult.missed)")

        sample.items.forEach { core.remove($0.key) }
        check("an index with everything removed is empty", core.isEmpty, "\(core.lineCount) lines, \(core.wordTotal) words")
    }

    /// Which result stays open while the results change around it.
    private static func choiceChecks() {
        let core = SearchCore()
        func put(_ id: String, _ text: String, _ field: SearchItem.Line.Field = .text, age: Double) {
            core.upsert(
                SearchItem(
                    key: "d:" + id, source: .dictation, date: Date(timeIntervalSince1970: 1_000 - age), title: "",
                    lines: [.init(id: field == .text ? "text" : "original", field: field, text: text)]))
        }
        for (age, id) in ["a", "b", "c", "d"].enumerated() { put(id, "ferry number \(id)", age: Double(age)) }
        var choice = SearchChoice()
        func ask(_ text: String, exists: Bool = true) -> String? {
            choice.settle(core.search(SearchQuery(text)), asked: .init(text: text)) { _ in exists }
            return choice.hit?.itemID
        }
        _ = ask("f")
        put("z", "fer", age: 9)
        check("the best result is open while typing", ask("fer") == "z" && ask("ferry") == "a")
        choice.pick(core.search(SearchQuery("ferry")).hits[2])
        check("a chosen result stays open while typing goes on", ask("ferry n") == "c")
        put("c", "ferry number c", .original, age: 2)
        check("an edited result stays open when another version matches", ask("ferry n") == "c" && choice.hit?.line == "original")
        put("c", "something else", age: 2)
        check("an edited result stays open when it no longer matches", ask("ferry n") == "c")
        check("a new question moves on from it", ask("ferry") == "a")
        choice.pick(core.search(SearchQuery("ferry")).hits[1])
        core.remove("d:b")
        check("after a delete the next result opens", ask("ferry", exists: false) == "d")
    }

    // MARK: Staying current with the Store

    private static func storeSearchChecks(_ model: AppModel) async {
        let folder = Paths.root.appendingPathComponent("search", isDirectory: true)
        try? Paths.ensureDirectory(folder)
        guard let store = try? Store(vault: model.vault, url: folder.appendingPathComponent("search.sqlite")) else {
            check("search store opens", false)
            return
        }
        func find(_ text: String, _ filter: SearchFilter = SearchFilter()) -> [SearchHit] {
            store.index.searchNow(text, filter: filter, limit: .max).hits
        }

        // Dictations.
        let dictation = UUID().uuidString
        _ = try? store.beginRecording(id: dictation, targetApp: "Mail", audioFile: "none")
        store.update(dictation) { $0.rawText = "um send the wombat memo" }
        check("a new dictation is searchable at once", find("wombat").first?.itemID == dictation)
        store.update(dictation) {
            $0.cleanText = "Send the platypus memo."
            $0.status = .done
        }
        check("a corrected dictation is found by both versions",
            find("platypus").first?.field == .text && find("wombat").first?.field == .original)
        store.update(dictation) { $0.cleanText = "Send the echidna memo." }
        check("replaced text leaves the index", find("platypus").isEmpty && !store.index.inspect { $0.knows("platypus") })

        // A live meeting.
        let meeting = UUID().uuidString
        _ = try? store.beginMeeting(id: meeting, micFile: "a", systemFile: "b")
        func say(_ text: String, _ start: Double, _ speaker: String, _ track: MeetingSegment.Track = .system) -> String {
            let id = UUID().uuidString
            store.addSegment(
                MeetingSegment(id: id, meetingID: meeting, track: track, speaker: speaker, start: start, end: start + 3, text: text))
            return id
        }
        let first = say("the harbor crane needs grease", 0, "s1")
        check("a live line is searchable at once", find("grease").first?.line == first)
        let second = say("order the grease today", 5, "s2")
        store.updateMeeting(meeting) { $0.details.title = "Quayside review" }
        check("an edited title is searchable", find("quayside").first?.field == .title)
        store.updateMeeting(meeting) { $0.details.speakerNames = ["s1": "Ingrid", "s2": "Kwame"] }
        check("a named speaker is searchable, on their lines",
            find("ingrid crane").first?.line == first && find("grease", SearchFilter(person: "kwame")).map(\.line) == [second])
        store.updateMeeting(meeting) { $0.details.speakerNames["s1"] = "Beatriz" }
        check("a voice named but not listed is a result of its own", find("beatriz").first?.line == "voices")
        check("a renamed speaker is found by the new name only",
            find("beatriz crane").first?.line == first && find("ingrid").isEmpty && find("grease", SearchFilter(person: "ingrid")).isEmpty)
        store.relabelSegments(meeting, [first: ("s2", false)])
        check("a relabeled line moves to its new speaker",
            Set(find("grease", SearchFilter(person: "kwame")).map(\.line)) == [first, second] && find("grease", SearchFilter(person: "beatriz")).isEmpty)
        store.updateMeeting(meeting) { $0.details.notes = "## Summary\nThe pelican delivery slipped." }
        check("notes are searchable by line", find("pelican").first?.line == "note:1")
        store.updateMeeting(meeting) { $0.details.notes = "## Summary\nThe heron delivery slipped." }
        check("rewritten notes replace the old ones", find("pelican").isEmpty && find("heron").first?.line == "note:1")

        // Splitting a line the way speaker recognition does: the lists change, nothing else is called.
        var lines = store.segments(of: meeting)
        let cut = MeetingSegment(
            id: UUID().uuidString, meetingID: meeting, track: .system, speaker: "s1", start: 7, end: 8, text: "today")
        if let index = lines.firstIndex(where: { $0.id == second }) {
            lines[index].text = "order the grease"
            lines.append(cut)
        }
        store.meetingSegments[meeting] = lines
        check("a line split in two is found in its new parts",
            find("today").map(\.line) == [cut.id] && find("order").map(\.line) == [second])
        store.relabelSegments(meeting, [cut.id: ("me", true)])
        check("a line hidden as an echo is not a result", find("today").isEmpty)

        // Directory.
        let term = VocabularyTerm(text: "Ravenna", aliases: ["raven a"], kind: .person, note: "tugboat captain")
        store.saveTerms([term])
        check("Directory entries and notes are searchable", find("tugboat").first?.itemID == term.id && find("ravenna").first?.itemID == term.id)
        store.deleteTerms([term.id])
        check("a deleted entry leaves the index", find("tugboat").isEmpty && !store.index.inspect { $0.knows("tugboat") })

        // Searches as the screens run them.
        let answer = await store.index.search("grease")
        check("a screen's search gets the same answer", answer?.typed == "grease" && answer?.hits.count == 2)
        let (held, release) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        let index = store.index
        DispatchQueue.global().async {
            index.inspect { _ in
                held.signal()
                release.wait()
            }
        }
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                held.wait()
                done.resume()
            }
        }
        let stale = Task { await index.search("grease") }
        try? await Task.sleep(nanoseconds: 50_000_000)
        stale.cancel()
        release.signal()
        check("a search nobody waits for any more is skipped", await stale.value == nil)
        check("History and Meetings use the index",
            store.search("memo echidna").map(\.id) == [dictation] && store.searchMeetings("crane quayside").map(\.id) == [meeting])

        // Nothing readable on disk, with the index full and in use.
        let backup = folder.appendingPathComponent("backup.sqlite")
        check("a backup is made", (try? store.snapshot(to: backup)) != nil)
        let marks = ["echidna", "wombat", "grease", "beatriz", "Beatriz", "quayside", "Quayside", "heron"]
        let files = readableFiles(in: Paths.root, holding: marks)
        check("no file on disk has readable text", files.found.isEmpty && files.read >= 3, "\(files.read) files read \(files.found)")

        // Deleting and restoring.
        store.delete(dictation)
        check("a deleted dictation leaves the index at once", find("echidna").isEmpty && !store.index.inspect { $0.knows("echidna") })
        store.deleteMeeting(meeting)
        check("a deleted meeting leaves the index at once",
            find("grease").isEmpty && !store.index.inspect { $0.knows("grease") || $0.knows("beatriz") || $0.knows("heron") })
        do {
            try store.restore(from: backup)
            check("a restored backup is searchable", find("echidna").count == 1 && find("grease crane").count == 1)
        } catch {
            check("search restore", false, error.localizedDescription)
        }
        store.deleteAll()
        check("Delete everything empties the index", store.index.inspect { $0.isEmpty } && find("grease").isEmpty)
        // Delete everything also removes the audio folder, which later checks use.
        try? Paths.ensure()
    }

    private static func readableFiles(in folder: URL, holding marks: [String]) -> (read: Int, found: [String]) {
        var read = 0
        var found: [String] = []
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        while let url = files?.nextObject() as? URL {
            guard let data = try? Data(contentsOf: url) else { continue }
            read += 1
            for mark in marks {
                let wide = mark.data(using: .utf16LittleEndian) ?? Data()
                if data.range(of: Data(mark.utf8)) != nil || data.range(of: wide) != nil {
                    found.append("\(url.lastPathComponent): \(mark)")
                }
            }
        }
        return (read, found)
    }

    // MARK: Speed

    /// Typing while the index holds ten thousand lines and a meeting is adding
    /// more: how long the main thread is ever kept busy.
    private static func responsivenessChecks() async {
        let index = SearchIndex()
        var snapshot = SearchIndex.Snapshot()
        for item in SearchSample(lines: 10_000).items {
            let id = item.id
            switch item.source {
            case .dictation:
                var dictation = Dictation(id: id, createdAt: item.date)
                dictation.rawText = item.lines[0].text
                dictation.status = .done
                snapshot.items.append(dictation)
            case .todo: break
            case .quickNote:
                snapshot.notes.append(QuickNote(id: id, createdAt: item.date, updatedAt: item.date, text: item.lines[0].text))
            case .meeting:
                var meeting = Meeting(id: id, createdAt: item.date)
                meeting.details.title = item.title
                snapshot.meetings.append(meeting)
                snapshot.segments[id] = item.lines.filter { $0.field == .spoken }.map {
                    MeetingSegment(
                        id: $0.id, meetingID: id, track: .system, speaker: $0.speaker ?? "s1", start: $0.start, end: $0.start + 5,
                        text: $0.text)
                }
            case .entry: break
            }
        }
        var handoff = SearchBench.milliseconds { index.update(snapshot) }
        let started = DispatchTime.now().uptimeNanoseconds
        _ = await index.search("ready")
        let build = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6

        // A heartbeat on the main actor notices anything that blocks it.
        var worst = 0.0
        let heartbeat = Task { @MainActor in
            var last = DispatchTime.now().uptimeNanoseconds
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000)
                let now = DispatchTime.now().uptimeNanoseconds
                worst = max(worst, Double(now - last) / 1e6)
                last = now
            }
        }
        var slowest = 0.0
        let live = snapshot.meetings[0].id
        for (step, typed) in ["b", "bu", "bud", "budg", "budge", "budget", "budget ", "budget d", "budget da", "t", "th", "the"].enumerated() {
            snapshot.segments[live]?.append(
                MeetingSegment(
                    id: "live-\(step)", meetingID: live, track: .mic, speaker: "me", start: 9_000 + Double(step), end: 9_001,
                    text: "live line number \(step)"))
            handoff = max(handoff, SearchBench.milliseconds { index.update(snapshot) })
            let start = DispatchTime.now().uptimeNanoseconds
            _ = await index.search(typed)
            slowest = max(slowest, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        heartbeat.cancel()
        let added = await index.search("live line number 11")
        check("live lines are found among ten thousand", added?.hits.first?.line == "live-11")
        check("typing never waits for the index", worst < 50 && handoff < 16,
            String(format: "main thread held at most %.1f ms, handing over a change %.2f ms, slowest answer %.0f ms, built in %.0f ms", worst, handoff, slowest, build))
    }

    // MARK: Screenshots

    /// The search screens with made-up data.
    static func searchSnapshots(_ model: AppModel, to folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = model.store
        let meeting = sampleMeeting(model)
        let long = longMeeting(store)
        var dictations: [String] = []
        for (raw, clean) in [
            ("um tell chris the latency numbers look good on the older macbook", "Tell Chris the latency numbers look good on the older MacBook."),
            ("remind me to book the ferry before friday", "Remind me to book the ferry before Friday."),
        ] {
            let id = UUID().uuidString
            _ = try? store.beginRecording(id: id, targetApp: "Mail", audioFile: "none")
            store.update(id) {
                $0.rawText = raw
                $0.cleanText = clean
                $0.status = .done
                $0.wordCount = clean.wordCount
                $0.audioFile = nil
            }
            dictations.append(id)
        }
        store.saveTerms([VocabularyTerm(text: "Chris", aliases: ["Kris"], kind: .person, note: "runs the latency tests")])
        let navigation = DashboardWindow.shared.navigation
        /// Results arrive a moment after the view does, so this waits without
        /// holding up the main actor, then presses `keys` one by one.
        func shot(_ name: String, _ view: AnyView, width: CGFloat = 940, keys: [NSEvent] = []) async {
            let window = stage(view, size: NSSize(width: width, height: 640))
            try? await Task.sleep(nanoseconds: 900_000_000)
            for key in keys {
                if !window.performKeyEquivalent(with: key) { window.sendEvent(key) }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            capture(window, to: folder.appendingPathComponent(name))
            window.orderOut(nil)
        }
        func search(
            _ name: String, _ text: String, kind: SearchFilter.Kind? = nil, person: String? = nil, between: Bool = false,
            width: CGFloat = 940, keys: [NSEvent] = []
        ) async {
            navigation.searchText = text
            navigation.searchKind = kind
            navigation.searchPerson = person
            navigation.searchDates.when = between ? .between : .any
            navigation.openSearch()
            await shot(name, AnyView(DashboardWindow.shared.makeRootView(tab: .search)), width: width, keys: keys)
        }
        await search("search-empty.png", "")
        await search("search-everything.png", "latency chris")
        await search("search-arrow-down.png", "latency", keys: [key(125), key(125)])
        await search("search-deep-line.png", "\"harbor crane inspection\"")
        await search("search-next-match.png", "numbers", kind: .meetings, keys: Array(repeating: key(5, .maskCommand), count: 3))
        await search("search-close-spelling.png", "latancy")
        await search("search-directory.png", "runs tests", kind: .directory)
        await search("search-dictation.png", "older macbook", kind: .dictations)
        await search("search-person.png", "", person: "chris")
        await search("search-nothing.png", "xylophone", between: true, width: 780)
        await scrollChecks(store)
        navigation.searchText = ""
        (navigation.searchKind, navigation.searchPerson, navigation.searchDates) = (nil, nil, SearchDates())
        await shot("search-history-tab.png", AnyView(DashboardWindow.shared.environment(HistoryView(query: "book ferry"))), width: 760)
        await shot("search-meetings-tab.png", AnyView(DashboardWindow.shared.environment(MeetingsView(query: "harbor inspection"))), width: 760)
        await shot(
            "search-shortcut.png", AnyView(DashboardWindow.shared.makeRootView(tab: .home)),
            keys: [key(3, [.maskCommand, .maskShift])])
        check("the shortcut opens Search from any tab", navigation.tab == .search)
        store.deleteTerms(Set(store.terms.map(\.id)))
        dictations.forEach(store.delete)
        store.deleteMeeting(meeting)
        store.deleteMeeting(long)
    }

    /// Next match inside one long text has to move the view to it.
    private static func scrollChecks(_ store: Store) async {
        let id = UUID().uuidString
        let filler = String(repeating: "and then we went on about the other things for quite a while ", count: 60)
        _ = try? store.beginRecording(id: id, targetApp: nil, audioFile: "none")
        store.update(id) {
            $0.rawText = "zeppelin first " + filler + "zeppelin second " + filler + "zeppelin third " + filler
            $0.status = .done
            $0.audioFile = nil
        }
        let navigation = DashboardWindow.shared.navigation
        (navigation.searchText, navigation.searchKind, navigation.searchPerson) = ("zeppelin", nil, nil)
        navigation.searchDates.when = .any
        let window = stage(AnyView(DashboardWindow.shared.makeRootView(tab: .search)), size: NSSize(width: 940, height: 640))
        func offset() -> CGFloat {
            func all(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
            let tallest = window.contentView.map(all)?.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
            return tallest?.contentView.bounds.origin.y ?? -1
        }
        try? await Task.sleep(nanoseconds: 900_000_000)
        var offsets = [offset()]
        for _ in 0..<2 {
            _ = window.performKeyEquivalent(with: key(5, .maskCommand))
            try? await Task.sleep(nanoseconds: 400_000_000)
            offsets.append(offset())
        }
        window.orderOut(nil)
        check("next match scrolls to it inside a long text",
            offsets[0] < 100 && offsets[1] > offsets[0] + 400 && offsets[2] > offsets[1] + 400, "\(offsets)")
        store.delete(id)
    }

    /// A key press as the keyboard makes it. Only handed to our own window, never posted.
    static func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) -> NSEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
        event.flags = flags
        return NSEvent(cgEvent: event)!
    }

    /// Long enough that the line searched for starts far off the screen.
    @discardableResult
    static func longMeeting(_ store: Store) -> String {
        let id = UUID().uuidString
        _ = try? store.beginMeeting(id: id, micFile: "none", systemFile: "none")
        for index in 0..<160 {
            let text = index == 117
                ? "Before we close, the harbor crane inspection moved to the ninth, so the ferry has to wait."
                : "Point \(index + 1) was short, and we agreed to come back to it once the numbers are in from the other team."
            store.addSegment(
                MeetingSegment(
                    id: UUID().uuidString, meetingID: id, track: index % 3 == 0 ? .mic : .system,
                    speaker: index % 3 == 0 ? MeetingSegment.me : (index % 3 == 1 ? "s1" : "s2"), start: Double(index) * 11,
                    end: Double(index) * 11 + 8, text: text))
        }
        store.updateMeeting(id) {
            $0.details.title = "Ferry schedule review"
            $0.details.people = ["Priya", "Marek"]
            $0.details.speakerNames = ["s1": "Priya", "s2": "Marek"]
            $0.status = .done
            $0.duration = 1_760
            $0.micFile = nil
            $0.systemFile = nil
        }
        return id
    }
}
