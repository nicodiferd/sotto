import SwiftUI

/// "Which is better?": the same dictation cleaned up two ways, shown side by
/// side without a label, and a count of which the owner picks. The cheapest
/// evidence one person can make: a true 70 to 30 preference is found by 47
/// choices more often than not, and by 85 nearly always.
struct BlindQuestion: Identifiable, Sendable {
    /// Saved with the count: never change it, never use it again.
    let id: String
    let title: String
    let a: String
    let b: String
    /// The dictation cleaned up one way. Nil when it could not be done.
    let clean: @MainActor @Sendable (Dictation, Trial.Side, DictationController) async -> String?

    func name(_ side: Trial.Side) -> String { side == .a ? a : b }

    static let prompt = BlindQuestion(id: "prompt", title: "Old cleanup or new cleanup", a: "Old", b: "New") { item, side, controller in
        try? await controller.cleanAnother(item.id, sides: [Trial.cleanupPrompt.id: side]).get()
    }

    static let style = BlindQuestion(id: "style", title: "Tidy or Rewrite", a: "Tidy", b: "Rewrite") { item, side, controller in
        try? await controller.cleanAnother(item.id, style: side == .a ? .tidy : .rewrite).get()
    }

    static let all: [BlindQuestion] = [prompt, style]
}

/// What was picked so far. Counts and the ids of dictations already shown: no text.
struct BlindCount: Codable, Equatable, Identifiable {
    var id: String
    var a = 0
    var b = 0
    var same = 0
    /// Shown a second time with the sides swapped, and picked the same way again.
    var repeats = 0
    var agreed = 0
    var outcome: TrialOutcome?
    /// Dictations that were shown, so that none comes twice. The newest 400.
    var seen: [String] = []

    var choices: Int { a + b }
}

extension SettingKey where Value == [BlindCount] {
    static let blind = SettingKey("screens.blind", [])
}

/// Decided before the first pair: a look at 47 choices, at 85 and at 194, and
/// a side wins a look only when chance alone would do it less than once in 60
/// tries, so that the three looks together stay under one false winner in 20.
enum BlindRule {
    static let looks = [47, 85, 194]
    static let sitting = 10
    static let bar = 0.05 / 3

    /// The chance of `most` or more out of `count` when both sides are equally good.
    static func chance(_ most: Int, of count: Int) -> Double {
        guard count > 0 else { return 1 }
        var term = pow(0.5, Double(count))
        var total = 0.0
        for k in 0...count {
            if k >= most { total += term }
            term *= Double(count - k) / Double(k + 1)
        }
        return min(1, total)
    }

    /// The next number of choices at which somebody looks.
    static func next(after choices: Int) -> Int? { looks.first { $0 > choices } }

    static func decide(a: Int, b: Int) -> TrialOutcome? {
        let count = a + b
        guard looks.contains(count) else { return nil }
        if 2 * chance(max(a, b), of: count) < bar { return .won(a > b ? .a : .b) }
        return count == looks.last ? .same : nil
    }
}

/// Makes the pairs and keeps the count.
@MainActor
final class BlindChoices: ObservableObject {
    struct Pair: Identifiable, Equatable {
        var id = UUID()
        var itemID: String
        var left: String
        var right: String
        /// Which way the left one is. Shuffled for every pair.
        var leftIs: Trial.Side
        /// Shown before in this sitting, with the sides the other way round.
        var isRepeat = false
    }

    enum Pick { case left, right, same }

    let store: Store
    let settings: AppSettings
    let controller: DictationController
    /// The pairs of the sitting, in memory only, and how far it is.
    @Published private(set) var pairs: [Pair] = []
    @Published private(set) var at = 0
    @Published private(set) var isPreparing = false
    /// Which way was picked for a dictation in this sitting.
    private var picked: [String: Trial.Side?] = [:]

    init(store: Store, settings: AppSettings, controller: DictationController) {
        self.store = store
        self.settings = settings
        self.controller = controller
    }

    /// The question the owner chose, or the first one that is not decided.
    @Published var asking: String?
    var question: BlindQuestion? {
        BlindQuestion.all.first { $0.id == asking && count($0.id).outcome == nil } ?? BlindQuestion.all.first { count($0.id).outcome == nil }
    }
    func count(_ id: String) -> BlindCount { settings[.blind].first { $0.id == id } ?? BlindCount(id: id) }
    var current: Pair? { pairs.indices.contains(at) ? pairs[at] : nil }
    var isOver: Bool { !isPreparing && at >= pairs.count }

    private func change(_ id: String, _ edit: (inout BlindCount) -> Void) {
        var all = settings[.blind]
        var count = all.first { $0.id == id } ?? BlindCount(id: id)
        edit(&count)
        all.removeAll { $0.id == id }
        objectWillChange.send()
        settings[.blind] = all + [count]
    }

    /// A pair from two texts, or nothing when they are the same.
    static func pair(_ itemID: String, a: String, b: String, leftIs: Trial.Side) -> Pair? {
        guard a != b else { return nil }
        return Pair(itemID: itemID, left: leftIs == .a ? a : b, right: leftIs == .a ? b : a, leftIs: leftIs)
    }

    /// Nine pairs and one of them again with its sides swapped, somewhere after its first showing.
    static func sitting(_ pairs: [Pair], using random: inout some RandomNumberGenerator) -> [Pair] {
        var sitting = Array(pairs.prefix(BlindRule.sitting - 1))
        guard sitting.count >= 4 else { return sitting }
        let first = Int.random(in: 0..<sitting.count / 2, using: &random)
        let again = sitting[first]
        sitting.append(Pair(itemID: again.itemID, left: again.right, right: again.left, leftIs: again.leftIs.other, isRepeat: true))
        return sitting
    }

    /// Lets go of the ids of dictations that were deleted.
    func forgetGone() {
        for count in settings[.blind] where count.seen.contains(where: { store.item($0) == nil }) {
            change(count.id) { $0.seen.removeAll { self.store.item($0) == nil } }
        }
    }

    /// Cleans recent dictations both ways until there are enough pairs that differ.
    func prepare() async {
        // A sitting that was left in the middle goes on where it was.
        guard let question, !isPreparing, pairs.isEmpty || at >= pairs.count else { return }
        isPreparing = true
        defer { isPreparing = false }
        (pairs, at, picked) = ([], 0, [:])
        var found: [Pair] = []
        if Practice.isOn {
            found = Self.madeUp
        } else {
            forgetGone()
            let seen = Set(count(question.id).seen)
            let recent = store.items.filter { $0.status == .done && !$0.unreadable && controller.canRedo($0) && $0.rawText.wordCount >= 6 && !seen.contains($0.id) }.prefix(30)
            for item in recent where found.count < BlindRule.sitting - 1 {
                guard let a = await question.clean(item, .a, controller), let b = await question.clean(item, .b, controller) else { continue }
                // One that came out the same both ways is not shown, and not tried again.
                guard let pair = Self.pair(item.id, a: a, b: b, leftIs: Bool.random() ? .a : .b) else {
                    change(question.id) { $0.seen = Array(($0.seen + [item.id]).suffix(400)) }
                    continue
                }
                found.append(pair)
                pairs = found
            }
        }
        begin(found)
    }

    /// Another question: a sitting that was under way for the last one is over.
    func ask(_ id: String) {
        guard asking != id else { return }
        asking = id
        (pairs, at, picked) = ([], 0, [:])
    }

    /// Starts a sitting with these pairs.
    func begin(_ found: [Pair]) {
        var random = SystemRandomNumberGenerator()
        (pairs, at, picked) = (Self.sitting(found, using: &random), 0, [:])
    }

    func choose(_ pick: Pick) {
        guard let question, let pair = current else { return }
        let way: Trial.Side? = pick == .same ? nil : pick == .left ? pair.leftIs : pair.leftIs.other
        if pair.isRepeat {
            let before = picked[pair.itemID]
            change(question.id) {
                $0.repeats += 1
                if before == .some(way) { $0.agreed += 1 }
            }
        } else {
            picked.updateValue(way, forKey: pair.itemID)
            change(question.id) {
                switch way {
                case .a: $0.a += 1
                case .b: $0.b += 1
                case nil: $0.same += 1
                }
                $0.seen = Array(($0.seen + [pair.itemID]).suffix(400))
                $0.outcome = BlindRule.decide(a: $0.a, b: $0.b)
            }
        }
        at += 1
        // Decided in the middle of a sitting: the rest would count for nothing.
        if count(question.id).outcome != nil { at = pairs.count }
    }

    func start(over id: String) {
        objectWillChange.send()
        settings[.blind] = settings[.blind].filter { $0.id != id }
    }

    /// How it stands, in words. The sides are only named once it is decided.
    func standing(_ question: BlindQuestion) -> String {
        let count = count(question.id)
        switch count.outcome {
        case .won(let side):
            let (most, all) = (side == .a ? count.a : count.b, count.choices)
            return "You picked \(question.name(side)) \(most) of \(all) times. More than chance would give."
        case .same: return "No clear preference after \(count.choices) picks: \(question.a) \(count.a), \(question.b) \(count.b)."
        case .stopped(let reason): return reason
        case nil:
            let next = BlindRule.next(after: count.choices) ?? BlindRule.looks[0]
            return "\(count.choices) of \(next) picks"
        }
    }

    func consistency(_ question: BlindQuestion) -> String? {
        let count = count(question.id)
        guard count.repeats >= 3 else { return nil }
        let steady = count.agreed * 5 >= count.repeats * 4
        return "Shown a pair twice, you picked the same \(count.agreed) of \(count.repeats) times."
            + (steady ? "" : " The difference may be too small to matter.")
    }

    /// For the practice copy, which has no model to ask.
    static let madeUp: [Pair] = [
        ("Remind me to book the ferry before Friday.", "Please remind me to book the ferry before Friday."),
        ("Tell Priya the greenhouse roof is two thousand.", "Tell Priya that the greenhouse roof costs two thousand."),
        ("The pergola needs a second coat of paint.", "The pergola needs a second coat."),
        ("Ask Marek whether the Harborline invoice went out.", "Ask Marek if the Harborline invoice has gone out."),
        ("The Seedbook export is broken again, I think.", "I think the Seedbook export is broken again."),
        ("Can you move the market stall meeting to Thursday?", "Could you move the market stall meeting to Thursday?"),
        ("Order twelve bags of compost and four big planters, and ask whether they deliver on Saturday morning.", "Please order twelve bags of compost and four of the big planters. Ask whether they deliver on Saturday morning."),
        ("We need a carpenter for the shed roof by the end of the month.", "We need a carpenter for the shed roof before the month ends."),
        ("Send Bo the seating plan, and the three people who did not ask for it.", "Send the seating plan to Bo and to the three people who did not ask for it."),
    ].enumerated().compactMap { index, texts in pair("practice-\(index)", a: texts.0, b: texts.1, leftIs: index % 2 == 0 ? .a : .b) }
}

/// One sitting: up to ten pairs, a key for each answer.
struct BlindSheet: View {
    @EnvironmentObject private var choices: BlindChoices
    @EnvironmentObject private var models: ModelStatus
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Which is better?").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: Theme.Space.s12)
                if choices.current != nil, !choices.isPreparing {
                    Text("\(choices.at + 1) of \(choices.pairs.count)")
                        .foregroundStyle(Theme.quiet)
                        .monospacedDigit()
                        .accessibilityLabel("Pair \(choices.at + 1) of \(choices.pairs.count)")
                }
            }
            content
        }
        .padding(Theme.Space.s20)
        .frame(width: 680)
        .frame(minHeight: 360, alignment: .top)
        .task { await choices.prepare() }
    }

    @ViewBuilder private var content: some View {
        if choices.isPreparing {
            waiting("Cleaning up your last dictations two ways", detail: choices.pairs.isEmpty ? nil : "\(counted(choices.pairs.count, "pair")) ready")
        } else if let pair = choices.current {
            Text("The same dictation, cleaned up two ways. Differences are marked.")
                .foregroundStyle(Theme.quiet)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: Theme.Space.s12) {
                side("1", pair.left, against: pair.right)
                side("2", pair.right, against: pair.left)
            }
            HStack(spacing: Theme.Space.s8) {
                Button("1  Left") { choices.choose(.left) }.keyboardShortcut("1", modifiers: [])
                Button("2  Right") { choices.choose(.right) }.keyboardShortcut("2", modifiers: [])
                Button("0  No Difference") { choices.choose(.same) }.keyboardShortcut("0", modifiers: [])
                Spacer(minLength: Theme.Space.s12)
                Button("Stop") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        } else {
            done
        }
    }

    private func waiting(_ text: String, detail: String?) -> some View {
        VStack(spacing: Theme.Space.s12) {
            ProgressView()
            Text(text)
            if let detail { Text(detail).font(.callout).foregroundStyle(Theme.quiet) }
            Button("Stop") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity, minHeight: 240)
    }

    @ViewBuilder private var done: some View {
        let question = choices.question ?? BlindQuestion.all.last
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            if choices.pairs.isEmpty {
                Text(models.polish == .ready || Practice.isOn
                    ? "Nothing to compare yet. It needs dictations of six words or more."
                    : "Needs the cleanup model.")
            } else {
                Text("Done for now.").font(.headline)
            }
            if let question {
                Text(choices.standing(question)).monospacedDigit()
                if let steady = choices.consistency(question) { Text(steady).foregroundStyle(Theme.quiet) }
            }
            HStack {
                Spacer()
                if choices.question != nil, !choices.pairs.isEmpty {
                    Button("10 More") { Task { await choices.prepare() } }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One text, with the words the other one does not have marked.
    private func side(_ key: String, _ text: String, against other: String) -> some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s8) {
                Text(key)
                    .font(.headline.monospacedDigit())
                    .frame(width: 22, height: 22)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous))
                    .accessibilityHidden(true)
                ScrollView {
                    Text(Self.marked(text, against: other))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 190)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Text \(key): \(text)")
    }

    static func marked(_ text: String, against other: String) -> AttributedString {
        var marked = AttributedString()
        for part in WordDiff.parts(from: other, to: text) {
            switch part {
            case .same(let word): marked += AttributedString(word + " ")
            case .new(let word):
                var differs = AttributedString(word)
                differs.backgroundColor = Theme.match
                differs.underlineStyle = .single
                marked += differs + AttributedString(" ")
            case .gone: break
            }
        }
        return marked
    }
}
