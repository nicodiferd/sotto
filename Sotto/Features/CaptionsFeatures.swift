import Foundation

/// The switches of the captions.
extension Feature {
    static let captions = Feature(
        id: "captions.meeting", title: "Captions during a meeting",
        line: "A small window over the call shows the words of both sides as they are said. It opens by itself with a meeting. If you share your whole screen, others may see it.",
        group: .notes, isOnByDefault: true,
        howToTry: "Start a meeting, or open the practice copy and click New Meeting.", opens: "settings:captions")
    static let captionsOpen = Feature(
        id: "captions.opens", title: "Captions open with the meeting",
        line: "Off, they wait for the shortcut or the menu bar.",
        group: .notes, isOnByDefault: true,
        howToTry: "Start a meeting and look at the bottom of the screen.", opens: "settings:captions")
    static let captionsAlone = Feature(
        id: "captions.alone", title: "Captions without a meeting",
        line: "For a video, a talk or a call you do not want to keep. Nothing is saved. Control-Option-C shows or hides captions, Control-Option-M the last half minute.",
        group: .notes, isOnByDefault: true,
        howToTry: "Play a video and choose Start Captions in the menu bar.", opens: "settings:captions")

    static let captionsFeatures: [Feature] = [captions, captionsOpen, captionsAlone]
}

enum CaptionLook: String, Codable, CaseIterable, Identifiable {
    case auto, dark, light
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "Like the Mac"
        case .dark: return "Dark"
        case .light: return "Light"
        }
    }
}

extension SettingKey where Value == CaptionLook {
    static let captionLook = SettingKey("captions.look", .auto)
}

extension SettingKey where Value == Double {
    static let captionSize = SettingKey("captions.size", 22)
}

extension SettingKey where Value == Bool {
    /// The window has said once how to keep it from opening by itself.
    static let captionsExplained = SettingKey("captions.explained", false)
    /// Without a meeting: the microphone as well as the sound of the Mac.
    static let captionMicrophone = SettingKey("captions.microphone", false)
    /// Without a meeting: they are there whenever Sotto is.
    static let captionsAtStart = SettingKey("captions.atStart", false)
}

extension SettingKey where Value == [String: [Double]] {
    /// Where the window stands and how large it is, by display.
    static let captionFrames = SettingKey("captions.frames", [:])
}
