import AppKit
import Combine

/// The app the owner works in, for the menu bar and Settings, and the choices
/// they make for it.
@MainActor
final class AppPlaces: ObservableObject {
    private let store: Store
    private let settings: AppSettings
    /// The last app in front that was not Sotto, or the last site a dictation went to in it.
    @Published private(set) var current: AppPlace?
    /// The same cleanup was chosen by hand three times in this app.
    @Published private(set) var offer: (place: AppPlace, cleanup: AppProfile.Cleanup)?
    var onOffer: ((AppPlace, AppProfile.Cleanup) -> Void)?
    private var watch: AnyCancellable?

    init(store: Store, settings: AppSettings) {
        self.store = store
        self.settings = settings
    }

    func start() {
        guard !Practice.isOn else {
            current = AppPlace(id: "com.example.harborchat", name: "Harbor Chat", kind: .chat)
            return
        }
        look(NSWorkspace.shared.frontmostApplication)
        watch = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                Task { @MainActor in self?.look(app) }
            }
    }

    private func look(_ app: NSRunningApplication?) {
        guard let app, let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier else { return }
        see(AppPlace(id: id, name: app.localizedName ?? id, kind: AppKind(bundleID: id)))
    }

    /// Also called with the site a dictation went to.
    func see(_ place: AppPlace) {
        if place != current { current = place }
        if let offer, offer.place != place { self.offer = nil }
    }

    /// How a dictation into this window is treated, or nil while the switch is off.
    func profile(for context: DictationContext) -> AppProfile? {
        guard settings.isOn(.appProfiles) else { return nil }
        let choices = settings[.appChoices]
        guard let place = AppPlace(context) else {
            // An earlier dictation: only the name and the kind of its app are known.
            guard context.appName != nil || context.appKind != nil else { return nil }
            let known = choices.places.values.filter { $0.name == context.appName }
            return known.count == 1 ? choices.profile(known[0]) : choices.profile(AppGroup(context.appKind))
        }
        if place.kind != .browser, place.id.hasPrefix("site:") { see(place) }
        return choices.profile(place)
    }

    func set(_ profile: AppProfile?, for place: AppPlace) {
        settings[.appChoices].set(profile, for: place)
        if offer?.place == place { offer = nil }
        guard store.personal.habits.runs[place.id] != nil else { return }
        var habits = store.personal.habits
        habits.forget(place.id)
        store.personal.setHabits(habits)
    }

    /// The owner changed cleanup for all apps while in this one.
    func changedCleanup(to cleanup: AppProfile.Cleanup) {
        guard settings.isOn(.appProfiles), let place = current, settings[.appChoices].profile(place).cleanup != cleanup else { return }
        var habits = store.personal.habits
        let isEnough = habits.chose(cleanup, in: place.id)
        store.personal.setHabits(habits)
        guard isEnough else { return }
        offer = (place, cleanup)
        onOffer?(place, cleanup)
    }

    func acceptOffer() {
        guard let offer else { return }
        var profile = settings[.appChoices].profile(offer.place)
        profile.cleanup = offer.cleanup
        set(profile, for: offer.place)
    }
}
