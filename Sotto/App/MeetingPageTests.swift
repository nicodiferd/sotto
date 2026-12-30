import SwiftUI

/// What the meeting pages must hold at every window size, and what their
/// dialogs may promise.
@MainActor
enum MeetingPageTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        words(check)
        await liveTop(model, check)
    }

    /// A sentence before something that cannot be undone says what really happens.
    private static func words(_ check: SafetyTests.Check) {
        let again = VoicesCard.againMessage
        check("Identify Again does not promise that every name stays",
            !again.contains("Names you gave are kept.") && again.contains("asks you again") && again.contains("cannot be undone"), again)
        let other = OnlyOne.Other(pid: 1, version: "0.4.0")
        let question = OnlyOne.question(other).text
        check("the question at the start says that quitting the other one ends its meeting",
            question.contains("history") && question.contains("stop the meeting first") && question.contains("ends the recording"), question)
    }

    /// The worst case in the middle of a call: the microphone stopped, two
    /// voices at it, the notes field under the transcript, the smallest window.
    private static func liveTop(_ model: AppModel, _ check: SafetyTests.Check) async {
        let meetings = model.meetings
        meetings.startPretend(at: 29)
        for _ in 0..<100 where meetings.liveView?.askMe.count != 2 { try? await Task.sleep(nanoseconds: 100_000_000) }
        check("the made-up call asks which one is you", meetings.liveView?.askMe.count == 2, "\(meetings.liveView?.askMe.count ?? 0)")
        for size in [NSSize(width: 780, height: 520), NSSize(width: 940, height: 640)] {
            LiveMeeting.lastFit = nil
            let window = SelfTest.stage(AnyView(DashboardWindow.shared.makeRootView(tab: .meetings)), size: size)
            for _ in 0..<30 where (LiveMeeting.lastFit?.top ?? 0) < 1 || LiveMeeting.lastFit?.room == .infinity { try? await Task.sleep(nanoseconds: 100_000_000) }
            try? await Task.sleep(nanoseconds: 300_000_000)
            let fit = LiveMeeting.lastFit
            check("the top of a running meeting is whole at \(Int(size.width)) by \(Int(size.height)), question and warning included",
                fit.map { $0.top >= 1 && $0.top <= $0.room } == true,
                fit.map { String(format: "top %.0f, room %.0f, microphone down: \(meetings.isMicrophoneDown)", $0.top, $0.room) } ?? "not measured")
            window.orderOut(nil)
        }
        check("transcript and notes keep their least in the smallest window",
            LiveMeeting.topRoom(height: 468, notesBelow: true) + LiveMeeting.heading + LiveMeeting.leastTranscript + LiveMeeting.notesBelow + 2 <= 468, "")
        let id = meetings.activeID ?? ""
        meetings.stop()
        for _ in 0..<100 where meetings.isBusy { try? await Task.sleep(nanoseconds: 100_000_000) }
        model.store.deleteMeeting(id)
        LiveMeeting.lastFit = nil
    }
}
