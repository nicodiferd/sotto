import Foundation

/// Decides who said each word, from when the word was said and who was
/// talking then. The words themselves are never touched.
enum WordCredit {
    struct Tuning {
        /// A word's edges are not exact, so a little on both sides counts too.
        var margin = 0.06
        /// A word nobody was heard on goes to whoever talked this close to it.
        var reach = 1.0
        /// The voice that was already talking keeps a word unless another is this much surer.
        var stay = 0.12
        /// A pause this long means the next word can be a new speaker's on its own.
        var pause = 0.25
    }

    /// A voice number for each word, or nil when no voice was heard anywhere near.
    static func voices(for words: [WordTime], in track: VoiceTrack, tuning: Tuning = Tuning()) -> [Int?] {
        guard track.count > 0 else { return words.map { _ in nil } }
        let frames = track.activity[0].count
        func share(_ voice: Int, _ word: WordTime) -> Double {
            let from = max(0, min(frames, Int((word.start - tuning.margin) / VoiceTrack.frame)))
            let to = max(from, min(frames, Int((word.end + tuning.margin) / VoiceTrack.frame) + 1))
            guard to > from else { return 0 }
            var sum = 0
            for index in from..<to { sum += Int(track.activity[voice][index]) }
            return Double(sum) / Double(to - from) / 255
        }
        func nearest(_ word: WordTime) -> Int? {
            let middle = Int((word.start + word.end) / 2 / VoiceTrack.frame)
            for distance in 0...Int(tuning.reach / VoiceTrack.frame) {
                for index in [middle - distance, middle + distance] where index >= 0 && index < frames {
                    if let voice = track.activity.indices.max(by: { track.activity[$0][index] < track.activity[$1][index] }),
                        track.activity[voice][index] >= 128
                    {
                        return voice
                    }
                }
            }
            return nil
        }

        var result = [Int?](repeating: nil, count: words.count)
        var previous: Int?
        for (index, word) in words.enumerated() {
            let shares = track.activity.indices.map { share($0, word) }
            let best = shares.indices.max { shares[$0] < shares[$1] }!
            var choice: Int? = shares[best] >= 0.3 ? best : nearest(word)
            // Two people at once: stay with whoever has the floor unless it is clear.
            if let current = previous, index > 0, word.start - words[index - 1].end < tuning.pause,
                let picked = choice, picked != current, shares[picked] - shares[current] < tuning.stay
            {
                choice = current
            }
            result[index] = choice
            if choice != nil { previous = choice }
        }

        // A single word inside someone else's running sentence is an edge
        // error. A reply with a pause around it stands.
        for index in words.indices.dropFirst().dropLast() {
            guard let before = result[index - 1], result[index + 1] == before, result[index] != before,
                words[index].start - words[index - 1].end < tuning.pause / 2,
                words[index + 1].start - words[index].end < tuning.pause / 2
            else { continue }
            result[index] = before
        }
        // Words nobody was heard on follow the word before them, or after them at the start.
        for index in words.indices where result[index] == nil && index > 0 { result[index] = result[index - 1] }
        for index in words.indices.reversed() where result[index] == nil && index + 1 < words.count {
            result[index] = result[index + 1]
        }
        return result
    }
}
