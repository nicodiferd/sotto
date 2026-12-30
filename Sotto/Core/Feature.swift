import SwiftUI

/// Something new since 3.0 that can be switched off again. Off is exactly
/// what 0.3.0 did. A lane lists its own in `Sotto/Features`.
struct Feature: Identifiable, Hashable, Sendable {
    enum Group: String, CaseIterable, Identifiable, Sendable {
        case hearing, cleanup, cursor, personal, notes, pill, screens
        var id: String { rawValue }
        var title: String {
            switch self {
            case .hearing: return "Hearing"
            case .cleanup: return "Cleanup"
            case .cursor: return "At the cursor"
            case .personal: return "Personal"
            case .notes: return "Meetings and notes"
            case .pill: return "While dictating"
            case .screens: return "Screens"
            }
        }
    }

    /// What the owner decided about it.
    enum Verdict: String, Codable, CaseIterable, Sendable { case none, keep, drop }

    /// Saved with the switch and in `DictationRun`: never change it, never use it again.
    let id: String
    let title: String
    /// One line that says what the owner notices.
    let line: String
    let group: Group
    var isOnByDefault = false
    var needsDownload = false
    /// What it measured against 3.0, with the size of the test: "Names right:
    /// 71 of 100, was 52 (100 clips)". Shown on the What's New page.
    var measured: String? = nil
    /// One line that tells the owner how to see it for themselves.
    var howToTry: String? = nil
    /// Where "Try it" goes: a tab ("history"), a place in Settings
    /// ("settings:cleanup"), or "trials", "quality", "choices".
    var opens: String? = nil

    static let all: [Feature] =
        hearingFeatures + cleanupFeatures + cursorFeatures + personalFeatures + notesFeatures + captionsFeatures + pillFeatures + screensFeatures

    fileprivate var onKey: SettingKey<Bool> { SettingKey("feature." + id, isOnByDefault) }
    /// The name its switch is stored under.
    var setting: String { onKey.stored }
    fileprivate var verdictKey: SettingKey<Verdict> { SettingKey("verdict." + id, .none) }
}

extension AppSettings {
    func isOn(_ feature: Feature) -> Bool { self[feature.onKey] }
    func setOn(_ feature: Feature, _ isOn: Bool) { self[feature.onKey] = isOn }
    /// For a switch: `Toggle(feature.title, isOn: settings.binding(for: feature))`.
    func binding(for feature: Feature) -> Binding<Bool> { binding(feature.onKey) }

    func verdict(_ feature: Feature) -> Feature.Verdict { self[feature.verdictKey] }
    func setVerdict(_ feature: Feature, _ verdict: Feature.Verdict) { self[feature.verdictKey] = verdict }

    /// One click back to 3.0. The verdicts stay.
    func turnEverythingOff() { Feature.all.filter(isOn).forEach { setOn($0, false) } }

    /// The ids of everything that is on, for the numbers kept per dictation.
    var featuresOn: [String] { featuresOn([:]) }

    /// The same for one dictation, whose sides in the trials count before the switches.
    func featuresOn(_ sides: Trial.Sides) -> [String] {
        Feature.all.filter { feature in
            Trial.all.first { $0.feature == feature }.map { $0.side(self, sides) == .b } ?? isOn(feature)
        }.map(\.id)
    }
}
