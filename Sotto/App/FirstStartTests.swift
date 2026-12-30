import FluidAudio
import SwiftUI

/// `--selftest --only first-start`: a Mac that never had Sotto, also one with
/// little room, a network that blocks the models, or no Accessibility.
@MainActor
enum FirstStartTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        order(check)
        withoutAccessibility(check)
        both(check)
        room(check)
        network(check)
        await download(model, check)
    }

    /// What a new Mac shows, one thing after the other.
    private static func order(_ check: SafetyTests.Check) {
        var facts = HomeStatus.Facts(keys: "\u{2303}\u{2325}Space", microphone: .notAsked, mayPaste: false, speech: .downloading(0.2), cleanup: .notDownloaded, cleanupSize: "3 GB")
        var seen: [HomeStatus.Action?] = []
        func next(_ change: (inout HomeStatus.Facts) -> Void) {
            let status = HomeStatus.make(facts)
            seen.append(status.action)
            print("INFO  first start: \(status.text)")
            change(&facts)
        }
        next { $0.microphone = .allowed }
        next { $0.mayPaste = true }
        next { $0.speech = .ready }
        next { $0.cleanup = .ready }
        check("a new Mac asks for the microphone, then Accessibility, waits for the speech model, then offers cleanup",
            seen == [.allowMicrophone, .allowPaste, nil, .downloadCleanup] && HomeStatus.make(facts).isWell, "\(seen)")
        let cleanup = HomeStatus.make(.init(cleanup: .notDownloaded, cleanupSize: "3 GB")).text
        let keys = HomeStatus.make(.init(keys: "Left \u{2303}\u{2325}", cleanup: .notDownloaded)).text
        check("and which keys to hold", keys.hasPrefix("Hold Left \u{2303}\u{2325} and talk."), keys)
        check("without the cleanup model Home says that dictation works", cleanup.hasPrefix("Dictation works.") && cleanup.contains("3 GB"), cleanup)
    }

    /// Where a company does not allow it.
    private static func withoutAccessibility(_ check: SafetyTests.Check) {
        check("Control and Option alone are not promised without Accessibility", Hotkeys.keys(chord: true, mayWatch: false, shortcut: "\u{2303}\u{2325}Space") == "\u{2303}\u{2325}Space", "")
        check("with it they are", Hotkeys.keys(chord: true, mayWatch: true, shortcut: "\u{2303}\u{2325}Space") == "Left \u{2303}\u{2325}", "")
        let waiting = HomeStatus.make(.init(keys: "\u{2303}\u{2325}Space", mayPaste: false))
        check("Home says which keys work until then, and offers to leave it at that", waiting.text.contains("\u{2303}\u{2325}Space") && waiting.other == .onlyCopy, waiting.text)
        let copied = HomeStatus.make(.init(keys: "\u{2303}\u{2325}Space", wantsPaste: false, mayPaste: false))
        check("then it is ready, and asks no more", copied.isWell && copied.text.contains("\u{2303}\u{2325}Space"), copied.text)
    }

    /// W38 and W45: both in the way at once, as on a Mac a company manages.
    private static func both(_ check: SafetyTests.Check) {
        let blocked = ModelTrouble.sentence(URLError(.cannotFindHost), .speech)
        let facts = HomeStatus.Facts(keys: "\u{2303}\u{2325}Space", mayPaste: false, speech: .failed(blocked), cleanup: .notDownloaded, cleanupSize: "3 GB")
        let status = HomeStatus.make(facts)
        check("a blocked speech model is named before Accessibility, with Try Again", status.text.contains("huggingface.co") && status.action == .loadSpeech, status.text)
        let loading = [ModelState.notDownloaded, .downloading(0.2), .loading, .failed(blocked)].flatMap { speech in
            HomeStatus.problems(.init(keys: "\u{2303}\u{2325}Space", mayPaste: false, speech: speech, cleanup: .notDownloaded, cleanupSize: "3 GB")).map(\.text)
                .filter { $0.lowercased().contains("hold ") || $0.contains("Dictation works") }
        }
        check("nobody is told to hold the keys and talk while there is no speech model", loading.isEmpty, loading.first ?? "")
        // X10: after Try Again on a better network, or at the first start.
        let slow = HomeStatus.make(.init(keys: "\u{2303}\u{2325}Space", mayPaste: false, speech: .downloading(0.4), cleanup: .notDownloaded, cleanupSize: "3 GB"))
        check("the download of the speech model shows also without Accessibility, once",
            slow.progress == 0.4 && slow.text.contains("40%") && slow.action == .allowPaste && slow.other == .onlyCopy && slow.more.count == 1 && !slow.more[0].contains("40%"), "\(slow.text) \(slow.more)")
        // The width Home's first line has in a window of 780 points, beside its two buttons.
        func height(_ text: String) -> CGFloat {
            let line = HomeStatusLine(status: HomeStatus(text: text, action: .loadCleanup)) { Color.clear.frame(width: 190, height: 24) }.frame(width: 542)
            return NSHostingView(rootView: line).fittingSize.height
        }
        let long = ModelTrouble.onHome(ModelTrouble.sentence(URLError(.cannotFindHost), .cleanup), .cleanup)
        check("the longest sentence is whole in the smallest window", height(long) > height("One\nTwo\nThree") + 8, "\(height(long)) and \(height("One\nTwo\nThree")) for three lines")
    }

    private static func room(_ check: SafetyTests.Check) {
        func refusal(_ kind: ModelTrouble.Kind, _ size: Double, _ free: Double?) -> String? {
            do { try ModelTrouble.checkRoom(for: kind, size: size, free: free); return nil } catch { return ModelTrouble.sentence(error, kind) }
        }
        let small = refusal(.cleanup, 3, 1.25)
        check("too little room is said before the download, with both numbers", small == "The cleanup model needs 4 GB and this Mac has 1.2 GB free. Make room, then try again." || small?.contains("1.3 GB") == true, small ?? "nothing")
        check("enough room is no matter, and neither is a Mac that does not say", refusal(.speech, 0.6, 1.7) == nil && refusal(.speech, 0.6, nil) == nil, "")
        check("every cleanup model has its size", AppSettings.polishModels.compactMap(\.gigabytes) == [3, 1.6, 20], "\(AppSettings.polishModels.map(\.gigabytes))")
        check("this Mac says how much is free", ModelTrouble.freeSpace() ?? 0 > 0, "")
    }

    private static func network(_ check: SafetyTests.Check) {
        func http(_ text: String) -> Error { SottoError.message(text) }
        let cases: [(String, Error, ModelTrouble.Reason)] = [
            ("no network", URLError(.notConnectedToInternet), .offline),
            ("a name that is not found", DownloadError.downloadFailed(path: "a", underlying: URLError(.cannotFindHost)), .blocked),
            ("a company\u{2019}s own certificate", URLError(.serverCertificateUntrusted), .blocked),
            ("a page that says no", DownloadError.htmlErrorResponse(path: "a", snippet: "<html>"), .blocked),
            ("a refusal in words", http("HTTP error (Status 403): no"), .blocked),
            ("a slow network", DownloadError.stalled(path: "a", window: 30), .cutShort),
            ("a lost connection", NSError(domain: "x", code: 1, userInfo: [NSUnderlyingErrorKey: URLError(.networkConnectionLost)]), .cutShort),
            ("a full disk", CocoaError(.fileWriteOutOfSpace), .diskFull),
            ("anything else", DownloadError.modelNotFound(path: "a"), .other),
        ]
        for (name, error, wanted) in cases {
            let sentence = ModelTrouble.sentence(error, .speech)
            check("\(name) is told as it is", ModelTrouble.reason(error) == wanted && sentence.contains("speech model") && !sentence.contains("Status") && !sentence.contains("Error"), sentence)
        }
        let home = HomeStatus.make(.init(speech: .failed(ModelTrouble.sentence(URLError(.cannotFindHost), .speech))))
        check("Home names the site that is blocked and lets one try again", home.text.contains("huggingface.co") && home.action == .loadSpeech, home.text)
        let cleanup = HomeStatus.make(.init(cleanup: .failed(ModelTrouble.sentence(URLError(.cannotFindHost), .cleanup))))
        check("and for cleanup says that dictation works without it", cleanup.text.hasSuffix("Dictation works without it.") && cleanup.action == .loadCleanup, cleanup.text)
    }

    /// The way through the app, with a stand-in for the download.
    private static func download(_ model: AppModel, _ check: SafetyTests.Check) async {
        let saved = (model.speechModels, model.models.speech, model.models.speechName)
        defer { (model.speechModels, model.models.speech, model.models.speechName) = saved }
        model.models.speech = .notDownloaded
        model.speechModels = (isThere: { _ in false }, use: { _, _ in throw DownloadError.downloadFailed(path: "a", underlying: URLError(.cannotFindHost)) })
        await model.loadSpeechModel()
        var said = ""
        if case .failed(let text) = model.models.speech { said = text }
        check("a blocked first download ends in that sentence, not in the library\u{2019}s", said == ModelTrouble.sentence(URLError(.cannotFindHost), .speech), said)
        model.speechModels.use = { _, _ in }
        await model.loadSpeechModel()
        check("and Try Again on a better network gets it", model.models.speech == .ready, "\(model.models.speech)")
    }

    /// `--only first-start --audio <file>`: how long until the first sentence is
    /// there, with a real download. Point CFFIXED_USER_HOME and HOME at an empty
    /// folder, or it finds the model of this Mac.
    static func timed(_ model: AppModel, _ url: URL) async {
        let isNew = !Transcriber.isDownloaded
        let began = Date()
        func passed() -> String { String(format: "%.0f s", Date().timeIntervalSince(began)) }
        guard let sound = try? SelfTest.loadAudio(url) else { return print("INFO  cannot read \(url.lastPathComponent)") }
        let steps = Task { @MainActor in
            var last = ""
            while !Task.isCancelled {
                let now = HomeStatus.make(.init(cleanup: .notDownloaded, cleanupSize: "3 GB").with { $0.speech = model.models.speech }).text
                let kind = String(now.prefix { $0 != "," })
                if kind != last { print("INFO  after \(passed()): \(now)") }
                last = kind
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        await model.loadSpeechModel()
        try? await Task.sleep(nanoseconds: 300_000_000)
        steps.cancel()
        guard model.models.speech == .ready else { return print("INFO  stopped after \(passed()): \(model.models.speech)") }
        let heard = try? await model.transcriber.transcribe(sound)
        print("INFO  \(isNew ? "first start" : "model was here"): the first sentence after \(passed()): \(heard ?? "nothing")")
    }
}

private extension HomeStatus.Facts {
    func with(_ change: (inout Self) -> Void) -> Self {
        var facts = self
        change(&facts)
        return facts
    }
}
