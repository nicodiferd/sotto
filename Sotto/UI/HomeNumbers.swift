import Charts
import SwiftUI

/// One day of Home's chart.
struct HomeDay: Identifiable, Equatable {
    var day: Date
    var words: Int
    var id: Date { day }
}

/// What Home's chart says in words, and which of its days carry a date.
enum HomeDays {
    /// Every second day, counted back from the last one: today always has its
    /// date, and seven dates have room where fourteen would crowd.
    static func dated(_ days: [Date]) -> [Date] {
        days.enumerated().filter { (days.count - 1 - $0.offset) % 2 == 0 }.map(\.element)
    }

    /// "Today: 465 words", "Tue, Dec 22: 1 word".
    static func words(_ day: HomeDay, now: Date = Date(), calendar: Calendar = .current) -> String {
        let name = calendar.isDate(day.day, inSameDayAs: now) ? "Today" : day.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        return "\(name): \(counted(day.words, "word"))"
    }

    /// The day under the pointer: the one whose bar, or the room above and below it, is pointed at.
    static func day(at date: Date, in days: [HomeDay], calendar: Calendar = .current) -> HomeDay? {
        days.first { calendar.isDate($0.day, inSameDayAs: date) }
    }
}

/// The four numbers since the first dictation, each on a card of its own, and
/// under them a bar per day for the last 14 days. Nothing here can be clicked:
/// there is no page with the same numbers to go to.
struct HomeNumbers: View {
    let stats: Store.Stats
    let days: [HomeDay]
    /// For a picture of the day the pointer is on.
    var pointed: Date?

    @State private var pointer: Date?

    struct Entry: Identifiable {
        var value: String
        var label: String
        var symbol: String
        var id: String { label }
    }

    /// "36 sec", "29 min", "1 h 05 min", and from ten hours on "212 h": a number to take in at a glance.
    static func length(_ seconds: Double) -> String {
        let hours = (seconds / 3600).rounded()
        return seconds >= 35_970 ? "\(Int(hours).formatted()) h" : formatLength(seconds)
    }

    static func entries(_ stats: Store.Stats) -> [Entry] {
        [
            Entry(value: stats.words.formatted(), label: "Words dictated", symbol: "text.word.spacing"),
            Entry(value: stats.dictations.formatted(), label: "Dictations", symbol: "waveform"),
            Entry(value: length(stats.speakingSeconds), label: "Time speaking", symbol: "timer"),
            Entry(value: length(stats.minutesSaved * 60), label: "Saved vs typing", symbol: "hare"),
        ]
    }

    /// The chart is only there when a day of it has words: no empty box.
    static func hasChart(_ days: [HomeDay]) -> Bool { days.contains { $0.words > 0 } }

    static let chartHeight: CGFloat = 88

    var body: some View {
        let entries = HomeNumbers.entries(stats)
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle("Your dictation")
                .padding(.horizontal, Theme.cardPadding)
                .padding(.bottom, Theme.Space.s8)
            Grid(horizontalSpacing: Theme.Space.s12, verticalSpacing: Theme.Space.s12) {
                GridRow { ForEach(entries) { HomeNumberTile(entry: $0) } }
            }
            if HomeNumbers.hasChart(days) {
                SectionTitle("Last 14 days")
                    .padding(.horizontal, Theme.cardPadding)
                    .padding(.top, Theme.sectionSpacing)
                    .padding(.bottom, Theme.Space.s8)
                Card { chart }
            }
        }
    }

    private var shown: HomeDay? { (pointed ?? pointer).flatMap { HomeDays.day(at: $0, in: days) } }

    private var chart: some View {
        let dated = HomeDays.dated(days.map(\.day))
        let shown = shown
        return Chart(days) { entry in
            BarMark(x: .value("Day", entry.day, unit: .day), y: .value("Words", entry.words))
                .foregroundStyle(Theme.chart)
                .cornerRadius(Theme.markRadius)
                .opacity(shown == nil || shown == entry ? 1 : 0.45)
                .accessibilityLabel(HomeDays.words(entry))
        }
        .chartXAxis {
            // A mark at the start of a day gets its date under the middle of that day's bar.
            AxisMarks(values: dated) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
            }
        }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine()
                AxisValueLabel()
            }
        }
        .chartOverlay { proxy in
            GeometryReader { space in
                let plot = proxy.plotFrame.map { space[$0] } ?? .zero
                ZStack(alignment: .topLeading) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let place): pointer = proxy.value(atX: place.x - plot.minX, as: Date.self)
                            case .ended: pointer = nil
                            }
                        }
                    if let shown, let x = proxy.position(forX: shown.day.addingTimeInterval(43_200)), let y = proxy.position(forY: shown.words) {
                        // Above its bar, and inside the chart at both ends.
                        Text(HomeDays.words(shown))
                            .font(.caption)
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, Theme.Space.s8)
                            .padding(.vertical, Theme.Space.s4)
                            .background(.background, in: RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
                            .position(
                                x: min(max(plot.minX + x, plot.minX + HomeNumbers.half), max(plot.minX + HomeNumbers.half, plot.maxX - HomeNumbers.half)),
                                y: max(plot.minY + y - Theme.Space.s16, plot.minY + Theme.Space.s12))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .frame(height: HomeNumbers.chartHeight)
        .accessibilityLabel("Words dictated per day over the last 14 days")
    }

    /// Half of the widest a day's words get.
    private static let half: CGFloat = 76
}

/// One number: its sign, the number, and what it counts. The sign has a
/// height of its own, so four cards in a row are equally tall and their
/// numbers stand on one line whatever the signs measure.
struct HomeNumberTile: View {
    let entry: HomeNumbers.Entry

    static let signHeight: CGFloat = 20

    var body: some View {
        Card(vertical: Theme.Space.s12) {
            VStack(alignment: .leading, spacing: Theme.Space.s4) {
                Image(systemName: entry.symbol)
                    .foregroundStyle(Theme.chart)
                    .frame(height: HomeNumberTile.signHeight, alignment: .center)
                    .accessibilityHidden(true)
                Text(entry.value)
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(entry.label)
                    .font(.callout)
                    .foregroundStyle(Theme.quiet)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.label): \(entry.value)")
    }
}
