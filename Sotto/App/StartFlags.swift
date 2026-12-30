import Foundation

/// The very first look at how Sotto was started, before the guard, the history,
/// the Keychain or a window. A flag Sotto does not know must never open the app:
/// `Sotto --help` once did, next to the owner's own.
enum StartFlags {
    enum Answer: Equatable {
        /// The app, or a command it knows.
        case start
        case help
        case unknown(String)
    }

    /// Every command, as `OnlyOne.commands` lists them, with what it does.
    static let usage: [(command: String, line: String)] = [
        ("--selftest", "checks on a throwaway folder and key; --selftest --list-sections names them"),
        ("--practice", "the practice copy on made-up data (use scripts/practice.sh)"),
        ("--meetings", "reads the meetings, changes nothing; also --notes, --transcript, --draft-notes"),
        ("--probe-app", "what the app in front lets Sotto see"),
        ("--verdicts", "what was kept and dropped"),
        ("--trials", "how the tests of two ways stand"),
        ("--replay", "goes over dictations again, changes nothing"),
        ("--learn", "adds words from your data to the Directory; --dry-run only lists them"),
    ]

    /// What macOS and Xcode pass has one dash (-NSDocumentRevisionsDebugMode, -AppleLanguages,
    /// -psn_0_1234) and starts the app. Next to a command, its own flags are its own business.
    static func answer(_ arguments: [String]) -> Answer {
        let arguments = arguments.dropFirst()
        if arguments.contains(where: ["--help", "-help", "-h"].contains) { return .help }
        guard !arguments.contains(where: OnlyOne.commands.contains), let flag = arguments.first(where: { $0.hasPrefix("--") }) else { return .start }
        return .unknown(flag)
    }

    static var text: String {
        "Sotto without a flag opens the app. Commands:\n" + usage.map { "  \($0.command.padding(toLength: 12, withPad: " ", startingAt: 0))  \($0.line)" }.joined(separator: "\n") + "\n"
    }

    /// Comes back only when Sotto may start.
    static func atStart() {
        switch answer(CommandLine.arguments) {
        case .start: return
        case .help:
            FileHandle.standardOutput.write(Data(text.utf8))
            exit(0)
        case .unknown(let flag):
            FileHandle.standardError.write(Data("Sotto does not know \(flag). Nothing was opened.\n\(text)".utf8))
            exit(2)
        }
    }
}
