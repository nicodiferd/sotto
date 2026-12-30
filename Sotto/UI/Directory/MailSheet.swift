import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Learn from My Sent Mail: choose a file, say which addresses are yours,
/// look through what was found, done. The mail is only in memory, and only
/// while it is read.
struct MailSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var personal: PersonalStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: ModelStatus
    @Environment(\.dismiss) private var dismiss

    enum Stage {
        case choose
        case working(String)
        case senders(MailFile.Found, [MailMiner.Sender])
        case review(MailMiner.Findings)
        case done(String)
    }

    @State private var stage = Stage.choose
    @State private var files: [URL] = []
    @State private var problem: String?
    @State private var progress = 0.0
    @State private var chosen = Set<String>()
    @State private var work: Task<Void, Never>?
    @State private var isOver = false
    @State private var check: MailCheck.Result?
    @State private var isChecking = false
    @State private var note: String?
    @State private var showsGmail = true
    @State private var showsAppleMail = false

    init() {}

    /// Opens at a later step (pictures).
    init(_ stage: Stage, files: [URL] = [], check: MailCheck.Result? = nil) {
        _stage = State(initialValue: stage)
        _files = State(initialValue: files)
        _check = State(initialValue: check)
        if case .review(let found) = stage { _chosen = State(initialValue: Self.ticked(found)) }
        if case .senders(_, let list) = stage { _chosen = State(initialValue: Set(list.filter(\.isLikely).map(\.id))) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            Text("Learn from my sent mail").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            switch stage {
            case .choose: choose
            case .working(let what): working(what)
            case .senders(let found, let list): senders(found, list)
            case .review(let found): review(found)
            case .done(let what): done(what)
            }
        }
        .padding(Theme.Space.s20)
        .frame(width: 680, height: 620)
        .onDisappear {
            work?.cancel()
            // From here on nothing can bring it back.
            personal.mailUndo = nil
        }
    }

    // MARK: Choose

    private var choose: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.s12) {
                    if !personal.mail.isEmpty { learned }
                    if let note {
                        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
                            Text(note).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
                            if personal.mailUndo != nil {
                                Button("Undo") {
                                    personal.undoMail()
                                    self.note = nil
                                    Task { await model.syncVocabulary() }
                                }
                                .help("Until you close this window")
                            }
                        }
                    }
                    Text("Sotto reads your sent mail once, on this Mac, for names, words and how you write. You choose what it keeps. The mail is not kept.")
                        .fixedSize(horizontal: false, vertical: true)
                    drop
                    if let problem { WarningLabel(problem) }
                    Text("How to get the file").font(.headline).accessibilityAddTraits(.isHeader)
                    steps("From Gmail", MailHelp.gmail, $showsGmail)
                    steps("From Apple Mail", MailHelp.appleMail, $showsAppleMail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, Theme.Space.s8)
            }
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    private var drop: some View {
        VStack(spacing: Theme.Space.s8) {
            Image(systemName: "envelope").font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
            if Practice.isOn {
                Text("Practice reads a sample mailbox.")
                Button("Read Sample Mail") { practice() }.buttonStyle(.borderedProminent)
            } else {
                Text("Drop a .mbox, a .zip from Google, or a folder of .eml files here")
                Button("Choose File or Folder\u{2026}") { pick() }.buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Space.s20)
        .background(isOver ? AnyShapeStyle(Theme.matchLine) : AnyShapeStyle(.background.secondary), in: RoundedRectangle(cornerRadius: Theme.fieldRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.fieldRadius, style: .continuous).strokeBorder(.separator, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        .dropDestination(for: URL.self) { urls, _ in
            guard !Practice.isOn, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
            look(urls)
            return true
        } isTargeted: { isOver = $0 }
    }

    private func steps(_ title: String, _ steps: [String], _ isOpen: Binding<Bool>) -> some View {
        DisclosureGroup(title, isExpanded: isOpen) {
            VStack(alignment: .leading, spacing: Theme.Space.s4) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
                        Text("\(index + 1).").monospacedDigit().foregroundStyle(Theme.quiet)
                        Text(LocalizedStringKey(step)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.top, Theme.Space.s8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// What is there from the last time, and the way back.
    private var learned: some View {
        let mail = personal.mail
        return Card {
            VStack(alignment: .leading, spacing: Theme.Space.s12) {
                BlockTitle(
                    "Learned from \(counted(mail.mails, "email")), \(shortDate(mail.at))",
                    caption: "\(counted(mail.people, "person", "people")) and \(counted(mail.words, "word")) in the Directory"
                ) {
                    Button("Remove All") {
                        let kept = personal.takeMailOut()
                        Task { await model.syncVocabulary() }
                        note = "Removed." + (kept > 0 ? " \(counted(kept, "word")) you changed since stayed in the Directory." : "")
                    }
                    .help("Takes out what was learned from your mail")
                }
                if !mail.style.isEmpty {
                    Divider()
                    Toggle("Lay out my mail this way", isOn: settings.binding(for: .mailStyle))
                    ForEach(mail.style.kinds) { kind in
                        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
                            Text(mail.style.line(kind) ?? "").fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: Theme.Space.s12)
                            Button("Remove") {
                                personal.dropMailHabit(kind)
                                note = "Removed."
                            }.accessibilityLabel("Remove: \(mail.style.line(kind) ?? "")")
                        }
                    }
                }
            }
        }
    }

    private func working(_ what: String) -> some View {
        VStack(spacing: Theme.Space.s12) {
            Spacer()
            ProgressView(value: progress) { Text(what) }.frame(maxWidth: 360)
            Text("Large files take a few minutes.").foregroundStyle(Theme.quiet)
            Button("Stop") {
                work?.cancel()
                stage = .choose
            }
            .keyboardShortcut(.cancelAction)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Whose mail

    private func senders(_ found: MailFile.Found, _ list: [MailMiner.Sender]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Which addresses are yours? Only email sent from them is read.").fixedSize(horizontal: false, vertical: true)
            if !found.leftOut.isEmpty {
                WarningLabel("Only your sent email is read. Left out: \(found.leftOut.prefix(4).joined(separator: ", "))\(found.leftOut.count > 4 ? " and \(found.leftOut.count - 4) more" : ""). To read one of them too, choose it by itself.")
            }
            List(list.prefix(30)) { sender in
                Toggle(isOn: tick(sender.id)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sender.email)
                        Text([sender.name, counted(sender.count, "email")].filter { !$0.isEmpty }.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
            }
            .listStyle(.inset)
            if list.count > 30 { Text("\(list.count - 30) more with fewer emails are not listed.").font(.caption).foregroundStyle(Theme.quiet) }
            HStack {
                Button("Back") { stage = .choose }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Read My Mail") { read(found, list.filter { chosen.contains($0.id) }) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(list.allSatisfy { !chosen.contains($0.id) })
            }
        }
    }

    private func tick(_ id: String) -> Binding<Bool> {
        Binding(get: { chosen.contains(id) }, set: { if $0 { chosen.insert(id) } else { chosen.remove(id) } })
    }

    // MARK: Review

    static func ticked(_ found: MailMiner.Findings) -> Set<String> {
        Set(found.people.filter(\.isTicked).map(\.id) + found.words.filter(\.isTicked).map(\.id) + found.habits.map(\.id))
    }

    private static func all(_ found: MailMiner.Findings) -> Set<String> { Set(found.people.map(\.id) + found.words.map(\.id) + found.habits.map(\.id)) }

    private func review(_ found: MailMiner.Findings) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            Text(found.headline).font(.headline).fixedSize(horizontal: false, vertical: true)
            if found.isEmpty {
                ContentUnavailableView("Nothing new", systemImage: "checkmark.circle", description: Text("Your Directory already has the names and words in this mail."))
                    .frame(maxHeight: .infinity)
            } else {
                Text("Only what is selected is added. Lines with passwords, numbers, addresses, health or money were skipped. People are listed whatever you wrote to them about, so look through the whole list.")
                    .foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Theme.Space.s8) {
                    Text("\(chosen.count) of \(Self.all(found).count) selected").font(.callout)
                    Spacer(minLength: Theme.Space.s12)
                    Button("Select All") { chosen = Self.all(found) }
                    Button("Select None") { chosen = [] }
                }
                if found.unsigned { Text("Sotto did not recognize the name you sign with, so it learned no sign-off.").foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true) }
                List {
                    if !found.habits.isEmpty {
                        Section("How you write") { ForEach(found.habits) { row($0.id, $0.line, $0.why) } }
                    }
                    if !found.people.isEmpty {
                        Section("People") {
                            ForEach(found.people) { person in
                                row(person.id, person.name, person.why, more: person.spellings.filter { $0 != person.name })
                            }
                        }
                    }
                    if !found.words.isEmpty {
                        Section("Words") { ForEach(found.words) { row($0.id, $0.text, $0.why) } }
                    }
                }
                .listStyle(.inset)
            }
            HStack {
                Button("Back") { stage = .choose }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(chosen.isEmpty ? "Add" : "Add \(chosen.count)") { add(found) }.keyboardShortcut(.defaultAction).disabled(chosen.isEmpty)
            }
        }
    }

    private func row(_ id: String, _ title: String, _ why: String, more: [String] = []) -> some View {
        Toggle(isOn: tick(id)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title) + Text(more.isEmpty ? "" : ", also " + more.joined(separator: ", ")).foregroundColor(.secondary)
                Text(why).font(.caption).foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 2)
    }

    // MARK: Done

    private func done(_ what: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            Label(what, systemImage: "checkmark.circle").font(.headline)
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
                Text("Sotto kept only what you selected. You can delete \(files.count > 1 ? "the \(files.count) files now" : "the file now" + (files.first.map { ": \($0.lastPathComponent)" } ?? "")).").fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Theme.Space.s12)
                if !files.isEmpty, !Practice.isOn { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(files) } }
            }
            Text("You can remove any of this later from this window.").font(.caption).foregroundStyle(Theme.quiet)
            if !personal.mail.style.isEmpty {
                Divider()
                checking
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    @ViewBuilder private var checking: some View {
        if let check {
            Text("\(check.mails.count == 5 ? "Five" : "\(check.mails.count)") sample emails, before and now. Would you send them?").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.s12) {
                    ForEach(check.mails) { one in
                        HStack(alignment: .top, spacing: Theme.Space.s16) {
                            ForEach([("Before", one.before), ("Now", one.after)], id: \.0) { title, text in
                                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                                    Text(title).font(.callout).foregroundStyle(Theme.quiet)
                                    Text(text).fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                        }
                        Divider()
                    }
                }
            }
        } else {
            HStack(spacing: Theme.Space.s8) {
                Text(models.polish == .ready ? "See it on five sample emails." : "Trying it on sample emails needs the cleanup model.").foregroundStyle(Theme.quiet)
                Spacer(minLength: Theme.Space.s12)
                if isChecking { ProgressView().controlSize(.small) }
                Button("Try It") { tryIt() }.disabled(isChecking || models.polish != .ready || !settings.cleanupEnabled)
            }
        }
    }

    // MARK: Actions

    private func pick() {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.allowsMultipleSelection) = (true, true, true)
        // Apple Mail's export is a folder that looks like a file.
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = "Read"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        look(panel.urls)
    }

    private func practice() {
        let url = Paths.root.appendingPathComponent("Sent.mbox")
        try? MailSample.mbox(MailSample.nora).write(to: url)
        look([url])
    }

    /// Runs `job` away from the main thread, with its progress on the bar.
    private func run<Value: Sendable>(_ what: String, _ job: @escaping @Sendable (@escaping (Double) -> Void) throws -> Value, then: @escaping @MainActor (Value) async -> Void) {
        work?.cancel()
        (progress, problem, note) = (0, nil, nil)
        stage = .working(what)
        let reading = Task.detached(priority: .userInitiated) {
            var last = 0.0
            return try job { now in
                guard now - last >= 0.01 || now >= 1 && last < 1 else { return }
                last = now
                Task { @MainActor in progress = now }
            }
        }
        work = Task {
            do {
                let value = try await withTaskCancellationHandler { try await reading.value } onCancel: { reading.cancel() }
                guard !Task.isCancelled else { return }
                await then(value)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                problem = (error as? SottoError)?.localizedDescription ?? "This file could not be read."
                stage = .choose
            }
        }
    }

    private func look(_ urls: [URL]) {
        files = urls
        if urls.contains(where: { ["tgz", "gz", "tar"].contains($0.pathExtension.lowercased()) }) {
            problem = "Open the .tgz in the Finder to unpack it, then choose the folder."
            return
        }
        run("Looking for your mail") { progress in
            let found = try MailFile.find(urls)
            let senders = try MailMiner.senders(found, progress: progress)
            guard !senders.isEmpty else { throw SottoError.message("There is no email in this file. Choose a .mbox, a .zip from Google, or a folder with .eml files.") }
            return (found, senders)
        } then: { found, senders in
            // The likely ones first.
            let list = senders.filter(\.isLikely) + senders.filter { !$0.isLikely }
            chosen = Set(list.filter(\.isLikely).map(\.id))
            stage = .senders(found, list)
        }
    }

    private func read(_ found: MailFile.Found, _ senders: [MailMiner.Sender]) {
        run("Reading what you wrote") { progress in try MailMiner.read(found, senders: senders, progress: progress) } then: { read in
            stage = .working("Counting names and words")
            let findings = await MailMiner.find(read, existing: store.terms, isDeclined: personal.isDeclinedForMail)
            guard !Task.isCancelled else { return }
            guard findings.mails > 0 else {
                problem = "There is no email in it that you wrote yourself from these addresses."
                stage = .choose
                return
            }
            chosen = Self.ticked(findings)
            stage = .review(findings)
        }
    }

    private func add(_ found: MailMiner.Findings) {
        let people = found.people.filter { chosen.contains($0.id) }, words = found.words.filter { chosen.contains($0.id) }
        let habits = Set(found.habits.filter { chosen.contains($0.id) }.map(\.kind))
        personal.take(found, people: people, words: words, habits: habits)
        Task { await model.syncVocabulary() }
        stage = .done("Added \(counted(people.count, "person", "people")), \(counted(words.count, "word")) and \(counted(habits.count, "thing")) about how you write.")
    }

    private func tryIt() {
        isChecking = true
        let tools = DictationTools(store: store, settings: settings, models: models, transcriber: model.transcriber, cleaner: model.cleaner)
        work = Task {
            let result = await MailCheck.run(tools)
            isChecking = false
            if !Task.isCancelled { check = result }
        }
    }
}

/// Checked on 28 December 2026 against Google's and Apple's help pages. Google's
/// page does not describe how to pick a label.
enum MailHelp {
    static let gmail = [
        "Open [takeout.google.com](https://takeout.google.com) in your browser. Take the ticks off everything except Mail.",
        "Beside Mail, open the list of what is included and leave only **Sent**. All of your mail works too, it only takes longer: Sotto reads just what you sent.",
        "Choose **Next step**. Keep the one-time export and .zip. Pick the largest size, so that it stays one file. Then choose **Create export**.",
        "Google sends you a link, usually the same day. It works for about a week.",
        "Drop the .zip here as it is.",
    ]
    static let appleMail = [
        "In Mail, select your Sent mailbox in the sidebar.",
        "Choose **Mailbox**, then **Export Mailbox**.",
        "Choose a folder and click **Choose**. Mail puts a file ending in .mbox there.",
        "Drop that file here.",
    ]
}
