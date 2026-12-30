import Foundation

/// Watches the field a text was pasted into for a minute, to see what the
/// owner corrects. The field's text stays in memory and is dropped at the end.
@MainActor
enum EditWatcher {
    nonisolated static let seconds = 60.0
    /// Often enough to see a fix that is sent right away.
    nonisolated static let step = 0.25

    struct Outcome: Equatable {
        /// The text was still there at the end. When the field was emptied,
        /// nobody can tell a message that was sent from one thrown away.
        var seen = false
        var edited = false
        var undone = false
        var wordsFixed = 0
        var changes: [Corrections.Change] = []
        /// The text as the owner left it, unless it was written anew. In memory only.
        var text: String?
    }

    /// Looks this long as often as `step`, then once a second.
    nonisolated static let closely = 10.0

    /// One text being followed.
    @MainActor private final class Follow {
        let place: PastedPlace
        var fixes: Fixes
        var last: String?
        let end: Date
        let isCancelled: () -> Bool
        let done: CheckedContinuation<Outcome, Never>

        /// How it ended, with the text still in the field.
        var seen: Outcome {
            var outcome = fixes.outcome
            outcome.seen = last != nil
            return outcome
        }

        init(_ place: PastedPlace, until end: Date, isCancelled: @escaping () -> Bool, done: CheckedContinuation<Outcome, Never>) {
            self.place = place
            fixes = Fixes(place.text)
            self.end = end
            self.isCancelled = isCancelled
            self.done = done
        }
    }

    /// A field with every text that was pasted there in the last minute. It is
    /// read once per look, however many there are.
    @MainActor private final class Field {
        let node: FieldNode
        let step: Double
        var hasFocus: () async -> Bool
        var follows: [Follow] = []
        var joined = Date()

        init(_ node: FieldNode, step: Double, hasFocus: @escaping () async -> Bool) {
            (self.node, self.step, self.hasFocus) = (node, step, hasFocus)
        }
    }
    private static var fields: [Field] = []

    /// `hasFocus` says whether the keyboard is still in the same field, and
    /// `isCancelled` that Sotto changed the text itself.
    static func watch(
        _ place: PastedPlace, seconds: Double = seconds, step: Double = step,
        hasFocus: @escaping () async -> Bool, isCancelled: @escaping () -> Bool = { false }
    ) async -> Outcome {
        await withCheckedContinuation { done in
            let follow = Follow(place, until: Date().addingTimeInterval(seconds), isCancelled: isCancelled, done: done)
            if let field = fields.first(where: { $0.node.isSame(as: place.node) }) {
                field.follows.append(follow)
                (field.hasFocus, field.joined) = (hasFocus, Date())
                return
            }
            let field = Field(place.node, step: step, hasFocus: hasFocus)
            field.follows = [follow]
            fields.append(field)
            Task { await run(field) }
        }
    }

    private static func run(_ field: Field) async {
        /// Length and cursor: as long as both stay, nothing was typed.
        var before: (length: Int?, cursor: NSRange?)?
        while !field.follows.isEmpty {
            let isClose = Date().timeIntervalSince(field.joined) < closely
            try? await Task.sleep(nanoseconds: UInt64((isClose ? field.step : max(field.step, 1)) * 1e9))
            for one in field.follows where one.isCancelled() { finish(one, Outcome(), in: field) }
            let isThere = await field.hasFocus()
            let (node, known) = (field.node, before)
            let isLast = !isThere || field.follows.contains { $0.end <= Date() }
            // Two looks have to agree before a word counts, so the text is read until they do.
            let isSettled = field.follows.allSatisfy { $0.last != nil && $0.last == $0.fixes.latest && $0.fixes.isSettled }
            let look = await ContextReader.offMain { () -> (length: Int?, cursor: NSRange?, text: FieldText?, isSame: Bool) in
                let (length, cursor) = (node.int("AXNumberOfCharacters"), node.range("AXSelectedTextRange"))
                if !isLast, isSettled, let known, length != nil, cursor != nil, known.length == length, known.cursor == cursor { return (length, cursor, nil, true) }
                return (length, cursor, FieldText(node), false)
            }
            before = (look.length, look.cursor)
            for one in field.follows {
                if !look.isSame {
                    guard let text = look.text, let now = one.place.now(in: text), !now.fieldIsEmpty else {
                        // Gone, sent or cleared: no lesson from that, and no telling which.
                        finish(one, one.isCancelled() ? Outcome() : one.fixes.outcome, in: field)
                        continue
                    }
                    // Half typed words are not lessons: two looks in a row, or the owner is done.
                    if now.text == one.last || !isThere { one.fixes.see(now.text) } else { one.fixes.glance(now.text) }
                    one.last = now.text
                    if now.text.hasSuffix("\n"), !one.place.text.hasSuffix("\n") {
                        finish(one, one.seen, in: field)
                        continue
                    }
                }
                if !isThere || one.end <= Date() { finish(one, one.isCancelled() ? Outcome() : one.seen, in: field) }
            }
        }
        fields.removeAll { $0 === field }
    }

    private static func finish(_ one: Follow, _ outcome: Outcome, in field: Field) {
        guard field.follows.contains(where: { $0 === one }) else { return }
        field.follows.removeAll { $0 === one }
        one.done.resume(returning: outcome)
    }

    /// Makes sense of a series of looks at the same text.
    @MainActor
    struct Fixes {
        private let pasted: String
        private let words: [String]
        private var found: [(heard: String, wanted: String)] = []
        private var last: String
        /// What was seen last, and that it was seen twice.
        var latest: String { last }
        private(set) var isSettled = false

        init(_ pasted: String) {
            self.pasted = pasted
            words = Self.words(pasted)
            last = pasted
        }

        static func words(_ text: String) -> [String] {
            text.split(whereSeparator: \.isWhitespace)
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"()[]\u{201C}\u{201D}")) }.filter { !$0.isEmpty }
        }

        /// The owner may still be typing.
        mutating func glance(_ text: String) {
            last = text
            isSettled = false
        }

        /// Cuts off what was typed behind the pasted text. It is no part of it,
        /// and with a corrected last word nobody could tell the two apart: at
        /// most as many new words as are gone belong to the correction.
        private func own(_ text: String) -> String {
            let parts = text.split(whereSeparator: \.isWhitespace)
            let now = parts.map { $0.trimmingCharacters(in: Self.marks) }
            let old = pasted.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: Self.marks) }
            var removed = Set(old.indices), inserted = Set(now.indices)
            for (a, b) in Self.kept(old, now) {
                removed.remove(a)
                inserted.remove(b)
            }
            let lastKept = now.indices.last { !inserted.contains($0) } ?? -1
            let lastOld = old.indices.last { !removed.contains($0) } ?? -1
            let end = min(now.count - 1, lastKept + (old.count - 1 - lastOld))
            guard end >= 0, end < now.count - 1 else { return text }
            return String(text[..<parts[end].endIndex])
        }

        private static let marks = CharacterSet(charactersIn: ".,;:!?\"()[]\u{201C}\u{201D}")

        /// Pairs of words that are in both, in order.
        private static func kept(_ old: [String], _ now: [String]) -> [(Int, Int)] {
            var removed = Set<Int>(), inserted = Set<Int>()
            for change in now.difference(from: old) {
                switch change {
                case .remove(let offset, _, _): removed.insert(offset)
                case .insert(let offset, _, _): inserted.insert(offset)
                }
            }
            return Array(zip(old.indices.filter { !removed.contains($0) }, now.indices.filter { !inserted.contains($0) }))
        }

        mutating func see(_ whole: String) {
            last = whole
            isSettled = true
            let text = own(whole)
            guard changed(text).removed <= mostRemoved else {
                found = []
                return
            }
            let now = Set(Self.words(text))
            for change in Corrections.changes(from: pasted, to: text, isEveryday: English.isEverydayWord) {
                // The last word is still there and only grew: somebody typed on.
                if change.wanted.lowercased().hasPrefix(change.heard.lowercased()), Self.words(text).last == change.wanted.split(separator: " ").last.map(String.init),
                    let next = change.wanted.dropFirst(change.heard.count).first, !next.isLetter { continue }
                // "Kedi's" for "keti" is about Kedi.
                var wanted = change.wanted
                if ["'s", "\u{2019}s"].contains(where: wanted.hasSuffix), !["'s", "\u{2019}s"].contains(where: change.heard.hasSuffix) { wanted = String(wanted.dropLast(2)) }
                found.removeAll { $0.heard == change.heard }
                if wanted != change.heard { found.append((change.heard, wanted)) }
            }
            // Put back the way it was.
            found.removeAll { one in Self.words(one.heard).allSatisfy(now.contains) && !Self.words(one.wanted).allSatisfy(now.contains) }
        }

        /// One word may always change, also in a text of two.
        private var mostRemoved: Int { max(1, Int(Double(words.count) * FixRule.mostChanged)) }

        /// Words of the pasted text that are gone, and new ones between them.
        /// What was typed behind or in front of it is no edit.
        private func changed(_ text: String) -> (removed: Int, inserted: Int) {
            let now = Self.words(text)
            var removed = Set<Int>()
            var inserted = Set<Int>()
            for change in now.difference(from: words) {
                switch change {
                case .remove(let offset, _, _): removed.insert(offset)
                case .insert(let offset, _, _): inserted.insert(offset)
                }
            }
            let kept = now.indices.filter { !inserted.contains($0) }
            guard let first = kept.first, let end = kept.last else { return (removed.count, 0) }
            return (removed.count, inserted.filter { $0 > first && $0 < end }.count)
        }

        var outcome: Outcome {
            var outcome = Outcome()
            if last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                outcome.undone = true
                return outcome
            }
            let last = own(last)
            let (removed, inserted) = changed(last)
            outcome.edited = removed + inserted > 0
            outcome.wordsFixed = removed
            guard removed <= mostRemoved else { return outcome }
            if outcome.edited { outcome.text = last }
            // Only what is still there at the end.
            let now = Self.words(last).joined(separator: " ") + " "
            outcome.changes = found.filter { one in [" ", "'s ", "\u{2019}s "].contains { ending in (" " + now).contains(" " + one.wanted + ending) } }.map { .init(heard: $0.heard, wanted: $0.wanted) }
            return outcome
        }
    }
}
