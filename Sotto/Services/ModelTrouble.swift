import FluidAudio
import Foundation

/// Why a model is not there, in one plain sentence each: too little room, no
/// network, a network that blocks huggingface.co, or a download that was cut
/// short. Said on Home and in Settings, next to Try Again.
enum ModelTrouble {
    enum Kind: String, CaseIterable {
        case speech = "speech model", cleanup = "cleanup model", notes = "notes model"
    }

    enum Reason: Equatable {
        case offline, blocked, cutShort, diskFull, other
    }

    /// Too little room, noticed before anything is downloaded.
    struct NoRoom: LocalizedError, Equatable {
        var kind: Kind
        var needs: Double
        var free: Double
        var errorDescription: String? {
            "The \(kind.rawValue) needs \(ModelTrouble.gigabytes(needs)) and this Mac has \(ModelTrouble.gigabytes(free)) free. Make room, then try again."
        }
    }

    /// In GB. Besides the files there has to be room to unpack them, and for the Mac itself.
    static let spare = 1.0

    static func gigabytes(_ size: Double) -> String {
        size < 0.05 ? "nothing" : String(format: size < 9.95 && (size * 10).rounded() != (size.rounded() * 10) ? "%.1f GB" : "%.0f GB", size)
    }

    /// What this Mac would give to something its owner asked for, in GB. Nil when macOS does not say.
    static func freeSpace() -> Double? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let bytes = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, bytes > 0 else { return nil }
        return Double(bytes) / 1e9
    }

    /// Before a download. `size` is what is downloaded, in GB.
    static func checkRoom(for kind: Kind, size: Double, free: Double? = freeSpace()) throws {
        guard let free, free < size + spare else { return }
        throw NoRoom(kind: kind, needs: size + spare, free: free)
    }

    static func reason(_ error: Error) -> Reason {
        var next: Error? = error
        for _ in 0..<6 {
            guard let now = next else { break }
            if let known = now as? DownloadError {
                switch known {
                case .downloadFailed(_, let underlying):
                    next = underlying
                    continue
                case .stalled: return .cutShort
                // A page instead of a file: the company's own "not allowed", or a sign-in for the Wi-Fi.
                case .htmlErrorResponse, .invalidResponse, .networkDisabled: return .blocked
                default: return .other
                }
            }
            let plain = now as NSError
            if plain.domain == NSURLErrorDomain {
                switch URLError.Code(rawValue: plain.code) {
                case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return .offline
                case .networkConnectionLost, .timedOut: return .cutShort
                case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                    .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired,
                    .userAuthenticationRequired, .badServerResponse, .cannotParseResponse, .httpTooManyRedirects, .redirectToNonExistentLocation, .appTransportSecurityRequiresSecureConnection:
                    return .blocked
                default: break
                }
            }
            if plain.domain == NSCocoaErrorDomain, plain.code == NSFileWriteOutOfSpaceError { return .diskFull }
            if plain.domain == NSPOSIXErrorDomain, plain.code == Int(ENOSPC) { return .diskFull }
            next = plain.userInfo[NSUnderlyingErrorKey] as? Error
        }
        // The other library says it only in words: "HTTP error (Status 403): ...".
        let words = String(describing: error)
        if ["403", "407", "451", "511"].contains(where: { words.contains("Status \($0)") }) || words.contains("<html") { return .blocked }
        return .other
    }

    /// One or two sentences, and what still works.
    static func sentence(_ error: Error, _ kind: Kind) -> String {
        if let room = error as? NoRoom { return room.localizedDescription }
        let what = kind.rawValue
        switch reason(error) {
        case .offline: return "This Mac is offline, so the \(what) could not be downloaded."
        case .blocked: return "This network does not let Sotto reach huggingface.co, where the \(what) comes from. Try another one, such as your phone\u{2019}s."
        case .cutShort: return "The download of the \(what) was cut short. Try again when the network is better."
        case .diskFull: return "This Mac ran out of room for the \(what). Make some, then try again."
        case .other: return "The \(what) did not load."
        }
    }

    /// For Home: what is wrong, and for cleanup that dictation goes on without it.
    static func onHome(_ sentence: String, _ kind: Kind) -> String {
        let known = sentence.contains(kind.rawValue) ? sentence : "The \(kind.rawValue) did not load."
        return kind == .cleanup ? known + " Dictation works without it." : known
    }
}
