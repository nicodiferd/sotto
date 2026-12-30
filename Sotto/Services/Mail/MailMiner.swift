import AppKit
import NaturalLanguage

/// Learns once from the mail the owner sent: who they write to, words they
/// use, and how they set a mail. Everything stays in memory and is gone when
/// the review is closed. The words go through `VocabularyMiner`, like those of
/// every other source.
enum MailMiner {
    /// A mail the owner wrote, only what they typed themselves.
    struct Mail: Sendable {
        var date: Date
        var to: [MailMessage.Address]
        /// How many people got it.
        var readers: Int
        /// The same for a mail and the answers to it.
        var thread: String
        var subject: String
        var text: String
        var language: String = "en"
    }

    // MARK: Whose mail is it

    /// An address that mail was sent from.
    struct Sender: Identifiable, Hashable, Sendable {
        var email: String
        var name: String
        var count: Int
        /// Of these, how many look like the owner sent them.
        var sent: Int
        var isLikely = false
        var id: String { email }
    }

    /// Reads only the headings, to ask which addresses are the owner's.
    static func senders(_ found: MailFile.Found, progress: (Double) -> Void = { _ in }) throws -> [Sender] {
        var known: [String: Sender] = [:]
        var names: [String: [String: Int]] = [:]
        try MailFile.read(found, progress: progress) { data in
            let mail = MailMessage(Data(data.prefix(60_000)))
            guard let from = mail.from else { return }
            var one = known[from.email] ?? Sender(email: from.email, name: "", count: 0, sent: 0)
            one.count += 1
            if mail.isLabelledSent || found.isOnlySent || !mail.hasArrived && mail.header("list-unsubscribe") == nil { one.sent += 1 }
            known[from.email] = one
            if !from.name.isEmpty { names[from.email, default: [:]][from.name, default: 0] += 1 }
        }
        var list = known.values.map { one in
            var one = one
            one.name = names[one.email]?.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? ""
            return one
        }.sorted { ($0.sent, $0.count, $1.email) > ($1.sent, $1.count, $0.email) }
        // The one most was sent from, and others under the same name.
        if let first = list.first, first.sent > 0 {
            let name = VocabularyText.key(first.name)
            for index in list.indices {
                list[index].isLikely = index == 0 || !name.isEmpty && VocabularyText.key(list[index].name) == name && list[index].sent * 2 > list[index].count
            }
        }
        return list
    }

    // MARK: Reading

    struct Skipped: Equatable, Sendable {
        /// From somebody else.
        var others = 0
        var automatic = 0
        /// Nothing typed in it: passed on, or only a file.
        var empty = 0
        /// The same text again and again.
        var templates = 0
    }

    struct Read: Sendable {
        var mails: [Mail] = []
        var skipped = Skipped()
        /// The owner's names, in small letters.
        var own = Set<String>()
        /// Most mails end with a sign-off, and nobody can tell whose name stands there.
        var unsigned = false
    }

    static func read(_ found: MailFile.Found, senders: [Sender], progress: (Double) -> Void = { _ in }) throws -> Read {
        let addresses = Set(senders.map(\.email))
        var result = Read()
        func parts(_ text: Substring) -> [String] { text.lowercased().split { !$0.isLetter && $0 != "-" }.map(String.init) }
        for sender in senders { result.own.formUnion(parts(sender.name[...]).filter { $0.count >= 2 }) }
        if result.own.isEmpty { for sender in senders { result.own.formUnion(parts(sender.email.prefix { $0 != "@" }).filter { $0.count >= 3 }) } }
        let recognizer = NLLanguageRecognizer()
        var seen = Set<Int>()
        try MailFile.read(found, progress: progress) { data in
            let message = MailMessage(data)
            guard let from = message.from, addresses.contains(from.email) else { result.skipped.others += 1; return }
            // A mail with two labels is in the file twice.
            if let id = message.header("message-id"), !seen.insert(id.hashValue).inserted { return }
            guard !message.isAutomatic else { result.skipped.automatic += 1; return }
            let text = message.text().map { MailOwn.typed($0.text) } ?? ""
            guard text.contains(where: \.isLetter) else { result.skipped.empty += 1; return }
            let subject = message.subject
            let bare = subject.replacingOccurrences(of: #"(?i)^(?:\s*(?:re|fwd?|aw|wg|antw|sv|vs|tr|rv|r|i|odp)\s*(?:\[\d+\])?\s*:)+\s*"#, with: "", options: .regularExpression)
            let to = message.to.filter { !addresses.contains($0.email) }, copied = message.copied.filter { !addresses.contains($0.email) }
            let mail = Mail(
                date: message.date ?? .distantPast, to: to.count + copied.count <= mostReaders ? to : [], readers: to.count + copied.count,
                thread: VocabularyText.key(bare).isEmpty ? UUID().uuidString : VocabularyText.key(bare) + (to.first?.email ?? ""), subject: subject, text: String(text.prefix(20_000)))
            result.mails.append(mail)
        }
        // Nicholas in the address book may sign as Nick. That has to be known before
        // anything is counted, or "Thanks," and "Nick" are two more paragraphs.
        learnName(&result)
        var kept: [Mail] = []
        for var mail in result.mails {
            mail.text = MailOwn.withoutSignature(mail.text, own: result.own)
            guard mail.text.contains(where: \.isLetter) else { result.skipped.empty += 1; continue }
            if mail.text.count >= 24 {
                recognizer.reset()
                recognizer.processString(String(mail.text.prefix(1_000)))
                if let language = recognizer.dominantLanguage, (recognizer.languageHypotheses(withMaximum: 1)[language] ?? 0) > 0.6 { mail.language = language.rawValue }
            }
            kept.append(mail)
        }
        result.mails = kept
        withoutRepeats(&result)
        return result
    }

    /// Adds the name that stands under the owner's mails. "Thanks, Tom" to Tom is no such name.
    private static func learnName(_ read: inout Read) {
        var names: [String: Int] = [:]
        var signed = 0
        for mail in read.mails {
            guard let name = MailOwn.signed(mail.text)?.lowercased() else { continue }
            signed += 1
            let readers = mail.to.map { folded($0.name + " " + $0.email) } + (MailWords.greeting(in: mail.text)?.names ?? []).map(folded)
            if !readers.contains(where: { $0.contains(folded(name)) }) { names[name, default: 0] += 1 }
        }
        read.unsigned = signed >= 15 && !read.own.contains { names[$0, default: 0] * 10 >= signed * 3 }
        guard let most = names.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), most.value >= 10, most.value * 10 >= signed * 3 else { return }
        read.own.insert(most.key)
        read.unsigned = false
    }

    /// A mail to more people than this says nothing about who the owner knows.
    static let mostReaders = 12
    /// A text in this many mails is a template, a disclaimer or a signature.
    private static let repeats = 4

    /// Takes out what is the same in mail after mail: signatures without a
    /// mark, disclaimers, and whole templates.
    private static func withoutRepeats(_ read: inout Read) {
        // Five words in a row, as numbers. In a large file only some of them are counted.
        let share = read.mails.count > 20_000 ? 8 : 1
        func runs(_ line: String) -> Set<Int> {
            let words = line.lowercased().split { !$0.isLetter }
            guard words.count >= 5 else { return [] }
            return Set((0...(words.count - 5)).map { words[$0..<($0 + 5)].joined(separator: " ").hashValue }.filter { $0 % share == 0 })
        }
        func plain(_ line: String) -> String { line.lowercased().filter { $0.isLetter || $0.isNumber } }
        var counted: [Int: Int] = [:]
        var short: [String: Int] = [:]
        for mail in read.mails {
            for run in runs(mail.text) { counted[run, default: 0] += 1 }
            for line in Set(mail.text.components(separatedBy: "\n").suffix(12).map(plain)) where !line.isEmpty { short[line, default: 0] += 1 }
        }
        let often = max(repeats, read.mails.count / 12)
        var kept: [Mail] = []
        for var mail in read.mails {
            let lines = mail.text.components(separatedBy: "\n")
            var gone = 0
            let all = lines.reduce(0) { $0 + $1.wordCount }
            var left = lines.enumerated().filter { _, line in
                let runs = runs(line)
                guard runs.count >= 2, runs.filter({ counted[$0, default: 0] >= repeats }).count * 10 >= runs.count * 6 else { return true }
                gone += line.wordCount
                return false
            }.map(\.element)
            if gone * 2 >= max(all, 1), gone >= 8 { read.skipped.templates += 1; continue }
            // Lines at the end that many mails end with, but not "Thanks, Nora".
            while let last = left.last {
                let isOurs = MailWords.signOff(in: last, own: read.own) != nil || MailOwn.isName(last, read.own) || MailWords.greeting(in: last) != nil
                guard last.trimmingCharacters(in: .whitespaces).isEmpty || !isOurs && last.wordCount >= 2 && short[plain(last), default: 0] >= often else { break }
                left.removeLast()
            }
            mail.text = left.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if mail.text.contains(where: \.isLetter) { kept.append(mail) } else { read.skipped.empty += 1 }
        }
        read.mails = kept
    }

    // MARK: What was found

    struct Person: Identifiable, Hashable, Sendable {
        /// "Katarzyna Nowak"
        var name: String
        /// "Kasia", when the owner calls them something else than their first name.
        var called: String?
        /// "Hi Kasia"
        var greeting: String?
        var mails: Int
        var last: Date
        /// Mails, where one from a year ago counts half.
        var weight: Double
        var isTicked = false
        /// What goes into the Directory: the name, and the one that is said.
        var spellings: [String]
        var id: String { "person:" + name.lowercased() }

        var why: String {
            var text = "You wrote to them \(mails == 1 ? "once" : mails == 2 ? "twice" : "\(mails) times"), last in \(MailMiner.month(last))."
            if let greeting { text += " You write \u{201C}\(greeting)\u{201D}." }
            return text
        }
    }

    struct Word: Identifiable, Hashable, Sendable {
        var text: String
        var kind: VocabularyTerm.Kind
        var mails: Int
        var last: Date
        var weight: Double
        var isTicked = false
        var id: String { "word:" + text }

        var why: String { "In \(mails) emails you wrote, last in \(MailMiner.month(last))." }
    }

    struct Habit: Identifiable, Hashable, Sendable {
        var kind: MailHabits.Kind
        var line: String
        var why: String
        var id: String { "habit:" + kind.rawValue }
    }

    struct Findings: Sendable {
        var mails = 0
        var people: [Person] = []
        var words: [Word] = []
        var habits: [Habit] = []
        var style = MailHabits()
        /// Words in half of the mails or less.
        var usualLength = 0
        var skipped = Skipped()
        var own = Set<String>()
        /// The name they put under a mail most often.
        var signs: String?
        /// They sign, but Sotto does not know the name as theirs.
        var unsigned = false
        /// What the habits were counted in.
        var language: String?

        /// "From 2,431 mails you sent: 38 people, 52 words, 5 things about how you write."
        var headline: String {
            "From \(counted(mails, "email")) you sent: \(counted(people.count, "person", "people")), \(counted(words.count, "word")), \(counted(habits.count, "thing")) about how you write"
        }
        var isEmpty: Bool { people.isEmpty && words.isEmpty && habits.isEmpty }
    }

    static func month(_ date: Date) -> String {
        date == .distantPast ? "an unknown month" : date.formatted(.dateTime.month(.wide).year().locale(Locale(identifier: "en_US")))
    }

    private static let halfLife = 365.0 * 86_400
    /// More than this and the names begin to pull at ordinary words.
    static let mostTicked = 60

    /// Everything the review page shows. Known and declined words are left out.
    @MainActor
    static func find(_ read: Read, existing: [VocabularyTerm], isDeclined: (String) -> Bool = { _ in false }) async -> Findings {
        var findings = Findings(mails: read.mails.count, skipped: read.skipped, own: read.own, unsigned: read.unsigned)
        guard !read.mails.isEmpty else { return findings }
        findings.signs = await Task.detached(priority: .userInitiated) {
            let names = read.mails.compactMap { MailWords.signOff(in: $0.text, own: read.own)?.name }.filter { !$0.isEmpty }
            return Dictionary(names.map { ($0, 1) }, uniquingKeysWith: +).max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        }.value
        let signs = findings.signs
        let (style, habits, length, language) = await Task.detached(priority: .userInitiated) { count(read, signs: signs) }.value
        findings.language = language
        (findings.style, findings.habits, findings.usualLength) = (style, habits, length)

        guard !Task.isCancelled else { return findings }
        let known = Set(existing.flatMap { [$0.key] + $0.aliases.map(VocabularyText.key) + ($0.formerNames ?? []).map(VocabularyText.key) })
        let everyone = await Task.detached(priority: .userInitiated) { people(read) }.value
        var people = everyone.filter { $0.mails >= 2 }
        for index in people.indices {
            people[index].spellings = people[index].spellings.filter { !known.contains(VocabularyText.key($0)) && !isDeclined($0) }
        }
        people = people.filter { !$0.spellings.isEmpty }.sorted { ($0.weight, $1.name) > ($1.weight, $0.name) }
        for index in people.indices { people[index].isTicked = index < mostTicked && people[index].mails >= 3 && people[index].weight >= 0.5 }
        findings.people = people

        var names = read.own
        for name in read.own { names.formUnion(name.split(separator: "-").map(String.init)) }
        for person in everyone { for name in [person.name, person.called ?? ""] { names.formUnion(name.lowercased().split { !$0.isLetter }.map(String.init)) } }
        findings.words = await words(read, names: names, existing: existing).filter { !isDeclined($0.text) }
        return findings
    }

    private static func newest(_ mails: [Mail]) -> Date { min(mails.map(\.date).max() ?? Date(), Date()) }
    private static func weight(_ date: Date, _ now: Date) -> Double { date == .distantPast ? 0.1 : pow(0.5, max(0, now.timeIntervalSince(date)) / halfLife) }

    // MARK: People

    /// Not a person: a company, a list, a program.
    private static let notPeople: Set<String> = [
        "support", "team", "info", "sales", "service", "services", "office", "billing", "accounts", "accounting", "admin", "help", "helpdesk", "desk", "reply", "noreply", "newsletter",
        "news", "notifications", "notification", "gmbh", "ag", "inc", "llc", "ltd", "limited", "corp", "bv", "kg", "ug", "sarl", "sa", "group", "club", "society", "association", "verein",
        "kundenservice", "hello", "contact", "kontakt", "orders", "bookings", "reservations", "jobs", "careers", "hr", "security", "marketing", "press", "committee", "list", "all", "everyone",
        "customer", "care", "bank", "insurance", "praxis", "clinic", "school", "department", "dept", "university", "library", "shop", "store", "hotel", "restaurant", "studio", "agency", "via",
    ]

    /// "Nowak, Katarzyna (Berlin)" is Katarzyna Nowak. Nil when it is nobody's name.
    static func personName(_ written: String) -> String? {
        var name = written.replacingOccurrences(of: #"[(\[].*?[)\]]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\s+(?:via|c/o|@|\||-)\s+.*$"#, with: "", options: .regularExpression)
        guard !name.contains("@"), !name.contains(where: \.isNumber) else { return nil }
        if let comma = name.firstIndex(of: ",") {
            let (last, first) = (name[..<comma], name[name.index(after: comma)...])
            // "Tom Reed, PhD" and "Reed, Tom" look alike.
            let isDegree = ["phd", "md", "msc", "ma", "ba", "mba", "jr", "sr", "esq", "cpa"].contains(first.lowercased().filter(\.isLetter))
            name = isDegree ? String(last) : first + " " + last
        }
        var parts = name.split(whereSeparator: \.isWhitespace).map(String.init)
        while let first = parts.first, MailWords.titles.contains(first.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))), first.count > 1 { parts.removeFirst() }
        parts = parts.filter { !($0.count <= 2 && $0.hasSuffix(".")) }
        guard (1...5).contains(parts.count), parts.allSatisfy({ part in part.allSatisfy { $0.isLetter || "'\u{2019}-.".contains($0) } }),
            !parts.contains(where: { notPeople.contains($0.lowercased().trimmingCharacters(in: .punctuationCharacters)) }), parts[0].count >= 2 else { return nil }
        // "KATARZYNA NOWAK" and "katarzyna nowak"; "van der Berg" and "McAllister" stay as they are.
        let whole = parts.joined(separator: " ")
        if whole == whole.uppercased() || whole == whole.lowercased() {
            return parts.map { part in part.split(separator: "-", omittingEmptySubsequences: false).map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined(separator: "-") }.joined(separator: " ")
        }
        return parts[0].first?.isUppercase == true ? whole : nil
    }

    private static func folded(_ text: String) -> String { text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() }

    private struct Tally {
        var names: [String: Double] = [:]
        var called: [String: Int] = [:]
        var greetings: [String: Int] = [:]
        var mails = 0
        var last = Date.distantPast
        var weight = 0.0
        var isAlone = false
    }

    static func people(_ read: Read) -> [Person] {
        let now = newest(read.mails)
        var byAddress: [String: Tally] = [:]
        for mail in read.mails {
            let greeting = MailWords.greeting(in: mail.text)
            let greeted = greeting?.names ?? []
            for reader in Set(mail.to) {
                var one = byAddress[reader.email] ?? Tally()
                one.mails += 1
                one.last = max(one.last, mail.date)
                one.weight += weight(mail.date, now)
                if let name = personName(reader.name) { one.names[name, default: 0] += 1 + weight(mail.date, now) }
                // With one reader the greeting is theirs. With more it has to fit the name.
                let own = Set((personName(reader.name) ?? "").split { !$0.isLetter && $0 != "-" }.map { folded(String($0)) })
                let fits = greeted.filter { own.contains(folded($0)) }
                let theirs = fits.isEmpty && mail.readers == 1 && greeted.count == 1 ? greeted : fits
                if let name = theirs.first, name.count >= 2 {
                    one.called[name, default: 0] += 1
                    if let greeting, greeted.count == 1 { one.greetings[greeting.word + " " + greeting.who, default: 0] += 1 }
                }
                byAddress[reader.email] = one
            }
        }
        // One person may have several addresses.
        var byName: [String: (name: String, tally: Tally)] = [:]
        for (email, one) in byAddress.sorted(by: { $0.key < $1.key }) {
            func most(_ list: [String: Int]) -> String? { list.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key }
            var name = one.names.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
            // Without a name in the address book, the one they are greeted with, when the address has it too.
            if name == nil, let called = most(one.called), one.called[called]! >= 2, folded(email).contains(folded(called)) { name = called }
            guard let name else { continue }
            let key = folded(name)
            guard var other = byName[key] else { byName[key] = (name, one); continue }
            other.tally.mails += one.mails
            other.tally.weight += one.weight
            other.tally.last = max(other.tally.last, one.last)
            other.tally.called.merge(one.called) { $0 + $1 }
            other.tally.greetings.merge(one.greetings) { $0 + $1 }
            // The spelling with its accents is the careful one.
            if name.unicodeScalars.filter({ !$0.isASCII }).count > other.name.unicodeScalars.filter({ !$0.isASCII }).count { other.name = name }
            byName[key] = other
        }
        return byName.values.compactMap { name, one -> Person? in
            let parts = name.split(separator: " ").map(String.init)
            guard !parts.allSatisfy({ read.own.contains($0.lowercased()) }) else { return nil }
            let often = one.called.filter { $0.value >= 2 }.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
            let called = often.flatMap { said in parts.contains { folded($0) == folded(said) } ? nil : said }
            var spellings = [name]
            // Said mostly by the first name, which the whole one does not stand for.
            // An everyday word such as Will would only pull at what was said.
            for single in Set([often ?? parts[0], called ?? parts[0]]).sorted() where parts.count > 1 || single != name {
                let written = parts.first { folded($0) == folded(single) } ?? single
                if written.count >= 3, !English.isPlain(written), !spellings.contains(written) { spellings.append(written) }
            }
            if let last = parts.last, parts.count > 1, last.count >= 4, !English.isListed(last.lowercased()), !English.isPlain(last), !spellings.contains(last) { spellings.append(last) }
            if parts.count == 1, English.isPlain(name) { return nil }
            return Person(
                name: name, called: called, greeting: one.greetings.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key, mails: one.mails, last: one.last, weight: one.weight,
                spellings: spellings)
        }
    }

    // MARK: Words

    private static let freeMail: Set<String> = [
        "gmail", "googlemail", "outlook", "hotmail", "live", "yahoo", "icloud", "me", "mac", "aol", "gmx", "web", "proton", "protonmail", "posteo", "mailbox", "fastmail", "hey", "free", "orange", "example",
    ]

    /// The same choice as Learn from My Data, on the sentences that hold nothing private.
    @MainActor
    private static func words(_ read: Read, names: Set<String>, existing: [VocabularyTerm]) async -> [Word] {
        let open = await Task.detached(priority: .userInitiated) {
            read.mails.map { mail -> (mail: Mail, sentences: [String]) in
                var text = mail.text
                // The greeting and the sign-off are not about anything.
                if let greeting = MailWords.greeting(in: text) { text = String(text[greeting.end...]) }
                if let end = MailWords.signOff(in: text, own: read.own) { text = String(text[..<end.start]) }
                return (mail, MailPrivate.open(text, subject: mail.subject))
            }
        }.value
        // Other languages: their ordinary words are not everyday English either.
        let abroad = await Task.detached(priority: .userInitiated) { () -> [String: Set<String>] in
            var words: [String: Set<String>] = [:]
            for one in open where one.mail.language != "en" {
                for sentence in one.sentences { words[one.mail.language, default: []].formUnion(VocabularyMiner.tokens(in: sentence).map(\.word)) }
            }
            return words
        }.value
        var foreign: [String: Set<String>] = [:]
        for (language, words) in abroad { foreign[language] = await SpellingIn.ordinary(words, language: language) }
        guard !Task.isCancelled else { return [] }
        let (typed, uses) = await Task.detached(priority: .userInitiated) { [foreign] () -> ([String: [String]], [String: [(thread: String, date: Date)]]) in
            var typed: [String: [String]] = [:]
            var uses: [String: [(thread: String, date: Date)]] = [:]
            for (mail, sentences) in open where !sentences.isEmpty {
                var sentences = sentences
                if mail.language != "en" {
                    let ordinary = foreign[mail.language] ?? []
                    // Only the rest, one by one, so that no two make a sentence.
                    sentences = sentences.map { VocabularyMiner.tokens(in: $0).filter { !ordinary.contains($0.word) }.map(\.word).joined(separator: ", ") }
                }
                typed[mail.thread, default: []] += sentences
                for word in Set(sentences.flatMap { VocabularyMiner.tokens(in: $0).map { $0.word.lowercased() } }) { uses[word, default: []].append((mail.thread, mail.date)) }
            }
            return (typed, uses)
        }.value
        let corpus = VocabularyMiner.Corpus(typed: typed)
        let counts = await Task.detached(priority: .userInitiated) { () -> VocabularyMiner.Counts in
            var counts = VocabularyMiner.count(corpus)
            counts.isMail = true
            return counts
        }.value
        guard !Task.isCancelled else { return [] }
        let suggestions = await VocabularyMiner.suggest(counts, corpus: corpus, existing: existing)
        let (now, domains) = await Task.detached(priority: .userInitiated) { () -> (Date, Set<String>) in
            var domains = Set<String>()
            for email in Set(read.mails.flatMap { $0.to.map(\.email) }) {
                let host = email.split(separator: "@").last?.split(separator: ".") ?? []
                if let name = host.dropLast().last { domains.insert(folded(String(name))) }
            }
            return (newest(read.mails), domains.subtracting(freeMail))
        }.value
        var result = suggestions.filter { $0.existingID == nil && !names.contains($0.text.lowercased()) }.compactMap { one -> Word? in
            let uses = uses[one.text.lowercased()] ?? []
            let threads = Set(uses.map(\.thread)).count
            guard threads >= 3, !MailPrivate.isPrivate(one.text) else { return nil }
            let weight = uses.reduce(0) { $0 + weight($1.date, now) }
            let isName = one.text != one.text.lowercased(), isCompany = domains.contains(folded(one.text))
            return Word(
                text: one.text, kind: isCompany ? .company : .term, mails: uses.count, last: uses.map(\.date).max() ?? .distantPast, weight: weight,
                // Rare ones are left to the owner: nobody else can tell a product from
                // a medicine. Small letters are more often jargon or a slip than a name.
                isTicked: weight >= 1 && (isCompany || threads >= (isName ? 6 : 12)))
        }.sorted { ($0.weight, $1.text) > ($1.weight, $0.text) }
        for index in result.indices where index >= mostTicked { result[index].isTicked = false }
        return result
    }

    // MARK: How they write

    /// Counts how mails are set. Something is a habit when most mails do it.
    static func count(_ read: Read, signs: String? = nil) -> (MailHabits, [Habit], Int, String) {
        // One language: two greet differently.
        let languages = Dictionary(grouping: read.mails, by: \.language).mapValues(\.count)
        let main = languages.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? "en"
        let mails = read.mails.filter { $0.language == main }
        var style = MailHabits()
        var why: [MailHabits.Kind: String] = [:]
        func percent(_ part: Int, _ whole: Int) -> String { "\(Int((Double(part) / Double(max(whole, 1)) * 100).rounded()))%" }

        var greetings: [MailHabits.Greeting: Int] = [:], signOffs: [MailHabits.SignOff: Int] = [:]
        var greeted = 0, signed = 0, exclaimed = 0, dashed = 0, numbered = 0, forms = (short: 0, long: 0)
        var paragraphs: [Double] = []
        // Of the mails with two or three sentences: how many are cut at each.
        var short = (all: 0, cut: 0)
        for mail in mails {
            var body = mail.text
            // All of it: "Thanks!" under a mail is a mark too.
            if body.contains("!") { exclaimed += 1 }
            if let found = MailWords.signOff(in: body, own: read.own) ?? MailWords.signOff(in: body), found.start > body.startIndex {
                // Only with their name below or beside it. "Thanks!" alone says nothing about "Best, Nora".
                if !found.name.isEmpty, MailOwn.isName(found.name, read.own) {
                    signed += 1
                    let phrase = found.phrase.prefix(1).uppercased() + found.phrase.dropFirst()
                    signOffs[.init(phrase: phrase, mark: found.mark, nameBelow: found.isNameBelow), default: 0] += 1
                }
                body = String(body[..<found.start]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let found = MailWords.greeting(in: body), !found.who.isEmpty, found.end < body.endIndex {
                greeted += 1
                let gap = body[..<found.end].reversed().prefix { $0.isWhitespace }.filter(\.isNewline).count >= 2
                greetings[.init(word: found.word.prefix(1).uppercased() + found.word.dropFirst(), mark: found.mark, ownLine: found.hasBreak, gap: gap), default: 0] += 1
                body = String(body[found.end...])
            }
            let lines = body.components(separatedBy: "\n")
            if lines.contains(where: { $0.range(of: #"^\s*[-*\x{2022}\x{2013}]\s+\S"#, options: .regularExpression) != nil }) { dashed += 1 }
            if lines.contains(where: { $0.range(of: #"^\s*\d{1,2}[.)]\s+\S"#, options: .regularExpression) != nil }) { numbered += 1 }
            let used = MailForms.count(body)
            forms = (forms.short + used.short, forms.long + used.long)
            let blocks = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0.range(of: #"^(?:[-*\x{2022}\x{2013}]|\d{1,2}[.)])\s"#, options: .regularExpression) == nil }
            let sentences = blocks.reduce(0) { $0 + CleanupPieces.sentences($1).count }
            if (2...3).contains(sentences) { short.all += 1; if blocks.count >= sentences { short.cut += 1 } }
            if sentences >= 4 { paragraphs.append(Double(sentences) / Double(blocks.count)) }
        }

        // The mark and the place count on their own: "Hi Tom," and "Hello Tom," are set alike.
        func most<Key: Hashable, Value: Hashable>(_ list: [Key: Int], _ value: (Key) -> Value) -> (Value, Int)? {
            Dictionary(list.map { (value($0.key), $0.value) }, uniquingKeysWith: +).max { ($0.value, "\($1.key)") < ($1.value, "\($0.key)") }.map { ($0.key, $0.value) }
        }
        struct Form: Hashable { var mark: String; var line: Bool }
        if greeted >= 15, let (form, count) = most(greetings, { Form(mark: $0.mark, line: $0.ownLine) }), count * 10 >= greeted * 8, let (word, _) = most(greetings, { $0.word }) {
            let gaps = greetings.filter { $0.key.mark == form.mark && $0.key.ownLine == form.line }
            style.greeting = .init(word: word, mark: form.mark, ownLine: form.line, gap: gaps.filter(\.key.gap).values.reduce(0, +) * 2 >= count)
            why[.greeting] = "In \(count) of the \(greeted) emails that begin with a greeting."
        }
        if signed >= 15, let (form, count) = most(signOffs, { Form(mark: $0.mark, line: $0.nameBelow) }), count * 10 >= signed * 8, let (phrase, _) = most(signOffs, { $0.phrase }) {
            style.signOff = .init(phrase: phrase, mark: form.mark, nameBelow: form.line)
            why[.signOff] = "In \(count) of the \(signed) emails with your name below a sign-off" + (signs.map { ", mostly \u{201C}\($0)\u{201D}." } ?? ".")
        }
        if paragraphs.count >= 12 {
            let middle = paragraphs.sorted()[paragraphs.count / 2]
            // Now and then a long one is fine, half of them is no habit.
            if middle <= 2.6, paragraphs.filter({ $0 <= 3.2 }).count * 4 >= paragraphs.count * 3 {
                style.paragraph = max(1, Int(middle.rounded()))
                if style.paragraph == 1, short.all >= 12, short.cut * 10 >= short.all * 8 { style.evenShort = true }
                why[.paragraph] = "Counted in \(paragraphs.count) emails with four sentences or more."
            }
        }
        if mails.count >= 40, exclaimed * 50 <= mails.count {
            style.noExclamation = true
            why[.exclamation] = exclaimed == 0 ? "None of \(mails.count) emails has one." : "Only \(exclaimed) of \(mails.count) emails have one."
        }
        let all = forms.short + forms.long
        if main == "en", all >= 30, max(forms.short, forms.long) * 100 >= all * 88 {
            style.forms = forms.short > forms.long ? .short : .long
            why[.forms] = "\(percent(max(forms.short, forms.long), all)) of the \(all) times you had the choice."
        }
        if dashed + numbered >= 5, max(dashed, numbered) * 10 >= (dashed + numbered) * 8, dashed > numbered {
            style.dashes = true
            why[.lists] = "In \(dashed) of the \(dashed + numbered) emails with a list."
        }
        let habits = style.kinds.map { Habit(kind: $0, line: style.line($0) ?? "", why: why[$0] ?? "") }
        let lengths = read.mails.map(\.text.wordCount).sorted()
        return (style, habits, lengths.isEmpty ? 0 : lengths[lengths.count / 2], main)
    }
}

/// Ordinary words of another language, as macOS knows them.
@MainActor
enum SpellingIn {
    static func ordinary(_ words: Set<String>, language: String) async -> Set<String> {
        let checker = NSSpellChecker.shared
        // Without a word list nobody can say what is a name: then none is taken.
        guard let known = checker.availableLanguages.first(where: { $0 == language || $0.hasPrefix(language + "_") || $0.hasPrefix(language + "-") }) else { return words }
        var result = Set<String>()
        for (index, word) in words.enumerated() {
            let isKnown = [word, word.lowercased()].contains { one in
                checker.checkSpelling(of: one, startingAt: 0, language: known, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
            }
            if isKnown { result.insert(word) }
            if index % 20 == 0 { await Task.yield() }
            if Task.isCancelled { return words }
        }
        return result
    }
}
