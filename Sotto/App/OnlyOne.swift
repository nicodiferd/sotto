import AppKit
import Foundation

/// Never two Sottos at work on one history: both would listen to the same keys,
/// and each would write over what the other has saved.
///
/// Two that know this are settled by a lock on a file in the data folder, which
/// macOS gives back when a process ends, also after a crash. Up to 0.3.0 Sotto
/// knows nothing of it, so those are looked for among the running apps.
enum OnlyOne {
    struct Other: Equatable {
        var pid: pid_t
        var version: String?
        /// It looks for others by itself, so it asks and nobody else has to.
        var knows = false

        var name: String { version.map { "Sotto \(Review.plain($0))" } ?? "Another Sotto" }
    }

    /// Another Sotto took over while this one was running: no keys, no microphone.
    /// Set on the main thread.
    nonisolated(unsafe) static var isAside = false

    // MARK: Who counts

    /// With one of these it is no app that listens and writes.
    static let commands: Set<String> = ["--selftest", "--practice", "--meetings", "--probe-app", "--verdicts", "--trials", "--replay", "--learn"]

    static func isApp(_ arguments: [String]) -> Bool { !arguments.dropFirst().contains(where: commands.contains) }

    /// What this file needs to know and do. The self test has made-up ones.
    struct World {
        /// Other real Sottos on the same data folder.
        var others: () -> [Other]
        /// True when this process has the lock, now or already.
        var lock: () -> Bool
        /// Who has it instead.
        var holder: () -> pid_t?
        var isAlive: (pid_t) -> Bool
        /// Asks it to quit the way its menu does. Never more than that.
        var quit: (pid_t) -> Void
        /// True for "Quit It and Go On".
        var ask: (Other) -> Bool
        var say: (_ title: String, _ text: String) -> Void
        var pause: (Double) -> Void
        var now: () -> Date = Date.init
    }

    static let patience = 15.0
    /// An app that is just starting does not hear the first time.
    static let again = 3.0

    static func question(_ other: Other) -> (title: String, text: String) {
        // Quitting the other one ends what it records, and it cannot say so itself.
        ("\(other.name) is still open", "Two at once would both write to your history. If it is recording a meeting, stop the meeting first: quitting ends the recording. Captions you did not keep are lost.")
    }

    static func stuck(_ other: Other) -> (title: String, text: String) {
        ("\(other.name) did not quit", "Quit it from its icon in the menu bar, then open this one again. Nothing was changed.")
    }

    /// Before the history is opened, a key is taken or the microphone touched.
    /// False: this one has to stop.
    static func mayLaunch(_ world: World) -> Bool {
        while true {
            var isMine = world.lock()
            func rivals() -> [Other] {
                let others = world.others()
                // One that knows of the lock and does not have it is asking by itself.
                guard !isMine else { return others.filter { !$0.knows } }
                let holder = world.holder().filter(world.isAlive)
                var found = others.filter { !$0.knows || $0.pid == holder }
                if let holder, !found.contains(where: { $0.pid == holder }) { found.append(Other(pid: holder, knows: true)) }
                return found
            }
            var found = rivals()
            if isMine, found.isEmpty { return true }
            if found.isEmpty {
                // Somebody has the lock and nobody is there: it is just ending.
                let end = world.now().addingTimeInterval(patience)
                while !isMine, found.isEmpty, world.now() < end {
                    world.pause(0.1)
                    isMine = world.lock()
                    found = rivals()
                }
                if isMine, found.isEmpty { return true }
                guard !found.isEmpty else {
                    let text = stuck(Other(pid: 0))
                    world.say(text.title, text.text)
                    return false
                }
            }
            for other in found {
                guard world.ask(other) else { return false }
                let end = world.now().addingTimeInterval(patience)
                var asked = Date.distantPast
                while world.isAlive(other.pid) {
                    if world.now().timeIntervalSince(asked) >= again {
                        world.quit(other.pid)
                        asked = world.now()
                    }
                    guard world.now() < end else {
                        let text = stuck(other)
                        world.say(text.title, text.text)
                        return false
                    }
                    world.pause(0.1)
                }
            }
            // Once more from the top: another one may have come in the meantime.
        }
    }
}

// MARK: The real world

extension OnlyOne {
    static let bundleID = "app.sotto.Sotto"

    /// The world of the app, or of a try of the self test on a folder of its own.
    static func system(folder: URL, trial: Bool = false, ask: ((Other) -> Bool)? = nil, say: ((String, String) -> Void)? = nil) -> World {
        func isRival(_ pid: pid_t) -> Bool {
            // It cannot be read: it is ending right now, or it is one to be careful with.
            guard let arguments = arguments(of: pid) else { return !trial && isAlive(pid) }
            guard trial else { return isApp(arguments) }
            return arguments.contains("--guard-try") && arguments.contains(folder.path)
        }
        return World(
            others: {
                NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).compactMap { app in
                    let pid = app.processIdentifier
                    guard pid > 0, pid != getpid(), isAlive(pid), isRival(pid) else { return nil }
                    let info = app.bundleURL.flatMap { NSDictionary(contentsOf: $0.appendingPathComponent("Contents/Info.plist")) }
                    // The app may have been built again while the old one runs: then
                    // the file says nothing about the process.
                    let isItsOwn = app.bundleURL.map { isUnchanged($0, since: pid) } ?? false
                    // Each one that knows of the lock says so with a mark of its own.
                    // Only while it is still starting, the file has to do.
                    let isStarting = !trial && isItsOwn && age(of: pid) < 10 && info?["SottoKnowsOthers"] as? Bool == true
                    return Other(
                        pid: pid, version: isItsOwn ? info?["CFBundleShortVersionString"] as? String : nil,
                        knows: isStarting || Lock.isMarked(pid, in: folder))
                }
            },
            lock: {
                Lock.mark(in: folder)
                return Lock.take(folder.appendingPathComponent("sotto.lock"))
            },
            holder: { Lock.holder(folder.appendingPathComponent("sotto.lock")) },
            isAlive: isAlive,
            quit: { pid in NSRunningApplication(processIdentifier: pid)?.terminate() },
            ask: ask ?? { panel(question($0), "Quit It and Go On", "Quit This One") },
            say: say ?? { _ = panel(($0, $1), "OK", nil) },
            pause: { Thread.sleep(forTimeInterval: $0) })
    }

    /// One that has ended and only waits to be cleared away does nothing any more.
    static func isAlive(_ pid: pid_t) -> Bool {
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return false }
        return Int32(info.kp_proc.p_stat) != SZOMB
    }

    private static func started(_ pid: pid_t) -> Date? {
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let time = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_usec) / 1e6)
    }

    private static func age(of pid: pid_t) -> Double { started(pid).map { Date().timeIntervalSince($0) } ?? .infinity }

    /// Nothing of the app was put in place after the process began. Goes by
    /// when the file was last touched in any way, which a copy cannot fake.
    static func isUnchanged(_ app: URL, since pid: pid_t) -> Bool {
        guard let began = started(pid) else { return false }
        return ["Contents/Info.plist", "Contents/MacOS/Sotto"].allSatisfy { path in
            var info = stat()
            guard stat(app.appendingPathComponent(path).path, &info) == 0 else { return false }
            // With its fraction: a whole second calls a file of this very second older than the process.
            return Double(info.st_ctimespec.tv_sec) + Double(info.st_ctimespec.tv_nsec) / 1e9 < began.timeIntervalSince1970
        }
    }

    /// A question of macOS itself: there is no window of Sotto yet, and nothing of it may be started.
    private static func panel(_ text: (title: String, text: String), _ yes: String, _ no: String?) -> Bool {
        var answer: CFOptionFlags = 0
        let failed = CFUserNotificationDisplayAlert(
            0, kCFUserNotificationNoteAlertLevel, nil, nil, nil, text.title as CFString, text.text as CFString, yes as CFString, no as CFString?, nil, &answer)
        return failed == 0 && answer & 0x3 == kCFUserNotificationDefaultResponse
    }

    /// The arguments a process was started with.
    static func arguments(of pid: pid_t) -> [String]? {
        var name = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return nil }
        let count = bytes.withUnsafeBytes { Int($0.load(as: Int32.self)) }
        // The path of the program, zeros, then as many arguments, and after them the environment.
        var index = 4
        while index < size, bytes[index] != 0 { index += 1 }
        while index < size, bytes[index] == 0 { index += 1 }
        var found: [String] = []
        while found.count < count, index < size {
            let end = bytes[index..<size].firstIndex(of: 0) ?? size
            found.append(String(decoding: bytes[index..<end], as: UTF8.self))
            index = end + 1
        }
        return found.count == count ? found : nil
    }

    enum Lock {
        nonisolated(unsafe) private static var held: [String: Int32] = [:]

        /// Kept until the process ends, however it ends.
        static func take(_ url: URL) -> Bool {
            if held[url.path] != nil { return true }
            try? Paths.ensureDirectory(url.deletingLastPathComponent())
            let file = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
            // A folder that cannot be written is another problem, and one that is told.
            guard file >= 0 else { return true }
            guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
                close(file)
                return false
            }
            ftruncate(file, 0)
            let own = Array("\(getpid())".utf8)
            pwrite(file, own, own.count, 0)
            held[url.path] = file
            return true
        }

        private static func markFile(_ pid: pid_t, _ folder: URL) -> URL { folder.appendingPathComponent("sotto-\(pid).open") }

        /// Says that this process knows of the lock. Held like the lock itself,
        /// so nobody has to clean up for it to be over.
        static func mark(in folder: URL) {
            let own = markFile(getpid(), folder)
            guard held[own.path] == nil else { return }
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix("sotto-") && name.hasSuffix(".open") {
                guard let pid = pid_t(name.dropFirst(6).dropLast(5)), !isMarked(pid, in: folder) else { continue }
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
            _ = take(own)
        }

        static func isMarked(_ pid: pid_t, in folder: URL) -> Bool {
            let file = open(markFile(pid, folder).path, O_RDONLY | O_CLOEXEC)
            guard file >= 0 else { return false }
            defer { close(file) }
            guard flock(file, LOCK_SH | LOCK_NB) == 0 else { return true }
            flock(file, LOCK_UN)
            return false
        }

        static func holder(_ url: URL) -> pid_t? {
            (try? String(contentsOf: url, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }.filter { $0 != getpid() }
        }
    }

    /// First thing in the app. Comes back only when this one may go on.
    @MainActor static func atLaunch() {
        if OnlyOneTry.isAsked { return OnlyOneTry.atLaunch() }
        guard !Practice.isOn, Bundle.main.bundleIdentifier == bundleID else { return }
        if LearnCommand.isRequested, !AppModel.isSelfTest {
            // It writes to the Directory, which a running Sotto would not notice.
            let world = system(folder: Paths.root)
            guard world.lock(), world.others().filter({ !$0.knows }).isEmpty else {
                print("Sotto is open. Quit it first, then run --learn again.")
                exit(1)
            }
            return
        }
        guard isApp(CommandLine.arguments) else { return }
        guard mayLaunch(system(folder: Paths.root)) else { exit(0) }
    }
}

private extension Optional {
    func filter(_ isIncluded: (Wrapped) -> Bool) -> Wrapped? { flatMap { isIncluded($0) ? $0 : nil } }
}
