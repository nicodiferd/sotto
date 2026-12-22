import AppKit
import CoreServices

/// Pauses Spotify and Apple Music while the microphone is open, then resumes
/// only the players it paused. A player that was already paused stays paused.
///
/// Players are driven with raw Apple Events on a private serial queue, so a
/// slow or hung player can never delay recording, and pause and resume always
/// run in the order they were asked for.
final class MediaPauser {
    struct Player: Equatable {
        let name: String
        let bundleID: String
        /// Four-letter suite of the player's own play and pause commands.
        let suite: String
    }

    static let players = [
        Player(name: "Spotify", bundleID: "com.spotify.client", suite: "spfy"),
        Player(name: "Music", bundleID: "com.apple.Music", suite: "hook"),
    ]

    enum Permission {
        case allowed, denied, notAsked, notRunning
    }

    private let queue = DispatchQueue(label: "app.sotto.media")
    /// Players this object paused and still owes a resume. Only touched on `queue`.
    private var paused: [Player] = []

    func pause() {
        queue.async { [self] in
            for player in Self.players where Self.isRunning(player) && Self.isPlaying(player) {
                if Self.command("Paus", to: player) { paused.append(player) }
            }
        }
    }

    func resume() {
        queue.async { [self] in
            for player in paused where Self.isRunning(player) {
                _ = Self.command("Play", to: player)
            }
            paused.removeAll()
        }
    }

    /// Asks macOS for permission to control each player that is open now, so
    /// the one-time prompt shows up from Settings instead of mid-dictation.
    /// macOS can only ask about apps that are running.
    func requestPermission(completion: @escaping @MainActor ([String: Permission]) -> Void) {
        queue.async {
            var result: [String: Permission] = [:]
            for player in Self.players {
                result[player.name] = Self.permission(for: player, ask: true)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    // MARK: Apple Events

    private static func isRunning(_ player: Player) -> Bool {
        !Practice.isOn && !NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID).isEmpty
    }

    private static func permission(for player: Player, ask: Bool) -> Permission {
        guard isRunning(player) else { return .notRunning }
        let target = NSAppleEventDescriptor(bundleIdentifier: player.bundleID)
        guard let address = target.aeDesc else { return .notAsked }
        let status = AEDeterminePermissionToAutomateTarget(
            address, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
        switch status {
        case noErr: return .allowed
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(procNotFound): return .notRunning
        default: return .notAsked
        }
    }

    /// `player state is playing`, read as the `pPlS` property of the application.
    private static func isPlaying(_ player: Player) -> Bool {
        guard let property = NSAppleEventDescriptor.record().coerce(toDescriptorType: DescType(typeObjectSpecifier))
        else { return false }
        property.setDescriptor(
            NSAppleEventDescriptor(typeCode: DescType(typeProperty)), forKeyword: AEKeyword(keyAEDesiredClass))
        property.setDescriptor(
            NSAppleEventDescriptor(enumCode: DescType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
        property.setDescriptor(NSAppleEventDescriptor(typeCode: code("pPlS")), forKeyword: AEKeyword(keyAEKeyData))
        property.setDescriptor(NSAppleEventDescriptor.null(), forKeyword: AEKeyword(keyAEContainer))

        let reply = send(
            eventClass: AEEventClass(kAECoreSuite), eventID: AEEventID(kAEGetData), to: player,
            directObject: property)
        return reply?.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.enumCodeValue == code("kPSP")
    }

    private static func command(_ eventID: String, to player: Player) -> Bool {
        send(eventClass: code(player.suite), eventID: code(eventID), to: player) != nil
    }

    /// Sends one event and waits briefly for the reply. Returns nil on any
    /// failure, including a reply that carries an error number.
    private static func send(
        eventClass: AEEventClass, eventID: AEEventID, to player: Player,
        directObject: NSAppleEventDescriptor? = nil
    ) -> NSAppleEventDescriptor? {
        let event = NSAppleEventDescriptor(
            eventClass: eventClass, eventID: eventID,
            targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: player.bundleID),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if let directObject { event.setParam(directObject, forKeyword: AEKeyword(keyDirectObject)) }
        guard let reply = try? event.sendEvent(options: [.waitForReply], timeout: 2) else {
            return nil
        }
        if let error = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber)), error.int32Value != 0 {
            return nil
        }
        return reply
    }

    static func code(_ text: String) -> FourCharCode {
        text.utf8.prefix(4).reduce(0) { $0 << 8 | FourCharCode($1) }
    }
}
