import AppKit
import Combine
import KeyboardShortcuts
import SwiftUI

extension KeyboardShortcuts.Name {
    static let captions = Self("captions", default: .init(.c, modifiers: [.control, .option]))
    static let missed = Self("missed", default: .init(.m, modifiers: [.control, .option]))
    /// Taken from other apps only while the pointer is on the captions: the window never has the keyboard.
    static let captionsBigger = Self("captionsBigger", default: .init(.equal, modifiers: [.command]))
    static let captionsSmaller = Self("captionsSmaller", default: .init(.minus, modifiers: [.command]))
}

/// What the window remembers while it is open.
@MainActor
final class CaptionsWindowState: ObservableObject {
    @Published var isFollowing = true { didSet { if oldValue, !isFollowing { onLeave() } } }
    /// The newest line when somebody began to read further up.
    var seen = 0
    var onLeave: () -> Void = {}
    @Published var isFinding = false
    @Published var query = ""
    /// Which of the lines that were found.
    @Published var match = 0
    var onFind: (Bool) -> Void = { _ in }

    func find() {
        // First, or the field would come up in a window that cannot be typed in.
        onFind(true)
        isFinding = true
    }

    func stopFinding() {
        guard isFinding else { return }
        (isFinding, query, match) = (false, "", 0)
        onFind(false)
    }

    /// So many lines are laid out, a few hours of them. The rest of a long day is
    /// one click further up, and Find looks in all of it.
    static let most = 1_000
    /// The first line that is laid out. It only moves on while nobody reads, a good piece at a time.
    @Published private(set) var first = 0

    func start(in rows: [CaptionsController.Row]) -> Int { first == 0 ? 0 : rows.firstIndex { $0.id == first } ?? 0 }

    func trim(_ rows: [CaptionsController.Row]) {
        guard isFollowing, !isFinding else { return }
        if rows.isEmpty { if first != 0 { first = 0 } } else if rows.count - start(in: rows) > Self.most * 5 / 4 { first = rows[rows.count - Self.most].id }
    }

    func showEarlier(_ rows: [CaptionsController.Row]) {
        let start = start(in: rows)
        if start > 0 { first = rows[max(0, start - Self.most)].id }
    }

    static let sizes = 14.0...44.0
    func resizeText(_ step: Double, _ settings: AppSettings) {
        settings[.captionSize] = min(max(settings[.captionSize] + step * 2, Self.sizes.lowerBound), Self.sizes.upperBound)
    }
}

/// It never takes the keyboard, except to type into Find, which somebody clicked.
final class CaptionsPanel: NSPanel {
    var isTyping = false
    override var canBecomeKey: Bool { isTyping }
    override var canBecomeMain: Bool { false }
}

private final class CaptionsHost: NSHostingView<CaptionsView> {
    var onPointer: (Bool) -> Void = { _ in }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var safeAreaInsets: NSEdgeInsets { .init() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self && $0.userInfo?["captions"] != nil }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: ["captions": true]))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea?.userInfo?["captions"] != nil { onPointer(true) }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea?.userInfo?["captions"] != nil { onPointer(false) }
    }
}

/// The small window over the call: above other windows and a full-screen
/// call, on every space, where it was left on each display.
@MainActor
final class CaptionsWindow: NSObject, NSWindowDelegate {
    let state = CaptionsWindowState()
    private let captions: CaptionsController
    private let settings: AppSettings
    private(set) var panel: CaptionsPanel?
    private var watches = Set<AnyCancellable>()
    private var leaving: Task<Void, Never>?
    private var isPointedAt = false
    /// The self test keeps it far off the screen.
    private let isOffscreen: Bool
    /// The frame before "What did I miss?" made it larger.
    private var before: NSRect?
    private var grown: NSRect?
    private var isPlacing = false

    static let usual = NSSize(width: 720, height: 210)
    static let least = NSSize(width: 380, height: 150)
    /// Seconds the words of a meeting that ended stay, when nobody is reading.
    static var stays = 20.0

    init(captions: CaptionsController, settings: AppSettings, offscreen: Bool = false) {
        (self.captions, self.settings, isOffscreen) = (captions, settings, offscreen)
        super.init()
        captions.onShow = { [weak self] in self?.show() }
        captions.isShown = { [weak self] in self?.isShown == true }
        captions.onHide = { [weak self] in self?.hide() }
        captions.onBegin = { [weak self] in
            self?.leaving?.cancel()
            self?.state.stopFinding()
            self?.state.isFollowing = true
            self?.state.seen = 0
        }
        state.onLeave = { [weak self] in self?.state.seen = self?.captions.rows.last?.id ?? 0 }
        captions.onEnded = { [weak self] in self?.leaveSoon() }
        state.onFind = { [weak self] in self?.find($0) }
        captions.$review.map { $0 != nil }.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.makeRoom($0) }.store(in: &watches)
    }

    var isShown: Bool { panel?.isVisible == true }

    func toggle() { captions.toggle(isShown: isShown) }

    /// The key: also when the window is hidden, or nothing was started.
    func whatDidIMiss() {
        guard settings.isOn(.captions) || settings.isOn(.captionsAlone) else { return }
        captions.whatDidIMiss()
    }

    func show() {
        leaving?.cancel()
        let panel = panel ?? make()
        guard !panel.isVisible else { return }
        state.isFollowing = true
        place(panel)
        // The practice copy never comes to the front by itself: it runs behind somebody's work.
        if Practice.isOn, !NSApp.isActive {
            panel.level = .normal
            panel.orderBack(nil)
        } else {
            panel.level = .floating
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        leaving?.cancel()
        state.stopFinding()
        pointer(false)
        captions.backToNow()
        makeRoom(false)
        panel?.orderOut(nil)
        captions.windowClosed()
    }

    private func leaveSoon() {
        leaving?.cancel()
        leaving = Task { [weak self] in
            repeat { try? await Task.sleep(nanoseconds: UInt64(Self.stays * 1e9)) } while !Task.isCancelled && self?.isBeingRead == true
            if !Task.isCancelled { self?.hide() }
        }
    }

    private var isBeingRead: Bool { isShown && (isPointedAt || state.isFinding || !state.isFollowing || captions.review != nil) }

    private func make() -> CaptionsPanel {
        let panel = CaptionsPanel(
            contentRect: NSRect(origin: .zero, size: Self.usual), styleMask: [.titled, .resizable, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.title = "Captions"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(button)?.isHidden = true }
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.animationBehavior = .none
        panel.minSize = Self.least
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        // What is said on a call is not for whoever sees the owner's screen. Older ways
        // of capturing keep to this. ScreenCaptureKit, which Zoom and Teams use, has not
        // since macOS 15.4, and Apple has no other way: Settings says so (docs/captions.md).
        panel.sharingType = .none
        if isOffscreen {
            // macOS moves a window with a title bar back onto the screen.
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
        }
        panel.delegate = self
        let host = CaptionsHost(rootView: CaptionsView(captions: captions, settings: settings, window: state, meetings: captions.meetings))
        host.sizingOptions = []
        host.onPointer = { [weak self] in self?.pointer($0) }
        panel.contentView = host
        self.panel = panel
        return panel
    }

    // MARK: The keyboard

    /// Only Find needs it, and gives it back.
    private func find(_ isTyping: Bool) {
        guard let panel, panel.isTyping != isTyping else { return }
        panel.isTyping = isTyping
        if isTyping {
            // A self test never takes the keyboard from whoever is at the Mac.
            if !isOffscreen { panel.makeKey() }
        } else if panel.isKeyWindow {
            // A window only lets go of the keyboard when it leaves.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    private func pointer(_ isOn: Bool) {
        guard isPointedAt != isOn else { return }
        isPointedAt = isOn
        CaptionHotkeys.pointer(isOn)
    }

    // MARK: Its place

    private func place(_ panel: NSPanel) {
        if isOffscreen { return panel.setFrame(NSRect(origin: NSPoint(x: -6_000, y: -6_000), size: Self.usual), display: true) }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        isPlacing = true
        panel.setFrame(Self.frame(settings[.captionFrames][PillPlacing.key(for: screen)], in: visible), display: true)
        isPlacing = false
    }

    /// Where it was left, brought back into sight when the display has become smaller.
    static func frame(_ saved: [Double]?, in visible: NSRect) -> NSRect {
        var frame = NSRect(x: visible.midX - usual.width / 2, y: visible.minY + 160, width: usual.width, height: usual.height)
        if let saved, saved.count == 4 { frame = NSRect(x: visible.minX + saved[0], y: visible.minY + saved[1], width: saved[2], height: saved[3]) }
        frame.size.width = min(max(frame.width, least.width), visible.width)
        frame.size.height = min(max(frame.height, least.height), visible.height)
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        return frame
    }

    private func remember() {
        guard let panel, panel.isVisible, !isPlacing, !isOffscreen, let screen = panel.screen else { return }
        let visible = screen.visibleFrame, frame = before ?? panel.frame
        var frames = settings[.captionFrames]
        frames[PillPlacing.key(for: screen)] = [frame.minX - visible.minX, frame.minY - visible.minY, frame.width, frame.height].map(Double.init)
        if frames != settings[.captionFrames] { settings[.captionFrames] = frames }
    }

    func windowDidMove(_ notification: Notification) {
        if !isPlacing { ownerMoved() }
        // Not on every step of a drag.
        moved?.cancel()
        moved = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled { self?.remember() }
        }
    }
    private var moved: Task<Void, Never>?

    func windowDidEndLiveResize(_ notification: Notification) {
        // The size somebody gives it while looking back is the one they want.
        before = nil
        remember()
    }

    /// Dragged while it is larger for looking back: the place to go back to moves along.
    private func ownerMoved() {
        guard let panel, let old = before, let grown else { return }
        guard panel.frame.size == grown.size else { return }
        before = old.offsetBy(dx: panel.frame.minX - grown.minX, dy: panel.frame.minY - grown.minY)
        self.grown = panel.frame
    }

    /// Half a minute of words needs more room than the last two lines. It goes back afterwards.
    private func makeRoom(_ isReviewing: Bool) {
        guard let panel else { return }
        isPlacing = true
        defer { isPlacing = false }
        if isReviewing, before == nil {
            before = panel.frame
            guard let visible = isOffscreen ? NSRect(x: -7_000, y: -6_500, width: 1_440, height: 900) : panel.screen?.visibleFrame else { return }
            var frame = panel.frame
            let height = min(max(frame.height, 440), visible.height * 0.7)
            // It grows away from the edge it is near.
            if frame.midY > visible.midY { frame.origin.y = frame.maxY - height }
            frame.size.height = height
            panel.setFrame(Self.frame([frame.minX - visible.minX, frame.minY - visible.minY, frame.width, frame.height].map(Double.init), in: visible), display: true)
            grown = panel.frame
        } else if !isReviewing, let old = before {
            before = nil
            panel.setFrame(old, display: true)
        }
    }
}

/// The keys of the captions. Registered once at launch, never in the practice copy or the self test.
@MainActor
enum CaptionHotkeys {
    /// Whether the two keys are taken from the whole Mac. Neither kind of captions on: none.
    static func wantsKeys(_ settings: AppSettings) -> Bool { settings.isOn(.captions) || settings.isOn(.captionsAlone) }
    private static var watch: AnyCancellable?
    private static var isRegistered = false

    static func register(_ model: AppModel, _ window: CaptionsWindow) {
        let settings = model.settings
        KeyboardShortcuts.onKeyDown(for: .captions) {
            dropDictation(model.controller)
            window.toggle()
        }
        KeyboardShortcuts.onKeyDown(for: .missed) {
            dropDictation(model.controller)
            window.whatDidIMiss()
        }
        KeyboardShortcuts.onKeyDown(for: .captionsBigger) { window.state.resizeText(1, settings) }
        KeyboardShortcuts.onKeyDown(for: .captionsSmaller) { window.state.resizeText(-1, settings) }
        isRegistered = true
        for name in [KeyboardShortcuts.Name.captionsBigger, .captionsSmaller] { ShortcutKeys.release(name) }
        let apply = {
            let isOn = wantsKeys(settings)
            for name in [KeyboardShortcuts.Name.captions, .missed] { isOn ? Hotkeys.take(name) : ShortcutKeys.release(name) }
        }
        apply()
        watch = settings.objectWillChange.debounce(for: .milliseconds(200), scheduler: RunLoop.main).sink { apply() }
    }

    /// Control and Option may have begun a dictation a moment before the letter. Nothing was said into it.
    private static func dropDictation(_ controller: DictationController) {
        if controller.isRecording, let started = controller.recordingStarted, KeyTime.now.timeIntervalSince(started) < 1 { controller.discard() }
    }

    /// Command-plus and minus belong to the app in front, except while the pointer is on the captions.
    static func pointer(_ isOn: Bool) {
        guard isRegistered else { return }
        for name in [KeyboardShortcuts.Name.captionsBigger, .captionsSmaller] { isOn ? Hotkeys.take(name) : ShortcutKeys.release(name) }
    }
}
