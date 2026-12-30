import SwiftUI

/// What the captions window shows.
struct CaptionsView: View {
    @ObservedObject var captions: CaptionsController
    @ObservedObject var settings: AppSettings
    @ObservedObject var window: CaptionsWindowState
    @ObservedObject var meetings: MeetingController
    @Environment(\.colorScheme) private var scheme
    @FocusState private var isTyping: Bool

    private var ink: CaptionInk { .of(settings[.captionLook], isMacDark: scheme == .dark) }
    private var size: CGFloat { settings[.captionSize] }
    private var rows: [CaptionsController.Row] { captions.review?.shown ?? captions.rows }

    private var found: [Int] {
        let query = window.query.trimmingCharacters(in: .whitespaces)
        guard window.isFinding, !query.isEmpty else { return [] }
        return captions.rows.filter { $0.line.text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }.map(\.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            bar
            if window.isFinding { finding }
            if let problem = captions.problem { note(problem, isWarning: !captions.isStarting) }
            if captions.isMicrophoneDown { note("Your microphone stopped. Sotto keeps trying.", isWarning: true) }
            if captions.isListening, let reason = captions.pace.reason {
                note(reason == .hot ? "This Mac is hot or saving power, so captions come later." : "This Mac is busy, so captions come later.", isWarning: false)
            }
            // One at a time, the most important first: the words need the room.
            if let trouble {
                note(trouble, isWarning: true)
            } else if isSilent, !captions.isAlone, !meetings.mayNeedPermission {
                note("\(MeetingController.nothingYet).", isWarning: false, symbol: "info.circle")
            } else if isSilent {
                silent
            } else if captions.isFirstTime {
                firstTime
            }
            if let quiet = captions.review?.quiet { note("Nobody spoke in the last \(Self.minutes(quiet)). Before that:", isWarning: false) }
            words
            buttons
            if captions.isAsking { asking } else if captions.isOffInMeeting { off } else if captions.kind == .alone || captions.kind == nil { alone }
        }
        .background(Color(ink: ink.ground))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(ink: ink.edge), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .environment(\.colorScheme, ink.isDark ? .dark : .light)
        .ignoresSafeArea()
        .onChange(of: captions.rows.count, initial: true) { _, _ in window.trim(captions.rows) }
        .onChange(of: window.isFollowing) { _, _ in window.trim(captions.rows) }
    }

    // MARK: Words

    @ViewBuilder private var words: some View {
        Group {
            if rows.isEmpty {
                Text(empty)
                    .font(.system(size: size * 0.8, weight: .medium))
                    .foregroundStyle(Color(ink: ink.quiet))
                    .multilineTextAlignment(.center)
                    .padding(18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let matches = found
                let focus = captions.review != nil ? rows.first?.id : matches.isEmpty ? nil : matches[min(window.match, matches.count - 1)]
                CaptionText(
                    rows: laidOut(focus), ink: ink, size: captions.review == nil ? size : (size * 1.3).rounded(),
                    isFollowing: Binding(
                        get: { captions.review == nil && window.isFollowing && matches.isEmpty },
                        set: { if captions.review == nil, matches.isEmpty { window.isFollowing = $0 } }),
                    query: window.isFinding ? window.query.trimmingCharacters(in: .whitespaces) : "",
                    // Looking back begins with the oldest of the lines, and reads on from there.
                    focus: focus,
                    mark: { captions.mark($0) })
            }
        }
        .frame(maxHeight: .infinity)
    }

    /// Without the lines that wait further up, unless what was found stands there.
    private func laidOut(_ focus: Int?) -> [CaptionsController.Row] {
        guard captions.review == nil else { return rows }
        let start = window.start(in: rows)
        guard start > 0 else { return rows }
        let found = focus.flatMap { id in rows.firstIndex { $0.id == id } } ?? start
        return Array(rows[max(0, min(start, found - 50))...])
    }

    /// In a row of their own: they never lie on a word.
    @ViewBuilder private var buttons: some View {
        if captions.review != nil || (!window.isFollowing && !rows.isEmpty) {
            HStack(spacing: 10) {
                if let review = captions.review {
                    if review.shown.count < review.rows.count { pill("30 seconds more", "chevron.up") { captions.whatDidIMiss() } }
                    pill("Back to now", "arrow.down") { back() }
                } else {
                    if window.start(in: rows) > 0 { pill("Earlier words", "chevron.up") { window.showEarlier(rows) } }
                    let new = captions.rows.reversed().prefix { $0.id > window.seen }.count
                    pill(new > 0 ? "Back to now, \(counted(new, "new line"))" : "Back to now", "arrow.down") { back() }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .overlay(alignment: .top) { Rectangle().fill(Color(ink: ink.edge)).frame(height: 1) }
        }
    }

    private var empty: String {
        if let review = captions.review { return "Nobody spoke in the last \(Self.minutes(review.seconds))." }
        if captions.isOffInMeeting { return "No captions for this meeting." }
        if captions.isListening { return "Listening. Words appear here as they are said." }
        if captions.isWaitingForModel { return "Words appear here as they are said." }
        return captions.kind == nil ? "Captions for whatever this Mac plays." : "Nothing was said."
    }

    private func back() {
        captions.backToNow()
        window.stopFinding()
        window.isFollowing = true
    }

    private func pill(_ title: String, _ symbol: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Label(title, systemImage: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(ink: ink.ground))
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(Color(ink: ink.text), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: Around them

    private var bar: some View {
        HStack(spacing: 2) {
            HStack(spacing: 6) {
                if captions.isListening {
                    Circle().fill(Color(ink: ink.recording)).frame(width: 9, height: 9).accessibilityHidden(true)
                }
                Text(state).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(ink: ink.quiet)).lineLimit(1)
            }
            Spacer(minLength: 8)
            if captions.kind != nil {
                Button { captions.whatDidIMiss() } label: {
                    Text("What did I miss?").font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
                        .padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Shows the last 30 seconds, large and still")
                icon("Find in captions", "magnifyingglass") { window.isFinding ? window.stopFinding() : window.find() }
                    .keyboardShortcut("f", modifiers: .command)
            }
            icon("Smaller text", "textformat.size.smaller") { window.resizeText(-1, settings) }
                .keyboardShortcut("-", modifiers: .command)
            icon("Bigger text", "textformat.size.larger") { window.resizeText(1, settings) }
                .keyboardShortcut("=", modifiers: .command)
            icon(captions.isAlone ? "Close captions" : "Hide captions", "xmark") { captions.closeAsked() }
        }
        .foregroundStyle(Color(ink: ink.text))
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .frame(height: 34)
    }

    private var state: String {
        if captions.review != nil { return "Looking back" }
        switch captions.kind {
        case .meeting: return captions.isListening ? "Recording" : "The meeting ended. Its transcript is in Meetings."
        case .alone: return captions.isListening ? "Listening" : captions.isStarting ? "Starting" : captions.isPaused || captions.isWaitingForModel ? "Paused" : "Stopped"
        case nil: return "Captions"
        }
    }

    private func icon(_ title: String, _ symbol: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: 30, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    private func note(_ text: String, isWarning: Bool, symbol: String = "clock") -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: isWarning ? "exclamationmark.triangle.fill" : symbol).foregroundStyle(Color(ink: isWarning ? ink.warning : ink.quiet))
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Color(ink: ink.text))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.bottom, 6)
    }

    static func minutes(_ seconds: Double) -> String {
        seconds < 90 ? "\(Int(seconds)) seconds" : counted(Int((seconds / 60).rounded()), "minute")
    }

    /// The sound stopped. It goes away by itself.
    private var trouble: String? {
        guard captions.isListening else { return nil }
        if case .meeting = captions.kind { return meetings.captureProblem }
        return captions.sound.stoppedAt.map { "No sound from this Mac since \($0.formatted(date: .omitted, time: .shortened)). Trying again." }
    }

    private var isSilent: Bool {
        guard captions.isListening else { return false }
        if case .meeting = captions.kind { return meetings.isCallSilent }
        return CaptionsController.maySaySilent(captions.sound)
    }

    private var silent: some View {
        row((captions.isAlone
            ? "No sound from this Mac yet. If something is playing, let Sotto record system audio."
            : "Nothing from the call yet. If they are talking, let Sotto record system audio."), isWarning: true) {
            Button("Open System Settings") { MeetingsView.openSystemAudioSettings() }
        }
    }

    /// Once, with the first meeting.
    private var firstTime: some View {
        row("Captions open with every meeting. To stop that: Settings, Captions.", isWarning: false) {
            Button("OK") { captions.understood() }
        }
    }

    private func row(_ text: String, isWarning: Bool, @ViewBuilder _ buttons: () -> some View) -> some View {
        HStack(spacing: Theme.Space.s12) {
            note(text, isWarning: isWarning, symbol: "info.circle")
            buttons().controlSize(.small).fixedSize().padding(.trailing, 18)
        }
        
    }

    private func foot(_ text: String, @ViewBuilder _ buttons: () -> some View) -> some View {
        HStack(spacing: Theme.Space.s12) {
            Text(text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Group(content: buttons).fixedSize()
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Color(ink: ink.text))
        .padding(.horizontal, 18)
        .padding(.vertical, Theme.Space.s8)
        .overlay(alignment: .top) { Rectangle().fill(Color(ink: ink.edge)).frame(height: 1) }
    }

    private var asking: some View {
        foot("Delete these words? They are not saved anywhere.") {
            Button("Cancel") { captions.answer(.cancel) }
            Button("Delete") { captions.answer(.delete) }
            Button("Keep This Text") { captions.answer(.keep) }
        }
    }

    private var off: some View {
        foot("Captions during a meeting are switched off.") { Button("Turn On") { captions.turnOn() } }
    }

    private var finding: some View {
        let count = found.count
        return HStack(spacing: 4) {
            TextField("Find in captions", text: $window.query)
                .textFieldStyle(.roundedBorder)
                .focused($isTyping)
                .onSubmit { window.match = count == 0 ? 0 : (window.match + 1) % count }
                .onExitCommand { window.stopFinding() }
                .onChange(of: window.query) { _, _ in window.match = 0 }
            Text(window.query.trimmingCharacters(in: .whitespaces).isEmpty ? "" : count == 0 ? "Not found" : "\(min(window.match, count - 1) + 1) of \(count)")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(Color(ink: ink.quiet))
                .frame(minWidth: 60)
            Group {
                icon("Earlier line", "chevron.up") { window.match = (window.match + count - 1) % max(1, count) }
                icon("Later line", "chevron.down") { window.match = (window.match + 1) % max(1, count) }
            }
            .foregroundStyle(Color(ink: ink.text))
            .disabled(count == 0)
            Button("Done") { window.stopFinding() }.controlSize(.small)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 6)
        .onAppear { isTyping = true }
    }

    /// Without a meeting: what is listened to, that nothing is kept, and the way to keep it.
    private var alone: some View {
        HStack(spacing: 10) {
            Text(captions.isKept
                ? captions.isListening ? "Saved as a quick note. New words are added." : "Saved as a quick note."
                : "Nothing is saved until you choose Keep This Text. No sound is kept.")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color(ink: ink.quiet))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !captions.isListening {
                Toggle("My microphone too", isOn: settings.binding(.captionMicrophone)).toggleStyle(.checkbox).fixedSize()
            }
            if !captions.rows.isEmpty { Button("Keep This Text") { captions.keep() }.disabled(captions.isKept).fixedSize() }
            if captions.isListening || captions.isWaitingForModel {
                Button("Stop") { captions.stopAlone() }.fixedSize()
            } else {
                Button("Start") { captions.startAlone() }.fixedSize()
            }
        }
        .font(.system(size: 12, weight: .medium))
        .controlSize(.regular)
        .foregroundStyle(Color(ink: ink.text))
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { Rectangle().fill(Color(ink: ink.edge)).frame(height: 1) }
    }
}
