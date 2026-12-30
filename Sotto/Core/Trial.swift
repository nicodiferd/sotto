import Combine
import Foundation

/// A small question settled by numbers: two ways of doing one thing, handed
/// out in turn, with one main number and a stopping rule that was fixed
/// before the first dictation. Everything it keeps is a count or a time, on
/// this Mac, next to the dictation it belongs to.
///
/// A trial never writes a setting. It only answers, for one dictation, which
/// of the two ways counts (`side`), and what the owner set stays as it is
/// underneath. So there is nothing to put back, whatever ends it.
struct Trial: Identifiable, Sendable {
    enum Side: String, Codable, CaseIterable, Sendable {
        case a, b
        var other: Side { self == .a ? .b : .a }
        var letter: String { rawValue.uppercased() }
    }
    /// Which side counts, by the id of the trial.
    typealias Sides = [String: Side]

    /// What changes sides. Anything seen or heard changes by day, so that the
    /// owner is not thrown by something that is there every other time.
    enum Unit: String, Sendable { case dictation, day }

    /// Saved with each dictation: never change it, never use it again. No "," or "=".
    let id: String
    let title: String
    /// The way it was in 3.0.
    let a: String
    let b: String
    let unit: Unit
    /// What the owner notices while it runs, in one sentence.
    var notice = ""
    /// What can go wrong, when something can. Said before it is started.
    var caution: String?
    /// The switch it tries, when it is one: its row says that a trial decides.
    var feature: Feature?
    /// The name its setting is stored under. The owner touches it: the trial ends.
    let setting: String
    /// What the owner has set.
    let current: @MainActor @Sendable (AppSettings) -> Side
    /// "Use this one", when the owner says so after the end.
    let choose: @MainActor @Sendable (AppSettings, Side) -> Void
    /// Why both ways are the same just now, in words for the page. No
    /// dictation gets a side then.
    var idle: @MainActor @Sendable (AppSettings) -> String? = { _ in nil }
    /// Whether the two ways could differ for this dictation at all. Must not
    /// depend on which one it got.
    var counts: @MainActor @Sendable (Dictation, DictationRun) -> Bool = { _, _ in true }

    func name(_ side: Side) -> String { side == .a ? a : b }

    /// The way that counts for a dictation: its side while the trial runs,
    /// else what the owner has set.
    @MainActor
    func side(_ settings: AppSettings, _ sides: Sides) -> Side { sides[id] ?? current(settings) }

    /// By day: A B B A from its first day on, so that each side gets early and
    /// late days, and the first day is the way of 3.0.
    static func daySide(_ day: Int) -> Side { [.a, .b, .b, .a][((day % 4) + 4) % 4] }

    /// Days since 2001, in the Mac's own calendar.
    static func day(_ date: Date, calendar: Calendar = .current) -> Int {
        let start = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
        return calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: date)).day ?? 0
    }

    /// "prompt=b,sound=a", as saved in `DictationRun.variant`.
    static func sides(in variant: String?) -> Sides {
        var sides: Sides = [:]
        for part in (variant ?? "").split(separator: ",") {
            let pair = part.split(separator: "=")
            if pair.count == 2, let side = Side(rawValue: String(pair[1])) { sides[String(pair[0])] = side }
        }
        return sides
    }

    static func variant(_ sides: Sides) -> String? {
        sides.isEmpty ? nil : sides.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.rawValue)" }.joined(separator: ",")
    }
}

/// What one side of a trial came to. Counts and sums, nothing else.
struct TrialNumbers: Codable, Equatable, Sendable {
    struct Day: Codable, Equatable, Sendable {
        var count = 0
        var well = 0
    }

    /// Dictations of which Sotto knows how they went.
    var count = 0
    var well = 0
    /// Those nobody could see. They are in no share.
    var unknown = 0
    /// Cleanup was asked, and how often it refused.
    var asked = 0
    var refused = 0
    /// From release to text. Sums of logarithms, for a middle that one slow
    /// dictation does not move, and how far the times spread.
    var timed = 0
    var logTime = 0.0
    var logSquares = 0.0
    /// Only while it runs.
    var days: [Int: Day] = [:]

    var share: Double { count == 0 ? 0 : Double(well) / Double(count) }

    /// The middle time in milliseconds.
    var time: Int? { timed == 0 ? nil : Int(exp(logTime / Double(timed)).rounded()) }

    /// `went` is nil when nobody could see it.
    mutating func add(well went: Bool?, asked wasAsked: Bool = false, refused wasRefused: Bool = false, ms: Int? = nil, day: Int) {
        if let went {
            count += 1
            days[day, default: Day()].count += 1
            if went {
                well += 1
                days[day, default: Day()].well += 1
            }
        } else {
            unknown += 1
        }
        if wasAsked { asked += 1 }
        if wasRefused { refused += 1 }
        if let ms, ms > 0 {
            let time = log(Double(ms))
            timed += 1
            logTime += time
            logSquares += time * time
        }
    }

    /// What stays after the end: what the page shows.
    var kept: TrialNumbers {
        var kept = self
        kept.days = [:]
        return kept
    }
}

/// How a trial ended.
enum TrialOutcome: Codable, Equatable, Sendable {
    case won(Trial.Side)
    /// The limit was reached and the sides were not told apart.
    case same
    /// Ended early, and why.
    case stopped(String)
}

/// The rule, decided before the first dictation: nobody looks before each side
/// has 200, then once every 100 more, a side wins a look only when it is 99%
/// sure, and at 1,000 a side it ends as "no difference". Looking more often, or
/// stopping at 95%, names a winner in half of all trials where nothing differs.
/// Over all looks together it names one in about 5 of 100 such trials.
enum TrialRule {
    static let firstLook = 200
    static let every = 100
    static let limit = 1_000
    /// A day with fewer dictations than this says too little about that day.
    static let dayMinimum = 5
    /// Before these, the guards have too little to go by.
    static let guardMinimum = 30
    static let guardRefusals = 6
    /// The guards look after every dictation, hundreds of times in a trial. So
    /// they need far more than one look does.
    static let guardTimes = 1.4
    static let guardApart = 3.6

    /// How many a side needs before look number `looks` (from 0).
    static func needed(looks: Int) -> Int { min(limit, firstLook + looks * every) }

    /// How far apart two shares are, in units of what chance does. Positive when the first is higher.
    static func apart(_ wellA: Int, _ countA: Int, _ wellB: Int, _ countB: Int) -> Double {
        guard countA > 0, countB > 0 else { return 0 }
        let (na, nb) = (Double(countA), Double(countB))
        let all = Double(wellA + wellB) / (na + nb)
        let spread = (all * (1 - all) * (1 / na + 1 / nb)).squareRoot()
        return spread > 0 ? (Double(wellA) / na - Double(wellB) / nb) / spread : 0
    }

    /// A list of numbers as what a comparison needs of it.
    struct Middle {
        var count = 0.0
        var mean = 0.0
        /// How far the mean itself may be off, squared.
        var spread = 0.0

        init(count: Int, sum: Double, squares: Double) {
            guard count >= 2 else { return }
            self.count = Double(count)
            mean = sum / self.count
            spread = max(0, squares - sum * mean) / (self.count - 1) / self.count
        }

        init(_ values: [Double]) {
            self.init(count: values.count, sum: values.reduce(0, +), squares: values.reduce(0) { $0 + $1 * $1 })
        }
    }

    /// The same for two lists of numbers that may spread differently, with
    /// the bar it has to clear to be 99% sure (higher for short lists).
    static func apart(_ a: Middle, _ b: Middle) -> (by: Double, bar: Double) {
        guard a.count >= 2, b.count >= 2, a.spread + b.spread > 1e-12 else { return (0, .infinity) }
        let freedom = (a.spread + b.spread) * (a.spread + b.spread) / (a.spread * a.spread / (a.count - 1) + b.spread * b.spread / (b.count - 1))
        return ((a.mean - b.mean) / (a.spread + b.spread).squareRoot(), bar(freedom))
    }

    /// Student's t at 99.5%, rounded to the careful side.
    static func bar(_ freedom: Double) -> Double { table.last { $0.0 <= freedom }?.1 ?? .infinity }
    private static let table: [(Double, Double)] = [
        (1, 63.66), (2, 9.925), (3, 5.841), (4, 4.604), (5, 4.032), (6, 3.707), (7, 3.499), (8, 3.355), (9, 3.250),
        (10, 3.169), (12, 3.055), (15, 2.947), (20, 2.845), (30, 2.750), (60, 2.660), (120, 2.617), (1_000, 2.581),
    ]

    /// One look: the side that is ahead by more than chance allows, if any.
    /// By day the days are compared, because dictations of one day hang together.
    static func look(_ unit: Trial.Unit, a: TrialNumbers, b: TrialNumbers) -> Trial.Side? {
        switch unit {
        case .dictation:
            let by = apart(a.well, a.count, b.well, b.count)
            return abs(by) >= 2.576 ? (by > 0 ? .a : .b) : nil
        case .day:
            func shares(_ numbers: TrialNumbers) -> Middle {
                Middle(numbers.days.values.filter { $0.count >= dayMinimum }.map { Double($0.well) / Double($0.count) })
            }
            let (by, bar) = apart(shares(a), shares(b))
            return abs(by) >= bar ? (by > 0 ? .a : .b) : nil
        }
    }

    /// A reason to end before a look is due. Only by dictation: a slow day has
    /// a hundred reasons, and no guard by day was right often enough.
    static func harm(_ trial: Trial, a: TrialNumbers, b: TrialNumbers) -> String? {
        guard trial.unit == .dictation else { return nil }
        if a.timed >= guardMinimum, b.timed >= guardMinimum, let ta = a.time, let tb = b.time {
            let (slow, fast, side) = ta > tb ? (ta, tb, Trial.Side.a) : (tb, ta, .b)
            if Double(slow) > Double(fast) * 1.3 {
                let (by, bar) = apart(
                    Middle(count: a.timed, sum: a.logTime, squares: a.logSquares), Middle(count: b.timed, sum: b.logTime, squares: b.logSquares))
                if abs(by) >= bar * guardTimes {
                    return "\(trial.name(side)) was slower by \(Int((Double(slow) / Double(max(1, fast)) - 1) * 100))%."
                }
            }
        }
        if a.asked >= guardMinimum, b.asked >= guardMinimum {
            let (ra, rb) = (Double(a.refused) / Double(a.asked), Double(b.refused) / Double(b.asked))
            let (worse, better, most, side) = ra > rb ? (ra, rb, a.refused, Trial.Side.a) : (rb, ra, b.refused, .b)
            if most >= guardRefusals, worse >= better * 2, abs(apart(a.refused, a.asked, b.refused, b.asked)) >= guardApart {
                return "\(trial.name(side)): cleanup was skipped twice as often."
            }
        }
        return nil
    }

    /// What happens after a dictation: a guard, a look when one is due, or nothing.
    static func decide(_ trial: Trial, looks: Int, a: TrialNumbers, b: TrialNumbers) -> (outcome: TrialOutcome?, looks: Int) {
        if let reason = harm(trial, a: a, b: b) { return (.stopped(reason), looks) }
        let have = min(a.count, b.count)
        guard have >= needed(looks: looks) else { return (nil, looks) }
        if let winner = look(trial.unit, a: a, b: b) { return (.won(winner), looks + 1) }
        return (have >= limit ? .same : nil, looks + 1)
    }
}

/// A trial that runs or ran. Saved in the preferences: ids, dates and counts.
struct TrialState: Codable, Equatable, Identifiable {
    var id: String
    var started: Date
    /// The day it began, so that its first day is the way things were.
    var firstDay: Int
    /// Sides still to hand out. Four at a time, two of each, in a mixed order.
    var block: [Trial.Side] = []
    var looks = 0
    var ended: Date?
    var outcome: TrialOutcome?
    /// The numbers as they were at the end. They stay when dictations are deleted.
    var a: TrialNumbers?
    var b: TrialNumbers?

    var isRunning: Bool { ended == nil }

    /// The side of a day, for a trial that changes by day. Its first day is side A.
    func side(on day: Int) -> Trial.Side { Trial.daySide(day - firstDay) }
}

extension SettingKey where Value == [TrialState] {
    static let trials = SettingKey("screens.trials", [])
}

extension SettingKey where Value == Bool {
    /// The start sound test that began by itself was ended.
    static let soundTestEnded = SettingKey("screens.soundTestEnded", false)
}

/// Hands out sides, keeps the tally and ends a trial by its rule. Reads the
/// settings and never writes one, except when the owner presses Use.
@MainActor
final class Trials: ObservableObject {
    let store: Store
    let settings: AppSettings
    /// The self test moves the clock.
    var now: () -> Date = { Date() }
    /// Numbers to show instead of counted ones: the practice copy has no dictations to count.
    var madeUp: [String: (a: TrialNumbers, b: TrialNumbers)] = [:]
    /// The trial that ended because the owner touched its setting, for the
    /// screens where that happens. Until the next start, or a relaunch.
    @Published private(set) var said: String?

    init(store: Store, settings: AppSettings) {
        self.store = store
        self.settings = settings
        settings.onChange = { [weak self] in self?.follow($0) }
    }

    var isOn: Bool { settings.isOn(.trials) }
    var states: [TrialState] { settings[.trials] }
    var running: [TrialState] { states.filter { $0.isRunning && trial($0.id) != nil } }
    func state(_ id: String) -> TrialState? { states.last { $0.id == id } }
    /// Every trial there is. The self test adds made-up ones.
    var catalogue = Trial.all
    func trial(_ id: String) -> Trial? { catalogue.first { $0.id == id } }

    private func change(_ id: String, _ edit: (inout TrialState) -> Void) {
        var all = states
        guard let index = all.lastIndex(where: { $0.id == id }) else { return }
        edit(&all[index])
        objectWillChange.send()
        settings[.trials] = all
    }

    // MARK: Starting and ending

    /// The trial that decides about this switch right now.
    func decides(_ feature: Feature) -> Bool { deciding(feature) != nil }

    /// For the row of a switch or a setting: that a trial decides, and what it
    /// is today. Nil when only the owner does.
    func deciding(_ feature: Feature) -> String? { trial(for: { $0.feature == feature }).flatMap(deciding) }

    func deciding(_ trial: Trial) -> String? {
        guard isOn, let state = running.first(where: { $0.id == trial.id }) else { return nil }
        let ends = "Changing this ends it."
        if let idle = trial.idle(settings) { return "A test is waiting: \(idle) \(ends)" }
        guard trial.unit == .day else { return "A test is running here. \(ends)" }
        return "A test is running: \(trial.name(state.side(on: Trial.day(now()))).lowercased()) today. \(ends)"
    }

    private func trial(for match: (Trial) -> Bool) -> Trial? { catalogue.first(where: match) }

    /// Why it cannot start now, in words for the page. One at a time by day,
    /// or nobody could tell which of the two made the difference.
    func blocked(_ trial: Trial) -> String? {
        if state(trial.id)?.isRunning == true { return "Running" }
        if let other = running.compactMap({ self.trial($0.id) }).first(where: { $0.unit == trial.unit }) {
            return "Starts after \u{201C}\(other.title)\u{201D} has ended."
        }
        return trial.idle(settings)
    }

    @discardableResult
    func start(_ trial: Trial) -> Bool {
        guard isOn, blocked(trial) == nil else { return false }
        said = nil
        objectWillChange.send()
        settings[.trials] = states.filter { $0.id != trial.id } + [TrialState(id: trial.id, started: now(), firstDay: Trial.day(now()))]
        return true
    }

    /// 4.0 and 4.1 began the start sound test by themselves, and on its silent days the sound was
    /// missing while its switch was on. That test ends here, once. One the owner starts later goes on.
    func endUnasked() {
        guard !settings[.soundTestEnded], !AppModel.readsOnly else { return }
        settings[.soundTestEnded] = true
        end(Trial.startSound.id, .stopped("The start sound follows its switch again."))
    }

    private func end(_ id: String, _ outcome: TrialOutcome) {
        guard let state = state(id), state.isRunning else { return }
        let numbers = numbers(state)
        change(id) {
            $0.ended = now()
            $0.outcome = outcome
            $0.block = []
            ($0.a, $0.b) = (numbers.a.kept, numbers.b.kept)
        }
    }

    /// The owner ends it.
    func stop(_ id: String) { end(id, .stopped("You stopped it.")) }

    /// The owner changed a setting, wherever that was. What they set counts
    /// from this moment, so a trial of it is over. The same when Trials go off.
    func follow(_ setting: String) {
        let isAll = setting == Feature.trials.setting && !isOn
        for state in states where state.isRunning {
            guard let trial = trial(state.id), isAll || trial.setting == setting else { continue }
            end(state.id, .stopped(isAll ? "Tests were turned off." : "You changed the setting yourself."))
            said = "The test \u{201C}\(trial.title)\u{201D} ended: \(isAll ? "tests were turned off" : "you changed its setting")."
        }
    }

    /// Takes a finished one off the page.
    func clear(_ id: String) {
        guard state(id)?.isRunning == false else { return }
        objectWillChange.send()
        settings[.trials] = states.filter { $0.id != id }
    }

    /// "Use this one", after the end.
    func choose(_ id: String, _ side: Trial.Side) {
        guard state(id)?.isRunning == false, let trial = self.trial(id) else { return }
        trial.choose(settings, side)
        objectWillChange.send()
    }

    // MARK: A dictation

    /// At key down, before anything depends on it: this dictation's sides,
    /// for `DictationRun.variant`.
    func draw() -> String? {
        guard isOn else { return nil }
        var sides: Trial.Sides = [:]
        for state in running {
            guard let trial = self.trial(state.id), trial.idle(settings) == nil else { continue }
            if trial.unit == .day {
                sides[trial.id] = state.side(on: Trial.day(now()))
            } else {
                var block = state.block.isEmpty ? [Trial.Side.a, .a, .b, .b].shuffled() : state.block
                sides[trial.id] = block.removeFirst()
                change(state.id) { $0.block = block }
            }
        }
        return Trial.variant(sides)
    }

    /// The sides of a dictation that count now. A trial that ended since has none.
    func sides(of id: String) -> Trial.Sides {
        guard isOn else { return [:] }
        return Trial.sides(in: store.runs[id]?.variant).filter { state($0.key)?.isRunning == true }
    }

    // MARK: Numbers

    /// Counted from the dictations that are still there. One that was
    /// recovered after a crash was never pasted, so it says nothing.
    func numbers(_ state: TrialState) -> (a: TrialNumbers, b: TrialNumbers) {
        if let made = madeUp[state.id] { return made }
        if let a = state.a, let b = state.b { return (a, b) }
        var numbers = (a: TrialNumbers(), b: TrialNumbers())
        guard let trial = trial(state.id) else { return numbers }
        for item in store.items where item.createdAt >= state.started {
            guard let run = store.runs[item.id], let side = Trial.sides(in: run.variant)[state.id], trial.counts(item, run) else { continue }
            let fate = Fate(item, run)
            guard fate != .aside else { continue }
            let asked = DictationRun.asksCleanup(run.cleanup)
            let add = { (numbers: inout TrialNumbers) in
                numbers.add(
                    well: fate.wentWell, asked: asked, refused: asked && run.cleanup.flatMap(CleanupRefusal.init) != nil,
                    ms: item.status == .done ? run.ms?["total"] : nil, day: Trial.day(item.createdAt))
            }
            if side == .a { add(&numbers.a) } else { add(&numbers.b) }
        }
        return numbers
    }

    /// Ends what its rule says is over. Runs after each dictation, never
    /// between a key press and the microphone.
    func review() {
        guard isOn else { return }
        for state in running {
            guard let trial = self.trial(state.id) else { continue }
            let numbers = numbers(state)
            let (outcome, looks) = TrialRule.decide(trial, looks: state.looks, a: numbers.a, b: numbers.b)
            if looks != state.looks { change(state.id) { $0.looks = looks } }
            if let outcome { end(state.id, outcome) }
        }
    }

    /// Plain text for `Sotto --trials` and for "Copy my choices".
    func report() -> String {
        guard !states.isEmpty else { return "No trials yet." }
        return states.compactMap { state -> String? in
            guard let trial = self.trial(state.id) else { return nil }
            let numbers = numbers(state)
            func side(_ side: Trial.Side, _ numbers: TrialNumbers) -> String {
                let time = numbers.time.map { ", \($0) ms" } ?? ""
                let unknown = numbers.unknown > 0 ? ", \(numbers.unknown) could not be seen" : ""
                return "\(trial.name(side)): \(numbers.well) of \(numbers.count) went well\(unknown)\(time)"
            }
            let status: String
            switch state.outcome {
            case nil: status = "running, \(min(numbers.a.count, numbers.b.count)) of \(TrialRule.needed(looks: state.looks)) a side until the next look"
            case .won(let winner): status = "\(trial.name(winner)) won"
            case .same: status = "no difference found"
            case .stopped(let reason): status = "stopped: \(reason)"
            }
            // While it runs the sides stay unnamed, here too.
            let detail = state.isRunning ? "" : " (\(side(.a, numbers.a)); \(side(.b, numbers.b)))"
            return "\(trial.title): \(status)\(detail)"
        }
        .joined(separator: "\n")
    }
}

extension Trial {
    /// Why a test ended, as it was saved, in the words of 4.1: one that 4.0 ended still says "trial" and "refused".
    static func plain(_ reason: String) -> String {
        reason.replacingOccurrences(of: "Trials were", with: "Tests were").replacingOccurrences(of: "was refused", with: "was skipped")
    }
}

extension TrialNumbers {
    /// Made-up numbers of a believable shape, for the practice copy and the renders.
    static func made(count: Int, well: Int, unknown: Int, ms: Int, from day: Int) -> TrialNumbers {
        var numbers = TrialNumbers()
        for index in 0..<count {
            numbers.add(well: index * well / max(1, count) != (index + 1) * well / max(1, count), ms: ms + (index * 37) % 400 - 200, day: day + index * 8 / max(1, count))
        }
        for index in 0..<unknown { numbers.add(well: nil, ms: ms, day: day + index * 8 / max(1, unknown)) }
        return numbers
    }
}

extension Trials {
    /// One trial that runs and one that ended, with made-up numbers.
    func fillMadeUp() {
        let day = Trial.day(now())
        // Not the start sound: that is the test 4.2 ended, and the practice copy should not show it running.
        let running = TrialState(id: Trial.liveWords.id, started: now().addingTimeInterval(-9 * 86_400), firstDay: day - 9)
        var ended = TrialState(id: Trial.cleanupPrompt.id, started: now().addingTimeInterval(-21 * 86_400), firstDay: day - 21)
        ended.looks = 2
        ended.ended = now().addingTimeInterval(-2 * 86_400)
        ended.outcome = .won(.b)
        ended.a = TrialNumbers.made(count: 312, well: 237, unknown: 121, ms: 1_180, from: day - 21).kept
        ended.b = TrialNumbers.made(count: 309, well: 271, unknown: 118, ms: 1_210, from: day - 21).kept
        madeUp[running.id] = (.made(count: 143, well: 120, unknown: 52, ms: 1_100, from: day - 9), .made(count: 139, well: 121, unknown: 47, ms: 1_090, from: day - 9))
        objectWillChange.send()
        settings[.trials] = [running, ended]
    }
}
