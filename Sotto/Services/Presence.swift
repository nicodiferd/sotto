import CoreGraphics
import Foundation

/// Whether somebody works at this Mac. Only how long ago a key or the pointer
/// was used, and whether the screen is locked: macOS tells that to every app.
enum Presence {
    static let idleAfter = 600.0

    static func isAway(idle: Double, isLocked: Bool) -> Bool {
        // The key that locks the screen is one, too. And whoever types the password is back already.
        idle >= idleAfter || (isLocked && idle >= 30)
    }

    static var isAway: Bool { isAway(idle: idle, isLocked: isLocked) }

    /// Seconds since the last key, click or movement, also one that another program sent.
    static var idle: Double {
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return min(CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any), CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any))
    }

    static var isLocked: Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false }
}
