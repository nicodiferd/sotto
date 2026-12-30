import Foundation

/// The pill lane's switches: what is seen, heard and felt while talking.
/// Declared as `static let`, so code can say `settings.isOn(.name)`.
extension Feature {
    static let pillEscapeStops = Feature(
        id: "pill.escapeStops", title: "Escape stops a text that is on its way",
        line: "After you let go, Escape keeps the text in History, until the pill offers to paste it as heard.", group: .pill, isOnByDefault: true)
    static let pillArming = Feature(
        id: "pill.arming", title: "Dim until the microphone answers",
        line: "The pill stays dim and its clock waits until the microphone delivers sound.",
        group: .pill, isOnByDefault: true)
    static let pillSettles = Feature(
        id: "pill.settles", title: "No pill for a stray tap",
        line: "The pill appears a moment after the press, so a single tap or another shortcut no longer flashes it.",
        group: .pill, isOnByDefault: true)
    static let pillStays = Feature(
        id: "pill.stays", title: "One place per dictation",
        line: "The pill keeps its display from the press to the end, wherever the mouse goes.",
        group: .pill, isOnByDefault: true)
    static let pillNotHearing = Feature(
        id: "pill.notHearing", title: "Says when it hears nothing",
        line: "After 3 seconds without a voice the pill names the microphone.",
        group: .pill, isOnByDefault: true)
    static let pillEndings = Feature(
        id: "pill.endings", title: "Endings that say what happened",
        line: "Pasted, Pasted as heard, or Copied with the key to press, instead of always Pasted.",
        group: .pill, isOnByDefault: true)
    static let pillSkipCleanup = Feature(
        id: "pill.skipCleanup", title: "A way out of slow cleanup",
        line: "When cleanup takes longer than 3 seconds, Escape pastes the text as heard.",
        group: .pill, isOnByDefault: true)
    static let pillControls = Feature(
        id: "pill.controls", title: "Buttons on the pill",
        line: "Point at the pill to stop, cancel, undo or fix. Drag it to move it.",
        group: .pill, isOnByDefault: true)
    static let pillCancelCare = Feature(
        id: "pill.cancelCare", title: "A cancel can be taken back",
        line: "Cancelling more than 30 seconds asks once, and every cancel offers Undo for a while.",
        group: .pill, isOnByDefault: true)
    static let pillLiveWords = Feature(
        id: "pill.liveWords", title: "Words while you talk",
        line: "Your last two lines appear above the pill as you talk.",
        group: .pill, isOnByDefault: true)
    static let pillMicFollows = Feature(
        id: "pill.micFollows", title: "Goes on when the microphone changes",
        line: "When a microphone is unplugged or falls silent, another one takes over and what you said is kept.",
        group: .pill, isOnByDefault: true)
    static let pillEarlySpeech = Feature(
        id: "pill.earlySpeech", title: "Talk before the model is loaded",
        line: "Right after launch a dictation is recorded and written out a moment later.",
        group: .pill, isOnByDefault: true)
    static let pillShortSays = Feature(
        id: "pill.shortSays", title: "Too short or too quiet says so",
        line: "The pill says so when a recording was too short or too quiet.",
        group: .pill, isOnByDefault: true)
    static let pillHandsFreeAsks = Feature(
        id: "pill.handsFreeAsks", title: "Hands-free asks after a long silence",
        line: "A hands-free recording that hears nothing for a minute asks whether it is still wanted, and stops after three.",
        group: .pill, isOnByDefault: true)
    static let pillMicOrder = Feature(
        id: "pill.micOrder", title: "Microphones in your order",
        line: "Uses the first connected microphone on your list.",
        group: .pill)
    static let pillMenu = Feature(
        id: "pill.menu", title: "A menu bar menu that pastes",
        line: "A recent dictation is pasted into the app in front on a click, with its time and app, plus microphones and Fix Last.",
        group: .pill, isOnByDefault: true)
    static let pillSounds = Feature(
        id: "pill.sounds", title: "Sounds you can tell apart",
        line: "Start, finished, failed and cancelled each have their own sound, soft or classic, with a volume.",
        group: .pill, isOnByDefault: true)
    static let pillSpeaks = Feature(
        id: "pill.speaks", title: "VoiceOver hears the pill",
        line: "Recording, finished and every notice are announced to VoiceOver.",
        group: .pill, isOnByDefault: true)
    static let editByVoice = Feature(
        id: "pill.editByVoice", title: "Edit by voice",
        line: "Select text, hold the key and say \u{201C}shorter\u{201D} or \u{201C}make it a list\u{201D}. Can get a translation wrong.",
        group: .pill)
    static let quickNote = Feature(
        id: "pill.quickNote", title: "Quick note",
        line: "A shortcut opens a floating note you can dictate into.",
        group: .pill)

    static let pillFeatures: [Feature] = [
        pillEscapeStops, pillArming, pillSettles, pillStays, pillNotHearing, pillEndings, pillSkipCleanup, pillControls, pillCancelCare,
        pillLiveWords, pillMicFollows, pillEarlySpeech, pillShortSays, pillHandsFreeAsks, pillMicOrder, pillMenu,
        pillSounds, pillSpeaks, editByVoice, quickNote,
    ]
}

/// Choices that are not on or off.
enum PillLook: String, Codable, CaseIterable, Identifiable {
    /// As in 3.0, but better.
    case classic
    /// Bolder: a tile with the level as one moving shape.
    case bold
    var id: String { rawValue }
    var title: String { self == .classic ? "Classic" : "Bold" }
}

enum PillPlace: String, Codable, CaseIterable, Identifiable {
    case bottom, top, cursor
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bottom: return "Bottom of the screen"
        case .top: return "Top, under the menu bar"
        case .cursor: return "Near the text cursor"
        }
    }
}

enum PillSize: String, Codable, CaseIterable, Identifiable {
    case regular, small
    var id: String { rawValue }
    var title: String { self == .regular ? "Regular" : "Small" }
}

extension SettingKey where Value == PillLook {
    static let pillLook = SettingKey("pill.look", .classic)
}

extension SettingKey where Value == PillPlace {
    static let pillPlace = SettingKey("pill.place", .bottom)
}

extension SettingKey where Value == PillSize {
    static let pillSize = SettingKey("pill.size", .regular)
}

extension SettingKey where Value == Int {
    /// Milliseconds the pill waits after the press: 0, 150 or 300.
    static let pillDelay = SettingKey("pill.delay", 150)
}

extension SettingKey where Value == [String: [Double]] {
    /// Where the pill was dragged to, per display: the middle of the pill as
    /// a share of the display's width and height.
    static let pillSpots = SettingKey("pill.spots", [:])
}
