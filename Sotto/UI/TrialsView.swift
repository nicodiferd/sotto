import SwiftUI

/// Every test on one page: what runs, what ended and how, what could start.
struct TrialsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var trials: Trials
    @EnvironmentObject private var navigation: DashboardNavigation
    @EnvironmentObject private var choices: BlindChoices
    @EnvironmentObject private var models: ModelStatus

    private var ready: [Trial] { trials.catalogue.filter { trials.state($0.id) == nil } }
    private var ended: [TrialState] { trials.states.filter { !$0.isRunning } }

    var body: some View {
        Form {
            if !settings.isOn(.trials) {
                Section {
                    LabeledContent {
                        Button("Turn On") { settings.setOn(.trials, true) }
                    } label: {
                        Text("Tests are off")
                        Text("Nothing is being compared.")
                    }
                }
            }
            if settings.isOn(.blindChoice) {
                Section {
                    ForEach(BlindQuestion.all) { question in
                        let count = choices.count(question.id)
                        LabeledContent {
                            if count.outcome == nil {
                                Button("Compare 10") {
                                    choices.ask(question.id)
                                    navigation.choosing = true
                                }
                                .disabled(models.polish != .ready && !Practice.isOn)
                                .help(models.polish == .ready || Practice.isOn ? "About two minutes" : "Needs the cleanup model")
                                .accessibilityLabel("Compare 10: \(question.title)")
                            } else {
                                Button("Start Over") { choices.start(over: question.id) }
                            }
                        } label: {
                            Text(question.title)
                            Text(choices.standing(question))
                            if let steady = choices.consistency(question) { Text(steady) }
                        }
                    }
                } header: {
                    Text("Which is better?")
                } footer: {
                    Text("You see one dictation cleaned up two ways and pick the better one. Press 1, 2, or 0 for no difference. Only your picks are saved, never the text.")
                }
            }
            if let said = trials.said { Section { Text(said) } }
            if !trials.running.isEmpty {
                Section("Running") {
                    ForEach(trials.running) { state in
                        if let trial = trials.trial(state.id) { RunningRow(trial: trial, state: state) }
                    }
                }
            }
            if !ended.isEmpty {
                Section("Ended") {
                    ForEach(ended) { state in
                        if let trial = trials.trial(state.id) { EndedRow(trial: trial, state: state) }
                    }
                }
            }
            Section {
                if ready.isEmpty {
                    Text("No more tests to start.").foregroundStyle(.secondary)
                }
                ForEach(ready) { trial in
                    let blocked = trials.blocked(trial)
                    LabeledContent {
                        Button("Start") { trials.start(trial) }
                            .disabled(blocked != nil || !settings.isOn(.trials))
                            .accessibilityLabel("Start the test \(trial.title)")
                    } label: {
                        Text(trial.title)
                        Text("\(trial.a), or \(trial.b.lowercased()). \(trial.unit == .day ? "Switches daily." : "Switches each dictation.")")
                        if let caution = trial.caution { Text(caution) }
                        if let blocked, settings.isOn(.trials) { Text(blocked) }
                    }
                }
            } header: {
                Text("Ready to start")
            } footer: {
                Text("A test switches between two ways and counts how often your text was pasted and left unchanged. It never changes your settings. Only counts are saved.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Tests")
        .sheet(isPresented: $navigation.choosing) { BlindSheet() }
    }
}

private struct RunningRow: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var trials: Trials
    let trial: Trial
    let state: TrialState

    var body: some View {
        let numbers = trials.numbers(state)
        let have = min(numbers.a.count, numbers.b.count)
        let need = TrialRule.needed(looks: state.looks)
        VStack(alignment: .leading, spacing: Theme.Space.s8) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
                VStack(alignment: .leading, spacing: Theme.Space.s2) {
                    Text(trial.title).font(.headline)
                    Text("\(trial.a), or \(trial.b.lowercased()).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: Theme.Space.s12)
                Button("Stop") { trials.stop(state.id) }
                    .accessibilityLabel("Stop the test \(trial.title)")
            }
            ProgressView(value: Double(min(have, need)), total: Double(need))
                .accessibilityLabel("Dictations counted")
                .accessibilityValue("\(have) of \(need) each")
            Text(Self.progress(have: have, need: need, today: trial.unit == .day ? trial.name(state.side(on: Trial.day(trials.now()))) : nil))
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if numbers.a.unknown + numbers.b.unknown > 0 {
                Text("\((numbers.a.unknown + numbers.b.unknown).formatted()) more could not be checked.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if let idle = trial.idle(settings) { WarningLabel("Waiting: \(idle)") }
        }
        .padding(.vertical, Theme.Space.s4)
    }

    /// "139 of 200 dictations each. Today: silent." By dictation the side stays hidden.
    static func progress(have: Int, need: Int, today: String?) -> String {
        "\(have) of \(need) dictations each. " + (today.map { "Today: \($0.lowercased())." } ?? "Which way each one got shows at the end.")
    }
}

private struct EndedRow: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var trials: Trials
    let trial: Trial
    let state: TrialState

    var body: some View {
        let numbers = trials.numbers(state)
        let set = trial.current(settings)
        VStack(alignment: .leading, spacing: Theme.Space.s8) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
                Text(trial.title).font(.headline)
                Spacer(minLength: Theme.Space.s12)
                Button("Clear") { trials.clear(state.id) }
                    .help("Takes it off this page. It can be started again.")
                    .accessibilityLabel("Clear the test \(trial.title)")
            }
            Text(verdict).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: Theme.Space.s16, verticalSpacing: Theme.Space.s4) {
                GridRow {
                    Text("")
                    Text("Checked")
                    Text("Unchanged")
                    Text("Unknown")
                    Text("Speed")
                    Text("")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                ForEach(Trial.Side.allCases, id: \.self) { side in
                    let these = side == .a ? numbers.a : numbers.b
                    GridRow {
                        Text(trial.name(side))
                        Text(these.count.formatted()).gridColumnAlignment(.trailing)
                        Text(these.count == 0 ? "none" : these.share.formatted(.percent.precision(.fractionLength(0))))
                            .gridColumnAlignment(.trailing)
                        Text(these.unknown.formatted()).gridColumnAlignment(.trailing)
                        Text(these.time.map(Quality.seconds) ?? "not timed").gridColumnAlignment(.trailing)
                        if set == side {
                            Text("In use").foregroundStyle(.secondary)
                        } else {
                            Button("Use") { trials.choose(state.id, side) }
                                .accessibilityLabel("Use \(trial.name(side))")
                        }
                    }
                    .monospacedDigit()
                }
            }
        }
        .padding(.vertical, Theme.Space.s4)
    }

    private var verdict: String {
        switch state.outcome {
        case .won(let side): return "\(trial.name(side)) did better."
        case .same: return "No difference after \(TrialRule.limit.formatted()) dictations each. Use the one you like."
        case .stopped(let reason): return "Ended early. \(Trial.plain(reason))"
        case nil: return ""
        }
    }
}

/// Beside a setting that a test is about: that it decides, or that touching the setting has just ended it.
/// Goes once Settings shows the notice as the row's caption.
struct TrialNote: View {
    @EnvironmentObject private var trials: Trials
    let trial: Trial

    var body: some View {
        if let text = trials.deciding(trial) ?? (trials.said?.contains(trial.title) == true ? trials.said : nil) {
            Text(text)
                .font(.caption)
                .foregroundStyle(Theme.quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
