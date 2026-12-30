import SwiftUI

/// Everything Sotto would like to add, in one list, each with where it comes from.
struct ProposalsSheet: View {
    @EnvironmentObject private var personal: PersonalStore
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    /// The last Never, to take it back.
    @State private var declined: Proposal?

    /// Corrected in other apps: waiting for a yes, or learned this week.
    private var fixes: [WordFix] { Self.fixes(store) }
    static func fixes(_ store: Store) -> [WordFix] {
        store.waitingFixes + store.learnedFixes.filter { $0.lastSeen.timeIntervalSinceNow > -7 * 86_400 }
    }

    var body: some View {
        let list = personal.proposals
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            Text("Suggestions").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if list.isEmpty, fixes.isEmpty {
                ContentUnavailableView("Nothing to review", systemImage: "checkmark.circle", description: Text("Words Sotto finds appear here."))
                    .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(fixes) { FixRow(fix: $0) }
                    ForEach(list) { ProposalRow(proposal: $0) { declined = $0 } }
                }
                .listStyle(.inset)
            }
            if settings[.learnsFromOthers] == .undecided, !settings.learnsFromOthers(store) {
                HStack(spacing: Theme.Space.s8) {
                    Text("Also check Wispr Flow and Claude Code once a day?").fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Theme.Space.s12)
                    Button("No") { settings[.learnsFromOthers] = .no }
                    Button("Yes") { settings[.learnsFromOthers] = .yes }
                }
                .font(.callout)
            }
            HStack(spacing: Theme.Space.s8) {
                if let declined {
                    Text("\u{201C}\(declined.text.prefix(40))\u{201D} will not be suggested again.").foregroundStyle(Theme.quiet).lineLimit(1)
                    Button("Undo") {
                        personal.allowAgain(declined)
                        self.declined = nil
                    }
                }
                Spacer(minLength: Theme.Space.s12)
                let words = list.filter { PersonalStore.isClear($0, terms: store.terms) }
                let waiting = store.waitingFixes
                if words.count + waiting.count > 1 {
                    Button("Add All \(words.count + waiting.count)") {
                        waiting.forEach { store.accept($0.id) }
                        words.forEach(personal.accept)
                    }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.Space.s20)
        .frame(width: 560, height: 480)
    }
}

/// A word the owner corrected where they had dictated it.
private struct FixRow: View {
    @EnvironmentObject private var store: Store
    let fix: WordFix

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
            VStack(alignment: .leading, spacing: Theme.Space.s2) {
                Text("\(fix.heard) should be \(fix.wanted)").lineLimit(2)
                Text(fix.count == 1 ? "You fixed it once" : "You fixed it \(fix.count) times")
                    .font(.caption)
                    .foregroundStyle(Theme.quiet)
            }
            Spacer(minLength: Theme.Space.s12)
            if fix.state == .learned {
                Text("Added").foregroundStyle(Theme.quiet)
                Button("Remove") { store.undo(fix.id) }.accessibilityLabel("Remove \(fix.wanted)")
            } else {
                Button("Never") { store.decline(fix.id) }.accessibilityLabel("Never suggest \(fix.wanted)")
                Button("Add") { store.accept(fix.id) }.accessibilityLabel("Add \(fix.wanted)")
            }
        }
        .padding(.vertical, Theme.Space.s4)
    }
}

struct ProposalRow: View {
    @EnvironmentObject private var personal: PersonalStore
    let proposal: Proposal
    var onNever: (Proposal) -> Void = { _ in }
    @State private var phrase = ""

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
            VStack(alignment: .leading, spacing: Theme.Space.s2) {
                Text(headline).lineLimit(proposal.kind == .snippet ? 3 : 2)
                Text(proposal.from)
                    .font(.caption)
                    .foregroundStyle(Theme.quiet)
                if proposal.kind == .snippet {
                    TextField("Phrase to say for it", text: $phrase).textFieldStyle(.roundedBorder).frame(maxWidth: 260).padding(.top, Theme.Space.s4)
                }
            }
            Spacer(minLength: Theme.Space.s12)
            if proposal.addedID == nil {
                Button("Never") { never() }.accessibilityLabel("Never suggest \(proposal.text)")
                // Heard right after all: a name that only looks like the other one.
                if proposal.kind == .spelling, proposal.aliases.count == 1, let form = proposal.aliases.first {
                    Button("New Word") { personal.acceptAsWord(form, of: proposal) }.accessibilityLabel("Add \(form) as a word of its own")
                } else if proposal.kind == .spelling {
                    Menu("New Word") {
                        ForEach(proposal.aliases, id: \.self) { form in Button(form) { personal.acceptAsWord(form, of: proposal) } }
                    }
                    .fixedSize()
                }
                Button("Add") {
                    var one = proposal
                    if one.kind == .snippet { one.phrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines) }
                    personal.accept(one)
                }
                .disabled(proposal.kind == .snippet && Snippets.words(phrase).isEmpty)
                .accessibilityLabel("Add \(proposal.text)")
            } else {
                Text("Added").foregroundStyle(Theme.quiet)
                Button("Remove") { never() }.accessibilityLabel("Remove \(proposal.text)")
                Button("Keep") { personal.accept(proposal) }.accessibilityLabel("Keep \(proposal.text)")
            }
        }
        .padding(.vertical, Theme.Space.s4)
    }

    private func never() {
        personal.decline(proposal)
        onNever(proposal)
    }

    private var headline: String {
        switch proposal.kind {
        case .word: return proposal.aliases.isEmpty ? proposal.text : "\(proposal.text), misheard as \(proposal.aliases.joined(separator: ", "))"
        case .spelling: return "\(proposal.aliases.joined(separator: ", ")) should be \(proposal.text)"
        case .snippet: return "Snippet: \(proposal.text)"
        case .writing: return "How I write: \(proposal.text)"
        case .working: return "Working on: \(proposal.text)"
        }
    }
}
