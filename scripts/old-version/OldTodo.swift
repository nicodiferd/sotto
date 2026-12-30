import CryptoKit
import Foundation

/// 4.0's own code on a folder that 4.1 wrote, with a throwaway key.
@MainActor
enum OldTodo {
    static func visit(_ folder: URL) -> Int32 {
        Paths.overrideRoot = folder
        guard let key = try? Data(contentsOf: folder.appendingPathComponent("throwaway.key")),
            let store = try? Store(vault: Vault(key: SymmetricKey(data: key)), url: Paths.database) else { print("FAIL old: does not open"); return 1 }
        print("old: \(store.meetings.count) meetings, unreadable \(store.meetings.filter(\.unreadable).count)")
        let page = store.index.pageNow(PeopleBook(terms: store.terms, ownName: "Robin").owner, PeopleBook(terms: store.terms, ownName: "Robin"))
        print("old: open \(page.open.map(\.text)) done \(page.done.map(\.text))")
        if let task = page.open.first(where: { $0.text == "send the offer to Bram" }) { store.setDone(true, task) }
        store.updateMeeting("rewritten") { $0.details.notes = "## Action items\n- Robin: order the glass again for the greenhouse" }
        store.updateMeeting("lost") { $0.details.notes = "## Summary\nNothing." }
        store.deleteMeeting("deleted")
        let copy = folder.appendingPathComponent("by-old.sqlite")
        try? store.snapshot(to: copy)
        let isGood = (try? store.validateSnapshot(copy)) != nil && (try? store.restore(from: copy)) != nil && store.meetings.count == 4
        print(isGood ? "OLD OK" : "FAIL old: backup")
        return isGood ? 0 : 1
    }
}
