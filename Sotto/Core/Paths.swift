import Foundation

/// Where Sotto keeps its data. Everything lives under one folder so that
/// "delete everything" and backups have a single place to look.
enum Paths {
    /// Set by the self test so it never touches real user data.
    static var overrideRoot: URL?

    static var root: URL {
        if let overrideRoot { return overrideRoot }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Sotto", isDirectory: true)
    }

    static var database: URL { root.appendingPathComponent("sotto.sqlite") }
    static var audioDir: URL { root.appendingPathComponent("audio", isDirectory: true) }
    static var defaultBackupDir: URL { root.appendingPathComponent("backups", isDirectory: true) }

    static func audioFile(_ name: String) -> URL { audioDir.appendingPathComponent(name) }

    /// Meeting audio has its own folder: the dictation sweep clears anything
    /// in `audioDir` that no dictation points to.
    static var meetingAudioDir: URL { root.appendingPathComponent("meetings", isDirectory: true) }
    static func meetingAudioFile(_ name: String) -> URL { meetingAudioDir.appendingPathComponent(name) }

    /// Creates the data folders, readable by this user only.
    static func ensure() throws {
        let fm = FileManager.default
        for dir in [root, audioDir, meetingAudioDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    static func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    static func restrictToOwner(_ url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

enum SottoError: LocalizedError {
    case modelNotReady
    case noInputDevice
    case message(String)

    var errorDescription: String? {
        switch self {
        case .modelNotReady: return "The model is not ready yet."
        case .noInputDevice: return "No microphone is available."
        case .message(let text): return text
        }
    }
}

extension String {
    var wordCount: Int {
        split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }
}
