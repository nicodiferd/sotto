import AppKit
import ApplicationServices

/// `Sotto --probe-app [--after 3] [--times 1]`: what the app in front lets
/// Sotto see. Prints yes or no and lengths, never text, titles or names. It
/// changes nothing, except that an Electron app is asked to open up, as in a
/// dictation.
enum ProbeCommand {
    @MainActor
    static func runIfAsked() {
        let arguments = CommandLine.arguments
        guard arguments.contains("--probe-app") else { return }
        guard !Practice.isOn else {
            print("The practice copy looks at no app.")
            exit(2)
        }
        func number(_ flag: String, _ usual: Int) -> Int {
            arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? Int(arguments[$0 + 1]) : nil } ?? usual
        }
        guard AXIsProcessTrusted() else {
            print("""
                No Accessibility access here. macOS judges a command by the app it was started from: allow your terminal in
                System Settings, Privacy & Security, Accessibility, or start Sotto itself with
                  open -n -a Sotto --stdout "$(tty)" --args --probe-app
                """)
            exit(1)
        }
        let wait = min(max(number("--after", 3), 0), 60)
        for round in 0..<min(max(number("--times", 1), 1), 50) {
            print("\(round == 0 ? "" : "\n")Click into the text field to try. Looking in \(wait) s.")
            fflush(stdout)
            // The run loop has to turn, or the app in front would be the one from the start.
            RunLoop.current.run(until: Date().addingTimeInterval(Double(wait)))
            print(probe())
        }
        exit(0)
    }

    private static func probe() -> String {
        guard let app = NSWorkspace.shared.frontmostApplication else { return "No app in front" }
        let id = app.bundleIdentifier
        if FieldReader.isSecureInputOn { return "\(id ?? "app"): secure input is on, Sotto reads nothing now" }
        let began = Date()
        let reading = ContextReading(DictationContext(bundleID: id))
        let node = AXNode.app(app.processIdentifier)
        let deadline = began.addingTimeInterval(ContextReader.limit)
        let field = Electron.focused(in: node, pid: app.processIdentifier, until: deadline)
        ContextReader.look(node, field: field, bundleID: id, names: true, until: deadline, reading)
        let took = Date().timeIntervalSince(began)
        return report(reading.current, field: field, app: id, milliseconds: Int(took * 1_000))
    }

    /// Yes, no and lengths. Nothing in here may print what was read.
    static func report(_ found: DictationContext, field: FieldNode?, app: String?, milliseconds: Int) -> String {
        func line(_ name: String, _ isThere: Bool, _ detail: String = "") -> String {
            name.padding(toLength: 22, withPad: " ", startingAt: 0) + (isThere ? "yes" : "no") + (detail.isEmpty ? "" : "  (\(detail))")
        }
        func size(_ text: String?) -> String { "\((text ?? "").count) characters" }
        let kind: String
        switch found.field {
        case .text: kind = "text"
        case .search: kind = "search or address"
        case .secure: kind = "password, not read"
        case .notText: kind = "takes no text"
        case .unknown, nil: kind = "cannot tell"
        }
        return [
            "\(app ?? "unknown app"), kind \(app.map { AppKind(bundleID: $0).rawValue } ?? "other"), read in \(milliseconds) ms",
            line("Field found", field != nil, kind),
            line("Text before cursor", found.before != nil, size(found.before)),
            line("Text after cursor", found.after != nil, size(found.after)),
            line("Selection", !(found.selection ?? "").isEmpty, size(found.selection)),
            line("Selection settable", field?.isSettable(kAXSelectedTextRangeAttribute) ?? false, "needed to swap"),
            line("Window title", found.windowTitle != nil, size(found.windowTitle)),
            line("Document or address", found.document != nil),
            line("Names in the window", found.names != nil, "\(found.names?.count ?? 0)"),
        ].joined(separator: "\n")
    }
}
