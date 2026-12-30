import Foundation

/// Made-up dictations with numbers, a correction and two trials, so that
/// Home, History, Quality and Trials have something to show in the practice
/// copy and in the renders.
extension PracticeData {
    static let longApp = "Harborline Greenhouse Planning Studio Professional"

    static func screens(_ model: AppModel) {
        let store = model.store
        let said: [(String, String)] = [
            ("um remind me to book the ferry before friday", "Remind me to book the ferry before Friday."),
            ("tell priya the greenhouse roof is uh two thousand", "Tell Priya the greenhouse roof is two thousand."),
            ("the pergola needs a second coat of paint", "The pergola needs a second coat of paint."),
            ("ask marek whether the harbor line invoice went out", "Ask Marek whether the Harborline invoice went out."),
            ("so the seed book export is broken again i think", "The Seedbook export is broken again, I think."),
            ("can you move the market stall meeting to thursday", "Can you move the market stall meeting to Thursday?"),
            ("ok", "Ok."),
            ("please order twelve bags of compost and uh four of the big planters for the shed and ask whether they deliver on saturday morning because nobody is there in the afternoon", "Please order twelve bags of compost and four of the big planters for the shed, and ask whether they deliver on Saturday morning, because nobody is there in the afternoon."),
        ]
        let apps = ["Mail", "Slack", "Terminal", "Notes", longApp]
        let refusals = [CleanupRefusal.length, .swearing, .length, .timeout]
        for index in 0..<44 {
            let (raw, clean) = said[index % said.count]
            let id = "practice-screens-\(index)"
            _ = try? store.beginRecording(id: id, targetApp: apps[index % apps.count], audioFile: "none")
            // Several a day, back over two weeks.
            let age = Double(index) * 0.31 * 86_400 + Double(index % 5) * 1_800 + 3_000
            let refused = index % 11 == 5 ? refusals[index / 11 % refusals.count] : nil
            store.update(id) {
                $0.createdAt = Date().addingTimeInterval(-age)
                $0.rawText = raw
                $0.cleanText = refused == nil ? clean : nil
                $0.status = index == 9 ? .failed : .done
                $0.error = index == 9 ? "Cancelled" : nil
                $0.wordCount = clean.wordCount
                $0.duration = Double(raw.wordCount) * 0.4 + 0.6
                $0.pasted = index % 7 != 3
                $0.audioFile = nil
            }
            store.updateRun(id) {
                $0.ms = ["hear": 180 + index * 7 % 90, "cleanup": 420 + index * 53 % 700, "deliver": 90, "total": 760 + index * 53 % 900 + (index % 13 == 0 ? 2_400 : 0)]
                $0.seconds = Double(raw.wordCount) * 0.4 + 0.6
                $0.cleanup = refused?.rawValue ?? DictationRun.Cleanup.used.rawValue
                $0.again = index % 17 == 4 ? true : nil
                // Nobody looks into a terminal.
                let isTerminal = apps[index % apps.count] == "Terminal"
                $0.landing = (index % 7 == 3 ? Landing.noField : isTerminal ? .sent : .seen).rawValue
                $0.fieldReadable = !isTerminal
                $0.watched = !isTerminal && index % 6 != 2
                // The speech model was not sure of the names.
                $0.sure = WordDiff.words(raw).map { ["harbor", "line", "seed", "book", "marek", "priya"].contains($0) ? 34 : 96 }
            }
        }
        // Three the owner corrected: the same word twice, so that it can be taught.
        for (index, fix) in [(3, "Ask Marek whether the Harbourline invoice went out."), (19, "Ask Marek whether the Harbourline invoice went out today."), (4, "The SeedBook export is broken again, I think.")] {
            let id = "practice-screens-\(index)"
            guard let item = store.item(id) else { continue }
            store.keepSent(item.deliveredText, of: id)
            store.update(id) { $0.cleanText = fix }
            store.updateRun(id) { $0.edited = true }
        }
        // One where the check put a word back, and a longer one with a piece the model failed on.
        store.updateRun("practice-screens-2") { $0.cleanupPutBack = 1 }
        store.keepPlaces([KeptPlace(kept: "The pergola needs a second coat of paint.", offered: "The pergola needed a coat of paint.", reasons: ["number"])], of: "practice-screens-2")
        store.updateRun("practice-screens-7") { $0.cleanupFailed = 1 }
        store.keepPlaces([KeptPlace(kept: "because nobody is there in the afternoon", reasons: [CleanupRefusal.timeout.rawValue])], of: "practice-screens-7")
        model.trials.fillMadeUp()
    }
}
