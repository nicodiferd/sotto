import Foundation

/// When one word was said, in seconds.
struct WordTime: Codable, Hashable {
    var start: Double
    var end: Double

    /// The words of a transcript as they are counted everywhere times are used.
    static func split(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Gives every word of `text` a time. Dictionary boosting can change words
    /// after they were timed, so words are matched up first, and a word with
    /// no match shares the gap between its neighbours. Always returns exactly
    /// one time per word, in order.
    static func align(_ text: String, to timed: [(text: String, time: WordTime)], length: Double) -> [WordTime] {
        let words = split(text)
        guard !words.isEmpty else { return [] }
        if words.count == timed.count { return timed.map(\.time) }
        let wanted = words.map(VocabularyText.key)
        let heard = timed.map { VocabularyText.key($0.text) }
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in wanted.difference(from: heard) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var result = [WordTime?](repeating: nil, count: words.count)
        var source = 0
        for index in words.indices where !inserted.contains(index) {
            while removed.contains(source) { source += 1 }
            if source < timed.count { result[index] = timed[source].time }
            source += 1
        }
        var index = 0
        while index < result.count {
            guard result[index] == nil else {
                index += 1
                continue
            }
            var end = index
            while end < result.count, result[end] == nil { end += 1 }
            let from = index == 0 ? 0 : result[index - 1]!.end
            let to = max(from, end == result.count ? length : result[end]!.start)
            let step = (to - from) / Double(end - index)
            for (position, target) in (index..<end).enumerated() {
                result[target] = WordTime(
                    start: from + step * Double(position), end: from + step * Double(position + 1))
            }
            index = end
        }
        return result.map { $0! }
    }
}
