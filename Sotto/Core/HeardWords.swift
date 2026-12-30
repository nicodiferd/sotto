import FluidAudio
import Foundation

/// The words the speech model wrote, with when they were said and how sure it was of them.
struct HeardWords {
    var texts: [String] = []
    /// Seconds in the audio the model was given.
    var times: [WordTime] = []
    /// The least sure piece of each word, 0 to 1.
    var sure: [Float] = []

    init(tokens: [TokenTiming]) {
        // The mark of a new word can come alone, before a digit.
        var isNew = true
        for token in tokens where !token.token.isEmpty && token.token != "<blank>" && token.token != "<pad>" {
            let starts = token.token.first == " " || token.token.first == "\u{2581}"
            let text = token.token.trimmingCharacters(in: CharacterSet(charactersIn: " \u{2581}"))
            guard !text.isEmpty else {
                isNew = isNew || starts
                continue
            }
            if starts || isNew {
                isNew = false
                texts.append(text)
                times.append(WordTime(start: token.startTime, end: token.endTime))
                sure.append(token.confidence)
            } else {
                texts[texts.count - 1] += text
                times[times.count - 1].end = token.endTime
                sure[sure.count - 1] = min(sure[sure.count - 1], token.confidence)
            }
        }
    }
}

/// Compares two readings of the same stretch of sound.
struct SoundReader {
    let tokenizer: CtcTokenizer

    private func pieces(_ text: String) -> [Int] { tokenizer.encode(text) }

    /// The phrase as written, in lower case, without marks at its ends and with
    /// spaces for hyphens, which are not heard ("open-source").
    private func readings(_ text: String) -> [String] {
        let bare = text.trimmingCharacters(in: .punctuationCharacters)
        var seen = Set<String>()
        let plain = bare.replacingOccurrences(of: "-", with: " ")
        return [text, bare, bare.lowercased(), plain, plain.lowercased()].filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// How much better `entry` explains the sound than the words written there.
    /// Both are laid over the same frames, between the same neighbours, so an
    /// extra or missing sound counts for as long as it lasts.
    func gain(
        of entry: NameFinder.Entry, at range: Range<Int>, in words: HeardWords, scores: SoundScores
    ) -> (gain: Float, frames: Int)? {
        let near = 0.8
        let first = words.times[range.lowerBound]
        let last = words.times[range.upperBound - 1]
        var before: [Int] = []
        var from = max(0, first.start - 0.3)
        if range.lowerBound > 0, first.start - words.times[range.lowerBound - 1].end < near {
            before = pieces(words.texts[range.lowerBound - 1])
            from = max(0, words.times[range.lowerBound - 1].start - 0.08)
        }
        var after: [Int] = []
        var to = last.end + 0.4
        if range.upperBound < words.texts.count, words.times[range.upperBound].start - last.end < near {
            after = pieces(words.texts[range.upperBound])
            to = words.times[range.upperBound].end + 0.12
        }
        let window = scores.frames(from: from, to: to)
        func best(_ ways: [String]) -> Float? {
            ways.flatMap(readings).compactMap { scores.fit(before + pieces($0) + after, in: window) }.max()
        }
        guard let heard = best([words.texts[range].joined(separator: " ")]), let term = best(entry.forms.map(\.text)) else { return nil }
        return (term - heard, window.count)
    }
}
