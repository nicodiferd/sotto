import Foundation

/// When a recording may end after the key is released. 3.0 always waited 0.2 s.
/// This looks at the loudness of the last moments: when the voice had already
/// stopped there is nothing to wait for, and when a word is still running on it
/// may take a little longer.
enum LastWord {
    /// Never longer than this after the release.
    static let most = 0.4
    /// How far below the voice counts as quiet, on the meter's scale where 1 is 50 dB.
    private static let drop: Float = 0.3

    /// `levels` are the meter's values, newest last, one per buffer of about 85 ms.
    /// True when the last two were quiet, compared with how loud the voice was.
    static func isOver(_ levels: [Float]) -> Bool {
        guard levels.count >= 2, let loudest = levels.max(), loudest > drop else { return false }
        return levels.suffix(2).allSatisfy { $0 < loudest - drop }
    }
}
