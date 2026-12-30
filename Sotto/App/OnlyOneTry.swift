import AppKit
import CryptoKit
import Foundation

/// A real try of `OnlyOne` with real processes, on a folder of its own with a
/// key of its own, see `scripts/try_two.sh`. It only sees processes that were
/// started for the same folder: the owner's Sotto is none of them.
///
///     Sotto --selftest --guard-try <folder> [--old] [--answer go|quit] [--aside quit|other] [--busy 3] [--seconds 20]
///
/// `--old` behaves like 0.3.0, which knows nothing of the lock.
@MainActor
enum OnlyOneTry {
    nonisolated static var folder: URL? { value("--guard-try").map { URL(fileURLWithPath: $0) } }
    nonisolated static var isAsked: Bool { CommandLine.arguments.contains("--selftest") && folder != nil }

    nonisolated private static func value(_ flag: String) -> String? {
        let arguments = CommandLine.arguments
        return arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
    }
    nonisolated private static var isOld: Bool { CommandLine.arguments.contains("--old") }

    /// One line for everything that happens, from all processes, in order.
    nonisolated private static func note(_ what: String) {
        guard let folder else { return }
        let line = Array(String(format: "%.2f %d %@\n", Date().timeIntervalSince1970, getpid(), what).utf8)
        let file = open(folder.appendingPathComponent("log").path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        Darwin.write(file, line, line.count)
        Darwin.close(file)
    }

    nonisolated static func atLaunch() {
        guard let folder else { return }
        note(isOld ? "starts, old" : "starts")
        guard !isOld else { return }
        let world = OnlyOne.system(
            folder: folder, trial: true,
            ask: { other in
                note("asks about \(other.pid)")
                return value("--answer") == "go"
            }, say: { title, _ in note("says \(title)") })
        guard OnlyOne.mayLaunch(world) else {
            note("stops")
            exit(3)
        }
    }

    /// `--selftest --guard-look`: what a start of the app would find now. Looks, and does nothing.
    static func look() {
        let world = OnlyOne.system(folder: Paths.root)
        let others = world.others()
        print(others.isEmpty ? "no other Sotto is open" : others.map { "\($0.name) is open, process \($0.pid)\($0.knows ? ", and asks by itself" : "")" }.joined(separator: "\n"))
    }

    private static var store: Store?
    private static var aside: StandAside?

    static func run() async -> Int32 {
        guard let folder else { return 2 }
        let keyFile = folder.appendingPathComponent("throwaway.key")
        if !FileManager.default.fileExists(atPath: keyFile.path) {
            try? SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.write(to: keyFile)
        }
        guard let key = try? Data(contentsOf: keyFile),
            let store = try? Store(vault: Vault(key: SymmetricKey(data: key)), url: folder.appendingPathComponent("sotto.sqlite"))
        else { return 1 }
        self.store = store
        write("opened")
        note("open, \(store.items.count) dictations")
        if !isOld {
            let world = OnlyOne.system(folder: folder, trial: true)
            let aside = StandAside(.init(
                others: world.others, isAlive: world.isAlive, quit: world.quit, letGo: { note("lets go") }, takeBack: { _ in note("takes back") }, isBusy: { false },
                isInMeeting: { CommandLine.arguments.contains("--meeting-on") },
                ask: { other in
                    note("asks while running, about \(other.pid)")
                    return value("--aside") == "other" ? .quitOther : .quitThis
                },
                say: { other, _ in note("says that \(other.pid) did not quit") }, leave: { NSApp.terminate(nil) }))
            aside.start()
            self.aside = aside
        }
        try? await Task.sleep(nanoseconds: UInt64((value("--seconds").flatMap(Double.init) ?? 20) * 1e9))
        atQuit()
        return 0
    }

    private static func write(_ text: String) {
        let id = UUID().uuidString
        _ = try? store?.beginRecording(id: id, targetApp: nil, audioFile: "none")
        store?.update(id) { ($0.rawText, $0.status) = ("\(text) by \(getpid())", .done) }
    }

    /// Asked to quit in the middle of something: it finishes first.
    static func atQuit() {
        guard isAsked, store != nil else { return }
        if let seconds = value("--busy").flatMap(Double.init) { Thread.sleep(forTimeInterval: seconds) }
        write("finished")
        store = nil
        note("closed")
    }
}
