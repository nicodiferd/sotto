import AppKit
import Combine
import SwiftUI

/// Which of the pill's new behaviours are on. All off is the pill of 3.0.
struct PillOptions: Equatable {
    var arming = false
    var settles = false
    /// Seconds after the press before the pill shows.
    var delay = 0.0
    var notHearing = false
    /// The words of 4.0: "Cleaning up" for "Polishing".
    var newWords = false
    var skipCleanup = false
    var controls = false
    var liveWords = false
    /// Work that is on its way can be stopped.
    var stops = false

    static let threePointZero = PillOptions()
    static let all = PillOptions(
        arming: true, settles: true, delay: 0.15, notHearing: true, newWords: true, skipCleanup: true, controls: true, liveWords: true,
        stops: true)

    init(
        arming: Bool = false, settles: Bool = false, delay: Double = 0, notHearing: Bool = false, newWords: Bool = false,
        skipCleanup: Bool = false, controls: Bool = false, liveWords: Bool = false, stops: Bool = false
    ) {
        (self.arming, self.settles, self.delay, self.notHearing) = (arming, settles, delay, notHearing)
        (self.newWords, self.skipCleanup, self.controls, self.liveWords) = (newWords, skipCleanup, controls, liveWords)
        self.stops = stops
    }

    @MainActor
    init(_ settings: AppSettings) {
        arming = settings.isOn(.pillArming)
        settles = settings.isOn(.pillSettles)
        delay = Double(max(0, min(600, settings[.pillDelay]))) / 1_000
        notHearing = settings.isOn(.pillNotHearing)
        newWords = settings.isOn(.pillEndings)
        skipCleanup = settings.isOn(.pillSkipCleanup)
        controls = settings.isOn(.pillControls)
        liveWords = settings.isOn(.pillLiveWords)
        stops = settings.isOn(.pillEscapeStops)
    }
}

/// What the dictation controller says at one moment.
struct PillInputs {
    var phase: DictationController.Phase = .idle
    var levels: [Float] = []
    var recordingStarted: Date?
    var handsFree = false
    var isWaitingForSecondTap = false
    var signals = PillSignals()
    /// This recording's pill was on screen already: it does not go away again.
    var wasShown = false
}

extension PillFace {
    /// Seconds of cleanup before the pill offers the way out.
    static var offerAfter = 3.0

    /// What to show. Depends on nothing but what is passed in.
    static func make(_ input: PillInputs, options: PillOptions, now: Date) -> PillFace {
        var face = PillFace()
        let signals = input.signals
        face.finishing = signals.finishing
        face.oldWords = !options.newWords
        switch input.phase {
        case .idle:
            return face
        case .recording:
            let began = signals.pressedAt ?? input.recordingStarted ?? now
            // A stray tap, or the start of another shortcut, shows nothing.
            if options.settles, options.delay > 0, !input.handsFree, !input.wasShown,
                now.timeIntervalSince(began) < options.delay || input.isWaitingForSecondTap
            {
                return face
            }
            face.levels = input.levels
            face.handsFree = input.handsFree
            face.microphone = signals.microphone
            face.note = signals.note
            face.chip = signals.selectedWords.map(PillWords.selected)
            if options.liveWords { face.live = signals.live }
            let sound = signals.sound
            face.state = options.arming && sound.startedAt == nil ? .arming : .recording
            face.started = options.arming ? sound.startedAt : input.recordingStarted
            if options.notHearing { face.hearing = sound.hearing(now) }
            if let trouble = sound.trouble {
                // Said at once, whatever else is on: nothing is being recorded right now.
                face.hearing = .silent
                face.trouble = trouble == .gone ? PillWords.noneLeft : PillWords.reconnecting
                face.note = nil
            }
            if face.hearing != .fine { face.state = .recording }
            switch signals.asking {
            case .cancel(let seconds):
                face.state = .asking(PillWords.askCancel(seconds))
                face.actions = [.yes, .no]
            // Whether anybody is there cannot be asked of a microphone that is not.
            case .stillThere where face.trouble == nil:
                face.state = .asking(PillWords.stillThere)
                face.actions = [.stop, .no]
            default:
                if options.controls { face.actions = [.stop, .cancel] }
            }
        case .transcribing:
            face.state = .transcribing
            if options.liveWords { face.live = signals.live }
            if options.controls, options.stops { face.actions = [.cancel] }
        case .polishing:
            face.state = .cleaning
            if options.liveWords { face.live = signals.live }
            if options.skipCleanup, let since = signals.asHeardSince, now.timeIntervalSince(since) >= offerAfter {
                face.note = PillWords.escAsHeard
            }
            if options.controls {
                face.actions = (options.skipCleanup && signals.asHeardSince != nil ? [.pasteAsHeard] : []) + (options.stops ? [.cancel] : [])
            }
        case .done(let text):
            face.state = .ended(text)
            if options.controls { face.actions = signals.actions }
        case .notice(let text):
            face.state = signals.tone == .problem && options.newWords ? .problem(text) : .notice(text)
            if options.controls { face.actions = signals.actions }
        }
        return face
    }

    /// When the face changes next without anything happening, if it does.
    static func nextChange(_ input: PillInputs, options: PillOptions, now: Date) -> Date? {
        var moments: [Date] = []
        let signals = input.signals
        switch input.phase {
        case .recording:
            let began = signals.pressedAt ?? input.recordingStarted ?? now
            if options.settles, options.delay > 0 { moments.append(began.addingTimeInterval(options.delay)) }
            if options.notHearing, let next = signals.sound.nextChange(now) { moments.append(next) }
        case .polishing:
            if options.skipCleanup, let since = signals.asHeardSince { moments.append(since.addingTimeInterval(offerAfter)) }
        default:
            break
        }
        return moments.filter { $0 > now }.min()
    }

    /// What VoiceOver is told when the face becomes this one. Levels and the
    /// clock change all the time and say nothing.
    var announcement: String? {
        switch state {
        case .hidden, .arming, .transcribing, .cleaning: return nil
        case .recording: return hearing == .fine && finishing == 0 && handsFree == false ? "Recording" : spoken
        case .ended, .notice, .problem, .asking: return spoken
        }
    }

    /// Two faces with the same key say the same thing aloud.
    var announcementKey: String { "\(state)|\(hearing)|\(trouble ?? "")|\(handsFree)|\(note ?? "")|\(chip ?? "")" }
}

/// Turns what the dictation controller does into what the pill shows, and
/// the pill's buttons into what the controller does.
@MainActor
final class PillModel: ObservableObject {
    @Published private(set) var face = PillFace()
    /// The mouse is over the pill.
    @Published var isPointedAt = false {
        didSet { controller.isPointedAt = isPointedAt }
    }
    /// The pill hangs from the top, so words and growth go downward.
    @Published var growsDown = false

    let controller: DictationController
    let settings: AppSettings
    /// Opens the small window that corrects the last dictation.
    var onFix: () -> Void = {}
    /// The pill is being dragged, and was let go.
    var onDrag: (_ ended: Bool) -> Void = { _ in }
    /// Tells VoiceOver. The self test listens here.
    var announce: (String) -> Void = PillModel.voiceOver

    private var subscription: AnyCancellable?
    private var wake: Task<Void, Never>?
    private var shownPress: Date?
    private var lastSaid = ""

    init(controller: DictationController, settings: AppSettings) {
        self.controller = controller
        self.settings = settings
        // Both publish before they change, so look a moment later.
        subscription = controller.objectWillChange.merge(with: settings.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.update() }
    }

    var options: PillOptions {
        var options = PillOptions(settings)
        // A trial of the words decides at key down whether there are any.
        if controller.trials?.decides(.pillLiveWords) == true { options.liveWords = true }
        return options
    }
    /// A change is due without anything happening. Never while the pill is hidden and idle.
    var isWaiting: Bool { wake != nil }

    func update(now: Date = Date()) {
        let pressed = controller.pill.pressedAt
        // On a busy main thread the last buffers may still be waiting behind this.
        var signals = controller.pill
        signals.sound.arrived(controller.lastSampleAt)
        let input = PillInputs(
            phase: controller.phase, levels: controller.levels, recordingStarted: controller.recordingStarted,
            handsFree: controller.handsFree, isWaitingForSecondTap: controller.isWaitingForSecondTap,
            signals: signals, wasShown: shownPress != nil && shownPress == pressed)
        let options = options
        let next = PillFace.make(input, options: options, now: now)
        if controller.phase == .recording {
            if !next.isHidden { shownPress = pressed }
        } else {
            shownPress = nil
        }
        if next != face {
            face = next
            say(next)
        }
        if next.isHidden, isPointedAt { isPointedAt = false }

        wake?.cancel()
        wake = nil
        guard let moment = PillFace.nextChange(input, options: options, now: now) else { return }
        wake = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0.01, moment.timeIntervalSinceNow) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.update()
        }
    }

    private func say(_ face: PillFace) {
        guard settings.isOn(.pillSpeaks) else { return }
        let key = face.announcementKey
        guard key != lastSaid else { return }
        lastSaid = key
        if let text = face.announcement, !text.isEmpty { announce(text) }
    }

    static func voiceOver(_ text: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func act(_ action: PillAction) {
        switch action {
        case .stop: controller.stop()
        case .cancel: if controller.isRecording { controller.cancel() } else { controller.stopWork() }
        case .pasteAsHeard: controller.skipCleanup()
        case .undoCancel: controller.undoCancel()
        case .undoPaste: controller.undoPaste()
        case .whatISaid: controller.pasteWhatISaid()
        case .fix: onFix()
        case .yes: controller.cancel()
        case .no: controller.keepGoing()
        case .tryAgain: controller.tryAgain()
        }
    }
}
