import Foundation

/// Where telling voices apart meets search and answers: what one does to a
/// meeting has to show at once in the other.
extension SelfTest {
    /// Writes the line it is told to, with the number the prompt gives it.
    private struct OneLine: AnswerModel {
        var row: String
        var about: String

        func stream(
            instructions: String, prompt: String, maxTokens: Int, timeout: Double, onText: @escaping @Sendable (String) async -> Void
        ) async throws {
            guard instructions == MeetingAsker.instructions else { return await onText("yes") }
            let line = prompt.components(separatedBy: "\n").first { $0.hasPrefix("[") && $0.contains(about) }
            await onText(line.map { "- \(row) \($0.prefix { $0 != "]" })]" } ?? "NONE")
        }
    }

    static func combinedChecks(_ model: AppModel) async {
        let store = model.store
        let meetings = model.meetings
        let print = VoiceTests.voice(3)

        /// Two voices on one source, the second one cut out of a line of the first.
        func addMeeting(_ title: String) -> (id: String, lines: [MeetingSegment]) {
            let id = UUID().uuidString
            _ = try? store.beginMeeting(id: id, micFile: id + ".mic", systemFile: id + ".call")
            func line(_ start: Double, _ speaker: String, _ text: String) -> MeetingSegment {
                MeetingSegment(
                    id: UUID().uuidString, meetingID: id, track: .system, speaker: speaker, start: start, end: start + 6, text: text)
            }
            let lines = [
                line(0, "s1", "the walnut budget is eleven thousand yes I will order the cabinets"),
                line(10, "s2", "the paint arrives on Tuesday"), line(20, "s1", "we still need a carpenter"),
            ]
            lines.forEach { store.addSegment($0) }
            store.updateMeeting(id) {
                $0.details.title = title
                $0.details.autoTitle = false
                $0.details.heard = [
                    "s1": HeardVoice(samples: [VoiceSample(print: print, seconds: 30, source: .call, meetingID: id, speaker: "s1")]),
                    "s2": HeardVoice(samples: [VoiceSample(print: VoiceTests.voice(5), seconds: 30, source: .call, meetingID: id, speaker: "s2")]),
                ]
                $0.status = .done
            }
            return (id, lines)
        }
        func find(_ text: String, _ person: String? = nil) -> [SearchHit] {
            store.index.searchNow(text, filter: SearchFilter(person: person, source: .meeting), limit: .max).hits
        }

        let (id, lines) = addMeeting("Workshop fitting")
        meetings.setSpeakerName(id, speaker: "s1", name: "Oda")
        check("naming a voice shows at once in search", find("walnut", "oda").map(\.line) == [lines[0].id] && find("oda cabinets").first?.speaker == "Oda")
        meetings.undoCorrection(id)
        check("undoing a name does too", find("walnut", "oda").isEmpty && find("walnut").first?.speaker == "Speaker 1")
        meetings.setSpeakerName(id, speaker: "s1", name: "Oda")

        // An answer is on screen while the meeting is corrected.
        let status = ModelStatus()
        status.polish = .ready
        let asker = AskController(
            store: store, models: status, settings: model.settings,
            model: OneLine(row: "Oda will order the cabinets", about: "order the cabinets"), dictation: model.controller)
        func ask() async {
            asker.ask("What did Oda say about the cabinets?")
            await asker.finish()
        }
        func settle(_ done: () -> Bool) async {
            for _ in 0..<60 where !done() { try? await Task.sleep(nanoseconds: 50_000_000) }
        }
        await ask()
        check("an answer names who said it", asker.answer?.statements.first?.sources.first?.line == lines[0].id && asker.answer?.statements.first?.isUnnamed == false)

        // The line is cut where the speaker changes: the second half was somebody else.
        var (left, right) = (lines[0], lines[0])
        (left.text, left.end) = ("the walnut budget is eleven thousand", 3)
        right = MeetingSegment(
            id: UUID().uuidString, meetingID: id, track: .system, speaker: "s1", start: 3, end: 6, text: "yes I will order the cabinets")
        let cut = store.splitSegments(id, [lines[0].id: [.init(segment: left, words: []), .init(segment: right, words: [])]])
        check("a cut line is found at its new place", cut && find("cabinets").map(\.line) == [right.id] && find("walnut").map(\.line) == [left.id])
        await settle { asker.answer?.statements.first?.sources.first?.line == right.id }
        check("a link follows its words into the new line",
            asker.answer?.statements.first?.sources.map(\.line) == [right.id] && asker.answer?.rows.first?.hit.text == right.text
                && asker.answer?.cited(in: "m:" + id) == [right.id] && asker.chosen == asker.answer?.rows.first?.tag)

        meetings.moveLines(id, [right.id], to: "s2")
        check("a moved line belongs to its new speaker at once", find("cabinets", "oda").isEmpty && find("cabinets").first?.speaker == "Speaker 2")
        await settle { asker.answer?.statements.isEmpty == true }
        check("an answer does not go on crediting the wrong person", asker.answer?.statements.isEmpty == true && asker.answer?.isOutdated == true)
        meetings.undoCorrection(id)
        check("undoing a move does too", find("cabinets", "oda").map(\.line) == [right.id])

        meetings.mergeVoices(id, "s2", into: "s1")
        check("merged voices are one person at once", find("paint", "oda").map(\.line) == [lines[1].id])
        meetings.undoCorrection(id)
        check("undoing a merge does too", find("paint", "oda").isEmpty && find("paint").first?.speaker == "Speaker 2")

        // A guess is a question, in search and in answers.
        store.updateMeeting(id) { $0.details.suggestions = ["s2": NameSuggestion(name: "Pim", reason: .voice)] }
        check("a guessed name is not searched as if it were sure", find("paint", "pim").isEmpty && find("paint").first?.guess == "Pim" && find("paint").first?.speaker == "Speaker 2")
        let guessing = AskController(
            store: store, models: status, settings: model.settings,
            model: OneLine(row: "The paint arrives on Tuesday", about: "paint arrives"), dictation: model.controller)
        guessing.ask("When does the paint arrive?")
        await guessing.finish()
        let guess = guessing.answer?.statements.first
        check("an answer that rests on a guessed name is uncertain", guess?.isUnnamed == true && guess?.caution?.contains("may be Pim") == true, guess?.caution ?? "none")
        let naming = AskController(
            store: store, models: status, settings: model.settings, model: OneLine(row: "Pim said the paint arrives on Tuesday", about: "paint arrives"),
            dictation: model.controller)
        store.saveTerms([VocabularyTerm(text: "Pim", kind: .person)])
        naming.ask("What did Pim say about the paint?")
        await naming.finish()
        let named = naming.answer?.statements.count == 1 && naming.answer?.statements.first?.isUnnamed == true
        let suggestion = store.meeting(id)?.details.suggestions
        store.updateMeeting(id) { $0.details.suggestions = nil }
        await settle { naming.answer?.statements.isEmpty == true }
        check("an answer lets go of a guess that is turned down", named && naming.answer?.statements.isEmpty == true, "\(named), \(naming.answer?.nothing ?? "")")
        store.updateMeeting(id) { $0.details.suggestions = suggestion }
        meetings.acceptSuggestion(id, speaker: "s2")
        await settle { guessing.answer?.statements.first?.isUnnamed == false }
        check("and certain once the name is confirmed",
            find("paint", "pim").map(\.line) == [lines[1].id] && guessing.answer?.statements.first?.isUnnamed == false && guessing.answer?.statements.first?.sources.first?.speaker == "Pim")

        // What people sound like stays out of everything but the Store.
        check("the Store has voices to leak", store.terms.contains(where: \.knowsVoice) && store.meeting(id)?.voiceKeys.isEmpty == false)
        check("no voice print is in the index", !store.index.holdsVoices)
        let shared = [meetings.markdown(id) ?? "", String(describing: find("paint")), String(describing: guessing.answer)].joined()
        check("no voice print is in an export, a result or an answer", !shared.contains("VoiceSample") && !shared.contains("HeardVoice") && !shared.contains("packed"))
        let packed = print.withUnsafeBytes { Data($0) }
        var leaks: [String] = []
        let files = FileManager.default.enumerator(at: Paths.root, includingPropertiesForKeys: nil)
        while let url = files?.nextObject() as? URL {
            guard let data = try? Data(contentsOf: url) else { continue }
            if data.range(of: packed) != nil || data.range(of: Data(packed.base64EncodedString().utf8)) != nil { leaks.append(url.lastPathComponent) }
        }
        check("no voice print is readable on disk", leaks.isEmpty, "\(leaks)")

        store.forgetVoices(of: Set(store.terms.filter { ["Oda", "Pim"].contains($0.text) }.map(\.id)))
        check("forgetting a voice clears the prints and keeps the words",
            !store.terms.contains { $0.text == "Oda" && $0.knowsVoice } && store.meeting(id)?.voiceKeys.isEmpty == true && find("walnut", "oda").count == 1)

        // Delete everything, on a store of its own.
        let folder = Paths.root.appendingPathComponent("combined", isDirectory: true)
        try? Paths.ensureDirectory(folder)
        if let other = try? Store(vault: model.vault, url: folder.appendingPathComponent("combined.sqlite")) {
            let gone = UUID().uuidString
            _ = try? other.beginMeeting(id: gone, micFile: "a", systemFile: "b")
            let line = MeetingSegment(id: UUID().uuidString, meetingID: gone, track: .mic, speaker: "me", start: 0, end: 2, text: "the walnut desk")
            other.addSegment(line)
            other.saveWords([WordTime(start: 0, end: 1)], for: line)
            var owner = OwnerVoice()
            owner.add(VoiceSample(print: print, seconds: 9, source: .dictation))
            other.saveOwnerVoice(owner)
            other.deleteAll()
            let again = try? Store(vault: model.vault, url: folder.appendingPathComponent("combined.sqlite"))
            check("Delete everything clears words, times, voices and the index",
                other.index.inspect { $0.isEmpty } && other.ownerVoice.samples.isEmpty && again?.ownerVoice.samples.isEmpty == true && again?.words(of: gone).isEmpty == true
                    && again?.meetings.isEmpty == true)
            try? Paths.ensure()
        } else {
            check("combined store opens", false)
        }
        store.deleteMeeting(id)
        store.deleteTerms(Set(store.terms.map(\.id)))
    }
}
