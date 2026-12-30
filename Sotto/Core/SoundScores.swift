import Foundation

/// How well a phrase fits a stretch of sound.
///
/// The word spotting model gives, for every 40 ms, the log likelihood of each
/// word piece and of "nothing new" (blank). A phrase fits by the best way of
/// laying its pieces over the frames, every frame accounted for. Two phrases
/// laid over the same frames can be compared directly: the difference is how
/// much more likely the sound is under one than under the other.
struct SoundScores {
    /// One row per frame.
    let rows: [[Float]]
    /// Seconds per row.
    let frame: Double
    let blank: Int

    /// Log likelihood of `pieces` over all frames of `range`, or nil when they do not fit in.
    func fit(_ pieces: [Int], in range: Range<Int>) -> Float? {
        let range = range.clamped(to: 0..<rows.count)
        guard !pieces.isEmpty, range.count >= pieces.count else { return nil }
        // States: blank, piece, blank, piece, ..., blank.
        let states = pieces.count * 2 + 1
        var best = [Float](repeating: -.infinity, count: states)
        best[0] = 0
        var isFirst = true
        for index in range {
            let row = rows[index]
            guard row.count > blank else { return nil }
            var next = [Float](repeating: -.infinity, count: states)
            for state in 0..<states {
                var from = best[state]
                if isFirst {
                    from = state <= 1 ? 0 : -.infinity
                } else {
                    if state >= 1 { from = max(from, best[state - 1]) }
                    // A blank between two different pieces may be skipped.
                    if state >= 3, state % 2 == 1, pieces[state / 2] != pieces[state / 2 - 1] { from = max(from, best[state - 2]) }
                }
                guard from > -.infinity else { continue }
                next[state] = from + (state % 2 == 0 ? row[blank] : row[pieces[state / 2]])
            }
            best = next
            isFirst = false
        }
        let score = max(best[states - 1], best[states - 2])
        return score.isFinite ? score : nil
    }

    func frames(from start: Double, to end: Double) -> Range<Int> {
        let first = max(0, min(rows.count, Int((start / frame).rounded(.down))))
        return first..<max(first, min(rows.count, Int((end / frame).rounded(.up))))
    }
}
