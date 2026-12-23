import SwiftUI

/// An answer from the meetings, in the place of the search results: each
/// statement with the lines it rests on, which open like any result.
struct AnswerList: View {
    @EnvironmentObject private var asker: AskController
    let answer: AskAnswer
    let askAgain: () -> Void

    var body: some View {
        ScrollViewReader { proxy in
            // The list lets go of its selection when a page opens on top of it.
            // The source that was open is still wanted on the way back.
            List(selection: Binding(get: { asker.chosen }, set: { if let tag = $0 { asker.chosen = tag } })) {
                Section {
                    status
                    ForEach(answer.statements) { statement in
                        StatementRow(statement: statement)
                        ForEach(statement.sources) { hit in
                            SourceRow(hit: hit).tag("\(statement.id)|\(hit.id)")
                        }
                    }
                } header: {
                    Text("Answer")
                }
                if !answer.closest.isEmpty {
                    Section(answer.statements.isEmpty ? "Closest lines" : "Other close lines") {
                        ForEach(answer.closest) { hit in ResultRow(hit: hit).tag("closest|\(hit.id)") }
                    }
                }
            }
            .listStyle(.inset)
            .accessibilityLabel("Answer and its sources")
            .onChange(of: asker.chosen) { _, tag in
                if let tag { proxy.scrollTo(tag) }
            }
        }
        .onChange(of: answer.phase, initial: true) { _, _ in announce() }
    }

    /// What is happening, or how to read what is there.
    @ViewBuilder private var status: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch answer.phase {
            case .looking: working("Looking through your meetings")
            case .writing: working(answer.statements.isEmpty ? "Reading the closest lines" : "Checking the rest")
            case .waiting: working("Waiting for your dictation to finish")
            case .stopped: Text(answer.statements.isEmpty ? "Stopped." : "Stopped. This is what was found so far.")
            case .withoutModel(let reason):
                Text("No written answer").font(.headline)
                Text("\(reason) Below are the lines that fit best.")
            case .done:
                if let nothing = answer.nothing {
                    Text(nothing).font(.headline)
                    if !answer.closest.isEmpty { Text("Below are the closest lines.") }
                } else if answer.statements.isEmpty {
                    Text("The lines this answer rested on are gone.")
                } else {
                    Text("Written on this Mac from the lines under each statement. Open one to check it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let reason = answer.cutShort {
                Text("There may be more to it. \(reason)").font(.caption).foregroundStyle(.secondary)
            }
            if let understood = answer.understood, answer.nothing == nil {
                Text(understood).font(.caption).foregroundStyle(.secondary)
            }
            if answer.isOutdated {
                Text("Your meetings changed since this was written.").font(.caption).foregroundStyle(.secondary)
            }
            if !answer.isRunning, needsAskAgain {
                Button("Ask Again", action: askAgain).controlSize(.small)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .selectionDisabled()
    }

    private var needsAskAgain: Bool {
        if case .withoutModel = answer.phase { return true }
        return answer.isOutdated || answer.phase == .stopped || answer.cutShort != nil
    }

    private func working(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button("Stop") { asker.stop() }
                .controlSize(.small)
                .keyboardShortcut(".", modifiers: .command)
                .help("Stop answering (\u{2318}.)")
        }
    }

    /// The keyboard stays in the field, so VoiceOver is told what happened.
    private func announce() {
        let text: String
        switch answer.phase {
        case .looking, .writing: return
        case .waiting: text = "Waiting for your dictation to finish"
        case .stopped: text = "Stopped"
        case .withoutModel(let reason): text = "No written answer. \(reason) \(answer.closest.count) close lines."
        case .done: text = answer.nothing ?? answer.statements.map(\.spoken).joined(separator: " ")
        }
        AccessibilityNotification.Announcement(text).post()
    }
}

extension AskStatement {
    /// Why to be careful with it.
    var caution: String? {
        if let guess = sources.lazy.compactMap(\.guess).first { return "Uncertain: this may be \(guess), but nobody confirmed it" }
        if isUnnamed { return "Uncertain: the speaker is not named" }
        if isMaybeSettled { return "Uncertain: it may have been settled later" }
        if isFromNotes { return "From the notes, not from what was said" }
        return nil
    }

    var spoken: String { caution.map { "\(text) \($0)." } ?? text }
}

private struct StatementRow: View {
    let statement: AskStatement

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(statement.text)
                .font(.body.weight(.medium))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let caution = statement.caution {
                Label(caution, systemImage: statement.isFromNotes && !statement.isUnnamed && !statement.isMaybeSettled ? "note.text" : "questionmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
        .listRowSeparator(.hidden)
        .selectionDisabled()
        .accessibilityElement(children: .combine)
    }
}

private struct SourceRow: View {
    let hit: SearchHit

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                PersonName(hit: hit, text: AttributedString(hit.speaker ?? "Notes")).fontWeight(.semibold)
                if let guess = hit.guess { Text("maybe \(guess)") }
                if hit.field == .spoken { Text(formatClock(hit.start)).monospacedDigit() }
                Spacer(minLength: 8)
                Text(hit.date, format: .dateTime.month(.abbreviated).day().year())
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(hit.snippet).font(.callout).lineLimit(3)
            Text(hit.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.vertical, 2)
        .padding(.leading, 12)
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "Source. \(hit.speaker ?? "Notes")\(hit.field == .spoken ? " at \(formatClock(hit.start))" : ""), \(hit.title), \(hit.date.formatted(.dateTime.month(.wide).day().year())). \(hit.snippet)")
        .opensPage(of: hit)
    }
}
