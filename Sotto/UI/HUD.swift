import AppKit
import Combine
import SwiftUI

/// The floating pill that shows recording and progress. It never takes focus,
/// so the app being dictated into stays frontmost: a panel that cannot become
/// key, in an app that is not activated by a click on it.
@MainActor
final class HUDController {
    let model: PillModel
    private let panel: PillPanel
    private let host: PillHostingView
    private var subscriptions = Set<AnyCancellable>()
    private let settings: AppSettings

    /// Where the pill of this dictation hangs: the point its middle stands
    /// on, or hangs from. Chosen when it appears and kept until it is gone.
    private var anchor: PillPlacing.Anchor?
    private var drag: (mouse: NSPoint, origin: NSPoint)?
    /// The pill itself, without its words and its shadow.
    private var pillSize = CGSize.zero
    /// Looks where the mouse is, only while the pill shows.
    private var mouse: Timer?
    var mouseLocation: () -> NSPoint = { NSEvent.mouseLocation }
    private var caret: CaretFinder.Found?
    private var caretFor: Date?

    /// The self test keeps the panel far off the screen.
    private let isOffscreen: Bool

    init(controller: DictationController, settings: AppSettings, offscreen: Bool = false) {
        self.settings = settings
        isOffscreen = offscreen
        model = PillModel(controller: controller, settings: settings)
        panel = PillPanel(
            contentRect: NSRect(origin: .zero, size: NSSize(width: 360, height: 64)),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        host = PillHostingView(rootView: PillRoot(model: model, settings: settings))
        host.sizingOptions = []
        panel.contentView = host

        panel.ignoresMouseEvents = true
        model.onDrag = { [weak self] ended in self?.dragged(ended: ended) }
        model.$face.removeDuplicates { $0.isHidden == $1.isHidden && $0.state == $1.state }
            .sink { [weak self] face in self?.changed(face) }
            .store(in: &subscriptions)
        // The panel is as large as the pill draws itself: measured whenever its shape may have changed.
        model.$face.map(\.shape).removeDuplicates()
            .combineLatest(model.$isPointedAt.removeDuplicates(), model.$growsDown.removeDuplicates())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.fit() }
            .store(in: &subscriptions)
        settings.objectWillChange.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.fit() }
            .store(in: &subscriptions)
        // The caret is looked for as soon as a recording begins, so that it is known when the pill shows.
        controller.$pill.map(\.pressedAt).removeDuplicates()
            .sink { [weak self] pressed in self?.pressed(pressed) }
            .store(in: &subscriptions)
    }

    private func pressed(_ at: Date?) {
        caret = nil
        caretFor = at
        guard let at, settings[.pillPlace] == .cursor, !Practice.isOn, !isOffscreen else { return }
        let app = NSWorkspace.shared.frontmostApplication?.processIdentifier
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = app.flatMap(CaretFinder.find)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.caretFor == at else { return }
                self.caret = found
            }
        }
    }

    private func changed(_ face: PillFace) {
        guard !face.isHidden else {
            panel.orderOut(nil)
            anchor = nil
            drag = nil
            mouse?.invalidate()
            mouse = nil
            panel.ignoresMouseEvents = true
            return
        }
        // 3.0 placed it again on every change, which could move it to another display.
        if anchor == nil || !settings.isOn(.pillStays) { anchor = choose() }
        model.growsDown = anchor?.hangs ?? false
        fit(face)
        panel.orderFrontRegardless()
        guard mouse == nil, model.options.controls else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.followMouse() } }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        mouse = timer
    }

    /// Where the pill itself is drawn, on the screen.
    var pillFrame: NSRect { PillPlacing.pill(of: pillSize, in: panel.frame, hangs: anchor?.hangs ?? false, margin: PillView.margin) }

    /// The panel takes the mouse only while it is on the pill. The words, the
    /// shadow and the room beside them belong to the app underneath: a window
    /// that takes clicks takes them on its clear parts too.
    private func followMouse() {
        // A press that began somewhere else, or on a button, ends where it began.
        guard drag == nil, NSEvent.pressedMouseButtons == 0 else { return }
        let corner = PillView.corner(settings[.pillLook], height: pillSize.height)
        let isOn = panel.isVisible && model.options.controls && PillPlacing.isOn(mouseLocation(), pillFrame, corner: corner)
        if panel.ignoresMouseEvents == isOn { panel.ignoresMouseEvents = !isOn }
        if model.isPointedAt != isOn { model.isPointedAt = isOn }
    }

    private func choose() -> PillPlacing.Anchor {
        let mouse = NSEvent.mouseLocation
        var screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let caret, let there = NSScreen.screens.first(where: { $0.frame.intersects(caret.field ?? caret.caret) }) { screen = there }
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1_440, height: 900)
        let spot = settings.isOn(.pillControls) ? settings[.pillSpots][PillPlacing.key(for: screen)] : nil
        return PillPlacing.anchor(
            in: visible, place: settings[.pillPlace], dragged: spot, caret: caret?.caret, field: caret?.field)
    }

    /// Makes the panel as large as the pill draws itself, around the anchor.
    private func fit(_ shown: PillFace? = nil) {
        let face = shown ?? model.face
        guard let anchor, !face.isHidden, drag == nil else { return }
        func measured(_ face: PillFace) -> CGSize {
            NSHostingView(
                rootView: PillView(
                    face: face, look: settings[.pillLook], size: settings[.pillSize], isPointedAt: model.isPointedAt,
                    wordsBelow: anchor.hangs)
            ).fittingSize
        }
        var alone = face
        alone.live = []
        let pill = measured(alone)
        let size = face.live.isEmpty ? pill : measured(face)
        guard size.width > 1, size.height > 1 else { return }
        pillSize = CGSize(width: pill.width - 2 * PillView.margin, height: pill.height - 2 * PillView.margin)
        var frame = PillPlacing.frame(for: size, at: anchor, margin: PillView.margin)
        if isOffscreen { frame.origin = NSPoint(x: -6_000, y: -6_000) }
        if frame != panel.frame { panel.setFrame(frame, display: true) }
    }

    private func dragged(ended: Bool) {
        guard model.options.controls else { return }
        let mouse = NSEvent.mouseLocation
        if drag == nil { drag = (mouse, panel.frame.origin) }
        guard let start = drag else { return }
        panel.setFrameOrigin(NSPoint(x: start.origin.x + mouse.x - start.mouse.x, y: start.origin.y + mouse.y - start.mouse.y))
        guard ended else { return }
        drag = nil
        let screen = panel.screen ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let spot = PillPlacing.spot(of: pillFrame, in: visible)
        var spots = settings[.pillSpots]
        spots[PillPlacing.key(for: screen)] = spot
        settings[.pillSpots] = spots
        anchor = PillPlacing.anchor(in: visible, place: settings[.pillPlace], dragged: spot, caret: nil, field: nil)
        model.growsDown = anchor?.hangs ?? false
        // Now, and not when the pill next changes.
        fit()
    }

    /// For the self test: the panel, to click into it.
    var window: NSPanel { panel }
}

/// Never key, never main: a click on it leaves the keyboard where it was.
final class PillPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Takes the first click, in a window that is not key.
final class PillHostingView: NSHostingView<PillRoot> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The pill as the panel shows it: the model's face in the chosen look.
struct PillRoot: View {
    @ObservedObject var model: PillModel
    @ObservedObject var settings: AppSettings

    var body: some View {
        PillView(
            face: model.face, look: settings[.pillLook], size: settings[.pillSize], isPointedAt: model.isPointedAt,
            wordsBelow: model.growsDown, act: model.act
        )
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { _ in model.onDrag(false) }
                .onEnded { _ in model.onDrag(true) }
        )
        // The pill's own edge is what stays in place, whatever the rest measures.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: model.growsDown ? .top : .bottom)
    }
}

/// Where the pill goes. Plain geometry, in screen points with the origin at
/// the bottom left.
enum PillPlacing {
    struct Anchor: Equatable {
        /// The middle of the pill.
        var x: CGFloat
        /// The pill's lower edge, or its upper edge when it hangs.
        var y: CGFloat
        /// It hangs from `y` and grows downward.
        var hangs = false
    }

    /// As in 3.0: the pill's lower edge this far above the Dock.
    static let fromBottom: CGFloat = 84
    static let fromTop: CGFloat = 10
    /// The gap to a text field.
    static let fromField: CGFloat = 8
    /// A field taller than this is a page, not a line to write in.
    static let tallField: CGFloat = 240
    /// Room the pill needs above a field, with words showing.
    static let room: CGFloat = 120

    static func anchor(in visible: NSRect, place: PillPlace, dragged: [Double]?, caret: NSRect?, field: NSRect?) -> Anchor {
        if let dragged, dragged.count == 3 {
            // The edge it was dropped with: the pill's height does not matter.
            return Anchor(
                x: clamp(visible.minX + dragged[0] * visible.width, visible), y: visible.minY + dragged[1] * visible.height, hangs: dragged[2] > 0)
        }
        if let dragged, dragged.count == 2 {
            let point = NSPoint(x: visible.minX + dragged[0] * visible.width, y: visible.minY + dragged[1] * visible.height)
            // In the upper half it hangs, so that its words never leave the screen.
            let hangs = point.y > visible.midY
            return Anchor(x: clamp(point.x, visible), y: hangs ? point.y + 20 : point.y - 20, hangs: hangs)
        }
        let bottom = Anchor(x: visible.midX, y: visible.minY + fromBottom)
        let top = Anchor(x: visible.midX, y: visible.maxY - fromTop, hangs: true)
        switch place {
        case .bottom: return bottom
        case .top: return top
        case .cursor:
            guard let caret, visible.intersects(field ?? caret) else { return bottom }
            if let field, field.height <= tallField {
                // A line to write in: right above it, or below when there is no room. Never on it.
                let x = clamp(caret.midX, visible)
                if field.maxY + fromField + room <= visible.maxY { return Anchor(x: x, y: field.maxY + fromField) }
                return Anchor(x: x, y: field.minY - fromField, hangs: true)
            }
            // A page: wherever the writing is not.
            return caret.midY < visible.midY ? top : bottom
        }
    }

    private static func clamp(_ x: CGFloat, _ visible: NSRect) -> CGFloat {
        min(max(x, visible.minX + 190), visible.maxX - 190)
    }

    /// The panel's frame for a pill that draws itself `size` large, shadow margin included.
    static func frame(for size: CGSize, at anchor: Anchor, margin: CGFloat) -> NSRect {
        let y = anchor.hangs ? anchor.y + margin - size.height : anchor.y - margin
        return NSRect(x: (anchor.x - size.width / 2).rounded(), y: y.rounded(), width: size.width.rounded(.up), height: size.height.rounded(.up))
    }

    /// The pill itself inside its panel, which also holds the words and the shadow.
    static func pill(of size: CGSize, in panel: NSRect, hangs: Bool, margin: CGFloat) -> NSRect {
        let y = hangs ? panel.maxY - margin - size.height : panel.minY + margin
        return NSRect(x: panel.midX - size.width / 2, y: y, width: size.width, height: size.height)
    }

    /// Whether a point is on a pill with round corners.
    static func isOn(_ point: NSPoint, _ pill: NSRect, corner: CGFloat) -> Bool {
        guard pill.width > 1, pill.height > 1 else { return false }
        let corner = min(corner, pill.width / 2, pill.height / 2)
        return CGPath(roundedRect: pill, cornerWidth: corner, cornerHeight: corner, transform: nil).contains(point)
    }

    /// Where a pill was dropped: its middle and the edge it keeps, as shares
    /// of the display, and whether it hangs. In the upper half it hangs, so
    /// that its words never leave the screen.
    static func spot(of pill: NSRect, in visible: NSRect) -> [Double] {
        let hangs = pill.midY > visible.midY
        let x = (pill.midX - visible.minX) / max(1, visible.width)
        let edge = hangs ? min(pill.maxY, visible.maxY - 4) : max(pill.minY, visible.minY + 4)
        return [Double(min(max(x, 0.05), 0.95)), Double((edge - visible.minY) / max(1, visible.height)), hangs ? 1 : 0]
    }

    /// A display's own name, the same after a restart.
    static func key(for screen: NSScreen?) -> String {
        guard let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
            let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue()
        else { return "main" }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
