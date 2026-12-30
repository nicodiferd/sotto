import Foundation

/// One user of a language model at a time, in the whole app. Two at once share
/// arrays inside the MLX library, which then stops the process: that happened
/// when the prompt was read ahead while a cleanup began.
///
/// A dictation is urgent: it goes before everything that waits, and whoever
/// has the turn is told to stop. A turn ends only when the model has really stopped.
final class ModelTurn: @unchecked Sendable {
    static let shared = ModelTurn()

    private struct Waiting {
        let id: Int
        let isUrgent: Bool
        let stop: (@Sendable () -> Void)?
        var isLoad = false
        let resume: CheckedContinuation<Bool, Never>
    }

    private let lock = NSLock()
    private var last = 0
    private var holder: Waiting?
    /// Waited for a load longer than anybody should.
    private var late: Set<Int> = []
    private var waiting: [Waiting] = []
    private var pushed: Set<Int> = []
    private var cancelled: Set<Int> = []

    /// Does `work` when it is its turn. `stop` is called when something urgent
    /// wants the turn, and `work` then has to end soon. A model that is being
    /// loaded (`isLoad`) cannot stop: what is urgent waits `patience` seconds
    /// for it and then throws `Late`.
    func run<T>(
        urgent: Bool, isLoad: Bool = false, patience: Double = ModelTurn.patience, stop: (@Sendable () -> Void)? = nil, _ work: () async throws -> T
    ) async throws -> T {
        let id = lock.withLock { last += 1; return last }
        let clock = urgent ? Task { [weak self] in
            try await Task.sleep(nanoseconds: UInt64(patience * 1_000_000_000))
            self?.giveUpOnLoad(id)
        } : nil
        let isMine = await withTaskCancellationHandler {
            await withCheckedContinuation { (resume: CheckedContinuation<Bool, Never>) in ask(Waiting(id: id, isUrgent: urgent, stop: stop, isLoad: isLoad, resume: resume)) }
        } onCancel: {
            giveUp(id)
        }
        clock?.cancel()
        guard isMine else {
            if lock.withLock({ late.remove(id) != nil }) { throw Late() }
            throw CancellationError()
        }
        defer { end(id) }
        do {
            try Task.checkCancellation()
            return try await work()
        } catch {
            // Also when it was told to stop before it had begun.
            if lock.withLock({ pushed.contains(id) }) { throw Pushed() }
            throw error
        }
    }

    /// How long a dictation waits for a model that is being loaded. After that it is delivered as heard.
    static let patience = 2.0
    struct Late: Error {}

    private func giveUpOnLoad(_ id: Int) {
        let mayGo = lock.withLock { () -> Bool in
            guard holder?.isLoad == true, waiting.contains(where: { $0.id == id }) else { return false }
            late.insert(id)
            return true
        }
        if mayGo { giveUp(id) }
    }

    /// Something urgent took the turn away.
    struct Pushed: Error {}

    private func ask(_ new: Waiting) {
        lock.lock()
        if cancelled.remove(new.id) != nil {
            lock.unlock()
            return new.resume.resume(returning: false)
        }
        guard holder != nil else {
            holder = new
            lock.unlock()
            return new.resume.resume(returning: true)
        }
        if new.isUrgent, let index = waiting.firstIndex(where: { !$0.isUrgent }) { waiting.insert(new, at: index) } else { waiting.append(new) }
        var stop: (@Sendable () -> Void)?
        if new.isUrgent, let holder, !holder.isUrgent, let ends = holder.stop {
            pushed.insert(holder.id)
            stop = ends
        }
        lock.unlock()
        stop?()
    }

    private func giveUp(_ id: Int) {
        lock.lock()
        if let index = waiting.firstIndex(where: { $0.id == id }) {
            let gone = waiting.remove(at: index)
            lock.unlock()
            return gone.resume.resume(returning: false)
        }
        // Cancelled before it asked. Whoever has the turn already notices by itself.
        if holder?.id != id { cancelled.insert(id) }
        lock.unlock()
    }

    private func end(_ id: Int) {
        lock.lock()
        pushed.remove(id)
        cancelled.remove(id)
        let next = waiting.isEmpty ? nil : waiting.removeFirst()
        holder = next
        lock.unlock()
        next?.resume.resume(returning: true)
    }
}
