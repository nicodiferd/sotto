import Charts
import SwiftUI

extension Quality {
    static func seconds(_ ms: Int) -> String {
        (Double(ms) / 1_000).formatted(.number.precision(.fractionLength(ms < 10_000 ? 2 : 1))) + " s"
    }

    static func share(_ part: Int, of whole: Int) -> String {
        whole == 0 ? "none" : (Double(part) / Double(whole)).formatted(.percent.precision(.fractionLength(0)))
    }
}

/// How dictations went, from the numbers kept next to them. Counts only.
struct QualityView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var navigation: DashboardNavigation

    var body: some View {
        let quality = Quality.of(store)
        let enough = quality.known >= Quality.enough
        Form {
            Section("Last 14 days") { lastDays }
            if !enough {
                Section {
                    Label {
                        Text("Not enough yet")
                        Text("Percentages appear after \(Quality.enough) checked dictations.")
                    } icon: {
                        Image(systemName: "hourglass").foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                row("Left unchanged", quality.count(.well), of: quality.known, enough)
                row("Edited", quality.count(.changed), of: quality.known, enough)
                row("Undone", quality.count(.undone), of: quality.known, enough)
                row("Dictated again", quality.count(.saidAgain), of: quality.known, enough)
                row("Not pasted", quality.count(.missed), of: quality.known, enough)
                LabeledContent("Could not check", value: "\(quality.count(.unknown)) of \(quality.all)")
                LabeledContent("Cancelled", value: quality.count(.cancelled).formatted())
                LabeledContent("Nothing heard", value: quality.count(.empty).formatted())
            } header: {
                Text("After pasting")
            } footer: {
                Text("Percentages cover the \(counted(quality.known, "dictation")) Sotto could check. Terminals and some apps cannot be checked.")
            }
            Section {
                LabeledContent("Typical", value: quality.middle.map(Quality.seconds) ?? "Not timed yet")
                LabeledContent("Slowest 1 in 10", value: quality.timed >= 10 ? quality.slow.map(Quality.seconds) ?? "" : "After 10 dictations")
            } header: {
                Text("Speed")
            } footer: {
                Text("From key up to text, over \(counted(quality.timed, "dictation")).")
            }
            Section("Cleanup skipped") {
                LabeledContent("Skipped", value: "\(quality.refused) of \(quality.asked)" + (quality.asked >= Quality.enough ? ", " + Quality.share(quality.refused, of: quality.asked) : ""))
                ForEach(quality.refusals, id: \.reason) { refusal in
                    LabeledContent(Outcomes.reason(refusal.reason), value: refusal.count.formatted())
                }
                LabeledContent("Kept some words as you said them", value: "\(quality.putBack) of \(quality.asked)")
                if quality.refusals.isEmpty, quality.asked > 0 {
                    Text("No cleanup was skipped.").foregroundStyle(.secondary)
                }
            }
            Section {
                table(quality.weeks, empty: "Nothing yet.")
            } header: {
                Text("Words you fixed, by week")
            } footer: {
                Text("Words you changed after Sotto delivered them.")
            }
            Section("Words you fixed, by app") {
                table(quality.apps, empty: "Nothing yet.")
            }
            Section("Words you fix most") {
                if quality.words.isEmpty {
                    Text("No fixes yet.").foregroundStyle(.secondary)
                }
                ForEach(quality.words) { word in
                    let known = isKnown(word)
                    LabeledContent {
                        HStack(spacing: Theme.Space.s8) {
                            Text(word.count == 1 ? "once" : "\(word.count) times").foregroundStyle(.secondary).monospacedDigit()
                            if known {
                                Text("In Directory").foregroundStyle(.secondary)
                            } else {
                                Button("Teach") {
                                    store.saveTerms(Corrections.terms(for: word.changes, existing: store.terms, isEveryday: English.isEverydayWord))
                                }
                                .help("Adds it to the Directory with what Sotto wrote instead")
                                .accessibilityLabel("Teach \(word.wanted)")
                            }
                        }
                    } label: {
                        Text(word.wanted)
                        Text("Misheard as " + word.changes.map(\.heard).joined(separator: ", "))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Quality")
    }

    /// Words per day, and what they saved. The Home of 4.0 had this.
    @ViewBuilder private var lastDays: some View {
        let days = store.dailyWords()
        // Of these 14 days, as the heading says: not of all time.
        let stats = Self.stats(store.items, since: days.first?.day ?? .distantPast)
        if stats.dictations == 0 {
            Text("Your words per day appear here.").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: Theme.Space.s12) {
                Text(Self.lastDaysLine(words: stats.words, dictations: stats.dictations, minutesSaved: stats.minutesSaved))
                    .monospacedDigit()
                if days.contains(where: { $0.words > 0 }) {
                    Chart(days, id: \.day) { entry in
                        BarMark(x: .value("Day", entry.day, unit: .day), y: .value("Words", entry.words))
                            .foregroundStyle(Theme.accentText)
                            .cornerRadius(2)
                    }
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day, count: 2)) { _ in
                            AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                        }
                    }
                    .frame(height: 96)
                    .accessibilityLabel("Words dictated per day over the last 14 days")
                }
            }
            .padding(.vertical, Theme.Space.s4)
        }
    }

    static func stats(_ items: [Dictation], since start: Date) -> Store.Stats {
        var stats = Store.Stats()
        for item in items where item.status == .done && item.createdAt >= start {
            stats.dictations += 1
            stats.words += item.wordCount
            stats.speakingSeconds += item.duration
        }
        return stats
    }

    /// "448 words in 46 dictations. About 8 minutes saved."
    static func lastDaysLine(words: Int, dictations: Int, minutesSaved: Double) -> String {
        let minutes = Int(minutesSaved.rounded())
        let saved = minutes < 1 ? "" : minutes < 60 ? " About \(counted(minutes, "minute")) saved." : " About \(formatLength(minutesSaved * 60)) saved."
        return "\(counted(words, "word")) in \(counted(dictations, "dictation")).\(saved)"
    }

    private func row(_ title: String, _ part: Int, of whole: Int, _ enough: Bool) -> some View {
        LabeledContent(title, value: enough ? "\(Quality.share(part, of: whole)), \(part) of \(whole)" : "\(part) of \(whole)")
            .monospacedDigit()
    }

    @ViewBuilder private func table(_ rows: [Quality.Row], empty: String) -> some View {
        if rows.isEmpty {
            Text(empty).foregroundStyle(.secondary)
        } else {
            Grid(alignment: .leading, horizontalSpacing: Theme.Space.s16, verticalSpacing: Theme.Space.s4) {
                GridRow {
                    Text("")
                    Text("Dictations").gridColumnAlignment(.trailing)
                    Text("Words").gridColumnAlignment(.trailing)
                    Text("Fixed per 100 words").gridColumnAlignment(.trailing)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                ForEach(rows) { row in
                    GridRow {
                        // The names take the room, so the numbers stand at the right in both tables.
                        Text(row.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Text(row.dictations.formatted())
                        Text(row.words.formatted())
                        Text(row.perHundred.map { $0.formatted(.number.precision(.fractionLength(1))) } ?? (row.seen == 0 ? "not checked" : "too few"))
                    }
                    .monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func isKnown(_ word: Quality.Word) -> Bool {
        let key = VocabularyText.key(word.wanted)
        return store.terms.contains { term in
            VocabularyText.key(term.text) == key && word.changes.allSatisfy { change in
                term.aliases.contains { VocabularyText.key($0) == VocabularyText.key(change.heard) }
            }
        }
    }
}
