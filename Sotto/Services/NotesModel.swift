import Foundation
import HuggingFace
import MLXHuggingFace
import MLXLMCommon

/// The model that writes notes. By default it is the one that cleans up
/// dictations. A bigger one is loaded for the job and let go afterwards, never
/// while a call is being recorded or memory is short. Either way a dictation
/// comes first: the step under way is dropped and done again after it.
actor NotesModel: AnswerModel {
    struct Choice: Identifiable, Hashable, Sendable {
        var id: String
        var title: String
        /// On disk, and about what it takes in memory, in GB.
        var size: Double
        var isLarge: Bool
    }

    /// Nothing between the large one and the cleanup model: Gemma 4 E4B measured no better (docs/notes-evaluation.md).
    static let choices: [Choice] = [
        Choice(id: "mlx-community/gemma-4-26b-a4b-it-4bit", title: "Gemma 4 26B (15 GB)", size: 15.4, isLarge: true),
    ]
    static func choice(_ id: String) -> Choice? { choices.first { $0.id == id } }

    /// Who wrote some notes, by the name the settings have for it.
    @MainActor static func writer(_ id: String) -> String {
        if let choice = choice(id) { return choice.title.components(separatedBy: " (")[0] }
        if let everyday = AppSettings.polishModels.first(where: { $0.id == id }) { return everyday.title.components(separatedBy: ",")[0] + ", the cleanup model" }
        return (id.split(separator: "/").last.map(String.init) ?? id).replacingOccurrences(of: "-", with: " ")
    }

    private static let seen = Seen()
    /// Pages ask with every drawing. What was there a moment ago is not looked up again.
    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var at: [String: Date] = [:]
        func has(_ id: String) -> Bool { lock.withLock { at[id].map { Date().timeIntervalSince($0) < 30 } ?? false } }
        func add(_ id: String) { lock.withLock { at[id] = Date() } }
    }

    /// All its files are in the folder the app loads from, whoever put them there.
    static func isOnDisk(_ id: String, folder hub: URL? = nil) -> Bool {
        if hub == nil, seen.has(id) { return true }
        let isThere = looksComplete(id, hub)
        if hub == nil, isThere { seen.add(id) }
        return isThere
    }

    private static func looksComplete(_ id: String, _ hub: URL?) -> Bool {
        guard let repo = Repo.ID(rawValue: id) else { return false }
        let cache = hub.map { HubCache(cacheDirectory: $0) } ?? .default
        let folder = cache.repoDirectory(repo: repo, kind: .model)
        guard let name = try? String(contentsOf: folder.appendingPathComponent("refs/main"), encoding: .utf8) else { return false }
        let files = folder.appendingPathComponent("snapshots/" + name.trimmingCharacters(in: .whitespacesAndNewlines))
        func size(_ name: String) -> Int {
            (try? files.appendingPathComponent(name).resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        }
        func isThere(_ name: String) -> Bool { size(name) > 0 }
        guard ["config.json", "tokenizer.json", "tokenizer_config.json"].allSatisfy(isThere) else { return false }
        struct Index: Decodable {
            struct Metadata: Decodable { var total_size: Int? }
            var metadata: Metadata?
            var weight_map: [String: String]
        }
        guard let data = try? Data(contentsOf: files.appendingPathComponent("model.safetensors.index.json")), let index = try? JSONDecoder().decode(Index.self, from: data)
        else { return isThere("model.safetensors") }
        let parts = Set(index.weight_map.values)
        // The files hold the weights and a little more. Less means that one was cut off.
        return !parts.isEmpty && parts.allSatisfy(isThere) && parts.reduce(0) { $0 + size($1) } >= index.metadata?.total_size ?? 0
    }

    private let everyday: Cleaner
    private let own: Cleaner
    private var current: Cleaner
    private(set) var modelID: String?
    /// True while a dictation is being recorded or written.
    private var isDictating: @MainActor @Sendable () -> Bool = { false }
    /// True while a call is being recorded.
    private var isCalling: @MainActor @Sendable () -> Bool = { false }
    /// True while nobody works at the Mac and nothing listens.
    private var isAlone: @MainActor @Sendable () -> Bool = { false }
    private var look: @Sendable () -> Mac = Mac.now
    /// Loaded while nobody was there. It goes at once when somebody comes back or the Mac runs short.
    private(set) var isBorrowed = false
    /// Since when the Mac is short of memory. Loading itself makes it so for a few seconds.
    private var shortSince: Date?
    static let spike = 5.0
    /// After it had to go for want of memory it is not tried again for a while: each time costs 15 GB of moving.
    private var restsUntil = Date.distantPast
    private var rest = 1_800.0
    func rest(for seconds: Double) { (rest, restsUntil) = (seconds, .distantPast) }
    private var release: Task<Void, Never>?
    /// One job at a time: two would load and unload the model under each other.
    private var isTaken = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// How often in a row the step under way had to give way.
    private var interruptions = 0
    static let patience = 5

    /// Thrown when a call began, or somebody came back to a borrowed place, while a bigger model was writing. The everyday
    /// model writes a draft, or what is there stays until the call is over.
    struct CallBegan: Error {}

    /// For the self test: answers in place of the large model.
    private var standIn: (model: any AnswerModel, loads: Bool, hasRoom: (@Sendable () -> Bool)?)?
    func pretend(_ model: any AnswerModel, loads: Bool = true, hasRoom: @escaping @Sendable () -> Bool) { standIn = (model, loads, hasRoom) }
    /// With the real rule on a made-up Mac.
    func pretend(_ model: any AnswerModel, on mac: @escaping @Sendable () -> Mac) { (standIn, look) = ((model, true, nil), mac) }
    func stopPretending() { (standIn, look) = (nil, Mac.now) }

    init(_ everyday: Cleaner, own: Cleaner = Cleaner()) {
        self.everyday = everyday
        self.own = own
        current = everyday
    }

    func follow(_ isDictating: @escaping @MainActor @Sendable () -> Bool, isCalling: @escaping @MainActor @Sendable () -> Bool = { false }, isAlone: @escaping @MainActor @Sendable () -> Bool = { false }) {
        self.isDictating = isDictating
        self.isCalling = isCalling
        self.isAlone = isAlone
    }

    /// Waits for the notes of another meeting. Every `take` needs its `done`.
    func take() async {
        if !isTaken {
            isTaken = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Gets the chosen model ready, or falls back to the everyday one.
    /// Returns how the lines should be read for it.
    func prepare(_ id: String) async -> NotesWriter.Tuning {
        release?.cancel()
        release = nil
        interruptions = 0
        if let choice = Self.choice(id), !(await isCalling()) {
            if await hasRoom(for: choice) {
                if standIn?.hasRoom == nil, current === everyday { (isBorrowed, shortSince) = (await isAlone(), nil) }
                do {
                    let isDictating = isDictating
                    // Notes can wait until nobody speaks and nothing is being cleaned.
                    if let standIn {
                        if !standIn.loads { throw SottoError.modelNotReady }
                    } else {
                        try await own.prepare(modelID: id, whenFree: {
                            while await isDictating() { try await Task.sleep(nanoseconds: 200_000_000) }
                            // The files are read by now. Somebody who came back meanwhile keeps the memory.
                            if await self.hasToGo { throw SottoError.modelNotReady }
                        }) { _ in }
                    }
                    current = own
                    modelID = id
                    // Loading takes a while, and a call may have begun in it.
                    if !(await isCalling()), !(await hasToGo) { return choice.isLarge ? .large : .small }
                } catch {}
            }
        }
        await letGo()
        return .small
    }

    /// The same for a model that writes alone or not at all. Nil when there is no room for it now.
    func prepareLarge(_ choice: Choice) async -> NotesWriter.Tuning? {
        let tuning = await prepare(choice.id)
        return current === everyday ? nil : tuning
    }

    /// Whether it could begin now: no call, and it is loaded or fits.
    func isFree(for choice: Choice) async -> Bool {
        if await isCalling() { return false }
        return await hasRoom(for: choice)
    }

    private func hasRoom(for choice: Choice) async -> Bool {
        if let hasRoom = standIn?.hasRoom { return hasRoom() }
        let mac = look()
        let isLoaded = standIn == nil ? await own.loadedModelID == choice.id : current !== everyday
        if isLoaded {
            let hasToGo = await hasToGo
            return mac.pressure == 1 && !hasToGo
        }
        return mac.hasRoom(for: choice.size, isAlone: Date() >= restsUntil ? await isAlone() : false)
    }

    /// A borrowed place is given back at once.
    private var hasToGo: Bool {
        get async {
            guard isBorrowed else { return false }
            let isAlone = await isAlone()
            guard isAlone else { return true }
            let pressure = look().pressure
            shortSince = pressure == 1 ? nil : shortSince ?? Date()
            guard pressure > 2 || shortSince.map({ Date().timeIntervalSince($0) >= Self.spike }) == true else { return false }
            restsUntil = Date().addingTimeInterval(rest)
            return true
        }
    }

    /// Fetches the files of a model because the user asked for it. It is not
    /// loaded: that takes as much memory again, and may be in the middle of a call.
    func download(_ id: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard !Practice.isOn else { throw SottoError.message("The practice copy does not download models.") }
        if let choice = Self.choice(id), !Self.isOnDisk(id) { try ModelTrouble.checkRoom(for: .notes, size: choice.size) }
        _ = try await #hubDownloader().download(
            id: id, revision: nil, matching: ["*.safetensors", "*.json", "*.jinja", "*.txt", "*.model"], useLatest: false
        ) { progress($0.fractionCompleted) }
    }

    /// Ends a job. A model that was loaded for it goes a little later: another
    /// Write Again often follows right away.
    func done(after seconds: Double = 60) {
        release?.cancel()
        release = nil
        if !waiting.isEmpty {
            waiting.removeFirst().resume()
            return
        }
        isTaken = false
        guard current !== everyday else { return }
        release = Task {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end, !Task.isCancelled, !(await self.hasToGo) { try? await Task.sleep(nanoseconds: 200_000_000) }
            guard !Task.isCancelled else { return }
            await self.letGoWhenFree()
        }
    }

    private func letGoWhenFree() async { if !isTaken { await letGo() } }

    /// A call needs the memory now. A job under way notices by itself.
    func callBegan() async { await letGoWhenFree() }

    func letGo() async {
        current = everyday
        isBorrowed = false
        await own.unload()
        modelID = await everyday.loadedModelID
    }

    func stream(
        instructions: String, prompt: String, maxTokens: Int, timeout: Double, onText: @escaping @Sendable (String) async -> Void
    ) async throws {
        let (isDictating, isCalling) = (self.isDictating, self.isCalling)
        if await hasToGo {
            await letGo()
            throw CallBegan()
        }
        // Interrupted again and again, the step is finished beside the dictation:
        // late notes are fine, no notes are not.
        if interruptions >= Self.patience {
            let text = try await current.respond(instructions: instructions, prompt: prompt, maxTokens: maxTokens, timeout: timeout)
            interruptions = 0
            return await onText(text)
        }
        while await isDictating() { try await Task.sleep(nanoseconds: 200_000_000) }
        let isBig = self.current !== everyday
        let current: any AnswerModel = isBig ? standIn?.model ?? self.current : self.current
        if isBig, await isCalling() {
            await letGo()
            throw CallBegan()
        }
        let work = Task { try await current.stream(instructions: instructions, prompt: prompt, maxTokens: maxTokens, timeout: timeout, onText: onText) }
        let stop = Stop()
        // The microphone opens before the words need cleaning: the Mac is free by then.
        let watch = Task {
            while !Task.isCancelled {
                try await Task.sleep(nanoseconds: 100_000_000)
                if isBig, await isCalling() { await stop.set(.call) } else if isBig, await self.hasToGo { await stop.set(.call) } else if await isDictating() { await stop.set(.dictation) } else { continue }
                work.cancel()
                return
            }
        }
        defer { watch.cancel() }
        do {
            try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            interruptions = 0
        } catch {
            if Task.isCancelled { throw CancellationError() }
            switch await stop.reason {
            case .call:
                await letGo()
                throw CallBegan()
            case .dictation:
                interruptions += 1
                throw Cleaner.GaveWay()
            case nil:
                if error is Cleaner.GaveWay { interruptions += 1 }
                throw error
            }
        }
    }

    private actor Stop {
        enum Reason { case call, dictation }
        private(set) var reason: Reason?
        func set(_ reason: Reason) { self.reason = reason }
    }

    // MARK: Memory

    /// What could be used without pushing other programs out, in GB.
    static func freeMemory() -> Double {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let pages = Double(stats.free_count) + Double(stats.external_page_count) + Double(stats.purgeable_count)
        return pages * Double(vm_kernel_page_size) / 1_073_741_824
    }

    /// 1 is normal, 2 is a warning, 4 is critical.
    static var pressure: Int32 {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 ? level : 4
    }

    /// How much of its memory macOS could hand out if it had to, in percent.
    static var level: Int32 {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_level", &level, &size, nil, 0) == 0 ? level : 0
    }

    /// What has been written to the disk for want of memory, in GB.
    static var swapUsed: Double {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 ? Double(swap.xsu_used) / 1_073_741_824 : 0
    }

    /// The memory of a Mac at one moment, in GB.
    struct Mac: Sendable {
        var pressure: Int32
        /// Free without pushing anything out.
        var free: Double
        /// What macOS can make free, as it counts itself.
        var available: Double

        @Sendable static func now() -> Mac {
            Mac(pressure: NotesModel.pressure, free: NotesModel.freeMemory(), available: Double(NotesModel.level) / 100 * Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824)
        }

        /// So much has to be left for everybody else once the model is in.
        static let left = 12.0

        /// While somebody works, only what is free counts: the model, what it needs while it reads
        /// a long meeting, and some air. While nobody does, macOS may make room.
        func hasRoom(for size: Double, isAlone: Bool) -> Bool {
            guard pressure == 1 else { return false }
            return free > size * 1.15 + 3 || (isAlone && available - size * 1.15 >= Self.left)
        }
    }
}
