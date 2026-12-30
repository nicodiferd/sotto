import AppKit
import Combine
import KeyboardShortcuts
import SwiftUI

extension KeyboardShortcuts.Name {
    static let quickNote = Self("quickNote", default: .init(.n, modifiers: [.control, .option]))
    static let draft = Self("draft", default: .init(.d, modifiers: [.control, .option]))
}

/// The quick notes and the one that is open. The list is the Store's own, so
/// a restore, a search result and this window all see the same notes. Only
/// what was typed and is not saved yet is held here.
@MainActor
final class QuickNoteBook: ObservableObject {
    let store: Store
    /// Called after a note was saved or deleted, for the backup.
    var onSaved: () -> Void = {}
    @Published private(set) var notes: [QuickNote] = []
    @Published private(set) var current: QuickNote?
    @Published var query = ""
    /// The last deleted note, for ten seconds.
    @Published private(set) var deleted: QuickNote?

    /// The open note was typed in and is not on disk like this. Nothing is written otherwise.
    private var isChanged = false
    /// The open note as the Store has it, to notice when it became another one.
    private var saved: QuickNote?
    private var saving: Task<Void, Never>?
    private var forgetting: Task<Void, Never>?
    private var following: AnyCancellable?

    init(store: Store) {
        self.store = store
        take(store.quickNotes())
        show(notes.first)
        following = store.$quickNoteList.dropFirst().sink { [weak self] in self?.take($0) }
    }

    /// The Store's list is what counts. A note being typed in stays open: when
    /// it was replaced on disk (a restore) or is gone, it goes on as a new
    /// note, so that neither version is lost.
    private func take(_ list: [QuickNote]) {
        notes = list
        guard let open = current else { return }
        let onDisk = list.first { $0.id == open.id }
        if isChanged {
            if onDisk != saved {
                current = QuickNote(id: UUID().uuidString, createdAt: open.createdAt, updatedAt: open.updatedAt, text: open.text)
                saved = nil
            }
        } else if let onDisk {
            show(onDisk)
        } else if saved != nil {
            show(list.first)
        }
    }

    private func show(_ note: QuickNote?) {
        (current, saved, isChanged) = (note, note, false)
    }

    /// Notes that hold every word of the search, newest first.
    var found: [QuickNote] { Self.search(notes, for: query) }

    static func search(_ notes: [QuickNote], for query: String) -> [QuickNote] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return notes }
        return notes.filter { note in
            let text = note.text.lowercased()
            return words.allSatisfy(text.contains)
        }
    }

    /// The text of the open note.
    var text: String {
        get { current?.text ?? "" }
        set { edit(newValue) }
    }

    /// A new note. An empty one is not kept until something is in it.
    func fresh(_ text: String = "") {
        flush()
        query = ""
        let note = QuickNote(id: UUID().uuidString, createdAt: Date(), updatedAt: Date(), text: text)
        (current, saved, isChanged) = (note, nil, !text.isEmpty)
        flush()
    }

    func open(_ note: QuickNote) {
        flush()
        show(notes.first { $0.id == note.id } ?? note)
        query = ""
    }

    private func edit(_ text: String) {
        // Typing with no note open begins one.
        var note = current ?? QuickNote(id: UUID().uuidString, createdAt: Date(), updatedAt: Date(), text: "")
        guard note.text != text else { return }
        note.text = text
        note.updatedAt = Date()
        current = note
        isChanged = true
        // Sealed a moment after the last key, and at once when the window closes.
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes what was typed to disk now. A note that was emptied is removed.
    func flush() {
        saving?.cancel()
        saving = nil
        guard isChanged, let note = current else { return }
        isChanged = false
        if note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // It stays open, empty, and is a note again once something is in it.
            let wasSaved = saved != nil
            saved = nil
            guard wasSaved else { return }
            store.deleteQuickNote(note.id)
        } else {
            let before = saved
            saved = note
            guard store.saveQuickNote(note) else {
                // Tried again with the next key, or when the window closes.
                (saved, isChanged) = (before, true)
                return
            }
        }
        onSaved()
    }

    func delete(_ note: QuickNote) {
        flush()
        let note = notes.first { $0.id == note.id } ?? note
        store.deleteQuickNote(note.id)
        if current?.id == note.id { show(notes.first) }
        onSaved()
        (deleted, store.removedNote) = (note, note)
        forgetting?.cancel()
        forgetting = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if !Task.isCancelled { self?.forgetDeleted() }
        }
    }

    private func forgetDeleted() {
        (deleted, store.removedNote) = (nil, nil)
    }

    func undoDelete() {
        // Delete Everything in the meantime means this one too.
        let note = store.removedNote
        forgetDeleted()
        guard let note else { return }
        flush()
        store.saveQuickNote(note)
        show(note)
        onSaved()
    }

    /// The note with what an assistant needs to know about it.
    static func forAI(_ note: QuickNote) -> String {
        let date = note.createdAt.formatted(date: .abbreviated, time: .shortened)
        return "A note of mine from \(date), dictated and typed:\n\n\(note.text.trimmingCharacters(in: .whitespacesAndNewlines))\n"
    }
}

/// One small floating window. It takes the keyboard, for typing, without
/// making Sotto the app in front.
@MainActor
final class QuickNoteWindow: NSObject, NSWindowDelegate {
    static let shared = QuickNoteWindow()
    private var panel: NSPanel?
    private(set) var book: QuickNoteBook?

    private func book(_ model: AppModel) -> QuickNoteBook {
        if let book { return book }
        let made = QuickNoteBook(store: model.store)
        made.onSaved = { [backups = model.backups] in backups.scheduleSoon() }
        book = made
        return made
    }

    var isOpen: Bool { panel?.isVisible ?? false }

    func toggle(_ model: AppModel) {
        if isOpen { close() } else { show(model) }
    }

    /// Opens the window on a fresh note that already holds `text`.
    func take(_ text: String, _ model: AppModel) {
        book(model).fresh(text)
        show(model)
    }

    func show(_ model: AppModel) {
        // The copy has no floating windows: they would sit on top of the owner's work.
        guard !Practice.isOn else { return }
        let book = book(model)
        if panel == nil {
            let panel = KeyPanel(
                contentRect: NSRect(x: 0, y: 0, width: 380, height: 320),
                styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
            panel.title = "Quick Note"
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.minSize = NSSize(width: 300, height: 220)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.delegate = self
            panel.contentView = NSHostingView(rootView: QuickNoteView(book: book))
            panel.setFrameAutosaveName("SottoQuickNote")
            if panel.frame.origin == .zero, let visible = NSScreen.main?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: visible.maxX - 400, y: visible.maxY - 340))
            }
            self.panel = panel
        }
        panel?.makeKeyAndOrderFront(nil)
    }

    func close() {
        book?.flush()
        panel?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) { book?.flush() }
}

struct QuickNoteView: View {
    @ObservedObject var book: QuickNoteBook
    @FocusState private var isTyping: Bool
    @State private var copied: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search notes", text: $book.query)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Search notes")
                if !book.query.isEmpty {
                    Button { book.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("Clear the search")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 30)
            .padding(.bottom, 8)
            Divider()
            if book.query.isEmpty { editor } else { results }
            Divider()
            bar
        }
        .frame(minWidth: 300, minHeight: 220)
        .onAppear { isTyping = true }
    }

    private var editor: some View {
        TextEditor(text: Binding(get: { book.text }, set: { book.text = $0 }))
            .font(.body)
            .scrollContentBackground(.hidden)
            // The editor keeps 5 of its own at the sides: its words begin at 12, under the search field's.
            .padding(.horizontal, 7)
            .padding(.vertical, 8)
            .focused($isTyping)
            .overlay(alignment: .topLeading) {
                if book.text.isEmpty {
                    Text("Type, or hold the shortcut and talk").foregroundStyle(.tertiary)
                        .padding(.horizontal, 12).padding(.vertical, 8).allowsHitTesting(false)
                }
            }
            .accessibilityLabel("Note")
    }

    @ViewBuilder private var results: some View {
        if book.found.isEmpty {
            Text("No matching notes").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(book.found) { note in
                Button { book.open(note) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(note.title).lineLimit(1)
                        Text(note.updatedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
        }
    }

    private var bar: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(book.notes.prefix(12)) { note in
                    Button(note.title.count > 40 ? String(note.title.prefix(40)) + "\u{2026}" : note.title) { book.open(note) }
                }
                if book.notes.isEmpty { Text("No notes yet") }
            } label: {
                Text(book.notes.count == 1 ? "1 note" : "\(book.notes.count) notes")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .controlSize(.small)
            Button { book.fresh() } label: { Image(systemName: "square.and.pencil") }
                .controlSize(.small)
                .help("New note")
                .accessibilityLabel("New note")
            if book.deleted != nil { Button("Undo Delete") { book.undoDelete() }.controlSize(.small).fixedSize() }
            Spacer(minLength: 0)
            Button(copied ?? "Copy") { copy(book.text, said: "Copied") }
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel(copied ?? "Copy this note")
            MoreMenu("this note") {
                Button("Copy for AI") { if let note = book.current { copy(QuickNoteBook.forAI(note), said: "Copied") } }
                Divider()
                Button("Delete", role: .destructive) { if let note = book.current { book.delete(note) } }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func copy(_ text: String, said: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        OutputService.copy(text)
        copied = said
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copied = nil
        }
    }
}

/// The result of an edit by voice before it replaces the selection: a small
/// panel that does not take the keyboard, so the selection stays selected.
@MainActor
final class VoiceEditPreview {
    static let shared = VoiceEditPreview()
    private var panel: NSPanel?

    func show(_ offer: VoiceEditOffer, controller: DictationController) {
        guard !Practice.isOn else { return }
        close()
        let panel = PillPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 200),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: VoiceEditPreviewView(offer: offer, controller: controller) { [weak self] in self?.close() })
        panel.contentView = host
        let size = host.fittingSize
        let mouse = NSEvent.mouseLocation
        let visible = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame ?? .zero
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.minY + 140, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}

struct VoiceEditPreviewView: View {
    @State var offer: VoiceEditOffer
    let controller: DictationController
    var close: () -> Void = {}
    @State private var isWorking = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\u{201C}\(offer.said)\u{201D}").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Text(offer.result).font(.body).lineLimit(12).frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                if failed { Text("No other version came out").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel", action: close)
                Button("Try Again") { retry() }.disabled(isWorking)
                Button("Accept") {
                    controller.acceptEdit(offer)
                    close()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isWorking)
            }
        }
        .padding(16)
        .frame(width: 420)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator))
    }

    private func retry() {
        isWorking = true
        failed = false
        Task {
            if let next = await controller.retryEdit(offer) { offer = next } else { failed = true }
            isWorking = false
        }
    }
}
