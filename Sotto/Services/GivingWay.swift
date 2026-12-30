import Foundation

/// The work that stops when a dictation needs the model. Each piece of work
/// has a turn of its own, so one that ends does not hide another.
struct GivingWay {
    private var running: [Int: () -> Void] = [:]
    private var stopped: Set<Int> = []
    private var last = 0

    var isEmpty: Bool { running.isEmpty }

    mutating func add(_ cancel: @escaping () -> Void) -> Int {
        last += 1
        running[last] = cancel
        return last
    }

    /// When the work is over, however it ended.
    mutating func remove(_ turn: Int) {
        running[turn] = nil
        stopped.remove(turn)
    }

    /// A dictation is why it was cancelled.
    func gaveWay(_ turn: Int) -> Bool { stopped.contains(turn) }

    mutating func giveWay() {
        stopped.formUnion(running.keys)
        cancelAll()
    }

    func cancelAll() { running.values.forEach { $0() } }
}
