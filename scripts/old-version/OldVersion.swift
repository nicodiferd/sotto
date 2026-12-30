import CryptoKit
import Foundation

/// Goes into a workspace of an older Sotto (see `docs/four-seams.md`), so that
/// its own code reads and changes a database a newer one wrote:
/// `Sotto --selftest --visit <folder>`. Never the real data: the
/// folder holds a key of its own.
@MainActor
enum OldVersion {
    static func visit(_ folder: URL, _ model: AppModel) async -> Int32 {
        var failures: Int32 = 0
        func check(_ name: String, _ passed: Bool, _ detail: String = "") {
            print("\(passed ? "PASS" : "FAIL")  old: \(name)  [\(detail)]")
            if !passed { failures += 1 }
        }
        Paths.overrideRoot = folder
        guard let key = try? Data(contentsOf: folder.appendingPathComponent("throwaway.key")),
            let store = try? Store(vault: Vault(key: SymmetricKey(data: key)), url: Paths.database)
        else {
            check("the database opens", false)
            return 1
        }
        let vault = store.vault
        let names = store.items.map(\.id).sorted()
        check("reads every dictation", names == ["again", "corrected", "fixed", "goes", "plain"] && !store.items.contains(where: \.unreadable), "\(names)")
        check("reads the original and the corrected text",
            store.item("corrected")?.rawText == "ship the keti build tonight" && store.item("corrected")?.cleanText == "Ship the Kedi build tonight.")
        check("reads the meetings", store.meetings.count == 3 && store.meetings.allSatisfy { !$0.unreadable }, "\(store.meetings.map(\.title))")
        check("reads the lines and notes of a meeting",
            store.segments(of: "notes").map(\.text) == ["we take the blue boat to the island"] && store.meeting("notes")?.details.notes?.contains("blue boat") == true)
        check("reads the Directory", store.terms.map(\.text).sorted() == ["Brindlow", "Kedi", "Seedbook"])
        check("finds both", store.search("keti").contains { $0.id == "corrected" } && !store.searchMeetings("island").isEmpty)

        let settings = model.settings
        settings.audioRetention = .forever
        settings.meetingAudioRetention = .forever
        settings.cleanupEnabled = false
        settings.playSounds = false
        await model.loadSpeechModel()
        check("the speech model loads", model.models.speech == .ready)
        let backups = BackupService(store: store, settings: settings)
        let controller = DictationController(
            store: store, vault: vault, settings: settings, models: model.models, transcriber: model.transcriber,
            cleaner: model.cleaner, backups: backups, permissions: model.permissions, voices: model.voices)

        // Through its own buttons: Transcribe Again, a correction, Delete.
        controller.retranscribe("again")
        for _ in 0..<600 where controller.phase.isBusy { try? await Task.sleep(nanoseconds: 50_000_000) }
        check("Transcribe Again works", store.item("again")?.status == .done && store.item("again")?.rawText.lowercased().contains("lunch") == true, store.item("again")?.rawText ?? "")
        controller.saveEdit("plain", text: "Changed by the old version.")
        store.delete("goes")
        store.deleteMeeting("gone")
        store.updateMeeting("notes") { $0.details.notes = "## Summary\nThe old version wrote this about the island." }
        store.updateMeeting("same") { $0.details.title = "Renamed by the old version" }

        // A crash in the old version, picked up by the old version.
        _ = try? store.beginRecording(id: "by-old", targetApp: "Mail", audioFile: "none")
        store.update("by-old") {
            $0.rawText = "written by the old version"
            $0.status = .cleaning
        }
        await controller.recoverUnfinished()
        check("recovers its own", store.item("by-old")?.status == .done)
        controller.sweepAudio()

        guard let snapshot = backups.backupNow() else {
            check("backs up", false, backups.lastError ?? "")
            return failures
        }
        check("restores its backup", (try? backups.restore(snapshot)) != nil && store.items.count == 5, "\(store.items.count)")
        let newer = folder.appendingPathComponent("backup-by-new.sqlite")
        check("accepts a backup the newer version made", (try? store.validateSnapshot(newer)) == 5)
        // As after a day of dictations: whatever is not among the newest thirty goes.
        for _ in 0..<34 { _ = backups.backupNow() }
        check("goes on backing up", backups.lastError == nil, backups.lastError ?? "")
        print(failures == 0 ? "OLD OK" : "OLD FAILED (\(failures))")
        return failures
    }
}
