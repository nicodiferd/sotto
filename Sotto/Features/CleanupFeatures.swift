import Foundation

/// The cleanup lane's switches. With all of them off a dictation is cleaned
/// exactly as in 0.3.0 (`CleanupPlan.three`).
extension Feature {
    static let cleanupPrompt = Feature(
        id: "cleanup.prompt", title: "Better cleanup",
        line: "Gets slips of the tongue, numbers and lists right more often.", group: .cleanup, isOnByDefault: true)
    static let cleanupGuard = Feature(
        id: "cleanup.guard", title: "Cleanup keeps your meaning",
        line: "A changed number, name or \u{201C}not\u{201D} is usually put back the way you said it.", group: .cleanup, isOnByDefault: true)
    static let cleanupPieces = Feature(
        id: "cleanup.pieces", title: "Long dictations in pieces",
        line: "Long dictations keep their end and your wording.", group: .cleanup, isOnByDefault: true)
    static let cleanupWarm = Feature(
        id: "cleanup.warm", title: "Cleanup starts at once",
        line: "The text appears sooner after you let go of the key.", group: .cleanup, isOnByDefault: true)
    static let cleanupQuick = Feature(
        id: "cleanup.quick", title: "Leave clean sentences alone",
        line: "A short sentence that needs no fixing is pasted right away.", group: .cleanup, isOnByDefault: true)
    static let cleanupEarly = Feature(
        id: "cleanup.early", title: "Clean while I talk",
        line: "Finished sentences are cleaned before you stop, so long dictations arrive sooner. Needs Listen ahead.", group: .cleanup, isOnByDefault: true)
    static let cleanupTakeBack = Feature(
        id: "cleanup.takeBack", title: "Say \u{201C}scratch that\u{201D}",
        line: "Said on its own, it removes the sentence before it. History keeps what you said.", group: .cleanup, isOnByDefault: true)
    static let cleanupApps = Feature(
        id: "cleanup.apps", title: "Mail looks like mail",
        line: "In mail the greeting and the sign-off stand on their own lines.", group: .cleanup, isOnByDefault: true)
    static let cleanupHabits = Feature(
        id: "cleanup.habits", title: "Follow my fixes",
        line: "A word you fixed in two dictations is written your way after that.", group: .cleanup, isOnByDefault: true)

    static let cleanupFeatures: [Feature] = [
        cleanupPrompt, cleanupGuard, cleanupPieces, cleanupWarm, cleanupQuick, cleanupEarly, cleanupTakeBack, cleanupApps, cleanupHabits,
    ]
}
