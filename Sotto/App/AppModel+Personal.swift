import Combine
import Foundation
import KeyboardShortcuts

/// The parts that know the owner: their project, their apps, their words.
@MainActor
final class PersonalModel {
    let projects: ProjectContext
    let places: AppPlaces
    let learner: QuietLearner
    let teachPanel: TeachPanelController
    fileprivate var watches: Set<AnyCancellable> = []

    init(store: Store, settings: AppSettings, controller: DictationController, isBusy: @escaping () -> Bool) {
        teachPanel = TeachPanelController(teaching: Teaching(store: store, controller: controller), settings: settings) { [weak controller] in
            controller?.say($0)
        }
        projects = ProjectContext(settings: settings, personal: store.personal)
        places = AppPlaces(store: store, settings: settings)
        learner = QuietLearner(store: store, settings: settings, project: projects, isBusy: isBusy)
    }
}

extension AppModel {
    /// Connects them to the dictation. In the practice copy they show made-up data.
    func startPersonal() {
        let (projects, places) = (personal.projects, personal.places)
        controller.onStart = { reading in
            projects.refresh()
            // The words for this window are looked up while the owner still talks.
            Task { _ = projects.words(for: await reading.value()) }
        }
        controller.completeContext = { [personalStore = store.personal, meetings] context in
            var context = context
            // The project of now says nothing about a dictation from before.
            var words = context.isPast ? nil : projects.words(for: context)
            if let project = words?.project, let known = personalStore.projectNames[project] {
                words?.allowed = known.allowed
                words?.refused = known.refused
            }
            if !context.isPast { personalStore.projectWords = words }
            // After the names on screen, those are nearer, and before the project's.
            if !context.isPast {
                let people = meetings.peopleNearby()
                if !people.isEmpty { context.names = (context.names ?? []) + people }
            }
            if let words {
                context.project = words.project
                context.projectWords = words
                context.names = (context.names ?? []) + words.listen
            }
            context.profile = places.profile(for: context)
            return context
        }
        places.onOffer = { [weak self] place, cleanup in
            self?.controller.say("Always \(cleanup == .off ? "no cleanup" : cleanup.title) in \(place.name)? See the menu bar")
        }
        projects.onChange = { [weak self] in Task { await self?.syncVocabulary() } }
        personal.learner.writer = { [weak self] in
            guard let self else { return }
            await AboutWriter.propose(store: self.store, cleaner: self.cleaner, isReady: self.models.polish == .ready)
        }
        store.personal.$justStopped.compactMap { $0 }.sink { [weak self] term in
            self?.controller.say("No longer listening for \u{201C}\(term.text)\u{201D}")
            Task { await self?.syncVocabulary() }
        }.store(in: &personal.watches)
        store.personal.$justRefused.compactMap { $0 }.sink { [weak self] form in
            self?.controller.say("\u{201C}\(form)\u{201D} stays as you say it")
            Task { await self?.syncVocabulary() }
        }.store(in: &personal.watches)
        // Never in the practice copy: it takes no key of the owner's.
        if !Practice.isOn {
            personal.teachPanel.whenFree = { [weak controller] in if let controller { controller.whenFree($0) } else { $0() } }
            KeyboardShortcuts.onKeyDown(for: .teach) { [weak self] in self?.personal.teachPanel.open() }
            if !settings.isOn(.teach) { ShortcutKeys.release(.teach) }
        }
        // Switches take effect at once.
        settings.objectWillChange.debounce(for: .milliseconds(300), scheduler: RunLoop.main).sink { [weak self] _ in
            guard let self else { return }
            let now = [self.settings.isOn(.projectWords), self.settings.isOn(.listening), self.settings.isOn(.teach)]
            guard now != self.personalSwitches else { return }
            self.personalSwitches = now
            if !Practice.isOn { if now[2] { Hotkeys.take(.teach) } else { ShortcutKeys.release(.teach) } }
            projects.refresh(force: true)
            Task { await self.syncVocabulary() }
        }.store(in: &personal.watches)
        personalSwitches = [settings.isOn(.projectWords), settings.isOn(.listening), settings.isOn(.teach)]
        if settings.isOn(.listening) { Task { [store] in await store.personal.seedUses() } }
        places.start()
        projects.refresh()
        personal.learner.start()
    }

    /// The words the speech model listens for, in the order they get a place.
    func listeningPlan() -> Listening.Plan {
        // 4.0 compares every word with what was heard, so there is a place for all.
        let limit = settings.isOn(.names) ? 100_000 : Transcriber.maxBoostTerms
        guard settings.isOn(.listening) else {
            let before = Listening.asBefore(store.terms)
            let guests = projectGuests(known: store.terms)
            var plan = Listening.Plan(terms: Array((guests + before).prefix(limit)))
            for (index, term) in before.enumerated() { plan.states[term.id] = index + guests.count < limit ? .listening : .waiting }
            return plan
        }
        return Listening.plan(
            terms: store.terms, uses: store.personal.uses, project: settings.isOn(.projectWords) ? personal.projects.words?.listen ?? [] : [],
            limit: limit)
    }

    private func projectGuests(known: [VocabularyTerm]) -> [VocabularyTerm] {
        guard settings.isOn(.projectWords), let words = personal.projects.words else { return [] }
        let keys = Set(known.map(\.key))
        return words.listen.filter { !keys.contains(VocabularyText.key($0)) }.prefix(Transcriber.maxBoostTerms / 3).map { VocabularyTerm(text: $0) }
    }
}
