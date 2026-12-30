import SwiftUI

/// How texts are treated in each kind of app, and in apps with choices of their own.
struct AppsSection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        if settings.isOn(.appProfiles) { AppsList(places: model.personal.places) }
    }
}

private struct AppsList: View {
    @ObservedObject var places: AppPlaces
    @EnvironmentObject private var settings: AppSettings

    private var own: [AppPlace] {
        settings[.appChoices].places.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        Section {
            ForEach(AppGroup.allCases) { group in
                ProfileRow(title: group.title, profile: Binding(
                    get: { settings[.appChoices].profile(group) }, set: { settings[.appChoices].set($0, for: group) }))
            }
        } header: {
            Text("Cleanup by app")
        } footer: {
            Text("For one app, use the Sotto menu while you are in it.")
        }
        if !own.isEmpty {
            Section("Apps with their own choices") {
                ForEach(own) { place in
                    ProfileRow(
                        title: place.name,
                        profile: Binding(get: { settings[.appChoices].profile(place) }, set: { places.set($0, for: place) }),
                        onRemove: { places.set(nil, for: place) })
                }
            }
        }
    }
}

private struct ProfileRow: View {
    let title: String
    @Binding var profile: AppProfile
    var onRemove: (() -> Void)?
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        LabeledContent(title) {
            Menu(profile.summary(usual: PersonalMenu.usual(settings))) {
                Picker("Cleanup", selection: $profile.cleanup) {
                    ForEach(AppProfile.Cleanup.allCases) { choice in
                        Text(choice == .usual ? "As in Settings (\(PersonalMenu.usual(settings)))" : choice.title).tag(choice)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Toggle("Final Period in Short Messages", isOn: $profile.finalPeriod)
                Toggle("Lists", isOn: $profile.lists)
                if let onRemove {
                    Divider()
                    Button("Remove These Choices", action: onRemove)
                }
            }
            .fixedSize()
            .accessibilityLabel(title)
        }
    }
}
