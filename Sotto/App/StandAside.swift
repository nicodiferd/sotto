import AppKit
import KeyboardShortcuts
import SwiftUI

/// Watches for another Sotto that is opened while this one runs. One that
/// knows of the lock asks by itself. An older one does not, so this one lets go
/// of the keys and the microphone, finishes what it is doing, and asks.
@MainActor
final class StandAside {
    enum Answer { case quitThis, quitOther, nothing }

    struct Hands {
        var others: () -> [OnlyOne.Other]
        var isAlive: (pid_t) -> Bool
        var quit: (pid_t) -> Void
        /// The keys at once, and the microphone when a dictation has it. A meeting goes on.
        var letGo: () -> Void
        var takeBack: (OnlyOne.Other) -> Void
        /// A dictation is still being written.
        var isBusy: () -> Bool
        /// A meeting is recorded, or its transcript is being finished.
        var isInMeeting: () -> Bool
        var ask: (OnlyOne.Other) async -> Answer
        /// It did not quit. Comes back when that was read, or it is gone.
        var say: (OnlyOne.Other, _ inMeeting: Bool) async -> Void
        var leave: () -> Void
    }

    private let hands: Hands
    private var timer: Timer?
    private var apps: NSKeyValueObservation?
    private var talk: Task<Void, Never>?
    private(set) var isAside = false
    static var step = 0.25

    init(_ hands: Hands) { self.hands = hands }

    /// macOS tells about apps that come and go, but not in every case about
    /// one that only lives in the menu bar, so there is a look now and then too.
    func start() {
        apps = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor in self?.look() }
        }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        // Also while a question is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        look()
    }

    /// The one that was seen. macOS stops listing an app when it begins to
    /// quit, and it may still be writing then: it counts until it is gone.
    private var seen: OnlyOne.Other?

    private var rival: OnlyOne.Other? {
        if let seen, hands.isAlive(seen.pid) { return seen }
        seen = hands.others().first { !$0.knows }
        return seen
    }

    private var last: OnlyOne.Other?

    func look() {
        guard let rival else { return comeBack() }
        guard !isAside else { return }
        last = rival
        isAside = true
        OnlyOne.isAside = true
        hands.letGo()
        talk = Task { await self.talk(to: rival) }
    }

    private func comeBack() {
        guard isAside, !isLeaving else { return }
        isAside = false
        OnlyOne.isAside = false
        talk?.cancel()
        if let last { hands.takeBack(last) }
    }

    private var isLeaving = false

    private func talk(to other: OnlyOne.Other) async {
        var wasToldInMeeting = false
        while !Task.isCancelled, isAside {
            if hands.isInMeeting() {
                // The call goes on and nobody can say it again. The other one was
                // only just opened, so it is the one to go, and nothing is asked.
                if wasToldInMeeting {
                    await pause()
                    if rival == nil { return look() }
                } else {
                    if await hasQuit(other) { return look() }
                    wasToldInMeeting = true
                    await hands.say(other, true)
                }
                continue
            }
            switch await hands.ask(other) {
            case .nothing:
                if rival == nil { return look() }
                await pause()
            case .quitThis:
                // Its text is written, its sound stays for the other one.
                isLeaving = true
                while hands.isBusy() { await pause() }
                return hands.leave()
            case .quitOther:
                if await hasQuit(other) { return look() }
                await hands.say(other, false)
            }
        }
    }

    /// Asks it to quit, for fifteen seconds. True when it is gone.
    private func hasQuit(_ other: OnlyOne.Other) async -> Bool {
        let end = Date().addingTimeInterval(OnlyOne.patience * Self.step / 0.25)
        var asked = Date.distantPast
        while rival != nil, Date() < end {
            if Date().timeIntervalSince(asked) >= OnlyOne.again * Self.step / 0.25 {
                hands.quit(other.pid)
                asked = Date()
            }
            await pause()
        }
        return rival == nil
    }

    private func pause() async { try? await Task.sleep(nanoseconds: UInt64(Self.step * 1e9)) }
}

extension StandAside {
    /// For the app itself.
    convenience init(_ model: AppModel) {
        let world = OnlyOne.system(folder: Paths.root)
        self.init(Hands(
            others: world.others, isAlive: world.isAlive, quit: world.quit,
            letGo: { model.letGo() }, takeBack: { model.takeBack(from: $0) },
            isBusy: { model.controller.isBusy }, isInMeeting: { model.meetings.isBusy },
            ask: { other in
                let words = Self.question(other, hasUnkept: model.captions.hasUnkept)
                switch await AsidePanel.show(words.title, words.text, ["Quit This One", "Quit the Other One"], while: { world.isAlive(other.pid) }) {
                case 0: return .quitThis
                case 1: return .quitOther
                default: return .nothing
                }
            },
            say: { other, inMeeting in
                let words = Self.stuck(other, inMeeting: inMeeting)
                _ = await AsidePanel.show(words.title, words.text, ["OK"], while: { world.isAlive(other.pid) })
            },
            leave: { NSApp.terminate(nil) }))
    }

    static func question(_ other: OnlyOne.Other, hasUnkept: Bool = false) -> (title: String, text: String) {
        ("\(other.name) was opened as well",
            "Two at once would both write to your history. This one has let go of the keys and the microphone. What you were just saying is saved."
                + (hasUnkept ? " The words in the captions are not: quitting this one deletes them." : ""))
    }

    static func stuck(_ other: OnlyOne.Other, inMeeting: Bool) -> (title: String, text: String) {
        (OnlyOne.stuck(other).title,
            "Quit it from its icon in the menu bar. " + (inMeeting
                ? "Your meeting goes on here. Dictation waits until the other one is gone."
                : "This one stays quiet until then."))
    }

    /// What the pill says once the other one is gone.
    static func back(from other: OnlyOne.Other, inMeeting: Bool) -> String {
        inMeeting ? "\(other.name) was closed. Your meeting is still recording" : "Sotto is listening again"
    }
}

/// A question that does not stop the app: what is being written goes on behind it.
@MainActor
enum AsidePanel {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    /// Which button, or nil when there was no more reason to ask.
    static func show(_ title: String, _ text: String, _ buttons: [String], while isNeeded: () -> Bool) async -> Int? {
        var answer: Int?
        let panel = make(AsideView(title: title, text: text, buttons: buttons) { answer = $0 })
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        while answer == nil, isNeeded() { try? await Task.sleep(nanoseconds: 100_000_000) }
        panel.close()
        return answer
    }

    static func make(_ view: AsideView) -> NSPanel {
        let panel = Panel(contentRect: .init(x: 0, y: 0, width: 420, height: 160), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Sotto"
        panel.level = .floating
        // Also over a call that fills the screen.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: view)
        panel.setContentSize(panel.contentView!.fittingSize)
        return panel
    }
}

struct AsideView: View {
    let title: String
    let text: String
    let buttons: [String]
    var choose: (Int) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Text(text).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                ForEach(Array(buttons.enumerated().reversed()), id: \.offset) { index, name in
                    Button(name) { choose(index) }
                        .keyboardShortcut(index == 0 ? .defaultAction : nil)
                }
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

extension AppModel {
    func letGo() {
        KeyboardShortcuts.isEnabled = false
        modifierHotkey?.stop()
        asideSince = Date()
        controller.letGo()
        captions.pause(for: .aside)
    }

    func takeBack(from other: OnlyOne.Other) {
        Task {
            while controller.isBusy { try? await Task.sleep(nanoseconds: 200_000_000) }
            guard !OnlyOne.isAside else { return }
            // The other one may have written in the meantime, also over what is going on here.
            store.reload(keeping: meetings.activeID, since: asideSince)
            KeyboardShortcuts.isEnabled = true
            modifierHotkey?.listen()
            // Shortcuts that depend on a switch look at it again.
            settings.objectWillChange.send()
            captions.isBack(from: .aside)
            controller.say(StandAside.back(from: other, inMeeting: meetings.isRecording))
            // Nothing was deleted while the other one was there.
            controller.sweepAudio()
            meetings.sweepAudio()
        }
    }
}
