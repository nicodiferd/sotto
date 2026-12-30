import AppKit
import KeyboardShortcuts
import SwiftUI

extension KeyboardShortcuts.Name {
    static let fixLast = Self("fixLast", default: .init(.e, modifiers: [.control, .option]))
}

/// A small floating window with the last dictation in it, to fix a word
/// without opening History: shortcut, edit, Return. Changed words are offered
/// as lessons in the same window.
@MainActor
final class FixLast {
    static let shared = FixLast()
    private var panel: NSPanel?

    /// After a text that is still on its way: it would land in here, and it is the one to fix.
    func open(_ model: AppModel) {
        model.controller.whenFree { [weak self] in self?.show(model) }
    }

    private func show(_ model: AppModel) {
        // The copy has no floating windows: they would sit on top of the owner's work.
        guard !Practice.isOn, let item = model.controller.lastDelivered else {
            if !Practice.isOn { model.controller.say("Nothing to fix yet", isProblem: true) }
            return
        }
        close()
        let panel = KeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 180),
            styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = "Fix Last Dictation"
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(
            rootView: FixLastView(item: item, store: model.store, controller: model.controller) { [weak self] in self?.close() })
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: visible.midX - 230, y: visible.minY + 140))
        }
        // Key without making Sotto the active app: the app that was typed in stays in front.
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
    }

    func close() {
        panel?.close()
        panel = nil
    }
}

/// A panel that takes the keyboard, for typing, without activating the app.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
}

struct FixLastView: View {
    let item: Dictation
    let store: Store
    let controller: DictationController
    var close: () -> Void = {}

    @State private var text: String
    @State private var lessons: [Corrections.Change]?
    @State private var chosen = Set<String>()
    /// What was saved, to be put in place of the old text once this window is gone.
    @State private var fixed: String?
    @FocusState private var isTyping: Bool

    init(item: Dictation, store: Store, controller: DictationController, lessons: [Corrections.Change]? = nil, close: @escaping () -> Void = {}) {
        self.item = item
        self.store = store
        self.controller = controller
        self.close = close
        _text = State(initialValue: item.deliveredText)
        _lessons = State(initialValue: lessons)
        _chosen = State(initialValue: Set((lessons ?? []).filter { !English.isEveryday($0.heard) }.map(\.id)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let lessons { teach(lessons) } else { edit }
        }
        .padding(.horizontal, 16)
        .padding(.top, 30)
        .padding(.bottom, 16)
        .frame(width: 460)
    }

    private var edit: some View {
        Group {
            TextField("The last dictation", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.body)
                .lineLimit(2...8)
                .focused($isTyping)
                .onSubmit(save)
                .padding(8)
                .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator))
                .help("Option-Return adds a line")
                .accessibilityLabel("The last dictation")
            HStack {
                Text("Return saves").font(.caption).foregroundStyle(Theme.quiet)
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear { isTyping = true }
    }

    /// One lesson is a question with two answers. Several are a list to tick.
    @ViewBuilder private func teach(_ lessons: [Corrections.Change]) -> some View {
        if lessons.count == 1, let lesson = lessons.first {
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.rule(lesson) + "?").font(.headline).fixedSize(horizontal: false, vertical: true)
                if let warning = LessonAsk.warning(lesson) { WarningLabel(warning).font(.caption) }
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Not Now") { finish() }.keyboardShortcut(.cancelAction)
                // Return never teaches an ordinary word: that takes a click.
                Button("Always") { remember(lessons, all: true) }.keyboardShortcut(LessonAsk.returnTeaches(lesson) ? .defaultAction : nil)
            }
        } else {
            Text("Remember these?").font(.headline)
            ForEach(lessons) { lesson in
                Toggle(isOn: Binding(
                    get: { chosen.contains(lesson.id) },
                    set: { if $0 { chosen.insert(lesson.id) } else { chosen.remove(lesson.id) } })
                ) {
                    Text(Self.rule(lesson))
                    if English.isEveryday(lesson.heard) { Text(Self.everyTime).font(.caption).foregroundStyle(Theme.quiet) }
                }
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Not Now") { finish() }.keyboardShortcut(.cancelAction)
                // With nothing ticked it remembers nothing, like Not Now: never a button that cannot be pressed.
                Button("Remember") { remember(lessons) }.keyboardShortcut(.defaultAction)
            }
        }
    }

    /// The words of a lesson, the same here and in History.
    static func rule(_ lesson: Corrections.Change) -> String {
        "Always write \u{201C}\(lesson.wanted)\u{201D} for \u{201C}\(lesson.heard)\u{201D}"
    }
    static let everyTime = "Replaces it every time you say it."

    private func save() {
        let fixed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let before = item.deliveredText
        guard !fixed.isEmpty, fixed != before else { return close() }
        controller.saveEdit(item.id, text: fixed)
        self.fixed = fixed
        let found = Corrections.changes(from: before, to: fixed, isEveryday: English.isEverydayWord)
        guard !found.isEmpty else { return finish() }
        // An ordinary word is left unticked: rewriting it everywhere is rarely wanted.
        chosen = Set(found.filter { !English.isEveryday($0.heard) }.map(\.id))
        lessons = found
        // Asked, and not answered yet: closing the window is no yes.
        store.answerCorrection(item.id, isAlways: false)
    }

    private func remember(_ lessons: [Corrections.Change], all: Bool = false) {
        let picked = all ? lessons : lessons.filter { chosen.contains($0.id) }
        guard !picked.isEmpty else { return finish() }
        store.saveTerms(Corrections.terms(for: picked, existing: store.terms, isEveryday: English.isEverydayWord))
        if picked.count == lessons.count { store.answerCorrection(item.id, isAlways: true) }
        finish(learned: picked.map(\.wanted))
    }

    /// Closes the window and then puts the fixed text where the old one was
    /// pasted. Only then: while this window is open it has the keyboard.
    private func finish(learned: [String] = []) {
        close()
        guard let fixed else { return }
        let (controller, item) = (controller, item)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            controller.say(await controller.putFixed(fixed, for: item.id))
            guard let first = learned.first else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            controller.say(learned.count == 1 ? PillWords.learned(first) : "Learned \(learned.count) words")
        }
    }
}
