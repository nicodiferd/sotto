import AppKit
import SwiftUI

extension CaptionBench {
    /// `--bench captions --day [hours]`: a day of talk without a break, made up
    /// and pushed through as fast as it goes. What the words cost in memory,
    /// what one pass more costs at the end of the day, and how the window scrolls.
    static func day(_ model: AppModel) async -> Int32 {
        let hours = VoiceEvaluation.argument(after: "--day").flatMap(Double.init) ?? 16
        let captions = CaptionsController(store: model.store, settings: model.settings, meetings: model.meetings, transcriber: model.transcriber) { true }
        captions.open = { _, _ in nil }
        captions.hear = { _ in nil }
        captions.startAlone()
        guard let hearer = captions.hearer else { return 1 }
        let state = CaptionsWindowState()
        let window = SelfTest.stage(AnyView(CaptionsView(captions: captions, settings: model.settings, window: state, meetings: model.meetings)), size: CaptionsWindow.usual)
        defer { window.orderOut(nil) }
        let words = "so the ferry leaves a little later than the timetable on the wall says and we wait for the others at the gate".split(separator: " ").map(String.init)
        func ms(_ act: () -> Void) -> Double {
            let began = ContinuousClock.now
            act()
            return (ContinuousClock.now - began) / .milliseconds(1)
        }
        /// The view takes in what changed, as in one turn of the run loop.
        func draw() { RunLoop.main.run(until: Date().addingTimeInterval(0.001)); window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded() }
        let before = VoiceEvaluation.footprint()
        VoiceEvaluation.say(String(format: "memory at the start: %.0f MB", before))
        var said = 0
        // 150 words a minute, three words a pass, a pause after 18.
        for hour in 1...max(1, Int(hours)) {
            var (pass, view, worst, count) = (0.0, 0.0, 0.0, 0)
            for _ in 0..<(150 * 60 / 3) {
                let start = Double(said) * 0.4
                let settled = (0..<3).map { CaptionWord(text: words[(said + $0) % words.count], start: start + Double($0) * 0.4, end: start + Double($0) * 0.4 + 0.3, isSure: true) }
                said += 3
                hearer.add(settled, open: [CaptionWord(text: "maybe", start: start + 1.2, end: start + 1.5)], on: .system, isOver: said % 18 == 0)
                let took = ms { captions.show() }
                pass += took
                count += 1
                // The window is drawn once for every tenth pass: enough to time it.
                if count % 10 == 0 {
                    let drawn = ms(draw)
                    view += drawn
                    worst = max(worst, drawn)
                }
            }
            if hour == 1 || hour % 4 == 0 {
                VoiceEvaluation.say(String(
                    format: "hour %d: %d words in %d lines, %d laid out, memory %.0f MB, the list %.2f ms a pass, the window %.1f ms (slowest %.0f)", hour, said, captions.rows.count,
                    captions.rows.count - state.start(in: captions.rows), VoiceEvaluation.footprint(), pass / Double(count), view / Double(count / 10), worst))
            }
        }
        func scroll(in view: NSView?) -> CaptionScroll? { view as? CaptionScroll ?? view?.subviews.lazy.compactMap { scroll(in: $0) }.first }
        guard let text = scroll(in: window.contentView) else { return 1 }
        func scrolled() -> (median: Double, worst: Double) {
            let end = text.text.frame.height
            let steps = (1...200).map { step in
                ms {
                    text.contentView.scroll(to: NSPoint(x: 0, y: end * (1 - CGFloat(step) / 200)))
                    text.reflectScrolledClipView(text.contentView)
                    draw()
                }
            }.sorted()
            return (steps[100], steps.last!)
        }
        let first = scrolled()
        VoiceEvaluation.say(String(format: "scrolling to the top: %.1f ms a step, slowest %.0f ms", first.median, first.worst))
        let earlier = ms { state.showEarlier(captions.rows); draw() }
        let second = scrolled()
        VoiceEvaluation.say(String(format: "Earlier words: %.0f ms, then %.1f ms a step, slowest %.0f ms", earlier, second.median, second.worst))
        state.isFinding = true
        let found = ms { state.query = "gate"; draw() }
        VoiceEvaluation.say(String(format: "Find in all of it: %.0f ms", found))
        VoiceEvaluation.say(String(format: "memory at the end: %.0f MB more than at the start", VoiceEvaluation.footprint() - before))
        captions.close()
        return 0
    }
}
