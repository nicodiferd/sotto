import AppKit
import Foundation

/// Finds words worth adding to the dictionary in what the speaker has already
/// said and written: Wispr Flow's local history and dictionary, Sotto's own
/// history, Claude Code prompts, and project folder names.
///
/// Everything is read from this Mac, read-only, and nothing leaves it. The
/// result is a list of suggestions for the user to review, never a silent edit.
enum VocabularyMiner {
    struct Sources: Sendable {
        var wisprFlow = true
        var sottoHistory = true
        var claudeCode = true
        var projectsFolder: URL?
    }

    /// One dictation from Sotto's history: what the speech model produced and
    /// what was delivered.
    struct SottoText: Sendable {
        let raw: String
        let delivered: String
    }

    /// Everything read from the sources, before analysis.
    struct Corpus: Sendable {
        /// Wispr Flow dictations: words the speaker actually said.
        var spoken: [String] = []
        /// Sotto dictations, as delivered.
        var sotto: [String] = []
        /// Typed prompts, grouped by the session they were written in. Words
        /// are counted once per session, so a list pasted five times in one
        /// conversation does not look like five uses.
        var typed: [String: [String]] = [:]
        var typedCount = 0
        var projectNames: [String] = []
        /// Words the speaker added to Wispr Flow's dictionary, with the
        /// spellings Wispr Flow saw before the correction.
        var wisprDictionary: [(text: String, aliases: [String])] = []
        /// Sotto's raw transcripts, the speech model's own mistakes.
        var heard: [String] = []
        /// One line per source, for the review screen.
        var notes: [String] = []
    }

    struct Suggestion: Identifiable, Hashable, Sendable {
        var id: String { key }
        let key: String
        var text: String
        var aliases: [String]
        var spoken = 0
        var typed = 0
        var inProjects = false
        var inWisprDictionary = false
        /// Set when the suggestion only adds new spellings to a word already in the dictionary.
        var existingID: String?
        var recommended = false
        var source: VocabularyTerm.Source = .conversations

        var evidence: String {
            var parts: [String] = []
            if inWisprDictionary { parts.append("in your Wispr Flow dictionary") }
            if spoken > 0 { parts.append("said in \(spoken) dictation\(spoken == 1 ? "" : "s")") }
            if typed > 0 { parts.append("typed in \(typed) Claude Code session\(typed == 1 ? "" : "s")") }
            if inProjects { parts.append("a project folder name") }
            return parts.joined(separator: " · ")
        }
    }

    // MARK: Reading (any thread)

    static func read(_ sources: Sources, sotto: [SottoText]) -> Corpus {
        var corpus = Corpus()
        // Only its own made-up history, never another app's data.
        guard !Practice.isOn else {
            corpus.sotto = sotto.map(\.delivered)
            corpus.heard = sotto.map(\.raw)
            return corpus
        }
        if sources.wisprFlow { readWisprFlow(into: &corpus) }
        if sources.sottoHistory {
            corpus.sotto += sotto.map(\.delivered)
            corpus.heard += sotto.map(\.raw)
            corpus.notes.append("Sotto: \(sotto.count) dictations")
        }
        if sources.claudeCode { readClaudeCode(into: &corpus) }
        if let folder = sources.projectsFolder { readProjects(in: folder, into: &corpus) }
        return corpus
    }

    /// The practice copy has neither app's data and does not look for it.
    private static var home: URL { Practice.isOn ? Paths.root : FileManager.default.homeDirectoryForCurrentUser }

    static var wisprFlowDatabase: URL {
        home
            .appendingPathComponent("Library/Application Support/Wispr Flow/flow.sqlite")
    }

    static var claudeFolder: URL {
        home.appendingPathComponent(".claude", isDirectory: true)
    }

    /// Wispr Flow keeps an unencrypted SQLite database. Only two tables are
    /// read: `History` (the delivered text of each dictation) and `Dictionary`.
    private static func readWisprFlow(into corpus: inout Corpus) {
        let url = wisprFlowDatabase
        guard FileManager.default.fileExists(atPath: url.path) else {
            corpus.notes.append("Wispr Flow: not found on this Mac")
            return
        }
        do {
            do {
                try readWisprFlow(db: SQLiteDB(path: url.path, readOnly: true), into: &corpus)
            } catch {
                // Wispr Flow is closed and its WAL database has no -shm file to share.
                try readWisprFlow(db: SQLiteDB(path: url.path, readOnly: true, immutable: true), into: &corpus)
            }
        } catch {
            corpus.notes.append("Wispr Flow: could not read its history (\(error.localizedDescription))")
        }
    }

    private static func readWisprFlow(db: SQLiteDB, into corpus: inout Corpus) throws {
        do {
            let texts = try db.query(
                "SELECT coalesce(nullif(formattedText, ''), asrText) FROM History "
                    + "WHERE coalesce(nullif(formattedText, ''), asrText) IS NOT NULL"
            ) { $0.text(0) ?? "" }
            corpus.spoken += texts

            // Words typed into the dictionary by hand last, then newest last, so
            // they win when two entries are the same word spelled differently.
            let rows = try db.query(
                "SELECT phrase, replacement, observedSource FROM Dictionary "
                    + "WHERE isDeleted = 0 AND isSnippet = 0 ORDER BY manualEntry, modifiedAt"
            ) { row in (row.text(0) ?? "", row.text(1), row.text(2)) }
            var entries = 0
            for (phrase, replacement, observed) in rows {
                let phrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
                let replacement = replacement?.trimmingCharacters(in: .whitespacesAndNewlines)
                let text = (replacement?.isEmpty == false ? replacement : nil) ?? phrase
                // Addresses and snippets are not speech vocabulary.
                guard VocabularyText.key(text).count >= 2, !text.contains("@"), text.count <= 60 else { continue }
                var aliases: [String] = []
                if text != phrase { aliases.append(phrase) }
                if let observed = observed?.trimmingCharacters(in: .whitespacesAndNewlines), !observed.isEmpty,
                    VocabularyText.key(observed) != VocabularyText.key(text)
                {
                    aliases.append(observed)
                }
                corpus.wisprDictionary.append((text, aliases))
                entries += 1
            }
            corpus.notes.append("Wispr Flow: \(texts.count) dictations, \(entries) dictionary words")
        }
    }

    /// Wispr Flow's own snippets, for an import the owner asks for. Read-only.
    static func wisprSnippets(_ url: URL) -> [Snippet] {
        guard !Practice.isOn, FileManager.default.fileExists(atPath: url.path) else { return [] }
        func read(_ db: SQLiteDB) throws -> [Snippet] {
            try db.query("SELECT phrase, replacement FROM Dictionary WHERE isDeleted = 0 AND isSnippet = 1") { row in
                Snippet(
                    phrase: (row.text(0) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    text: (row.text(1) ?? "").trimmingCharacters(in: .newlines))
            }.filter { !$0.phrase.isEmpty && !$0.text.isEmpty }
        }
        // Wispr Flow is closed when the first one fails: see `readWisprFlow`.
        if let found = try? read(SQLiteDB(path: url.path, readOnly: true)) { return found }
        return (try? read(SQLiteDB(path: url.path, readOnly: true, immutable: true))) ?? []
    }

    /// Claude Code keeps every prompt in `~/.claude/history.jsonl` and full
    /// sessions in `~/.claude/projects/**.jsonl`. Only text the user wrote is
    /// kept: tool output, subagent prompts, pasted blocks and system notes are
    /// skipped.
    private static func readClaudeCode(into corpus: inout Corpus) {
        let root = claudeFolder
        guard FileManager.default.fileExists(atPath: root.path) else {
            corpus.notes.append("Claude Code: not found on this Mac")
            return
        }
        var seen = Set<String>()
        func keep(_ text: String, session: String) {
            guard let cleaned = ownWords(text) else { return }
            if seen.insert(cleaned).inserted {
                corpus.typed[session, default: []].append(cleaned)
                corpus.typedCount += 1
            }
        }

        forEachLine(of: root.appendingPathComponent("history.jsonl"), containing: nil) { line in
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                let display = object["display"] as? String
            else { return }
            let session = object["sessionId"] as? String ?? object["project"] as? String ?? ""
            keep(display, session: session)
        }

        let projects = root.appendingPathComponent("projects", isDirectory: true)
        let files = FileManager.default.enumerator(at: projects, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "jsonl" && !$0.path.contains("/subagents/") } ?? []
        for file in files {
            forEachLine(of: file, containing: userMarker, skipping: toolResultMarker) { line in
                guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                    object["type"] as? String == "user",
                    object["isSidechain"] as? Bool != true,
                    object["isMeta"] as? Bool != true,
                    object["isCompactSummary"] as? Bool != true,
                    let message = object["message"] as? [String: Any]
                else { return }
                let session = object["sessionId"] as? String ?? file.lastPathComponent
                if let text = message["content"] as? String {
                    keep(text, session: session)
                } else if let parts = message["content"] as? [[String: Any]] {
                    let text = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                        .joined(separator: "\n")
                    keep(text, session: session)
                }
            }
        }
        corpus.notes.append("Claude Code: \(corpus.typedCount) prompts in \(corpus.typed.count) sessions")
    }

    /// A prompt without what was pasted into it, or nil when the user did not write it.
    static func ownWords(_ text: String) -> String? {
        let cleaned = stripTaggedBlocks(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 3, !cleaned.hasPrefix("/"), !cleaned.hasPrefix("Caveat:"),
            !cleaned.hasPrefix("[Request interrupted"),
            // Compaction summaries arrive as user messages but were written by the model.
            !cleaned.hasPrefix("This session is being continued"),
            !looksLikeCode(cleaned), !looksLikeList(cleaned)
        else { return nil }
        return cleaned
    }

    /// Repository names under the folder (any folder up to three levels down
    /// that holds a `.git`), or its direct subfolders when there are none.
    private static func readProjects(in folder: URL, into corpus: inout Corpus) {
        let fm = FileManager.default
        var names: [String] = []
        func walk(_ url: URL, depth: Int) {
            guard depth <= 3,
                let children = try? fm.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            else { return }
            for child in children where (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                if fm.fileExists(atPath: child.appendingPathComponent(".git").path) {
                    names.append(child.lastPathComponent)
                } else if !["node_modules", "build", "dist", "vendor", "archive"].contains(child.lastPathComponent) {
                    walk(child, depth: depth + 1)
                }
            }
        }
        walk(folder, depth: 1)
        if names.isEmpty {
            names = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
        }
        corpus.projectNames = names
        corpus.notes.append("Projects: \(names.count) folders in \(folder.path)")
    }

    // MARK: Counting (any thread)

    struct Counts: Sendable {
        /// Lowercased word to the number of dictations (`spoken`, `sotto`) or
        /// Claude Code sessions (`typed`) it appears in. `spoken` covers both
        /// Wispr Flow and Sotto; `sotto` is the Sotto share.
        var spoken: [String: Int] = [:]
        var sotto: [String: Int] = [:]
        var typed: [String: Int] = [:]
        /// Lowercased word to its surface spellings, weighted: a use in a
        /// dictation counts 10 (a speech product formats names properly), a
        /// typed use or folder name counts 1 (typing is often all lowercase).
        /// Words that start a sentence are left out, since their capital says
        /// nothing about the name; `initialSpellings` keeps them as a fallback.
        var spellings: [String: [String: Int]] = [:]
        var initialSpellings: [String: [String: Int]] = [:]
        var projects = Set<String>()
        /// Typed with care, to people: "SimpleFIN" is a name in there and not a piece of code.
        var isMail = false
        /// Words and adjacent word pairs from Sotto's raw transcripts.
        var heard: [String: (text: String, count: Int)] = [:]
    }

    static func count(_ corpus: Corpus) -> Counts {
        var counts = Counts()
        var spellings: [String: [String: Int]] = [:]
        var initialSpellings: [String: [String: Int]] = [:]
        /// Documents per word, and the weighted use of each spelling.
        func tally(_ docs: [String], weight: Int) -> [String: Int] {
            var table: [String: Int] = [:]
            for doc in docs {
                var inDoc = Set<String>()
                for token in tokens(in: doc) {
                    let key = token.word.lowercased()
                    if weight > 0 {
                        if token.startsSentence {
                            initialSpellings[key, default: [:]][token.word, default: 0] += weight
                        } else {
                            spellings[key, default: [:]][token.word, default: 0] += weight
                        }
                    }
                    inDoc.insert(key)
                }
                for key in inDoc { table[key, default: 0] += 1 }
            }
            return table
        }
        counts.spoken = tally(corpus.spoken + corpus.sotto, weight: 10)
        counts.typed = tally(corpus.typed.values.map { $0.joined(separator: "\n") }, weight: 1)
        counts.sotto = tally(corpus.sotto, weight: 0)

        for name in corpus.projectNames {
            let parts = name.split(whereSeparator: { "-_. ".contains($0) }).map(String.init)
            for part in parts where part.first?.isLetter == true {
                let key = part.lowercased()
                counts.projects.insert(key)
                spellings[key, default: [:]][part, default: 0] += 1
            }
        }
        counts.spellings = spellings
        counts.initialSpellings = initialSpellings

        for doc in corpus.heard {
            let list = tokens(in: doc).map(\.word)
            for (index, word) in list.enumerated() {
                counts.heard[word.lowercased(), default: (word, 0)].count += 1
                if index + 1 < list.count {
                    let pair = word + " " + list[index + 1]
                    counts.heard[pair.lowercased(), default: (pair, 0)].count += 1
                }
            }
        }
        return counts
    }

    // MARK: Choosing (main thread, uses the system spelling dictionary)

    /// Words people say or type in chat that are not worth a dictionary entry.
    private static let ignored: Set<String> = [
        "lol", "lmk", "idk", "tmr", "tmrw", "btw", "nvm", "pls", "plz", "imo", "tbh", "smh", "ngl", "thx",
        "omg", "wtf", "lmao", "okay", "yeah", "yup", "nah", "haha", "hahaha", "gonna", "wanna", "gotta",
        "kinda", "sorta", "dunno", "asap", "fyi", "aka", "etc", "env", "args", "init", "exec", "func", "sudo",
        "grep", "venv", "json", "yaml", "toml", "html", "localhost", "stdout", "stderr", "async", "const",
        "enum", "struct", "impl", "bool", "dict", "repo", "repos", "readme", "todo", "todos", "http", "https",
    ]

    /// Chat and shell shorthand that no list of names needs.
    static func isShorthand(_ key: String) -> Bool { ignored.contains(key) }

    /// What only the spell checker knows. It is asked on the main thread, a
    /// word at a time; everything else happens away from it.
    private struct Spelling: Sendable {
        var isEveryday: [String: Bool] = [:]
        var best: [String: String] = [:]
        /// The checker's guess for words that were only typed.
        var guess: [String: String] = [:]
    }

    /// What it takes to call a word a mistake for another one.
    struct Care: Sendable {
        /// How often it was heard that way.
        var hearings = 1
        /// How much alike the two are at least.
        var alike = 0.0
        /// What the owner said Never to, as `Proposal.refusals` puts it.
        var refused: Set<String> = []
    }

    @MainActor
    static func suggest(_ counts: Counts, corpus: Corpus, existing: [VocabularyTerm], care: Care = Care()) async -> [Suggestion] {
        let (words, heard) = await Task.detached(priority: .utility) { () -> ([String], Set<String>) in
            let words = Set(counts.spoken.keys).union(counts.typed.keys).union(counts.projects).sorted().filter { mayCount($0, counts) }
            let heard = counts.heard.keys.filter { VocabularyText.key($0).count >= 4 }.flatMap { $0.split(separator: " ").map { String($0).lowercased() } }
            return (words, Set(heard))
        }.value
        var spelling = Spelling(isEveryday: await English.lookUp(words + heard.sorted()))
        for word in words where spelling.isEveryday[word] != true {
            let best = bestSpelling(word, counts: counts)
            spelling.best[word] = best
            await Task.yield()
            if (counts.spoken[word] ?? 0) == 0, !counts.projects.contains(word), best == word {
                spelling.guess[word] = English.firstGuess(for: word)
                await Task.yield()
            }
        }
        return await Task.detached(priority: .utility) { [spelling] in choose(counts, corpus: corpus, existing: existing, words: words, spelling, care) }.value
    }

    /// Said or typed often enough to matter, and shaped like a word.
    private static func mayCount(_ word: String, _ counts: Counts) -> Bool {
        let spoken = counts.spoken[word] ?? 0
        let typed = counts.typed[word] ?? 0
        let project = counts.projects.contains(word)
        guard spoken >= 2 || typed >= 3 || (project && spoken + typed >= 1) else { return false }
        guard word.count >= 4, !ignored.contains(word), !isPlural(word, counts: counts) else { return false }
        let digits = word.filter(\.isNumber).count
        return digits * 2 < word.count && (spoken > 0 || project || digits == 0)
    }

    private static func choose(
        _ counts: Counts, corpus: Corpus, existing: [VocabularyTerm], words: [String], _ spelling: Spelling, _ care: Care
    ) -> [Suggestion] {
        let existingByKey = Dictionary(existing.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let existingAliasKeys = Set(existing.flatMap { $0.aliases.map(VocabularyText.key) })
        var found: [String: Suggestion] = [:]

        // 1. Wispr Flow dictionary words: the speaker already chose these.
        for entry in corpus.wisprDictionary {
            let key = VocabularyText.key(entry.text)
            var suggestion = found[key] ?? Suggestion(key: key, text: entry.text, aliases: [])
            // "Nicolo Di Ferdinando" and "Nicolo DiFerdinando": keep the other spelling as a rule.
            let previous = suggestion.text != entry.text ? [suggestion.text] : []
            suggestion.text = entry.text
            suggestion.aliases = merged(suggestion.aliases, entry.aliases + previous)
            suggestion.inWisprDictionary = true
            suggestion.recommended = true
            suggestion.source = .wisprFlow
            found[key] = suggestion
        }

        // 2. Words outside everyday English, said or typed often enough to matter.
        for word in words where spelling.isEveryday[word] != true {
            let spoken = counts.spoken[word] ?? 0
            let typed = counts.typed[word] ?? 0
            let project = counts.projects.contains(word)
            let surface = spelling.best[word] ?? word
            if spoken == 0 && !project {
                // Typed-only words: skip code identifiers and likely typos.
                if isCamelCase(surface), !counts.isMail { continue }
                if surface == word, let guess = spelling.guess[word], !guess.contains(" "),
                    VocabularyText.editDistance(guess.lowercased(), word) <= 2
                {
                    continue
                }
            }

            let key = VocabularyText.key(surface)
            guard !key.isEmpty, !care.refused.contains("word:" + key) else { continue }
            var suggestion = found[key] ?? Suggestion(key: key, text: surface, aliases: [])
            suggestion.spoken += spoken
            suggestion.typed += typed
            suggestion.inProjects = suggestion.inProjects || project
            if !suggestion.inWisprDictionary {
                suggestion.recommended =
                    spoken >= 3 || (spoken >= 2 && spoken + typed >= 3) || typed >= 10 || (project && spoken + typed >= 3)
                let sotto = counts.sotto[word] ?? 0
                suggestion.source =
                    spoken > sotto ? .wisprFlow : spoken > 0 ? .sotto : project ? .projects : .conversations
            }
            found[key] = suggestion
        }

        // 3. Misheard spellings become aliases of the word they were meant to
        // be, so "Keti" is learned as a mistake for "Kedi" instead of being
        // suggested as a word of its own. Two kinds of evidence count: spellings
        // in Sotto's raw transcripts (the speech model's own output), and rare
        // spellings that sit right next to a far more common word.
        func weight(_ suggestion: Suggestion?) -> Int {
            guard let suggestion else { return 0 }
            return suggestion.inWisprDictionary ? 100_000 : suggestion.spoken * 3 + suggestion.typed
        }
        var targets: [(key: String, weight: Int)] = found.values.map { ($0.key, weight($0)) }
        targets += existing.map { ($0.key, 1_000_000) }

        // Heard once a day for a week is heard often: the texts of before are counted in `spoken`.
        var mistakes: [(key: String, text: String, heard: Bool)] = counts.heard
            .filter { max($0.value.count, counts.spoken[$0.key] ?? 0) >= care.hearings }
            .map { (VocabularyText.key($0.key), $0.value.text, true) }
        let heardKeys = Set(mistakes.map(\.key))
        mistakes += found.values.filter { !heardKeys.contains($0.key) }.map { ($0.key, $0.text, false) }

        var aliasesFor: [String: [String]] = [:]
        var absorbed = Set<String>()
        for mistake in mistakes {
            let key = mistake.key
            guard key.count >= 4, existingByKey[key] == nil, !existingAliasKeys.contains(key),
                found[key]?.inWisprDictionary != true
            else { continue }
            let parts = mistake.text.split(separator: " ").map { String($0).lowercased() }
            // At least one word must be outside everyday English, or this is just normal speech.
            // (What is not from a transcript was looked up above, and is not.)
            guard !parts.allSatisfy({ spelling.isEveryday[$0] ?? false }) else { continue }

            var best: (key: String, score: Double, weight: Int)?
            for target in targets where target.key != key && target.key.count >= 4 {
                if parts.count > 1 && target.key.count < 6 { continue }
                // A word inside another ("Ferdinando" in "DiFerdinando") is a part, not a mistake.
                if target.key.contains(key) || key.contains(target.key) { continue }
                let minimum = max(VocabularyText.threshold(forLength: target.key.count), parts.count > 1 ? 0.75 : 0, care.alike)
                let longest = max(target.key.count, key.count)
                guard Double(abs(target.key.count - key.count)) <= Double(longest) * (1 - minimum) else { continue }
                let score = VocabularyText.similarity(key, target.key)
                guard score >= minimum, !care.refused.contains("spelling:" + target.key + ":" + key) else { continue }
                if best == nil || score > best!.score || (score == best!.score && target.weight > best!.weight) {
                    best = (target.key, score, target.weight)
                }
            }
            guard let best else { continue }
            let own = weight(found[key])
            // Heard spellings only need to be rarer than the target; spellings
            // from text need to be much rarer to count as a slip.
            if mistake.heard ? own > best.weight : best.weight < max(own, 1) * 8 { continue }
            aliasesFor[best.key, default: []].append(mistake.text)
            absorbed.insert(key)
        }

        for key in absorbed {
            if let removed = found[key], let target = aliasesFor.first(where: { $0.value.contains(removed.text) })?.key,
                var kept = found[target]
            {
                // The mistake's own misheard spellings belong to the real word too.
                kept.aliases = merged(kept.aliases, removed.aliases)
                found[target] = kept
            }
            found[key] = nil
        }
        for (key, aliases) in aliasesFor {
            if var suggestion = found[key] {
                suggestion.aliases = merged(suggestion.aliases, aliases)
                found[key] = suggestion
            } else if let term = existingByKey[key] {
                found[key] = Suggestion(
                    key: key, text: term.text, aliases: aliases, existingID: term.id, recommended: true, source: .sotto)
            }
        }

        // A suggestion that is already a known misspelling of another word goes.
        let aliasKeys = Set(found.values.flatMap { $0.aliases.map(VocabularyText.key) })
        for key in aliasKeys where found[key]?.inWisprDictionary == false { found[key] = nil }

        // 4. Words already in the dictionary: only keep new spellings for them.
        var result: [Suggestion] = []
        for var suggestion in found.values {
            if let term = existingByKey[suggestion.key] {
                let newAliases = suggestion.aliases.filter { alias in
                    let aliasKey = VocabularyText.key(alias)
                    return aliasKey != term.key && !term.aliases.contains { VocabularyText.key($0) == aliasKey }
                }
                guard !newAliases.isEmpty else { continue }
                suggestion.existingID = term.id
                suggestion.text = term.text
                suggestion.aliases = newAliases
            } else if existingAliasKeys.contains(suggestion.key) {
                continue
            }
            result.append(suggestion)
        }

        func score(_ s: Suggestion) -> Int {
            (s.inWisprDictionary ? 100_000 : 0) + (s.existingID != nil ? 50_000 : 0) + s.spoken * 3 + s.typed
                + (s.inProjects ? 10 : 0)
        }
        return Array(result.sorted { score($0) > score($1) }.prefix(250))
    }

    /// The dictionary changes for accepted suggestions: new words, or new
    /// misheard spellings merged into words already there.
    @MainActor
    static func terms(from suggestions: [Suggestion], existing: [VocabularyTerm]) -> [VocabularyTerm] {
        suggestions.map { suggestion in
            if let id = suggestion.existingID, var term = existing.first(where: { $0.id == id }) {
                term.aliases = mergeAliases(term.aliases, suggestion.aliases, excluding: term.text)
                return term
            }
            return VocabularyTerm(
                text: suggestion.text,
                aliases: mergeAliases([], suggestion.aliases, excluding: suggestion.text),
                source: suggestion.source,
                fixCase: !English.isEveryday(suggestion.text))
        }
    }

    // MARK: Text helpers

    private static let tokenPattern = try! NSRegularExpression(pattern: "\\p{L}[\\p{L}\\p{N}]*(?:['\u{2019}]\\p{L}+)?")
    private static let noisePattern = try! NSRegularExpression(
        pattern: "```[\\s\\S]*?```|`[^`\\n]*`|https?://\\S+|\\S+@\\S+\\.\\S+|\\S*[/\\\\]\\S*")
    private static let taggedBlock = try! NSRegularExpression(
        pattern: "<([a-zA-Z][a-zA-Z0-9_-]*)(?:\\s[^>]*)?>[\\s\\S]*?</\\1>")

    /// Words in a document, without code, links, paths, contractions or
    /// possessive endings. Dots and hyphens split words, so "kedi.dev" counts as
    /// "kedi" and "dev". `startsSentence` marks words whose capital may only
    /// be the start of a sentence.
    static func tokens(in text: String) -> [(word: String, startsSentence: Bool)] {
        let clean = noisePattern.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        let nsText = clean as NSString
        let enders = CharacterSet(charactersIn: ".!?:\n\"\u{201C}(-*#>")
        var result: [(String, Bool)] = []
        for match in tokenPattern.matches(in: clean, range: NSRange(location: 0, length: nsText.length)) {
            var word = nsText.substring(with: match.range)
            if let apostrophe = word.firstIndex(where: { $0 == "'" || $0 == "\u{2019}" }) {
                guard word[apostrophe...].dropFirst().lowercased() == "s" else { continue }
                word = String(word[..<apostrophe])
            }
            guard word.count >= 2 else { continue }
            // Look back past spaces for sentence punctuation or the start of the text.
            var index = match.range.location - 1
            while index >= 0, let scalar = UnicodeScalar(nsText.character(at: index)), scalar == " " || scalar == "\t" {
                index -= 1
            }
            let starts = index < 0
                || UnicodeScalar(nsText.character(at: index)).map { enders.contains($0) } ?? true
            result.append((word, starts))
        }
        return result
    }

    static func stripTaggedBlocks(_ text: String) -> String {
        guard text.contains("<") else { return text }
        return taggedBlock.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
    }

    /// Pasted code or logs: many brackets and operators for the length.
    private static func looksLikeCode(_ text: String) -> Bool {
        let symbols = text.unicodeScalars.filter { "{}[]();=<>$#|\\".unicodeScalars.contains($0) }.count
        return text.count > 40 && Double(symbols) / Double(text.count) > 0.04
    }

    /// Pasted lists (dependencies, file names): a comma for nearly every word.
    private static func looksLikeList(_ text: String) -> Bool {
        let words = text.wordCount
        let commas = text.filter { $0 == "," }.count
        return words >= 20 && Double(commas) / Double(words) > 0.3
    }

    private static func isCamelCase(_ word: String) -> Bool {
        var sawLower = false
        for character in word {
            if character.isLowercase { sawLower = true }
            if character.isUppercase && sawLower { return true }
        }
        return false
    }

    /// Picks how a word should be written from the weighted spellings (see
    /// `Counts.spellings`), in this order:
    /// 1. a deliberate mixed-case spelling ("SimpleFIN", "DiFerdinando") with
    ///    at least a fifth of the uses, since nobody types those by accident;
    /// 2. otherwise the most used spelling, except that a capitalized one wins
    ///    over lowercase when it has at least a quarter of the uses;
    /// 3. a lowercase result is capitalized when macOS only knows the word
    ///    with a capital ("Spotify").
    /// Long all-caps spellings ("WEBHOOK") are emphasis, so they only win alone.
    @MainActor
    static func bestSpelling(_ key: String, counts: Counts) -> String {
        func ranked(_ a: (key: String, value: Int), _ b: (key: String, value: Int)) -> Bool {
            a.value != b.value ? a.value < b.value : a.key > b.key
        }
        let source = counts.spellings[key].flatMap { $0.isEmpty ? nil : $0 } ?? counts.initialSpellings[key] ?? [:]
        let all = source.map { (key: $0.key, value: $0.value) }
        let shouting = { (spelling: String) in spelling.count > 5 && spelling == spelling.uppercased() }
        let options = all.filter { !shouting($0.key) }.isEmpty ? all : all.filter { !shouting($0.key) }
        let total = options.reduce(0) { $0 + $1.value }
        guard let top = options.max(by: ranked), total > 0 else { return key }

        let mixed = options.filter { option in
            option.key.dropFirst().contains(where: \.isUppercase) && option.key != option.key.uppercased()
        }
        if let best = mixed.max(by: ranked), best.value * 5 >= total { return best.key }
        guard top.key == top.key.lowercased() else { return top.key }
        if let capital = options.filter({ $0.key != $0.key.lowercased() }).max(by: ranked), capital.value * 4 >= total {
            return capital.key
        }
        let capitalized = top.key.prefix(1).uppercased() + top.key.dropFirst()
        return English.isKnownSpelling(capitalized) ? capitalized : top.key
    }

    /// "worktrees" next to "worktree": the singular is enough.
    private static func isPlural(_ word: String, counts: Counts) -> Bool {
        for suffix in ["es", "s"] where word.hasSuffix(suffix) {
            let singular = String(word.dropLast(suffix.count))
            if counts.spoken[singular] != nil || counts.typed[singular] != nil || counts.projects.contains(singular) {
                return true
            }
        }
        return false
    }

    private static func merged(_ base: [String], _ extra: [String]) -> [String] {
        var result = base
        for alias in extra where !result.contains(where: { VocabularyText.key($0) == VocabularyText.key(alias) }) {
            result.append(alias)
        }
        return result
    }

    // MARK: Fast line scanning

    private static let userMarker = Data("\"type\":\"user\"".utf8)
    private static let toolResultMarker = Data("\"tool_result\"".utf8)

    /// Calls `body` for each line of a file that contains `needle` (when set)
    /// and does not contain `excluded`. The file is memory mapped and lines are
    /// filtered before any copy or JSON parsing, which keeps a multi-gigabyte
    /// Claude Code folder down to a few seconds.
    private static func forEachLine(
        of url: URL, containing needle: Data?, skipping excluded: Data? = nil, _ body: (Data) -> Void
    ) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return }
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            let total = buffer.count
            var start = 0
            while start < total {
                let end: Int
                if let newline = memchr(base + start, 0x0A, total - start) {
                    end = UnsafeRawPointer(newline) - base
                } else {
                    end = total
                }
                let length = end - start
                if length > 0, matches(base + start, length, needle: needle, excluded: excluded) {
                    body(Data(bytes: base + start, count: length))
                }
                start = end + 1
            }
        }
    }

    private static func matches(_ line: UnsafeRawPointer, _ length: Int, needle: Data?, excluded: Data?) -> Bool {
        func contains(_ pattern: Data) -> Bool {
            pattern.withUnsafeBytes { memmem(line, length, $0.baseAddress, pattern.count) != nil }
        }
        if let needle, !contains(needle) { return false }
        if let excluded, contains(excluded) { return false }
        return true
    }
}
