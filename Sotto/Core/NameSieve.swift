import Accelerate
import Foundation

/// Leaves out the terms that a stretch of words cannot be, before anything is
/// compared letter by letter.
///
/// Every letter that the other side does not have costs at least one change, and
/// every sound at least what the nearest sound of the other side costs. The sums,
/// taken from either side, are a lower bound of the distance, and they are worked
/// out for all terms at once. Accelerate is as fast in a Debug build, where a loop
/// over 500 forms for every few words said takes seconds.
final class NameSieve: @unchecked Sendable {
    /// One way of saying a term that a stretch may be, and in which respect.
    struct Near {
        var entry: Int
        var form: Int
        var mayLook: Bool
        var maySound: Bool
    }

    /// Letters or sounds, whichever are compared. A form is a row, a letter a column.
    fileprivate final class Table {
        let sizes: [Float]
        /// The letters that occur in any form, and how often each does in every form.
        let alphabet: [UInt8]
        let counts: [Float]
        let leavingOut: [Float]
        private let rows: [[UInt8]]
        private let cost: (UInt8, UInt8) -> Float
        private let drop: (UInt8) -> Float
        /// What a letter of the stretch costs at least in every form, and what every
        /// letter of the alphabet costs at least next to it. Worked out when first met.
        private var known: [UInt8: (byForm: [Float], byLetter: [Float])] = [:]
        private let lock = NSLock()

        init(_ rows: [[UInt8]], sizes: [Float], drop: @escaping (UInt8) -> Float, cost: @escaping (UInt8, UInt8) -> Float) {
            (self.sizes, self.cost, self.drop) = (sizes, cost, drop)
            alphabet = Set(rows.joined()).sorted()
            let columns = Dictionary(uniqueKeysWithValues: alphabet.enumerated().map { ($1, $0) })
            var counts = [Float](repeating: 0, count: rows.count * max(1, alphabet.count))
            for (index, row) in rows.enumerated() { for letter in row { counts[index * alphabet.count + columns[letter]!] += 1 } }
            self.counts = counts
            self.rows = rows.map { Array(Set($0)) }
            leavingOut = alphabet.map(drop)
        }

        func costs(_ letter: UInt8) -> (byForm: [Float], byLetter: [Float]) {
            lock.withLock {
                if let costs = known[letter] { return costs }
                let byLetter = alphabet.map { cost($0, letter) }
                let nearest = Dictionary(uniqueKeysWithValues: alphabet.map { ($0, cost(letter, $0)) })
                let new = (rows.map { $0.reduce(drop(letter)) { min($0, nearest[$1]!) } }, byLetter)
                known[letter] = new
                return new
            }
        }
    }

    fileprivate let owners: [(entry: Int, form: Int)]
    fileprivate let letters: Table
    fileprivate let sounds: Table

    init(_ entries: [[(key: [UInt8], sounds: SoundAlike.Sounds)]]) {
        let forms = entries.flatMap { $0 }
        owners = entries.enumerated().flatMap { index, ways in ways.indices.map { (index, $0) } }
        letters = Table(forms.map(\.key), sizes: forms.map { Float($0.key.count) }, drop: { _ in 1 }, cost: { $0 == $1 ? 0 : 1 })
        sounds = Table(forms.map(\.sounds.codes), sizes: forms.map(\.sounds.weight), drop: SoundAlike.cost(leavingOut:), cost: { SoundAlike.cost($0, for: $1) })
    }

    func bounds(floor: Double) -> Bounds { Bounds(self, floor: floor) }

    /// The sums of one table for a stretch of words that grows at its end.
    private final class Sums {
        private let table: Table
        private var forward: [Float]
        private var nearest: [Float]
        private var backward: [Float]
        private var most: [Float]
        /// What is still to be spared: a form with less than 0 cannot be alike enough.
        private(set) var room: [Float]

        init(_ table: Table) {
            self.table = table
            let none = [Float](repeating: 0, count: table.sizes.count)
            (forward, backward, most, room) = (none, none, none, none)
            nearest = table.leavingOut
        }

        func restart() {
            vDSP.clear(&forward)
            nearest = table.leavingOut
        }

        func add(_ letters: some Sequence<UInt8>) {
            for letter in letters {
                let costs = table.costs(letter)
                vDSP_vadd(forward, 1, costs.byForm, 1, &forward, 1, vDSP_Length(forward.count))
                vDSP_vmin(nearest, 1, costs.byLetter, 1, &nearest, 1, vDSP_Length(nearest.count))
            }
        }

        /// The least left-over of all forms, after working out each of them.
        func measure(size: Float, share: Float) -> Float {
            let count = vDSP_Length(forward.count)
            var (size, minus, share) = (size, -size, share)
            // The larger of the two sums and the difference in size.
            vDSP_mmul(table.counts, 1, nearest, 1, &backward, 1, count, 1, vDSP_Length(nearest.count))
            vDSP_vsadd(table.sizes, 1, &minus, &room, 1, count)
            vDSP_vabs(room, 1, &room, 1, count)
            vDSP_vmax(room, 1, forward, 1, &room, 1, count)
            vDSP_vmax(room, 1, backward, 1, &room, 1, count)
            // What the larger of the two sizes allows, less that. A little is given for rounding.
            vDSP_vthr(table.sizes, 1, &size, &most, 1, count)
            vDSP_vneg(room, 1, &room, 1, count)
            vDSP_vsma(most, 1, &share, room, 1, &room, 1, count)
            var slack: Float = 0.01
            vDSP_vsadd(room, 1, &slack, &room, 1, count)
            var best: Float = -1
            vDSP_maxv(room, 1, &best, count)
            return best
        }
    }

    final class Bounds {
        private let owners: [(entry: Int, form: Int)]
        private let share: Float
        private let looks: Sums
        private let sounds: Sums

        fileprivate init(_ sieve: NameSieve, floor: Double) {
            share = Float(1 - floor)
            (owners, looks, sounds) = (sieve.owners, Sums(sieve.letters), Sums(sieve.sounds))
        }

        func restart() {
            looks.restart()
            sounds.restart()
        }

        func add(letters: [UInt8], sounds codes: ArraySlice<UInt8>) {
            looks.add(letters)
            sounds.add(codes)
        }

        /// What may still be alike enough, in the order of the terms.
        func near(letters: Int, weight: Float) -> [Near] {
            let isLook = looks.measure(size: Float(letters), share: share) >= 0
            let isSound = sounds.measure(size: weight, share: share) >= 0
            guard isLook || isSound else { return [] }
            var near: [Near] = []
            looks.room.withUnsafeBufferPointer { look in
                sounds.room.withUnsafeBufferPointer { sound in
                    var index = 0
                    while index < look.count {
                        if look[index] >= 0 || sound[index] >= 0 {
                            near.append(Near(entry: owners[index].entry, form: owners[index].form, mayLook: look[index] >= 0, maySound: sound[index] >= 0))
                        }
                        index += 1
                    }
                }
            }
            return near
        }
    }
}
