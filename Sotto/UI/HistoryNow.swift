import AppKit
import SwiftUI

/// Dictations that were deleted a moment ago. Each is out of sight at once
/// and gone for good when its own moment is over, or when Sotto quits. Until
/// then each can be taken back, the last one first. One for the whole app, so
/// that leaving History does not end the chance.
@MainActor
final class PendingDelete: ObservableObject {
    static let shared = PendingDelete()
    /// Oldest first.
    @Published private(set) var items: [Dictation] = []
    private var waiting: [String: (store: Store, timer: Task<Void, Never>)] = [:]
    private var quit: NSObjectProtocol?
    nonisolated static let seconds = 8.0

    init() {
        quit = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish() }
        }
    }

    deinit {
        if let quit { NotificationCenter.default.removeObserver(quit) }
    }

    var ids: Set<String> { Set(items.map(\.id)) }

    func delete(_ item: Dictation, in store: Store, after seconds: Double = PendingDelete.seconds) {
        guard waiting[item.id] == nil else { return }
        items.append(item)
        let id = item.id
        waiting[id] = (store, Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { self?.finish(id) }
        })
    }

    /// Brings back the one deleted last. Nil when there is none.
    @discardableResult func undo() -> Dictation? {
        guard let item = items.popLast() else { return nil }
        waiting.removeValue(forKey: item.id)?.timer.cancel()
        return item
    }

    private func finish(_ id: String) {
        guard let (store, timer) = waiting.removeValue(forKey: id) else { return }
        timer.cancel()
        items.removeAll { $0.id == id }
        store.delete(id)
    }

    /// All of them for good, now.
    func finish() {
        for id in items.map(\.id) { finish(id) }
    }

    /// What the bar says: which one, or how many.
    var line: String? {
        guard let last = items.last else { return nil }
        _ = last
        return items.count == 1 ? "Dictation deleted." : "\(items.count) dictations deleted."
    }
}

/// Which row of History is selected, and what a key may act on.
enum HistoryChoice {
    /// After the list changed. A new question selects its best match. Anything
    /// else (a new dictation, a correction, a delete that became final) leaves
    /// the owner's row alone while it is still listed.
    static func settle(_ selection: String?, in results: [String], newQuestion: Bool = false) -> String? {
        if !newQuestion, let selection, results.contains(selection) { return selection }
        return results.first
    }

    /// What Return, Delete and Command-C act on: the selected row, and only while it is in the list.
    static func chosen(_ selection: String?, in results: [String]) -> String? {
        selection.flatMap { results.contains($0) ? $0 : nil }
    }

    /// The row to select when this one goes: the one after it, or the last.
    static func neighbour(of id: String, in results: [String]) -> String? {
        let left = results.filter { $0 != id }
        guard let index = results.firstIndex(of: id) else { return left.first }
        return left.indices.contains(index) ? left[index] : left.last
    }

    /// Whether the keyboard is in a text. Then Command-Z and Command-C belong to that text.
    static func isTyping(_ responder: NSResponder?) -> Bool { responder is NSText }
}

/// The app that was in front before Sotto's window, so that Return in History
/// can put a dictation back where the owner was typing.
@MainActor
enum AppBefore {
    private(set) static var app: NSRunningApplication?
    private static var watch: NSObjectProtocol?

    /// At launch, so that the app is known before the window opens.
    static func start() {
        guard watch == nil, !Practice.isOn, !AppModel.isSelfTest else { return }
        note(NSWorkspace.shared.frontmostApplication)
        watch = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { note(app) }
        }
    }

    private static func note(_ candidate: NSRunningApplication?) {
        if let candidate, candidate.processIdentifier != ProcessInfo.processInfo.processIdentifier { app = candidate }
    }

    /// Brings that app to the front again. False when there is none or it did not come.
    static func goBack() async -> Bool {
        guard !Practice.isOn, OutputService.canPaste, let app, !app.isTerminated else { return false }
        app.activate()
        for _ in 0..<40 where NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return false }
        // Its window takes the keyboard a moment after the app is in front.
        try? await Task.sleep(nanoseconds: 120_000_000)
        return true
    }
}

/// Dictations of one day, under one heading.
struct HistoryDay: Identifiable {
    var id: Date
    var title: String
    var items: [Dictation]

    /// Newest day first: Today, Yesterday, then the date.
    static func group(_ items: [Dictation], now: Date = Date(), calendar: Calendar = .current) -> [HistoryDay] {
        var days: [HistoryDay] = []
        for item in items {
            let day = calendar.startOfDay(for: item.createdAt)
            if days.last?.id == day {
                days[days.count - 1].items.append(item)
            } else {
                days.append(HistoryDay(id: day, title: title(day, now: now, calendar: calendar), items: [item]))
            }
        }
        return days
    }

    static func title(_ day: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) { return "Yesterday" }
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        return day.formatted(sameYear ? .dateTime.weekday(.wide).month(.wide).day() : .dateTime.weekday(.wide).month(.wide).day().year())
    }
}

struct HistoryNow: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var controller: DictationController
    @EnvironmentObject private var navigation: DashboardNavigation
    @EnvironmentObject private var models: ModelStatus

    @State var query = ""
    @State private var selection: String?
    @State private var found = SearchResults()
    /// Only dictations made in this app, and only the ones that failed or were cancelled.
    @State private var app: String?
    @State private var onlyFailed = false
    @State private var correcting: Dictation?
    @State private var said: String?
    @ObservedObject private var pending = PendingDelete.shared
    @FocusState private var inList: Bool

    private var isSearching: Bool { !SearchQuery(query).isEmpty }
    private var hits: [String: SearchHit] {
        Dictionary(found.hits.map { ($0.itemID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// What the list shows, in its order.
    private var results: [Dictation] {
        var items: [Dictation]
        if isSearching {
            let known = Dictionary(store.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            items = found.hits.compactMap { known[$0.itemID] }
        } else {
            items = store.items
        }
        if let app { items = items.filter { $0.targetApp == app } }
        if onlyFailed { items = items.filter { $0.status == .failed } }
        let gone = pending.ids
        if !gone.isEmpty { items = items.filter { !gone.contains($0.id) } }
        return items
    }

    /// The apps there are dictations for, most used first.
    private var apps: [String] {
        var counts: [String: Int] = [:]
        for item in store.items { if let app = item.targetApp { counts[app, default: 0] += 1 } }
        return counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
    }

    /// What the keys and the detail are about: the selected row, and only while it is in the list.
    private var chosen: Dictation? {
        HistoryChoice.chosen(selection, in: results.map(\.id)).flatMap(store.item)
    }

    var body: some View {
        Group {
            if store.items.isEmpty {
                ContentUnavailableView(
                    "No dictations yet", systemImage: "waveform",
                    description: Text("Hold \(Hotkeys.dictateDescription) and talk. Dictations appear here."))
            } else {
                HSplitView {
                    list
                        .frame(minWidth: 260, idealWidth: 320, maxWidth: 420, maxHeight: .infinity)
                    detail
                        .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .navigationTitle("History")
        .searchable(text: $query, placement: .toolbar, prompt: "Search dictations")
        .searches(query, SearchFilter(source: .dictation, onePerItem: true), limit: 500, into: $found)
        .sheet(item: $correcting) { CorrectionSheet(item: $0) }
        .environment(\.deleteDictation) { delete($0) }
        // The sheet hangs on History, not on the detail, which goes away when another row is selected.
        .environment(\.correctDictation) { correcting = $0 }
        .onAppear {
            takeChoice()
            takeRequest()
            settle()
            // The keys work right away, without a click into the list first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { if correcting == nil { inList = true } }
        }
        .onChange(of: navigation.correctRequests) { _, _ in takeRequest() }
        .onChange(of: navigation.historyChoice) { _, _ in takeChoice() }
        // A new question selects its best match. The same question asked again,
        // because the history changed, leaves the owner's row alone.
        .onChange(of: found.typed) { _, _ in if isSearching { settle(newQuestion: true) } }
        .onChange(of: found.revision) { _, _ in settle() }
        .onChange(of: query) { _, _ in if !isSearching { settle() } }
        .onChange(of: app) { _, _ in settle() }
        .onChange(of: onlyFailed) { _, _ in settle() }
        .onChange(of: store.items.first?.id) { _, _ in settle() }
        .background {
            // Command-C copies the dictation wherever the keyboard is, except in a text that has its own Copy.
            Button("Copy Dictation") { copyChosen() }
                .keyboardShortcut("c", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
            // Command-Z takes a delete back while that is still possible.
            if !pending.items.isEmpty {
                Button("Undo Delete") { undo(key: true) }
                    .keyboardShortcut("z", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
    }

    /// Something is always selected when there is something: the newest, or the best match.
    private func settle(newQuestion: Bool = false) {
        let next = HistoryChoice.settle(selection, in: results.map(\.id), newQuestion: newQuestion)
        if next != selection { selection = next }
    }

    /// The dictation another page asked for is selected, with nothing filtering it away.
    /// It is asked for once: afterwards the selection is the owner's again.
    private func takeChoice() {
        guard let id = navigation.historyChoice else { return }
        navigation.historyChoice = nil
        guard store.item(id) != nil else { return }
        (query, app, onlyFailed) = ("", nil, false)
        selection = id
    }

    /// Command-E, the menu, or Fix on Home: the dictation asked for, the one selected, or the newest.
    private func takeRequest() {
        guard navigation.correctRequests != navigation.correctSeen else { return }
        navigation.correctSeen = navigation.correctRequests
        takeChoice()
        settle()
        if let item = chosen, !item.deliveredText.isEmpty { correcting = item }
    }

    // MARK: List

    private var list: some View {
        VStack(spacing: 0) {
            filters
            rows
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let line = pending.line {
                UndoBar(text: line, note: "Older backups still hold \(pending.items.count == 1 ? "it" : "them").") { undo() }
            } else if let said {
                NoteBar(text: said)
            }
        }
    }

    private var filters: some View {
        PaneBar(inList: true) {
            Picker("App", selection: $app) {
                Text("All apps").tag(String?.none)
                ForEach(apps, id: \.self) { Text($0).tag(String?.some($0)) }
            }
            .labelsHidden()
            // A long app name is cut, the button beside it never is.
            .frame(minWidth: 90, maxWidth: 160, alignment: .leading)
            .help("Only dictations made in one app")
            .accessibilityLabel("App")
            Toggle("Failed Only", isOn: $onlyFailed)
                .toggleStyle(.button)
                .fixedSize()
                .layoutPriority(1)
                .help("Only dictations that failed or were cancelled")
                .accessibilityLabel("Only failed or cancelled")
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var rows: some View {
        let (results, hits) = (results, hits)
        if results.isEmpty, isSearching, found.typed != query {
            // The answer is a moment away: no flash of "No matches".
            Color.clear
        } else if results.isEmpty {
            ContentUnavailableView(
                isSearching ? "No matches" : "Nothing here",
                systemImage: isSearching ? "magnifyingglass" : "line.3.horizontal.decrease.circle",
                description: Text(emptyReason))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: $selection) {
                if isSearching {
                    // Best first: days would tear that order apart.
                    ForEach(results) { item in HistoryRow(item: item, hit: hits[item.id]).tag(item.id) }
                } else {
                    ForEach(HistoryDay.group(results)) { day in
                        // The day's name as a row of its own: a section header draws a rule under it.
                        Text(day.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, Theme.Space.s8)
                            .listRowSeparator(.hidden)
                            .selectionDisabled()
                            .accessibilityAddTraits(.isHeader)
                        ForEach(day.items) { item in HistoryRow(item: item, timeOnly: true).tag(item.id) }
                    }
                }
            }
            .listStyle(.inset)
            .focused($inList)
            .accessibilityLabel("Dictations")
            .contextMenu(forSelectionType: String.self) { ids in
                if let item = ids.first.flatMap(store.item) { menu(item) }
            } primaryAction: { ids in
                if let item = ids.first.flatMap(store.item) { paste(item) }
            }
            .onKeyPress(.return) {
                guard let item = chosen else { return .ignored }
                paste(item)
                return .handled
            }
            .onDeleteCommand { if let item = chosen { delete(item) } }
        }
    }

    private var emptyReason: String {
        if isSearching { return "No dictation has \u{201C}\(query)\u{201D}\(app != nil || onlyFailed ? " with these filters" : "")." }
        if onlyFailed { return app.map { "No dictation in \($0) failed or was cancelled." } ?? "No dictation failed or was cancelled." }
        return app.map { "No dictations in \($0)." } ?? "No dictations."
    }

    @ViewBuilder private func menu(_ item: Dictation) -> some View {
        if !item.deliveredText.isEmpty {
            Button("Paste Where I Was") { paste(item) }
            Button("Copy") {
                OutputService.copy(item.deliveredText)
                say("Copied.")
            }
            if item.cleanText != nil {
                Button("Copy What Was Heard") {
                    OutputService.copy(item.rawText)
                    say("Copied what was heard.")
                }
            }
            Divider()
            Button("Fix\u{2026}") {
                selection = item.id
                correcting = item
            }
        }
        if !item.rawText.isEmpty, controller.canRedo(item) {
            Button("Clean Up Again") { controller.repolish(item.id) }
                .disabled((models.polish != .ready && store.terms.isEmpty) || controller.isBusy)
        }
        if item.audioFile != nil, controller.canRedo(item) {
            Button(item.rawText.isEmpty ? "Transcribe" : "Transcribe Again") { controller.retranscribe(item.id) }
                .disabled(models.speech != .ready || controller.isBusy)
        }
        Divider()
        Button("Delete", role: .destructive) { delete(item) }
    }

    // MARK: Actions

    /// Back to the app the owner came from, and then the way a dictation is
    /// delivered: not into a password field, and it says what became of it.
    private func paste(_ item: Dictation) {
        guard !item.deliveredText.isEmpty else { return }
        Task {
            guard !controller.isBusy, await AppBefore.goBack() else {
                OutputService.copy(item.deliveredText)
                return say(Practice.isOn ? "Copied. The practice copy does not paste." : "Copied. Press \u{2318}V to paste.")
            }
            let ended = await controller.pasteAgain(item)
            say(ended.message + ".")
            // The owner is looking at the other app by now.
            controller.say(ended.message, isProblem: ended.needsPaste)
        }
    }

    private func copyChosen() {
        let responder = NSApp.keyWindow?.firstResponder
        // A field or a selected text copies what is selected in it, as everywhere.
        if let responder, !(responder is NSTableView), !(responder is NSWindow), responder.responds(to: #selector(NSText.copy(_:))) {
            NSApp.sendAction(#selector(NSText.copy(_:)), to: responder, from: nil)
            return
        }
        guard let item = chosen, !item.deliveredText.isEmpty else { return }
        OutputService.copy(item.deliveredText)
        say("Copied.")
    }

    /// Out of sight now, gone for good in a moment. The next one is selected.
    private func delete(_ item: Dictation) {
        let next = HistoryChoice.neighbour(of: item.id, in: results.map(\.id))
        pending.delete(item, in: store)
        if selection == item.id { selection = next }
        said = nil
    }

    /// The one deleted last comes back. While something is being typed, Command-Z belongs to that text.
    private func undo(key: Bool = false) {
        if key, let text = NSApp.keyWindow?.firstResponder, HistoryChoice.isTyping(text) {
            text.undoManager?.undo()
            return
        }
        if let item = pending.undo() { selection = item.id }
    }

    /// A word about what just happened, for a moment, also for VoiceOver.
    private func say(_ text: String) {
        said = text
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if said == text { said = nil }
        }
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if let item = chosen {
            let id = item.id
            FoundDetail(
                source: .dictation, itemID: item.id, hit: isSearching ? hits[id] : nil, text: query,
                filter: SearchFilter(source: .dictation)
            ) { selection = nil }
            .id(item.id)
        } else {
            Color.clear
        }
    }
}

/// "Dictation deleted. Undo", at the foot of a list.
struct UndoBar: View {
    let text: String
    var note: String?
    let undo: () -> Void

    var body: some View {
        HStack(spacing: Theme.Space.s8) {
            VStack(alignment: .leading, spacing: Theme.Space.s2) {
                Text(text).font(.callout).lineLimit(2)
                if let note { Text(note).font(.caption).foregroundStyle(Theme.quiet).lineLimit(2) }
            }
            Spacer(minLength: Theme.Space.s12)
            Button("Undo", action: undo)
                .controlSize(.small)
                .help("Bring it back (\u{2318}Z)")
        }
        .padding(.horizontal, Theme.Space.s16)
        .padding(.vertical, Theme.Space.s8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

private struct NoteBar: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.Space.s16)
            .padding(.vertical, Theme.Space.s8)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
            .accessibilityHidden(true)
    }
}
