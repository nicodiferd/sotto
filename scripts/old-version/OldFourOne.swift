import CryptoKit
import Foundation

/// What 4.1 is asked beyond `OldVersion`, after it, in the same folder: a
/// history with the parts only 4.2 knows, and 4.2's settings.
@MainActor
enum OldFourOne {
    static func visit(_ folder: URL, _ model: AppModel) -> Int32 {
        var failures: Int32 = 0
        func check(_ name: String, _ passed: Bool, _ detail: String = "") {
            print("\(passed ? "PASS" : "FAIL")  4.1: \(name)  [\(detail)]")
            if !passed { failures += 1 }
        }
        guard let key = try? Data(contentsOf: folder.appendingPathComponent("throwaway.key")) else { return 1 }
        let vault = Vault(key: SymmetricKey(data: key))
        guard let store = try? Store(vault: vault, url: Paths.database) else { check("the database opens", false); return 1 }
        check("nothing is in the way", store.copyProblem == nil && store.unreadableCount == 0, store.copyProblem ?? "")
        check("reads the numbers, the correction and the notes line by line",
            store.runs["corrected"]?.ms?["total"] == 700 && store.corrections.contains { $0.id == "fixed" && $0.correction.wanted.contains("Tuesday") }
                && store.side("same").lines?.count == 2)
        check("reads the snippet that was brought in", store.personal.snippets.map(\.phrase) == ["my garden address"])
        if var term = store.terms.first(where: { $0.text == "Seedbook" }) {
            term.aliases.append("sea book")
            store.saveTerms([term])
        }
        store.personal.flush()

        // 4.2 made these its own way: a clone, not a VACUUM.
        let files = (try? FileManager.default.contentsOfDirectory(at: Paths.defaultBackupDir, includingPropertiesForKeys: nil)) ?? []
        let days = files.filter { $0.lastPathComponent.hasPrefix("day-") || $0.lastPathComponent.hasPrefix("version-") }
        check("its backups are whole for 4.1 too", !days.isEmpty && days.allSatisfy { (try? store.validateSnapshot($0)) == 5 }, "\(days.count)")

        // Settings.
        let settings = model.settings
        guard let theirs = NSDictionary(contentsOf: folder.appendingPathComponent("settings.plist")) as? [String: Any] else { check("settings are there", false); return 1 }
        settings.defaults.setPersistentDomain(theirs, forName: AppSettings.selfTestSuite)
        settings.values = [:]
        let wrong = Feature.all.filter { settings.isOn($0) == $0.isOnByDefault }.map(\.id)
        check("every switch is as 4.2 left it", wrong.isEmpty, wrong.joined(separator: " "))
        check("and the settings", settings[.pillPlace] == .top && settings[.captionSize] == 30 && settings[.afterPaste] == .keepDictation && settings[.notesLength] == .shorter
            && settings[.appChoices].groups["mail"]?.cleanup == .rewrite && settings[.appChoices].groups["mail"]?.finalPeriod == false)
        settings[.pillPlace] = .cursor
        ((settings.defaults.persistentDomain(forName: AppSettings.selfTestSuite) ?? [:]) as NSDictionary).write(to: folder.appendingPathComponent("settings-back.plist"), atomically: true)

        // Delete All Data, on a copy.
        let wiped = folder.appendingPathComponent("wiped", isDirectory: true)
        try? FileManager.default.createDirectory(at: wiped, withIntermediateDirectories: true)
        try? store.snapshot(to: wiped.appendingPathComponent("sotto.sqlite"))
        if let other = try? Store(vault: vault, url: wiped.appendingPathComponent("sotto.sqlite")) {
            other.deleteAll()
            check("deletes all of it", other.items.isEmpty && other.terms.isEmpty)
        } else { check("a copy opens", false) }
        try? Data().write(to: folder.appendingPathComponent("by-4.1"))
        print(failures == 0 ? "4.1 OK" : "4.1 FAILED (\(failures))")
        return failures
    }
}
