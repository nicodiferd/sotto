import SwiftUI

/// In the menu bar: how texts are treated in the app in front, and the project.
struct PersonalMenu: View {
    @ObservedObject var places: AppPlaces
    @ObservedObject var projects: ProjectContext
    @ObservedObject var settings = AppSettings.shared

    var body: some View {
        if settings.isOn(.appProfiles), let place = places.current {
            Menu("In \(place.name): \(settings[.appChoices].profile(place).summary(usual: Self.usual(settings)))") {
                AppProfileChoices(place: place, places: places)
            }
            if let offer = places.offer {
                Button("Always Use \(offer.cleanup == .off ? "No Cleanup" : offer.cleanup.title) in \(offer.place.name)") { places.acceptOffer() }
            }
        }
        if settings.isOn(.projectWords) {
            Menu("Working on: \(title)") {
                Picker("Project", selection: Binding(get: { projects.choice.saved }, set: { projects.choice = .init($0) })) {
                    Text("Automatic").tag("")
                    ForEach(choices, id: \.root) { repo in
                        Text(repo.folder == repo.name ? repo.name : "\(repo.name) (\(repo.folder))").tag(repo.root.path)
                    }
                    Text("Off").tag("off")
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
    }

    private var title: String {
        if projects.choice == .off { return "Off" }
        return projects.title ?? "No project"
    }

    /// The last ten, and the fixed one.
    private var choices: [ProjectReader.Repo] {
        let recent = Array(projects.repos.prefix(10))
        guard case .fixed(let path) = projects.choice, !recent.contains(where: { $0.root.path == path }),
            let fixed = projects.repos.first(where: { $0.root.path == path })
        else { return recent }
        return recent + [fixed]
    }

    static func usual(_ settings: AppSettings) -> String { settings.cleanupEnabled ? settings.cleanupStyle.title : "No cleanup" }
}

/// The choices for one app, in a menu.
struct AppProfileChoices: View {
    let place: AppPlace
    @ObservedObject var places: AppPlaces
    @ObservedObject var settings = AppSettings.shared

    private func binding<Value>(_ path: WritableKeyPath<AppProfile, Value>) -> Binding<Value> {
        Binding(
            get: { settings[.appChoices].profile(place)[keyPath: path] },
            set: {
                var profile = settings[.appChoices].profile(place)
                profile[keyPath: path] = $0
                places.set(profile, for: place)
            })
    }

    var body: some View {
        Picker("Cleanup", selection: binding(\.cleanup)) {
            ForEach(AppProfile.Cleanup.allCases) { choice in
                Text(choice == .usual ? "As in Settings (\(PersonalMenu.usual(settings)))" : choice.title).tag(choice)
            }
        }
        .pickerStyle(.inline)
        Divider()
        Toggle("Final Period in Short Messages", isOn: binding(\.finalPeriod))
        Toggle("Lists", isOn: binding(\.lists))
        if settings.isOn(.cursorSendWords), !place.id.hasPrefix("site:") {
            Toggle("Say \u{201C}Send It\u{201D} to Send", isOn: Binding(
                get: { settings[.sendWordsApps].contains(place.id) },
                set: { isOn in
                    settings[.sendWordsApps].removeAll { $0 == place.id }
                    if isOn { settings[.sendWordsApps].append(place.id) }
                }))
        }
        if settings[.appChoices].apps[place.id] != nil {
            Divider()
            Button("Same as Other \(AppGroup(place.kind).title)") { places.set(nil, for: place) }
        }
    }
}
