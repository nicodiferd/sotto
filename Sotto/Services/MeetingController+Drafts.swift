import Foundation

/// Better notes without a trip to Settings. When the large model cannot write
/// (a call is on, or memory is short), the everyday one writes a draft, and
/// this writes it again once there is room, also after a restart. The mark is
/// in `MeetingSide.isDraft`.
extension MeetingController {
    /// What the line on the notes offers.
    enum Offer: Equatable {
        /// The large model is on this Mac and nobody chose it.
        case better
        /// It was chosen: this many meetings of the last two weeks have the notes of the everyday one.
        case recent(Int)

        var words: String {
            switch self {
            case .better: return "The larger notes model is on this Mac. Use it for this and later meetings?"
            case .recent(1): return "Also write the notes of 1 other meeting from the last two weeks again?"
            case .recent(let count): return "Also write the notes of \(count) other meetings from the last two weeks again?"
            }
        }
        var button: String { self == .better ? "Use It" : "Write Again" }
    }

    static let recentDays = 14.0

    var largeModel: NotesModel.Choice? { settings.largeNotesModel(isOnDisk: isOnDisk) }

    func offer(for meeting: Meeting) -> Offer? {
        guard meeting.status == .done, meeting.details.notes != nil, !meeting.unreadable else { return nil }
        switch settings[.notesOffer] {
        case .over: return nil
        case .open: return settings.readyNotesModel(isOnDisk) == nil ? nil : .better
        case .recent:
            let count = largeModel == nil ? 0 : recentOnes().count
            return count == 0 ? nil : .recent(count)
        }
    }

    /// Yes to the line: the large model from now on, and for this meeting at once.
    func useBetterNotes(_ id: String) {
        guard let large = settings.readyNotesModel(isOnDisk) else { return }
        settings.chooseNotesModel(large.id, isOnDisk: isOnDisk)
        waitForLargeModel(id)
    }

    /// Yes to the second one: the last two weeks, one after another.
    func writeRecentAgain() {
        settings[.notesOffer] = .over
        for meeting in recentOnes() { store.updateSide(meeting.id) { ($0.isDraft, $0.draftTries) = (true, nil) } }
        writeDraftsAgain()
    }

    func dismissOffer() { settings[.notesOffer] = .over }

    private func recentOnes(now: Date = Date()) -> [Meeting] {
        store.meetings.filter {
            $0.status == .done && !$0.unreadable && $0.details.notes != nil && now.timeIntervalSince($0.createdAt) < Self.recentDays * 86_400
                && !isByLargeModel($0.id) && store.side($0.id).isDraft != true && !isShort($0.id)
        }
    }

    private func isShort(_ id: String) -> Bool {
        var words = 0
        for line in store.segments(of: id).spoken {
            words += line.text.wordCount
            if words >= 20 { return false }
        }
        return true
    }

    func isByLargeModel(_ id: String) -> Bool {
        guard let details = store.meeting(id)?.details, details.notes != nil else { return false }
        return details.notesModel.flatMap(NotesModel.choice)?.isLarge == true
    }

    /// Better notes follow, and the large model is still the one that writes them.
    func isDraft(_ id: String) -> Bool { store.side(id).isDraft == true && largeModel != nil }

    /// Has the large model write them as soon as there is room.
    func waitForLargeModel(_ id: String) {
        store.updateSide(id) { ($0.isDraft, $0.draftTries) = (true, nil) }
        writeDraftsAgain()
    }

    // MARK: Writing them

    private var drafts: [String] {
        store.meetings.filter { $0.status == .done && !$0.unreadable && store.side($0.id).isDraft == true }.sorted { $0.createdAt > $1.createdAt }.map(\.id)
    }

    /// Goes on by itself until there is no draft left. Called at every start and whenever one is added.
    func writeDraftsAgain() {
        guard draftWork == nil, !AppModel.readsOnly, largeModel != nil, !drafts.isEmpty else { return }
        draftWork = Task { [weak self] in
            while let self, let large = self.largeModel, !self.drafts.isEmpty, !Task.isCancelled {
                if let id = self.drafts.first(where: { self.working[$0] == nil }), await self.isFree(for: large) {
                    await self.writeDraft(id, large)
                    // The next one lets others have their turn first.
                    try? await Task.sleep(nanoseconds: UInt64(min(self.draftPause, 2) * 1e9))
                } else {
                    try? await Task.sleep(nanoseconds: UInt64(self.draftPause * 1e9))
                }
            }
            self?.draftWork = nil
        }
    }

    private func isFree(for large: NotesModel.Choice) async -> Bool {
        guard !isCalling, !isDictating(), working.isEmpty, !OnlyOne.isAside, models.polish == .ready else { return false }
        return await notesModel.isFree(for: large)
    }

    private func writeDraft(_ id: String, _ large: NotesModel.Choice) async {
        guard working[id] == nil, store.side(id).isDraft == true else { return }
        let tries = store.side(id).draftTries ?? 0
        // Three times begun and never done, also when it took Sotto down with it: the draft stays what it is.
        guard tries < 3, !isShort(id), store.updateSide(id, { $0.draftTries = tries + 1 }) else {
            store.updateSide(id) { $0.isDraft = nil }
            return
        }
        recognizeExport(id)
        setWorking(id, "Writing better notes")
        renameUsersLines(id)
        do {
            // No room after all, or a call: that was no try.
            if try await !writeCheckedNotes(id, with: large), await !notesModel.isFree(for: large) { store.updateSide(id) { $0.draftTries = tries } }
        } catch {
            if Self.isPassing(error) { store.updateSide(id) { $0.draftTries = tries } }
            // It would say the same again.
            if error is NothingCertain { store.updateSide(id) { ($0.isDraft, $0.draftTries) = (nil, nil) } }
        }
        setWorking(id, nil)
        if staleNotes.remove(id) != nil { renameInNotes(id) }
        await judgeTasks(id)
        exportMarkdown(id)
        backups.scheduleSoon()
    }
}
