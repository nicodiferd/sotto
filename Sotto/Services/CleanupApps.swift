import Foundation

/// One short extra line for the kind of app a dictation goes to. Every line has to earn its place in
/// `--bench cleanup --app`.
enum CleanupApps {
    static func line(for kind: AppKind?) -> String? {
        switch kind {
        case .mail:
            return "This is an email. When a greeting or a sign-off was said, it stands on a line of its own with an empty line between it and the text. Never add one that was not said."
        // Lines for coding tools ("keep every technical word") and notes ("lists are
        // welcome") were tried: they spoiled counted lists and helped nothing.
        case .notes, .terminal, .code, .assistant: return nil
        // The last period of a chat message belongs to the style of the app (`AppProfile`).
        case .chat, .browser, .other, nil: return nil
        }
    }
}
