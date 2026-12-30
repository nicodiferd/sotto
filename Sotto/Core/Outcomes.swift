import Foundation

/// Two texts compared word by word.
enum WordDiff {
    enum Part: Equatable {
        case same(String)
        case gone(String)
        case new(String)
    }

    static func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

    /// The words of both texts in reading order: kept, taken out, put in.
    static func parts(from old: String, to new: String) -> [Part] {
        let (before, after) = (words(old), words(new))
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in after.difference(from: before) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var parts: [Part] = []
        var (i, j) = (0, 0)
        while i < before.count || j < after.count {
            if i < before.count, removed.contains(i) {
                parts.append(.gone(before[i]))
                i += 1
            } else if j < after.count, inserted.contains(j) {
                parts.append(.new(after[j]))
                j += 1
            } else {
                if j < after.count { parts.append(.same(after[j])) }
                i += 1
                j += 1
            }
        }
        return parts
    }

    /// How many words differ: each run of changes counts as its longer side.
    /// Case and punctuation at the edges of a word do not count when `loose`.
    static func changed(from old: String, to new: String, loose: Bool = false) -> Int {
        func plain(_ text: String) -> String {
            guard loose else { return text }
            return words(text).map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }.joined(separator: " ")
        }
        var (total, gone, added) = (0, 0, 0)
        for part in parts(from: plain(old), to: plain(new)) {
            switch part {
            case .gone: gone += 1
            case .new: added += 1
            case .same:
                total += max(gone, added)
                (gone, added) = (0, 0)
            }
        }
        return total + max(gone, added)
    }
}

/// What became of one dictation, as far as Sotto could see. The one answer for
/// trials and for the Quality page.
enum Fate: Equatable {
    /// It arrived, was looked at until the end, and stayed as it was.
    case well
    /// Changed in the field, in History or by cleaning it up again.
    case changed
    /// Taken out again, or swapped for what was heard.
    case undone
    case saidAgain
    /// The text is there, but it did not get to where it was meant to go.
    case missed
    /// Escape, while recording or before it was pasted.
    case cancelled
    /// Nothing was heard.
    case empty
    case failed
    /// Nobody could see: a terminal, a field that cannot be read, one that was
    /// emptied, a text that was only copied.
    case unknown
    /// Not a text for the cursor, recovered after a crash, or not done yet: in no count.
    case aside

    init(_ item: Dictation, _ run: DictationRun) {
        guard item.status.isFinished, !item.recovered, !item.unreadable, run.job == nil, !run.isCarriedOut else {
            self = .aside
            return
        }
        if item.status == .failed {
            self = item.error == "Cancelled" ? .cancelled : item.error == "No speech detected" ? .empty : .failed
            return
        }
        let landing = run.landing.flatMap(Landing.init)
        if run.cleanup == CleanupRefusal.stopped.rawValue || landing == .stopped {
            self = .cancelled
        } else if landing?.needsPaste == true {
            self = .missed
        } else if run.undone == true && run.edited != true || run.swappedToHeard == true {
            self = .undone
        } else if run.edited == true || run.redone == true || item.sentText != nil {
            self = .changed
        } else if run.again == true {
            self = .saidAgain
        } else {
            self = run.watched == true && landing?.isPasted == true ? .well : .unknown
        }
    }

    /// Nil when nobody knows.
    var wentWell: Bool? { self == .unknown || self == .aside ? nil : self == .well }
}

/// What became of dictations, counted from the numbers kept next to them.
@MainActor
enum Outcomes {
    /// A dictation that says nearly the same as the one before it, in the same
    /// app and within a minute, means the first one was not good enough. Only
    /// the fact is kept, on the first one.
    static func noteSaidAgain(_ store: Store, _ id: String) {
        guard let item = store.item(id), item.status == .done,
            let before = store.items.first(where: { $0.id != id && $0.createdAt < item.createdAt && $0.status == .done }),
            ![id, before.id].contains(where: { store.runs[$0]?.job != nil || store.runs[$0]?.isCarriedOut == true })
        else { return }
        let gap = item.createdAt.timeIntervalSince(before.createdAt.addingTimeInterval(before.duration))
        guard gap < 60, before.targetApp == item.targetApp, store.runs[before.id]?.again != true else { return }
        func words(_ text: String) -> Set<String> {
            Set(WordDiff.words(text).map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty })
        }
        let (first, second) = (words(before.rawText), words(item.rawText))
        // Of the longer one: a long text holds half of a short one by itself.
        guard first.count >= 3, Double(first.intersection(second).count) >= 0.6 * Double(max(first.count, second.count)) else { return }
        store.updateRun(before.id) { $0.again = true }
    }

    static func reason(_ refusal: CleanupRefusal) -> String {
        switch refusal {
        case .length: return "Much longer or shorter than what you said"
        case .swearing: return "Would have dropped your swearing"
        case .chatter: return "Answered instead of editing"
        case .empty: return "Came back empty"
        case .timeout: return "Took too long"
        case .notLoaded: return "The model was not loaded"
        case .stopped: return "You pressed Escape"
        case .failed: return "The model failed"
        }
    }
}

/// The Quality page, as numbers. Nothing in here is saved.
struct Quality {
    struct Row: Identifiable {
        var id: String
        var title: String
        var dictations = 0
        var words = 0
        /// Words of those Sotto could look at again after the paste, and how many of them were fixed.
        var seen = 0
        var fixed = 0
        var perHundred: Double? { seen >= 100 ? Double(fixed) * 100 / Double(seen) : nil }
    }

    struct Word: Identifiable {
        var id: String { wanted }
        var wanted: String
        var changes: [Corrections.Change]
        var count: Int
    }

    /// Below this, a share says more about chance than about Sotto.
    static let enough = 20

    /// Dictations that have numbers and gave a text for the cursor.
    var all = 0
    var fates: [Fate: Int] = [:]
    func count(_ fate: Fate) -> Int { fates[fate] ?? 0 }
    /// Those Sotto knows the end of. Shares are of these.
    var known: Int { count(.well) + count(.changed) + count(.undone) + count(.saidAgain) + count(.missed) }
    var weeks: [Row] = []
    var apps: [Row] = []
    var timed = 0
    var middle: Int?
    var slow: Int?
    var asked = 0
    /// Cleaned dictations where the check put something back.
    var putBack = 0
    var refusals: [(reason: CleanupRefusal, count: Int)] = []
    var words: [Word] = []

    var refused: Int { refusals.reduce(0) { $0 + $1.count } }

    @MainActor
    static func of(_ store: Store, now: Date = Date(), calendar: Calendar = .current) -> Quality {
        var quality = Quality()
        var times: [Int] = []
        var refusals: [CleanupRefusal: Int] = [:]
        var weeks: [Date: Row] = [:]
        var apps: [String: Row] = [:]
        var words: [String: Word] = [:]
        let weekFormat = Date.FormatStyle().month(.abbreviated).day()

        for item in store.items {
            guard let run = store.runs[item.id] else { continue }
            let fate = Fate(item, run)
            guard fate != .aside else { continue }
            quality.fates[fate, default: 0] += 1
            guard ![.cancelled, .empty, .failed].contains(fate) else { continue }
            quality.all += 1
            if let ms = run.ms?["total"], ms > 0 { times.append(ms) }
            if DictationRun.asksCleanup(run.cleanup) {
                quality.asked += 1
                if (run.cleanupPutBack ?? 0) > 0 { quality.putBack += 1 }
                if let refusal = run.cleanup.flatMap(CleanupRefusal.init) { refusals[refusal, default: 0] += 1 }
            }

            // Fixed in History, or right where it was pasted: the same words are not counted twice.
            let fixed = max(item.sentText.map { WordDiff.changed(from: $0, to: item.deliveredText, loose: true) } ?? 0, run.wordsFixed ?? 0)
            let week = calendar.dateInterval(of: .weekOfYear, for: item.createdAt)?.start ?? calendar.startOfDay(for: item.createdAt)
            let app = item.targetApp ?? "Other"
            func add(_ row: inout Row) {
                row.dictations += 1
                row.words += item.wordCount
                guard run.fieldReadable == true else { return }
                row.seen += item.wordCount
                row.fixed += fixed
            }
            add(&weeks[week, default: Row(id: "\(week.timeIntervalSince1970)", title: "Week of " + week.formatted(weekFormat))])
            add(&apps[app, default: Row(id: app, title: app)])

            if let sent = item.sentText {
                for change in Corrections.changes(from: sent, to: item.deliveredText, isEveryday: English.isEverydayWord) {
                    let key = change.wanted.lowercased()
                    var word = words[key] ?? Word(wanted: change.wanted, changes: [], count: 0)
                    word.count += 1
                    if !word.changes.contains(change) { word.changes.append(change) }
                    words[key] = word
                }
            }
        }

        let sorted = times.sorted()
        quality.timed = sorted.count
        if !sorted.isEmpty {
            quality.middle = sorted[sorted.count / 2]
            quality.slow = sorted[min(sorted.count - 1, sorted.count * 9 / 10)]
        }
        quality.refusals = refusals.sorted { ($0.value, $1.key.rawValue) > ($1.value, $0.key.rawValue) }.map { ($0.key, $0.value) }
        quality.weeks = weeks.sorted { $0.key < $1.key }.suffix(8).map(\.value)
        quality.apps = apps.values.sorted { ($0.dictations, $1.title) > ($1.dictations, $0.title) }.prefix(6).map { $0 }
        quality.words = words.values.sorted { ($0.count, $1.wanted) > ($1.count, $0.wanted) }.prefix(10).map { $0 }
        return quality
    }
}

// MARK: What was delivered, before a correction

extension Store {
    /// A table of its own, which 0.3.0 does not know and leaves alone. 0.3.0
    /// reads the corrected text as the cleaned one, as before.
    static let sentSchema = """
        CREATE TABLE IF NOT EXISTS dictation_sent (
            id TEXT PRIMARY KEY,
            sent_enc BLOB
        );
        CREATE TRIGGER IF NOT EXISTS dictation_sent_gone AFTER DELETE ON dictation
            BEGIN DELETE FROM dictation_sent WHERE id = OLD.id; END;
        """

    static func readSent(db: SQLiteDB, vault: Vault) -> [String: String] {
        var sent: [String: String] = [:]
        _ = try? db.query("SELECT id, sent_enc FROM dictation_sent") { row in
            guard let id = row.text(0), let blob = row.blob(1) else { return }
            sent[id] = try? vault.openString(blob, context: id + ":sent")
        }
        return sent
    }

    func persistSent(_ text: String?, of id: String) throws {
        guard let text else { return try db.run("DELETE FROM dictation_sent WHERE id = ?", [.text(id)]) }
        try db.run(
            "INSERT OR REPLACE INTO dictation_sent (id, sent_enc) VALUES (?,?)",
            [.text(id), .blob(try vault.seal(text, context: id + ":sent"))])
    }

    /// Keeps what was delivered, the first time the owner corrects it.
    func keepSent(_ text: String, of id: String) {
        update(id) { if $0.sentText == nil { $0.sentText = text } }
    }
}

extension Dictation {
    /// The owner's own text, when they corrected this one.
    var ownText: String? { sentText != nil ? deliveredText : nil }

    /// Puts the owner's text back after what was heard changed under it.
    mutating func keep(own text: String) {
        cleanText = text == rawText ? nil : text
        wordCount = text.wordCount
    }
}
