import Foundation

/// How one dictation is cleaned. `three` is exactly what 0.3.0 did.
struct CleanupPlan: Equatable, Sendable {
    var prompt: CleanupPrompt?
    /// Compare word by word and put back what changed its meaning.
    var guards = false
    /// Clean long dictations in pieces of about this many words.
    var pieceWords: Int?
    /// And the first one of about this many, so that a dictation of forty words
    /// has only its end left when the key goes up.
    var firstWords: Int?
    /// Leave text alone that is short and already clean.
    var skipsClean = false
    /// Keep the fixed part of the prompt read.
    var staysWarm = false
    /// Lists are welcome although nobody counted out loud (notes).
    var allowsLists = false
    /// One more line for the kind of app the text goes to.
    var appLine: String?

    /// Words per piece in the app.
    static let usualPiece = 60
    static let usualFirst = 25
    static let three = CleanupPlan()
    var isThree: Bool { self == .three }
}

/// What came out, with what a benchmark or the numbers of a dictation need.
struct CleanupOutcome: Sendable {
    var text: String
    var refusal: CleanupRefusal?
    var pieces = 1
    var refusedPieces = 0
    /// Sentences put back as heard, and stretches where only some words were.
    var restored = 0
    var mended = 0
    var findings: [CleanupGuard.Finding] = []
    /// Places that were kept as said, and pieces that were not cleaned at all.
    var kept: [KeptPlace] = []
    /// The model was not asked at all.
    var wasSkipped = false
    /// For the benchmark: the result before the guard, and the model's time.
    var unguarded = ""
    var seconds = 0.0
    /// The parts of the wait, for the timing.
    var preparing = 0.0
    var reading = 0.0
    /// Pieces that were done while the owner was still talking.
    var early = 0
}

/// A stretch of a dictation that is cleaned on its own.
struct CleanupPart: Equatable, Sendable {
    var text: String
    /// What follows it: a space, or the line breaks the owner said.
    var glue = ""
    /// Directory terms this stretch probably mentions.
    var glossary: [String] = []
    /// What spoken forms typed out, to come back letter by letter.
    var kept: [String] = []
    /// Lines from About me that matter for this stretch, so that a piece cleaned
    /// ahead is asked for in the same words at the end.
    var about: AboutMe.Told?
    /// For the check afterwards.
    var known = CleanupGuard.Knowledge()
}

extension Cleaner {
    /// What the model is shown after the fixed prompt. The app line and the
    /// owner's own corrections come after the part that is kept warm.
    static func message(_ part: CleanupPart, _ request: CleanupRequest, appLine: String?) -> String {
        var message = ""
        if let appLine { message += "<note>\(appLine)</note>\n" }
        message += CleanupHabits.message(CleanupHabits.pick(request.examples, for: part.text))
        let about = part.about ?? request.about
        message += about.before
        return message + CleanupPrompt.list(part.glossary) + CleanupPrompt.wrap(part.text) + about.after
    }

    /// Line breaks said at the start or the end are part of the text.
    static func withBreaks(of said: String, _ text: String) -> String {
        guard said.contains(where: { !$0.isWhitespace }) else { return text }
        let start = said.prefix { $0.isWhitespace }.filter(\.isNewline), end = said.reversed().prefix { $0.isWhitespace }.filter(\.isNewline)
        return String(start) + text.trimmingCharacters(in: .whitespacesAndNewlines) + String(end)
    }

    /// Cuts a text at its line breaks, which always survive, and long parts
    /// into pieces. `glue` is what follows the piece.
    static func parts(_ text: String, size: Int?, first: Int? = nil) -> [CleanupPart] {
        var result: [CleanupPart] = []
        var rest = Substring(text)
        while !rest.isEmpty {
            let line = rest.prefix { $0 != "\n" }
            rest = rest.dropFirst(line.count)
            let breaks = rest.prefix { $0.isWhitespace }
            rest = rest.dropFirst(breaks.count)
            let pieces = size.map { CleanupPieces.pieces(String(line), size: $0, first: result.isEmpty ? first : nil) } ?? [String(line)]
            for (index, piece) in pieces.enumerated() {
                let trimmed = piece.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { continue }
                result.append(CleanupPart(text: trimmed, glue: index + 1 < pieces.count ? " " : String(breaks)))
            }
        }
        return result
    }

    /// Cleans a finished dictation a second way in the background, for the
    /// blind comparison. Gives way like `stream`: throws `GaveWay` as soon as
    /// a dictation needs the model, ask again later.
    func cleanAgain(_ request: CleanupRequest, _ parts: [CleanupPart], _ plan: CleanupPlan) async throws -> CleanupOutcome {
        guard cleaning == 0, giving.isEmpty else { throw GaveWay() }
        let work = Task { await self.run(request, parts, plan, isBehind: true) }
        let turn = giving.add { work.cancel() }
        defer { giving.remove(turn) }
        let outcome = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        if Task.isCancelled { throw CancellationError() }
        if giving.gaveWay(turn) { throw GaveWay() }
        return outcome
    }

    /// Cleans what is already certain while the owner still talks. The pieces
    /// wait here until `run` asks for exactly the same ones. `id` is the dictation.
    func cleanEarly(_ request: CleanupRequest, _ parts: [CleanupPart], _ plan: CleanupPlan, for id: String) {
        guard container != nil || replay != nil, !closed.contains(id) else { return }
        guard earlyWork == nil, cleaning == 0, parts.count > 1 || parts.first.map({ isFull($0, 0, plan) }) == true else { return }
        // As urgent as the dictation it is for: answers, notes and word packs stop now, not at the release.
        giving.giveWay()
        earlyWork = Task {
            _ = await self.run(request, parts, plan, onlyEarly: true)
            self.earlyWork = nil
        }
    }

    /// A piece that is long enough gets no more words, unless the next sentence
    /// takes it back. Then it is simply asked for again.
    private func isFull(_ part: CleanupPart, _ index: Int, _ plan: CleanupPlan) -> Bool {
        guard let size = index == 0 ? plan.firstWords ?? plan.pieceWords : plan.pieceWords else { return false }
        return part.text.wordCount >= size
    }

    /// Something of this dictation was cleaned, or is being cleaned, before the key went up.
    var isAhead: Bool { !early.isEmpty || earlyWork != nil }

    /// The recording is over: what is done stays for the cleanup, nothing new is begun.
    func closeEarly(_ id: String) {
        if !closed.contains(id) { closed = closed.suffix(20) + [id] }
    }

    /// Everything that waits is dropped: the dictation was cancelled, or is done.
    func forgetEarly(_ id: String? = nil) {
        if let id { closeEarly(id) }
        earlyWork?.cancel()
        early = [:]
    }

    /// Cleans the parts of `request.text` the way `plan` says. A piece the model fails on is
    /// delivered as heard; only when every piece failed is there a refusal.
    func run(_ request: CleanupRequest, _ parts: [CleanupPart], _ plan: CleanupPlan, onlyEarly: Bool = false, isBehind: Bool = false) async -> CleanupOutcome {
        if !onlyEarly && !isBehind { await takeOver(parts, request, plan) }
        defer {
            if !onlyEarly && !isBehind {
                cleaning -= 1
                early = [:]
            }
        }
        let prompt = plan.prompt ?? CleanupPrompt(instructions: Cleaner.prompt(for: request.style))
        var outcome = CleanupOutcome(text: "", pieces: 0)
        var firstRefusal: CleanupRefusal?
        for (index, part) in parts.enumerated() {
            if Task.isCancelled { return CleanupOutcome(text: request.text, refusal: .stopped) }
            // The last piece may still grow while the owner talks.
            if onlyEarly, stopsEarly || index == parts.count - 1 && !isFull(part, index, plan) { break }
            outcome.pieces += 1
            let shown = CleanupHabits.pick(request.examples, for: part.text)
            var written = part.text
            var before = part.text
            if plan.skipsClean, (shown.isEmpty && CleanupPieces.isClean(part.text, glossary: part.glossary)) || part.text.wordCount < 3 {
                if parts.count == 1 { outcome.wasSkipped = true }
                if part.text.wordCount < 3 {
                    written = CleanupGuard.light(part.text)
                    if part.text.first?.isUppercase == true { written = written.prefix(1).uppercased() + written.dropFirst() }
                }
                if !written.contains(where: \.isLetter) { written = part.text }
            } else {
                let message = prompt.isBare ? "text: \(part.text)\nout:" : Cleaner.message(part, request, appLine: plan.appLine)
                switch await writePiece(prompt, message, part.text, request.style, warm: plan.staysWarm, guarded: plan.guards, isEarly: onlyEarly, isUrgent: !isBehind) {
                case .success(let (text, wasEarly, seconds)):
                    outcome.seconds += seconds
                    outcome.preparing += lastWriting?.preparing ?? 0
                    outcome.reading += lastWriting?.reading ?? 0
                    before = text
                    if wasEarly { outcome.early += 1 }
                    if plan.guards {
                        // An "um" the model overlooked goes as well.
                        let bare = CleanupGuard.light(CleanupGuard.undressed(text, said: part.text, allowsLists: plan.allowsLists || shown.contains { $0.wanted.contains("\n- ") }))
                        let checked = CleanupGuard.check(bare, said: part.text, terms: part.glossary, protected: part.kept, style: request.style, habits: shown.flatMap(CleanupHabits.changes), known: part.known)
                        outcome.kept += checked.kept
                        outcome.restored += checked.restored
                        outcome.mended += checked.mended
                        outcome.findings += checked.findings
                        written = checked.text
                    } else {
                        written = text
                    }
                case .failure(let refusal):
                    if refusal == .stopped || refusal == .notLoaded { return CleanupOutcome(text: request.text, refusal: refusal) }
                    // A model was being loaded for too long: the next pieces would wait as long again.
                    if wasLate {
                        wasLate = false
                        return CleanupOutcome(text: request.text, refusal: refusal)
                    }
                    outcome.refusedPieces += 1
                    outcome.kept.append(KeptPlace(kept: part.text, reasons: [refusal.rawValue]))
                    firstRefusal = firstRefusal ?? refusal
                }
            }
            // A list ends with a line of its own.
            let glue = part.glue == " " && (written.split(separator: "\n").last?.first?.isNumber == true && written.contains("\n")) ? "\n" : part.glue
            outcome.text += written + glue
            outcome.unguarded += before + glue
        }
        outcome.text = Cleaner.withBreaks(of: request.text, outcome.text)
        if outcome.pieces > 0, outcome.refusedPieces == outcome.pieces { outcome.refusal = firstRefusal }
        return outcome
    }

    /// A dictation comes first: whatever else the model is writing stops, only
    /// a piece of this very dictation may be finished.
    private func takeOver(_ parts: [CleanupPart], _ request: CleanupRequest, _ plan: CleanupPlan) async {
        cleaning += 1
        giving.giveWay()
        guard let earlyWork else { return }
        let messages = parts.map { Cleaner.message($0, request, appLine: plan.appLine) }
        // A piece that still waits for the model is asked for again, so that one wait does not follow another.
        if let writing = earlyMessage, earlyHasTurn, messages.contains(writing) { stopsEarly = true } else { earlyWork.cancel() }
        // Escape ends the wait, and the piece with it.
        await withTaskCancellationHandler { await earlyWork.value } onCancel: { earlyWork.cancel() }
        stopsEarly = false
    }

    private func writePiece(
        _ prompt: CleanupPrompt, _ message: String, _ said: String, _ style: AppSettings.CleanupStyle, warm: Bool, guarded: Bool, isEarly: Bool, isUrgent: Bool
    ) async -> Result<(String, Bool, Double), CleanupRefusal> {
        let key = [prompt.instructions, message].joined(separator: "\u{1}")
        if let known = early[key] { return .success((known, true, 0)) }
        let replayKey = [replayModel, prompt.examples.map { "\($0)" }.joined(), key].joined(separator: "\u{1}")
        if let known = replay?(replayKey) {
            if known.isCutOff { return .failure(.length) }
            return Cleaner.check(known.text, raw: said, style: style, guarded: guarded).map { text in
                if isEarly { early[key] = text }
                return (text, false, known.seconds)
            }
        }
        guard let container else { return .failure(.notLoaded) }
        if isEarly { earlyMessage = message }
        defer { if isEarly { (earlyMessage, earlyHasTurn) = (nil, false) } }
        var ready: WarmPrompt?
        if warm { ready = await warmPrompt(prompt, urgent: isUrgent) }
        let words = said.wordCount
        let started = Date()
        do {
            var result = try await ModelTurn.shared.run(urgent: isUrgent) { [ready] in
                if isEarly { earlyHasTurn = true }
                return try await Cleaner.within(Double(20 + words / 10), late: TimedOut()) {
                    try await CleanupWriter.write(prompt, message: message, maxTokens: words * 3 + 96, warm: ready, in: container)
                }
            }
            if Task.isCancelled { return .failure(.stopped) }
            result.seconds = Date().timeIntervalSince(started)
            let seconds = result.seconds
            record?(replayKey, result)
            lastWriting = result
            // Half a text is no text.
            if result.isCutOff { return .failure(.length) }
            return Cleaner.check(result.text, raw: said, style: style, guarded: guarded).map { text in
                if isEarly { early[key] = text }
                return (text, false, seconds)
            }
        } catch {
            if Task.isCancelled || error is CancellationError { return .failure(.stopped) }
            wasLate = error is ModelTurn.Late
            return .failure(error is TimedOut || wasLate ? .timeout : .failed)
        }
    }

    /// The next prompt is read again.
    func forgetWarm() { warmPrompts = [] }

    /// Reads the fixed part of the prompt, unless that is done already.
    @discardableResult
    func warmPrompt(_ prompt: CleanupPrompt, urgent: Bool = false) async -> WarmPrompt? {
        if let known = warmPrompts.first(where: { $0.prompt == prompt }) { return known }
        guard let container else { return nil }
        let made = try? await ModelTurn.shared.run(urgent: urgent) { () async throws -> WarmPrompt in
            // Somebody may have read it while this waited.
            if let known = self.warmPrompts.first(where: { $0.prompt == prompt }) { return known }
            return try await CleanupWriter.warm(prompt, in: container)
        }
        guard let made else { return nil }
        // The model may have been changed while this was read.
        guard self.container === container else { return nil }
        // One for Tidy, one for Rewrite.
        warmPrompts = (warmPrompts.filter { $0.prompt != prompt } + [made]).suffix(2)
        return made
    }
}
