import Foundation

/// Which project is being worked on, and its names. Everything read is in
/// memory only and goes when the switch goes off.
@MainActor
final class ProjectContext: ObservableObject {
    /// Saved sealed: a word for automatic and off, or a folder, which may be a client's name.
    enum Choice: Equatable {
        case automatic, off
        case fixed(String)

        init(_ saved: String) { self = saved == "off" ? .off : saved.isEmpty ? .automatic : .fixed(saved) }
        var saved: String {
            switch self {
            case .automatic: return ""
            case .off: return "off"
            case .fixed(let path): return path
            }
        }
    }

    private let settings: AppSettings
    private let personal: PersonalStore
    /// The last touched first.
    @Published private(set) var repos: [ProjectReader.Repo] = []
    @Published private(set) var current: ProjectReader.Repo?
    /// Names of the current project, once they are read.
    @Published private(set) var words: ProjectWords?
    /// Called when other words are to be listened for.
    var onChange: (() -> Void)?

    private struct Known { var words: ProjectWords; var touched: Date; var readAt = Date() }
    /// A project an agent works in changes all the time. Reading it again can wait a little.
    private static let staysFresh = 5.0 * 60
    private var known: [String: Known] = [:]
    private var reading = Set<String>()
    private var lookedAt = Date.distantPast
    private var looking: Task<Void, Never>?
    /// A disk that does not answer must not end this for good.
    private static let patience = 30.0
    /// A title that names a project counts until another one does, or for this long.
    private var namedAt = Date.distantPast
    private static let namedFor = 30.0 * 60

    init(settings: AppSettings, personal: PersonalStore) {
        self.settings = settings
        self.personal = personal
        // The first days of 4.0 kept it readable in the preferences.
        let old = settings[.projectChoice]
        guard !old.isEmpty else { return }
        if personal.projectChoice.isEmpty { personal.setProjectChoice(old) }
        settings.reset(.projectChoice)
    }

    var isOn: Bool { settings.isOn(.projectWords) && choice != .off }

    var choice: Choice {
        get { Choice(personal.projectChoice) }
        set {
            personal.setProjectChoice(newValue.saved)
            objectWillChange.send()
            namedAt = .distantPast
            choose(nil)
        }
    }

    /// Looks for projects that were touched. At most once a minute.
    func refresh(force: Bool = false) {
        guard isOn else { return drop() }
        let since = Date().timeIntervalSince(lookedAt)
        guard looking == nil || since > Self.patience, force || since > 60 else { return }
        let round = Date()
        lookedAt = round
        let folders = settings.projectFolders
        looking = Task { [weak self] in
            let found = await Task.detached(priority: .utility) { ProjectReader.repos(in: folders) }.value
            guard let self, self.lookedAt == round else { return }
            self.looking = nil
            guard self.isOn else { return self.drop() }
            if found != self.repos { self.repos = found }
            self.choose(nil)
        }
    }

    /// Waits for a look around that is going on. For the self test.
    func settle() async {
        while looking != nil || !reading.isEmpty { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    private func drop() {
        guard current != nil || words != nil || !known.isEmpty else { return }
        (current, words, known, repos) = (nil, nil, [:], [])
        onChange?()
    }

    /// The names for a dictation into this window. What is not read yet is
    /// read for the next one: a dictation never waits for it.
    func words(for context: DictationContext) -> ProjectWords? {
        guard isOn else { return nil }
        choose(context)
        return words
    }

    private func choose(_ context: DictationContext?) {
        guard isOn else { return drop() }
        var next = current.flatMap { now in repos.first { $0.root == now.root } }
        switch choice {
        case .fixed(let path):
            next = repos.first { $0.root.path == path }
        case .automatic:
            if let context, let named = ProjectReader.named(in: context, repos, isEveryday: English.isEveryday) {
                namedAt = Date()
                next = named
            } else if Date().timeIntervalSince(namedAt) > Self.namedFor, let newest = repos.first {
                // Two projects in turn (an agent works in one of them) do not flap.
                if next == nil || newest.touched.timeIntervalSince(next!.touched) > Self.namedFor { next = newest }
            }
        case .off: next = nil
        }
        let changed = next?.root != current?.root
        if next != current { current = next }
        if changed { show(next.flatMap { known[$0.root.path]?.words }) }
        if let next { read(next) }
    }

    private func show(_ new: ProjectWords?) {
        guard new != words else { return }
        words = new
        onChange?()
    }

    private func read(_ repo: ProjectReader.Repo) {
        let path = repo.root.path
        if let there = known[path], there.touched == repo.touched || Date().timeIntervalSince(there.readAt) < Self.staysFresh { return }
        guard reading.insert(path).inserted else { return }
        Task { [weak self] in
            let raw = await Task.detached(priority: .utility) { ProjectReader.read(repo) }.value
            let words = await ProjectReader.words(raw)
            guard let self else { return }
            self.reading.remove(path)
            guard self.isOn else { return }
            self.known[path] = Known(words: words, touched: repo.touched)
            // A handful is enough, the last ones used.
            if self.known.count > 6, let old = self.known.keys.first(where: { $0 != path && $0 != self.current?.root.path }) { self.known[old] = nil }
            if self.current?.root == repo.root { self.show(words) }
        }
    }

    /// "Working on: sotto (four-personal)"
    var title: String? {
        guard let current else { return nil }
        return current.folder == current.name ? current.name : "\(current.name) (\(current.folder))"
    }
}

extension SettingKey where Value == String {
    /// Only read, to move it to the sealed store. See `ProjectContext.Choice`.
    static let projectChoice = SettingKey("personal.project", "")
}

extension SettingKey where Value == [String] {
    /// Folders to look for projects in, next to the one from 3.0.
    static let moreProjectFolders = SettingKey("personal.projectFolders", [])
}

extension AppSettings {
    var projectFolders: [URL] {
        var seen = Set<String>()
        // The practice copy only has its own folder.
        let more = Practice.isOn ? [] : self[.moreProjectFolders].map { URL(fileURLWithPath: $0, isDirectory: true) }
        return ([projectsFolder] + more).filter { seen.insert($0.standardizedFileURL.path).inserted }
    }
}
