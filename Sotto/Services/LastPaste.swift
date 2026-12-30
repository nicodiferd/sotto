import Foundation

/// The last text that was pasted, for a minute, and the one way to change it
/// afterwards: find exactly that text in the same field, select it, and paste
/// over it. What cannot be found that way is not touched. In memory only.
///
/// Whatever goes through here is Sotto's own change, so nothing is learned from
/// it: the dictation is marked before anything happens.
@MainActor
struct LastPaste {
    let id: String
    let target: OutputService.Target
    var landed: Landed
    /// The text Sotto stands for: as it was pasted, or as it was fixed since.
    var text: String
    /// Exactly what was said, with the spaces of the place. Nil for an edit
    /// by voice, where that is an instruction.
    let heard: String?
    /// What was selected there and went away with the paste. Empty when nothing
    /// was, nil when nobody knows.
    var replaced: String?
    /// Which of the two is in the field.
    var showsHeard = false
    var at = Date()
    /// Return was pressed after it. The field is another message by now.
    var isSent = false

    private var shown: String { showsHeard ? heard ?? text : text }

    static var now: LastPaste?

    /// For a minute, with the element and the place of the text, and nothing
    /// of what stands around it.
    static func keep(_ last: LastPaste) {
        var last = last
        let around = last.landed.focus.around
        last.landed.focus.around = .init(kind: around.kind, start: last.landed.start ?? around.start)
        now = last
        let (id, at) = (last.id, last.at)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64((limit + 1) * 1e9))
            if now?.id == id, now?.at == at { now = nil }
        }
    }

    /// Dictations whose text Sotto changed itself, or whose fix it already
    /// knows from the owner. The watcher learns nothing more from those.
    private static var settled: Set<String> = []
    static func isSwapped(_ id: String) -> Bool { settled.contains(id) }
    static func settle(_ id: String) { settled.insert(id) }

    static let limit = 60.0

    enum Result: Equatable {
        case swapped(toHeard: Bool)
        /// The field cannot be read or written, so the owner pastes it.
        case copied(toHeard: Bool)
        case same, nothing
        /// It was no dictation.
        case edit

        var message: String {
            switch self {
            case .swapped(true): return "Your exact words"
            case .swapped(false): return "Cleaned up again"
            case .copied(true): return "Copied what you said"
            case .copied(false): return "Copied the cleaned text"
            case .edit: return "That was an edit by voice"
            case .same: return "That is exactly what you said"
            case .nothing: return "Nothing pasted in the last minute"
            }
        }
    }

    /// Swaps the text in the field, or only copies the other one when that is
    /// not surely possible. Undo is not used: in a terminal it means something else.
    static func swap(settings: AppSettings, isHeld: () -> Bool, on place: OutputService.LandingOutlet) async -> Result {
        guard var last = now, Date().timeIntervalSince(last.at) <= limit else {
            now = nil
            return .nothing
        }
        guard let heard = last.heard else { return .edit }
        guard heard.trimmingCharacters(in: .whitespaces) != last.text.trimmingCharacters(in: .whitespaces) else { return .same }
        let other = last.showsHeard ? last.text : heard
        let toHeard = !last.showsHeard
        guard await put(settings, isHeld, on: place, over: last, { _ in other }) != nil else {
            PasteTransaction.put(other.trimmingCharacters(in: .whitespaces), on: place.clipboard)
            // The field still shows what it did.
            last.at = Date()
            keep(last)
            return .copied(toHeard: toHeard)
        }
        now?.showsHeard = toHeard
        return .swapped(toHeard: toHeard)
    }

    // MARK: Changing it

    enum Change: Equatable {
        case replaced
        /// Not surely possible, so the new text is on the clipboard. What the pill says.
        case copied(String)
    }

    /// Whether the text of this dictation can probably still be changed where it is.
    static func isOffered(_ id: String) -> Bool {
        guard let now, now.id == id, !now.isSent, Date().timeIntervalSince(now.at) <= limit, now.target.mayRead else { return false }
        return now.landed.focus.node != nil && now.landed.focus.around.kind.takesText && now.target.bundleID.map(AppKind.init) != .terminal
    }

    /// Whether it can be taken out again, with what was there before.
    static func canTakeOut(_ id: String) -> Bool { isOffered(id) && now?.replaced != nil }

    /// Puts another text where the one of this dictation stands. `text` gets
    /// the place, for the space and the small letter that belong there.
    static func replace(
        _ id: String, settings: AppSettings, isHeld: () -> Bool = { false }, on place: OutputService.LandingOutlet, called name: String,
        with text: (ContextReader.Focus) -> String
    ) async -> Change {
        settle(id)
        if isOffered(id), let last = now, let landed = await put(settings, isHeld, on: place, over: last, text) {
            now?.text = landed.text
            now?.showsHeard = false
            return .replaced
        }
        PasteTransaction.put(text(.init()).trimmingCharacters(in: .whitespaces), on: place.clipboard)
        return .copied("Copied \(name). Press \u{2318}V")
    }

    /// Takes the text of this dictation out again. False when it is not there
    /// any more exactly as it was pasted: then nothing is touched. A selection
    /// it had replaced is put back.
    static func takeOut(_ id: String, settings: AppSettings, isHeld: () -> Bool = { false }, on place: OutputService.LandingOutlet) async -> Bool {
        settle(id)
        guard canTakeOut(id), let last = now, let before = last.replaced else { return false }
        if !before.isEmpty {
            guard await put(settings, isHeld, on: place, over: last, { _ in before }) != nil else { return false }
            now = nil
            return true
        }
        guard let picked = await select(last.shown, last, on: place) else { return false }
        guard let over = OutputService.Over(picked.focus) else {
            await giveBack(picked)
            return false
        }
        let end = Date().addingTimeInterval(1.5)
        while isHeld(), Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
        // The last look: whatever else is selected by now is the owner's.
        guard let app = last.target.processID, place.front() == app, over.isStill(in: await place.focus(app, last.target.bundleID)),
            place.front() == app, place.press(.delete)
        else {
            await giveBack(picked)
            return false
        }
        await goBack(to: picked.cursor, in: picked.focus, from: over.start + over.length, by: -over.length)
        now = nil
        OwnPaste.forget()
        return true
    }

    /// Selects what stands there and pastes over it. Nil when it was not pasted.
    private static func put(
        _ settings: AppSettings, _ isHeld: () -> Bool, on place: OutputService.LandingOutlet, over last: LastPaste, _ text: (ContextReader.Focus) -> String
    ) async -> Landed? {
        settle(last.id)
        guard !last.isSent, let picked = await select(last.shown, last, on: place) else { return nil }
        guard let over = OutputService.Over(picked.focus) else {
            await giveBack(picked)
            return nil
        }
        let focus = picked.focus
        let landed = await OutputService.land(in: last.target, on: place, over: over, after: settings[.afterPaste], isHeld: isHeld, text: text)
        guard landed.landing.isPasted else {
            // A busy app may still take the text, and then it has to go over the old one.
            if landed.landing != .waiting { await giveBack(picked) }
            return nil
        }
        var next = last
        next.landed = landed
        next.landed.focus = focus
        next.at = Date()
        keep(next)
        if landed.isSeen { await goBack(to: picked.cursor, in: focus, from: over.start + over.length, by: landed.text.utf16.count - over.length) }
        return landed
    }

    /// A selection Sotto made: where, and what was there before.
    private struct Picked: @unchecked Sendable {
        var focus: ContextReader.Focus
        let node: FieldNode
        let range: NSRange
        /// Where the owner's cursor was, or the end of the text when nobody knows.
        let cursor: NSRange
    }

    /// Nothing came of it: the cursor goes back, or the next key would replace
    /// the text. Only while the selection is still the one Sotto made.
    private static func giveBack(_ picked: Picked) async {
        await ContextReader.offMain { _ = isGivenBack(picked) }
    }

    private nonisolated static func isGivenBack(_ picked: Picked) -> Bool {
        picked.node.range("AXSelectedTextRange") == picked.range && picked.node.select(picked.cursor)
    }

    /// The owner had typed on behind the text: the cursor goes back to where
    /// they were, unless they have moved it themselves by now.
    private static func goBack(to cursor: NSRange, in focus: ContextReader.Focus, from end: Int, by change: Int) async {
        guard cursor.length == 0, cursor.location > end, let node = focus.node else { return }
        await ContextReader.offMain {
            for _ in 0..<10 {
                if node.range("AXSelectedTextRange") == NSRange(location: end + change, length: 0) {
                    _ = node.select(NSRange(location: cursor.location + change, length: 0))
                    return
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
    }

    /// Selects the text in its field. Nil when it is not there, or not surely the only thing selected.
    private static func select(
        _ text: String, _ last: LastPaste, on place: OutputService.LandingOutlet
    ) async -> Picked? {
        guard let front = place.front(), front == last.target.processID, last.target.mayRead,
            last.target.bundleID.map(AppKind.init) != .terminal
        else { return nil }
        let current = await place.focus(front, last.target.bundleID)
        var known = last.landed.focus
        guard let node = current.node, let old = known.node, node.isSame(as: old) else { return nil }
        known.node = node
        guard let found = await PastedPlace.find(text, in: known, isExact: true) else { return nil }
        let bundleID = last.target.bundleID
        let range = NSRange(location: found.start, length: found.length)
        // Longer than can be compared: nothing is selected at all.
        guard range.length <= FieldReader.selectionLimit else { return nil }
        let (picked, isLate) = await ContextReader.offMain { () -> (Picked, Bool) in
            let cursor = node.range("AXSelectedTextRange") ?? NSRange(location: NSMaxRange(range), length: 0)
            var picked = Picked(focus: .init(), node: node, range: range, cursor: cursor)
            _ = node.select(range)
            // A web page answers a little later.
            for _ in 0..<10 {
                if node.range("AXSelectedTextRange") == range {
                    // With what stands on both sides, for the fit. `keep` drops it again.
                    picked.focus = ContextReader.Focus(node: node, around: FieldReader.around(node, bundleID: bundleID))
                    return (picked, false)
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            return (picked, true)
        }
        guard isLate else { return picked }
        // The app may still do it. Then it is taken back as soon as it shows.
        DispatchQueue.global(qos: .userInitiated).async {
            for _ in 0..<40 {
                if isGivenBack(picked) { return }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        return nil
    }
}
