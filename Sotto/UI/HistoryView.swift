import SwiftUI

/// History as it is with the switch on (`HistoryNow.swift`), or as 3.0 had it.
struct HistoryView: View {
    @EnvironmentObject private var settings: AppSettings
    /// What to search for on opening.
    var query = ""

    var body: some View {
        if settings.isOn(.fastHistory) { HistoryNow(query: query) } else { HistoryClassic(query: query) }
    }
}

/// History as in 3.0.
struct HistoryClassic: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var controller: DictationController

    @State var query = ""
    @State private var selection: String?
    @State private var found = SearchResults()

    private var isSearching: Bool { !SearchQuery(query).isEmpty }
    /// The matching line of each dictation found, by dictation.
    private var hits: [String: SearchHit] {
        Dictionary(found.hits.map { ($0.itemID, $0) }, uniquingKeysWith: { first, _ in first })
    }
    private var results: [Dictation] {
        guard isSearching else { return store.items }
        let items = Dictionary(store.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return found.hits.compactMap { items[$0.itemID] }
    }

    var body: some View {
        HSplitView {
            list
                .frame(minWidth: 260, idealWidth: 320, maxWidth: 420, maxHeight: .infinity)
            detail
                .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("History")
        .searchable(text: $query, placement: .toolbar, prompt: "Search your dictations")
        .searches(query, SearchFilter(source: .dictation, onePerItem: true), limit: 500, into: $found)
    }

    private var list: some View {
        let (results, hits) = (results, hits)
        return Group {
            if results.isEmpty, isSearching, found.typed != query {
                // The answer is a moment away: no flash of "No matches".
                Color.clear
            } else if results.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "No dictations yet" : "No matches",
                    systemImage: query.isEmpty ? "waveform" : "magnifyingglass",
                    description: Text(
                        query.isEmpty
                            ? "Press \(Hotkeys.dictateDescription) and speak. Everything you dictate is kept here."
                            : "Nothing in your history matches \u{201C}\(query)\u{201D}."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(results, selection: $selection) { item in
                    HistoryRow(item: item, hit: isSearching ? hits[item.id] : nil).tag(item.id)
                }
                .listStyle(.inset)
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let id = selection, let item = store.item(id) {
            FoundDetail(
                source: .dictation, itemID: item.id, hit: isSearching ? hits[id] : nil, text: query,
                filter: SearchFilter(source: .dictation)
            ) { selection = nil }
            .id(item.id)
        } else {
            ContentUnavailableView(
                "Select a dictation",
                systemImage: "text.quote",
                description: Text("The corrected text and what you originally said are kept separately."))
        }
    }
}

struct HistoryRow: View {
    let item: Dictation
    /// The part that matches a search, shown instead of the beginning.
    var hit: SearchHit?
    /// Under a day heading: the day is not said again.
    var timeOnly = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s2) {
            Text(hit.map(\.highlighted) ?? AttributedString(preview))
                .lineLimit(hit == nil ? 2 : 3)
                .foregroundStyle(item.status == .done ? .primary : .secondary)
            HStack(spacing: Theme.Space.s8) {
                Text(item.createdAt, format: timeOnly ? .dateTime.hour().minute() : .dateTime.month(.abbreviated).day().hour().minute())
                    .monospacedDigit()
                if let app = item.targetApp { Text(hit?.highlightedTitle ?? AttributedString(app)).lineLimit(1) }
                Spacer()
                if let remark = hit?.remark { Badge(text: remark, color: .secondary) }
                if item.sentText != nil { Badge(text: "Corrected", color: .secondary) }
                if item.recovered { Badge(text: "Recovered", color: .secondary) }
                if item.status == .failed { Badge(text: item.error == "Cancelled" ? "Cancelled" : "Failed", color: .secondary) }
                if !item.status.isFinished { Badge(text: "In progress", color: .secondary) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, Theme.Space.s4)
    }

    private var preview: String {
        if item.unreadable { return "Cannot be read with the current key" }
        let text = item.deliveredText
        if !text.isEmpty { return text }
        return item.error ?? "No text yet"
    }
}

struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption)
            .padding(.horizontal, Theme.Space.s4)
            .padding(.vertical, Theme.Space.s2)
            .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous))
            // The words keep to a colour that can be read on the tint.
            .foregroundStyle(color == Theme.accent ? Theme.accentText : color == Theme.recording ? Theme.recordingText : color)
    }
}

/// What Delete does where it can be undone. Without it, the detail asks first.
private struct DeleteDictationKey: EnvironmentKey {
    static let defaultValue: ((Dictation) -> Void)? = nil
}

/// Who shows the correction sheet. A list does, so that the sheet stays when another row gets selected.
private struct CorrectDictationKey: EnvironmentKey {
    static let defaultValue: ((Dictation) -> Void)? = nil
}

extension EnvironmentValues {
    var deleteDictation: ((Dictation) -> Void)? {
        get { self[DeleteDictationKey.self] }
        set { self[DeleteDictationKey.self] = newValue }
    }

    var correctDictation: ((Dictation) -> Void)? {
        get { self[CorrectDictationKey.self] }
        set { self[CorrectDictationKey.self] = newValue }
    }
}

/// Which texts of a dictation are shown, and what is said about each.
enum ThreeTexts {
    /// Heard is also what was delivered: nothing was changed on the way, and nothing since.
    static func heardWasDelivered(_ item: Dictation) -> Bool { item.cleanText == nil && item.sentText == nil }
    /// Somebody changed something: cleanup, or the owner.
    static func hasChanges(_ item: Dictation) -> Bool { item.cleanText != nil || item.sentText != nil }
    /// What Sotto delivered, when that is not what was heard.
    static func delivered(_ item: Dictation) -> String? {
        let text = item.sentText ?? item.cleanText
        return text == item.rawText ? nil : text
    }

    /// Under Heard: only that nothing was changed on the way, when that is so.
    static func heardCaption(_ item: Dictation) -> String? {
        heardWasDelivered(item) ? "Delivered as heard" : nil
    }

    /// Beside What changed, closed or open: "2 places kept as you said them".
    static func keptLine(_ places: [KeptPlace]) -> String? {
        let count = places.filter { $0.offered != nil }.count
        return count == 0 ? nil : "\(counted(count, "place")) kept as you said \(count == 1 ? "it" : "them")"
    }

    /// "1 part not cleaned up": the model failed on a piece of a longer one.
    static func failedCaption(_ parts: Int?) -> String? {
        guard let parts, parts > 0 else { return nil }
        return "\(counted(parts, "part")) not cleaned up"
    }

    /// "Heard to delivered: 5 words".
    static func changeLine(_ title: String, from old: String, to new: String) -> String {
        let count = WordDiff.changed(from: old, to: new)
        return "\(title): \(count == 0 ? "nothing changed" : counted(count, "word"))"
    }
}

struct DictationDetail: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var controller: DictationController
    @EnvironmentObject private var models: ModelStatus
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.deleteDictation) private var deleteWithUndo
    @Environment(\.correctDictation) private var correct

    let item: Dictation
    var match: MatchFocus?
    /// Opens on what changed (pictures).
    var opensChanges = false
    let onDelete: () -> Void
    @State private var confirmDelete = false
    @State private var editing = false
    @State private var showsChanges = false
    @State private var showsTimes = false
    @State private var another: Another?
    @StateObject private var player = RecordingPlayer()

    /// The same dictation cleaned up in the other style, to look at before anything is replaced.
    struct Another: Identifiable {
        let id = UUID()
        var style: AppSettings.CleanupStyle
        var text: String?
        var problem: String?
    }

    var body: some View {
        MatchScroll(match: match) {
            VStack(alignment: .leading, spacing: Theme.Space.s20) {
                meta
                if let error = item.error, item.status == .failed {
                    WarningLabel(error)
                }
                texts
                if settings.isOn(.threeTexts), ThreeTexts.hasChanges(item) || !places.isEmpty { changes }
                actions
            }
            .padding(Theme.Space.s20)
            .frame(maxWidth: Theme.pageWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $editing) { CorrectionSheet(item: item) }
        .sheet(item: $another) { CompareSheet(item: item, another: $0) }
        // What the owner changed is the first thing to look at in a corrected one.
        .onAppear { if item.sentText != nil || opensChanges { showsChanges = true } }
        .onDisappear { player.stop() }
        .confirmationDialog("Delete this dictation?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                store.delete(item.id)
                onDelete()
            }
        } message: {
            Text("Removed from this Mac. \(AppModel.shared.backups.staysInBackups("it", since: item.createdAt))")
        }
    }

    private var meta: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s4) {
            Text(item.createdAt, format: .dateTime.weekday(.wide).month(.wide).day().hour().minute())
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: Theme.Space.s4) {
                Text(metaLine)
                    .font(.callout)
                    .foregroundStyle(Theme.quiet)
                if let ms = store.runs[item.id]?.ms, !ms.isEmpty, settings.isOn(.fastHistory) {
                    Button("How long each step took", systemImage: "info.circle") { showsTimes = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("How long each step took")
                        .popover(isPresented: $showsTimes, arrowEdge: .bottom) { StepTimes(ms: ms) }
                }
            }
        }
    }

    /// "Mail, 8 words, 4 sec, recording kept".
    private var metaLine: String { Self.metaLine(item) }

    static func metaLine(_ item: Dictation) -> String {
        // A dictation without a text has no words to count.
        var parts = item.wordCount > 0 ? [counted(item.wordCount, "word")] : []
        if let app = item.targetApp { parts.insert(app, at: 0) }
        if item.duration >= 1 { parts.append(formatLength(item.duration)) }
        if item.audioFile != nil { parts.append("recording kept") }
        if item.recovered { parts.append("recovered") }
        return parts.joined(separator: ", ")
    }

    /// The newest text first: corrected, delivered, heard.
    /// An edit by voice or a draft: what was said is not the text.
    private var isInstruction: Bool { store.runs[item.id]?.isCarriedOut == true }

    /// One text of a dictation, as its card shows it.
    struct Shown: Identifiable {
        var id: String
        var title: String
        var caption: String?
        var text: String
        /// What the index calls this text.
        var line: String
        var marks = true
        var sure: [Int]?
        var isOffer = false
    }

    /// The cards, top to bottom. The first one has the word Copy, the others the icon.
    private var shown: [Shown] {
        var all: [Shown] = []
        let failed = ThreeTexts.failedCaption(store.runs[item.id]?.cleanupFailed)
        let delivered = [item.pasted ? "Pasted" : "Copied", failed].compactMap { $0 }.joined(separator: ", ")
        if let offer = controller.offers[item.id], item.sentText != nil, offer != item.deliveredText {
            // A machine never writes over what the owner corrected. Its text waits here for a yes.
            all.append(Shown(id: "offer", title: "New cleanup", caption: "Your correction is kept.", text: offer, line: "offer", marks: false, isOffer: true))
        }
        if let sent = item.sentText {
            all.append(Shown(id: "corrected", title: "Corrected", caption: "By you", text: item.deliveredText, line: "text"))
            if sent != item.rawText {
                all.append(Shown(id: "delivered", title: "Delivered", caption: delivered, text: sent, line: "sent", marks: false))
            }
        } else if let clean = item.cleanText {
            all.append(Shown(id: "delivered", title: "Delivered", caption: delivered, text: clean, line: "text"))
        }
        if let replaced = item.replacedText {
            all.append(Shown(id: "replaced", title: "Replaced", caption: "The text you selected", text: replaced, line: "replaced"))
        }
        if !item.rawText.isEmpty {
            all.append(Shown(
                id: "heard", title: isInstruction ? "Said" : "Heard", caption: isInstruction ? nil : ThreeTexts.heardCaption(item).map { [$0, failed].compactMap { $0 }.joined(separator: ", ") },
                text: item.rawText, line: item.cleanText == nil ? "text" : "original",
                sure: settings.isOn(.unsureWords) ? store.runs[item.id]?.sure : nil))
        }
        return all
    }

    @ViewBuilder private var texts: some View {
        let shown = shown
        ForEach(shown) { one in
            TextBlock(
                title: one.title, caption: one.caption, text: one.text, line: one.line, match: one.marks ? match : nil, sure: one.sure,
                isFirst: one.id == shown.first?.id
            ) {
                if one.isOffer {
                    HStack(spacing: Theme.Space.s8) {
                        Spacer(minLength: 0)
                        Button("Use This") { controller.useOffer(item.id) }
                            .help("Replaces your correction with this text")
                        Button("Keep Mine") { controller.offers[item.id] = nil }
                    }
                }
            }
        }
    }

    /// Where cleanup was not followed. Only what is still in the text, and nothing once the owner corrected it.
    private var places: [KeptPlace] {
        isInstruction ? [] : store.placesShown(item)
    }

    /// Word by word: what cleanup did, and what the owner did after it.
    private var changes: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s8) {
            FoldRow("What changed", detail: ThreeTexts.keptLine(places), isOpen: $showsChanges)
            if showsChanges {
                VStack(alignment: .leading, spacing: Theme.Space.s12) {
                    let delivered = item.sentText ?? item.deliveredText
                    if isInstruction, let replaced = item.replacedText {
                        ChangeBlock(title: "Replaced to delivered", old: replaced, new: delivered)
                    } else if delivered != item.rawText {
                        ChangeBlock(title: "Heard to delivered", old: item.rawText, new: delivered)
                    }
                    ForEach(Array(places.enumerated()), id: \.offset) { _, place in
                        KeptBlock(place: place) { controller.useCleaned(place, of: item.id) }
                    }
                    if let sent = item.sentText {
                        ChangeBlock(title: "Delivered to corrected", old: sent, new: item.deliveredText)
                    }
                }
                // On the text edge of the cards above.
                .padding(.horizontal, Theme.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// The buttons of a dictation, in the order of the row. What is not in the row is in More.
    enum Act: String {
        case transcribe, fix, cleanAgain, play, tryOther, faster, transcribeAgain, delete

        /// What the row shows and what More holds. A dictation without a text (failed, cancelled, kept after a
        /// restore) begins with Transcribe: its recording is the only way back to the words. A kept recording
        /// has Play in the row, where Stop is seen while it runs.
        static func plan(hasText: Bool, hasHeard: Bool, hasRecording: Bool, canRedo: Bool, canPlay: Bool, canTryOther: Bool) -> (row: [Act], more: [Act]) {
            var row: [Act] = [], more: [Act] = []
            let canHearAgain = hasRecording && canRedo
            if !hasHeard, canHearAgain { row.append(.transcribe) }
            if hasText { row.append(.fix) }
            if hasHeard, canRedo { row.append(.cleanAgain) }
            if hasRecording, canPlay { row.append(.play) }
            if hasHeard, canRedo, canTryOther { more.append(.tryOther) }
            if hasRecording, canPlay { more.append(.faster) }
            if hasHeard, canHearAgain { more.append(.transcribeAgain) }
            more.append(.delete)
            return (row, more)
        }
    }

    private var plan: (row: [Act], more: [Act]) {
        Act.plan(
            hasText: !item.deliveredText.isEmpty, hasHeard: !item.rawText.isEmpty, hasRecording: item.audioFile != nil,
            canRedo: controller.canRedo(item), canPlay: settings.isOn(.playAudio),
            canTryOther: settings.isOn(.compareCleanup) && settings.cleanupEnabled && models.polish == .ready)
    }

    /// One row at every width: what changes the text and the recording, then More.
    private var actions: some View {
        let plan = plan
        return HStack(spacing: Theme.Space.s8) {
            ForEach(plan.row, id: \.self) { button($0) }
            Spacer(minLength: Theme.Space.s12)
            MoreMenu("this dictation") {
                ForEach(plan.more.filter { $0 != .delete }, id: \.self) { button($0) }
                if plan.more.count > 1 { Divider() }
                button(.delete)
            }
            .foregroundStyle(.secondary)
            .tint(.secondary)
        }
    }

    @ViewBuilder private func button(_ act: Act) -> some View {
        switch act {
        case .transcribe:
            Button("Transcribe") { controller.retranscribe(item.id) }
                .buttonStyle(.borderedProminent)
                .disabled(models.speech != .ready || controller.isBusy)
                .help("Writes down the kept recording")
        case .fix:
            Button("Fix\u{2026}") { if let correct { correct(item) } else { editing = true } }
                .help("Fix words and teach them to Sotto (\u{2318}E)")
        case .cleanAgain:
            Button("Clean Up Again") { controller.repolish(item.id) }
                .disabled((models.polish != .ready && store.terms.isEmpty) || controller.isBusy)
                .help(item.sentText == nil ? "Uses the Directory and cleanup again" : "Cleans up again and shows it beside your correction")
        case .play:
            Button(player.playing == item.id ? "Stop" : "Play") { player.toggle(item, vault: model.vault) }
                .help("Plays the kept recording")
        case .tryOther:
            let other: AppSettings.CleanupStyle = settings.cleanupStyle == .tidy ? .rewrite : .tidy
            Button("Try \(other.title)\u{2026}") { another = Another(style: other) }
                .disabled(controller.isBusy)
        case .faster:
            Toggle("Play at 1.5\u{00D7}", isOn: $player.fast)
        case .transcribeAgain:
            Button("Transcribe Again") { controller.retranscribe(item.id) }
                .disabled(models.speech != .ready || controller.isBusy)
        case .delete:
            Button("Delete", role: .destructive) {
                if let deleteWithUndo { deleteWithUndo(item) } else { confirmDelete = true }
            }
        }
    }
}

/// Two texts as one: words taken out are struck through, words put in are underlined.
struct ChangeBlock: View {
    let title: String
    let old: String
    let new: String

    static func marked(from old: String, to new: String) -> AttributedString {
        var text = AttributedString()
        for part in WordDiff.parts(from: old, to: new) {
            var word: AttributedString
            switch part {
            case .same(let same): word = AttributedString(same)
            case .gone(let gone):
                word = AttributedString(gone)
                word.strikethroughStyle = .single
                word.foregroundColor = Theme.recordingText
            case .new(let new):
                word = AttributedString(new)
                word.underlineStyle = .single
                word.foregroundColor = Theme.success
            }
            text += word + AttributedString(" ")
        }
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s4) {
            Text(ThreeTexts.changeLine(title, from: old, to: new))
                .font(.callout)
                .foregroundStyle(Theme.quiet)
            ChangeText(old: old, new: new)
        }
    }
}

/// The marked text alone.
struct ChangeText: View {
    let old: String
    let new: String

    var body: some View {
        Text(ChangeBlock.marked(from: old, to: new))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(spoken)
    }

    /// VoiceOver cannot hear a strikethrough.
    private var spoken: String {
        WordDiff.parts(from: old, to: new).map { part in
            switch part {
            case .same(let word): return word
            case .gone(let word): return "removed \(word),"
            case .new(let word): return "added \(word),"
            }
        }
        .joined(separator: " ")
    }
}

/// A place that was kept as said: why, and what cleanup had made of it.
struct KeptBlock: View {
    let place: KeptPlace
    var take: () -> Void = {}

    /// What cleanup had, with a line under each word that is not in the text.
    static func underlined(_ offered: String, against kept: String) -> AttributedString {
        var text = AttributedString()
        for part in WordDiff.parts(from: kept, to: offered) {
            switch part {
            case .same(let word): text += AttributedString(word + " ")
            case .new(let word):
                var word = AttributedString(word)
                word.underlineStyle = .single
                text += word + AttributedString(" ")
            case .gone: continue
            }
        }
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s4) {
            Text(place.offered == nil ? place.why : "Kept as you said it. \(place.why)")
                .font(.callout)
                .foregroundStyle(Theme.quiet)
                .fixedSize(horizontal: false, vertical: true)
            if let offered = place.offered {
                // Nothing in red or struck out: that means something is gone, and here nothing is.
                Text(AttributedString("Cleanup had: ") + Self.underlined(offered, against: place.kept))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Cleanup had: \(offered)")
                Button("Use the cleaned one", action: take)
                    .buttonStyle(.wordLink)
                    .help("Changes the text here in History")
            } else {
                Text(place.kept).lineLimit(3).textSelection(.enabled)
            }
        }
    }
}

/// Milliseconds per step of one dictation.
private struct StepTimes: View {
    let ms: [String: Int]

    private static let names: [(key: String, title: String)] = [
        ("first", "Opening the microphone"), ("tail", "Waiting for the last word"), ("queue", "Waiting for the previous one"), ("hear", "Speech to text"), ("spokenForms", "Symbols and numbers"),
        ("directory", "Directory"), ("cleanup", "Cleanup"), ("fit", "Fitting"), ("deliver", "Pasting"), ("total", "Total"),
    ]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: Theme.Space.s16, verticalSpacing: Theme.Space.s4) {
            ForEach(Self.names.filter { ms[$0.key] != nil }, id: \.key) { name in
                GridRow {
                    Text(name.title).fontWeight(name.key == "total" ? .semibold : .regular)
                    Text(Quality.seconds(ms[name.key] ?? 0)).monospacedDigit().gridColumnAlignment(.trailing)
                }
            }
        }
        .font(.callout)
        .padding(Theme.Space.s12)
    }
}

/// The text as it is and the same dictation cleaned up the other way, side by side.
private struct CompareSheet: View {
    @EnvironmentObject private var controller: DictationController
    @Environment(\.dismiss) private var dismiss
    let item: Dictation
    @State var another: DictationDetail.Another

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            Text("Clean up as \(another.style.title)?").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: Theme.Space.s12) {
                side("Now", item.deliveredText)
                Divider()
                if let text = another.text {
                    side(another.style.title, text, against: item.deliveredText)
                } else if let problem = another.problem {
                    WarningLabel(problem).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(spacing: Theme.Space.s8) {
                        ProgressView().controlSize(.small)
                        Text("Cleaning up").foregroundStyle(Theme.quiet)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(minHeight: 160, alignment: .top)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Replace") {
                    if let text = another.text { controller.replaceCleaned(item.id, with: text) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(another.text == nil || another.text == item.deliveredText)
            }
        }
        .padding(20)
        .frame(width: 680)
        .task {
            switch await controller.cleanAnother(item.id, style: another.style) {
            case .success(let text): another.text = text
            case .failure(let refusal): another.problem = "Nothing to show: \(Outcomes.reason(refusal).lowercased())."
            }
        }
    }

    private func side(_ title: String, _ text: String, against other: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s8) {
            Text(title).font(.headline)
            ScrollView {
                Text(other.map { ChangeBlock.marked(from: $0, to: text) } ?? AttributedString(text))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 280)
            if let other, other == text {
                Text("Same as now.").font(.callout).foregroundStyle(Theme.quiet)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A word the speech model was not sure of.
struct UnsureWord: Identifiable, Equatable {
    var id: Int
    var word: String
    /// 0 to 100.
    var sure: Int

    /// Below this, a word gets its dotted line.
    static let limit = 50

    /// The doubtful words of a text, when there is a number for every word.
    static func find(in text: String, sure: [Int]?) -> [UnsureWord] {
        let words = WordDiff.words(text)
        guard let sure, sure.count == words.count else { return [] }
        return words.indices.filter { sure[$0] < limit }.map { UnsureWord(id: $0, word: words[$0], sure: sure[$0]) }
    }

    /// The text with a dotted line under each of them, as links that say which word was clicked.
    static func marked(_ text: String, _ unsure: [UnsureWord]) -> AttributedString {
        var marked = AttributedString(text)
        let numbers = Set(unsure.map(\.id))
        var index = 0
        var position = text.startIndex
        while position < text.endIndex {
            guard !text[position].isWhitespace else {
                position = text.index(after: position)
                continue
            }
            let end = text[position...].firstIndex(where: \.isWhitespace) ?? text.endIndex
            if numbers.contains(index), let range = Range(position..<end, in: marked) {
                marked[range].link = URL(string: "sotto-word:\(index)")
                marked[range].foregroundColor = .primary
                marked[range].underlineStyle = Text.LineStyle(pattern: .dot, color: Theme.warning)
            }
            index += 1
            position = end
        }
        return marked
    }

    /// The Directory word that sounds most like it, when one is close.
    static func suggestion(for word: String, in terms: [VocabularyTerm]) -> VocabularyTerm? {
        let key = VocabularyText.key(word)
        guard key.count >= 3 else { return nil }
        var best: (term: VocabularyTerm, score: Double)?
        for term in terms where term.enabled {
            let keys = ([term.text] + term.aliases).map(VocabularyText.key)
            // Written the Directory's way already, or known as a misheard form: nothing to suggest.
            guard !keys.contains(key) else { return nil }
            let score = keys.map { VocabularyText.similarity(key, $0) }.max() ?? 0
            if score >= 0.6, score > best?.score ?? 0 { best = (term, score) }
        }
        return best?.term
    }
}

private struct TextBlock<Foot: View>: View {
    @EnvironmentObject private var store: Store
    let title: String
    var caption: String?
    let text: String
    /// What the index calls this text.
    let line: String
    var match: MatchFocus?
    /// How sure the speech model was of each word, when the text is what it heard.
    var sure: [Int]?
    /// The first card of the pane says Copy in a word, the others with the icon.
    var isFirst = true
    /// Buttons that belong to this text, under it.
    @ViewBuilder var foot: Foot
    @State private var asked: UnsureWord?

    var body: some View {
        // While a search marks its matches, they come first.
        let unsure = match == nil ? UnsureWord.find(in: text, sure: sure) : []
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s12) {
                BlockTitle(title, caption: unsure.isEmpty ? caption : "Dotted: unsure of this word") {
                    CopyButton(what: "\(title.lowercased()) text", showsWord: isFirst) { text }
                        .foregroundStyle(isFirst ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                }
                Text(match?.highlighted(text, line: line) ?? UnsureWord.marked(text, unsure))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .matchAnchors(match?.anchors(in: text, line: line) ?? [])
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.openURL, OpenURLAction { url in
                        guard url.scheme == "sotto-word", let number = Int(url.absoluteString.dropFirst("sotto-word:".count)) else { return .systemAction }
                        asked = unsure.first { $0.id == number }
                        return .handled
                    })
                    .popover(item: $asked, arrowEdge: .bottom) { word in UnsureWordHelp(word: word) }
                    .accessibilityHint(unsure.isEmpty ? "" : "Unsure of: \(unsure.map(\.word).joined(separator: ", "))")
                foot
            }
        }
    }
}

/// What can be done about a doubtful word: teach the Directory's spelling, or nothing.
private struct UnsureWordHelp: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    let word: UnsureWord
    @State private var taught = false

    private var plain: String { word.word.trimmingCharacters(in: .punctuationCharacters) }

    var body: some View {
        let suggestion = UnsureWord.suggestion(for: plain, in: store.terms)
        VStack(alignment: .leading, spacing: Theme.Space.s8) {
            Text("\u{201C}\(plain)\u{201D} may be wrong").font(.headline)
            if taught, let suggestion {
                Text("Sotto writes \(suggestion.text) from now on. Clean Up Again fixes it here.").foregroundStyle(Theme.quiet)
            } else if let suggestion {
                Text("The Directory has \u{201C}\(suggestion.text)\u{201D}, which sounds like it.").foregroundStyle(Theme.quiet)
                Button("Write \(suggestion.text)") {
                    store.saveTerms(Corrections.terms(
                        for: [Corrections.Change(heard: plain, wanted: suggestion.text)], existing: store.terms, isEveryday: English.isEverydayWord))
                    taught = true
                }
                .help("From now on, for \u{201C}\(plain)\u{201D}")
                if English.isEveryday(plain) {
                    Text("Replaces it every time you say it.").font(.caption).foregroundStyle(Theme.quiet)
                }
            } else {
                Text("Nothing in the Directory sounds like it. Fix teaches the right spelling.").foregroundStyle(Theme.quiet)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(Theme.Space.s12)
        .frame(width: 300, alignment: .leading)
    }
}

/// The question after a fix: whether Sotto should write a word that way from now on.
@MainActor
enum LessonAsk {
    /// Whether Return may say yes. Never for an ordinary word: "cloud" would become "Claude" in every
    /// dictation from then on, so that takes a click on purpose, as ticking its box did in 4.0.
    static func returnTeaches(_ lesson: Corrections.Change) -> Bool {
        !English.isEveryday(lesson.heard)
    }

    /// Under the question, when the word is an ordinary one.
    static func warning(_ lesson: Corrections.Change) -> String? {
        English.isEveryday(lesson.heard) ? "\u{201C}\(lesson.heard)\u{201D} is an ordinary word. It would be replaced every time you say it." : nil
    }
}

/// The user fixes a delivered dictation by hand. Words they changed are
/// offered as lessons for the Directory, so the same mistake is not made again.
struct CorrectionSheet: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var controller: DictationController
    @Environment(\.dismiss) private var dismiss

    let item: Dictation
    @State private var text: String
    @State private var lessons: [Corrections.Change]?
    @State private var chosen = Set<String>()

    /// `lessons` opens it on its second step (pictures).
    init(item: Dictation, lessons: [Corrections.Change]? = nil) {
        self.item = item
        _text = State(initialValue: item.deliveredText)
        _lessons = State(initialValue: lessons)
        _chosen = State(initialValue: Set((lessons ?? []).filter { !English.isEveryday($0.heard) }.map(\.id)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            if let lessons {
                teach(lessons)
            } else {
                edit
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private var edit: some View {
        Group {
            Text("Fix this dictation").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text("Change the words Sotto got wrong.")
                .foregroundStyle(Theme.quiet)
            TextEditor(text: $text)
                .font(.body)
                .frame(height: 220)
                .padding(Theme.Space.s8)
                .overlay(RoundedRectangle(cornerRadius: Theme.fieldRadius, style: .continuous).strokeBorder(.quaternary))
                .accessibilityLabel("Text")
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    /// One lesson is a question. Several are a list to tick.
    @ViewBuilder private func teach(_ lessons: [Corrections.Change]) -> some View {
        if lessons.count == 1, let lesson = lessons.first {
            Text(Self.question(lesson)).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let warning = LessonAsk.warning(lesson) { WarningLabel(warning) }
            buttons("Always", returnSaysYes: LessonAsk.returnTeaches(lesson)) { [lesson] }
        } else {
            Text("Remember these?").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Theme.Space.s8) {
                ForEach(lessons) { lesson in
                    Toggle(isOn: Binding(
                        get: { chosen.contains(lesson.id) },
                        set: { if $0 { chosen.insert(lesson.id) } else { chosen.remove(lesson.id) } })
                    ) {
                        Text(Self.line(lesson))
                        if English.isEveryday(lesson.heard) { Text(Self.ordinary) }
                    }
                }
            }
            buttons("Remember", isOff: chosen.isEmpty) { lessons.filter { chosen.contains($0.id) } }
        }
    }

    static func line(_ lesson: Corrections.Change) -> String { "Always write \u{201C}\(lesson.wanted)\u{201D} for \u{201C}\(lesson.heard)\u{201D}" }
    static func question(_ lesson: Corrections.Change) -> String { line(lesson) + "?" }
    static let ordinary = "Replaces it every time you say it."

    private func buttons(_ yes: String, isOff: Bool = false, returnSaysYes: Bool = true, picked: @escaping () -> [Corrections.Change]) -> some View {
        HStack(spacing: Theme.Space.s8) {
            Spacer()
            Button("Not Now") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(yes) {
                let picked = picked()
                store.saveTerms(Corrections.terms(for: picked, existing: store.terms, isEveryday: English.isEverydayWord))
                if picked.count == lessons?.count { store.answerCorrection(item.id, isAlways: true) }
                dismiss()
            }
            .keyboardShortcut(returnSaysYes ? .defaultAction : nil)
            .disabled(isOff)
        }
    }

    private func save() {
        let before = item.deliveredText
        controller.saveEdit(item.id, text: text)
        let found = Corrections.changes(from: before, to: text, isEveryday: English.isEverydayWord)
        guard !found.isEmpty else {
            dismiss()
            return
        }
        // An ordinary word is left unticked: rewriting it everywhere is rarely wanted.
        chosen = Set(found.filter { !English.isEveryday($0.heard) }.map(\.id))
        lessons = found
        // Asked, and not answered yet: closing the sheet is no yes.
        store.answerCorrection(item.id, isAlways: false)
    }
}
