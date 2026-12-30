import Foundation
import KeyboardShortcuts

/// A setting that goes along in a `WordsFile`. Folders, microphones, models,
/// how long recordings are kept and everything about permissions stay behind:
/// they belong to one Mac.
@MainActor
struct CarriedSetting {
    let name: String
    /// What the owner chose, or nil when it is as Sotto came.
    let chosen: (AppSettings) -> Data?
    /// False when this Mac cannot read the value.
    let write: (AppSettings, Data) -> Bool
    let clear: (AppSettings) -> Void

    static func plain<Value: Codable & Equatable>(_ name: String, _ path: ReferenceWritableKeyPath<AppSettings, Value>, usual: Value) -> CarriedSetting {
        CarriedSetting(
            name: name,
            chosen: { $0[keyPath: path] == usual ? nil : try? JSONEncoder().encode($0[keyPath: path]) },
            write: { settings, data in
                guard let value = try? JSONDecoder().decode(Value.self, from: data) else { return false }
                settings[keyPath: path] = value
                return true
            },
            clear: { settings in
                settings[keyPath: path] = usual
                settings.defaults.removeObject(forKey: name)
            })
    }

    static func key<Value: Codable & Equatable>(_ key: SettingKey<Value>) -> CarriedSetting {
        CarriedSetting(
            name: key.stored,
            chosen: { $0[key] == key.defaultValue ? nil : try? JSONEncoder().encode($0[key]) },
            write: { settings, data in
                guard let value = try? JSONDecoder().decode(Value.self, from: data) else { return false }
                settings[key] = value
                return true
            },
            clear: { $0.reset(key) })
    }

    static let all: [CarriedSetting] = [
        plain("modifierChordEnabled", \.modifierChordEnabled, usual: true),
        plain("playSounds", \.playSounds, usual: true),
        plain("autoPaste", \.autoPaste, usual: true),
        plain("cleanupEnabled", \.cleanupEnabled, usual: true),
        plain("cleanupStyle", \.cleanupStyle.rawValueForFile, usual: AppSettings.CleanupStyle.tidy.rawValue),
        plain("pauseMediaWhileDictating", \.pauseMediaWhileDictating, usual: true),
        plain("vocabularyBoost", \.vocabularyBoost, usual: true),
        plain("meetingEchoCancellation", \.meetingEchoCancellation, usual: true),
        plain("meetingPromptEnabled", \.meetingPromptEnabled, usual: true),
        plain("learnOwnVoice", \.learnOwnVoice, usual: true),
        plain("liveNames", \.liveNames, usual: true),
        key(.afterPaste), key(.neverReadApps), key(.sendWordsApps),
        key(.pillLook), key(.pillPlace), key(.pillSize), key(.pillDelay), key(.editPreview),
        key(.startSound), key(.soundSet), key(.soundVolume),
        key(.notesLength), key(.captionLook), key(.captionSize),
    ] + Feature.all.filter { !$0.needsDownload }.map { key(SettingKey<Bool>("feature." + $0.id, $0.isOnByDefault)) }
}

/// What the last file added on this Mac, so that it can be taken out again.
/// One sealed row in `PersonalStore`.
struct BroughtWords: Codable, Equatable {
    var at = Date()
    /// New entries, as they were added.
    var words: [VocabularyTerm] = []
    /// New misheard spellings of entries that were here, by entry id.
    var misheard: [String: [String]] = [:]
    var snippets: [Snippet] = []
    var groups: [String: AppProfile] = [:]
    var apps: [String: AppProfile] = [:]
    var settings: [String: Data] = [:]
    /// The new keys, and those from before.
    var shortcuts: [String: Keys] = [:]
    struct Keys: Codable, Equatable { var new: [Int]; var old: [Int] }

    var isEmpty: Bool {
        words.isEmpty && misheard.isEmpty && snippets.isEmpty && groups.isEmpty && apps.isEmpty && settings.isEmpty && shortcuts.isEmpty
    }

    /// Asked in Settings, where the row stays for months: nothing brings the words back but the file.
    var question: String { "Remove \(summary) from this Mac? What you changed since stays. To have them again you need the file and its passphrase." }

    /// "3 words and names, 1 snippet and 2 switches"
    var summary: String {
        WordsMove.list([
            (words.count, "word or name", "words and names"), (misheard.values.reduce(0) { $0 + $1.count }, "misheard spelling", "misheard spellings"),
            (snippets.count, "snippet", "snippets"), (groups.count + apps.count, "style for an app", "styles for apps"),
            (settings.count, "setting", "settings"), (shortcuts.count, "shortcut", "shortcuts"),
        ])
    }
}

/// Takes the owner's words to another Mac, and brings them in there. Bringing
/// in only adds: what is on this Mac already stays as it is.
@MainActor
enum WordsMove {
    nonisolated static func list(_ parts: [(count: Int, one: String, many: String)]) -> String {
        parts.filter { $0.count > 0 }.map { counted($0.count, $0.one, $0.many) }.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    }

    static func summary(_ file: WordsFile) -> String {
        list([
            (file.words.count, "word or name", "words and names"), (file.words.reduce(0) { $0 + $1.misheard.count }, "misheard spelling", "misheard spellings"),
            (file.snippets.count, "snippet", "snippets"), (file.styles.groups.count + file.styles.apps.count, "style for an app", "styles for apps"),
            (file.settings.count, "setting", "settings"), (file.shortcuts.count, "shortcut", "shortcuts"),
        ])
    }

    // MARK: Out

    static func pack(_ store: Store, _ settings: AppSettings, now: Date = Date()) -> WordsFile {
        var file = WordsFile()
        let personal = store.personal
        let fromMail = Set(personal.mail.terms.keys)
        file.words = store.terms.filter { $0.source != .mail && !fromMail.contains($0.id) }.map { term in
            let use = personal.uses[term.id]
            return .init(
                text: term.text, misheard: term.aliases, kind: term.kind, source: term.source, pack: term.pack, isOn: term.enabled, fixCase: term.fixCase,
                pinned: term.isPinned, weight: ((use?.weight(at: now) ?? 0) * 100).rounded() / 100, stopped: use?.stopped == true)
        }
        file.snippets = personal.snippets.map { .init(phrase: $0.phrase, text: $0.text) }
        file.styles = settings[.appChoices]
        for setting in CarriedSetting.all { file.settings[setting.name] = setting.chosen(settings) }
        let emptied = settings[.emptiedShortcuts]
        for (name, _) in ShortcutKeys.first + ShortcutKeys.added {
            let keys = ShortcutKeys.keyboard.get(name)
            // Sotto emptied it because two had the same keys. The owner did not.
            if keys != name.defaultShortcut, !(keys == nil && emptied[name.rawValue] != nil) { file.shortcuts[name.rawValue] = numbers(keys) }
        }
        return file
    }

    private static func numbers(_ keys: KeyboardShortcuts.Shortcut?) -> [Int] { keys.map { [$0.carbonKeyCode, $0.carbonModifiers] } ?? [] }
    private static func keys(_ numbers: [Int]) -> KeyboardShortcuts.Shortcut? {
        numbers.count == 2 ? .init(carbonKeyCode: numbers[0], carbonModifiers: numbers[1]) : nil
    }

    // MARK: In

    /// Adds what is not here yet, and remembers it for `takeBack`.
    @discardableResult
    static func bringIn(_ file: WordsFile, _ store: Store, _ settings: AppSettings, now: Date = Date()) -> BroughtWords {
        var brought = BroughtWords(at: now)
        words(file, store, &brought, now)
        let personal = store.personal
        for one in file.snippets where !one.text.isEmpty && one.phrase.count <= Snippets.longestPhrase && one.text.count <= Snippets.longestText {
            let said = Snippets.words(one.phrase)
            guard !said.isEmpty, !(personal.snippets + brought.snippets).contains(where: { Snippets.words($0.phrase) == said }) else { continue }
            brought.snippets.append(Snippet(phrase: one.phrase, text: one.text, createdAt: now))
        }
        var choices = settings[.appChoices]
        for (group, style) in file.styles.groups where choices.groups[group] == nil && AppGroup(rawValue: group) != nil {
            choices.groups[group] = style
            brought.groups[group] = style
        }
        for (app, style) in file.styles.apps where choices.apps[app] == nil {
            guard let place = file.styles.places[app] else { continue }
            choices.set(style, for: place)
            brought.apps[app] = style
        }
        for setting in CarriedSetting.all {
            // Chosen here means that it stays, also when it was put back to what it was at first.
            guard let value = file.settings[setting.name], !settings.isStored(setting.name) else { continue }
            if setting.write(settings, value) { brought.settings[setting.name] = setting.chosen(settings) }
        }
        brought.shortcuts = newShortcuts(file)
        // Written first: something nobody can take out again would be worse than one thing less.
        personal.setBrought(brought.isEmpty ? personal.brought : brought)
        if choices != settings[.appChoices] { settings[.appChoices] = choices }
        store.saveTerms(brought.words)
        store.saveTerms(store.terms.compactMap { term in
            guard let more = brought.misheard[term.id] else { return nil }
            var term = term
            term.aliases += more
            return term
        })
        let known = Dictionary(file.words.map { (VocabularyText.key($0.text), $0) }) { first, _ in first }
        var uses: [String: WordUse] = [:]
        for term in brought.words {
            guard let word = known[term.key], word.weight > 0 || word.stopped else { continue }
            var use = WordUse(weight: min(max(0, word.weight), 10_000), weighedAt: now)
            if word.stopped { (use.stopped, use.undone) = (true, WordUse.mostUndone) }
            uses[term.id] = use
        }
        personal.setUses(uses)
        if !brought.snippets.isEmpty { personal.save(personal.snippets + brought.snippets) }
        set(brought.shortcuts.mapValues(\.new), settings)
        return brought
    }

    private static func words(_ file: WordsFile, _ store: Store, _ brought: inout BroughtWords, _ now: Date) {
        // Two entries must not claim the same spelling: whoever is here first keeps it.
        var texts = Dictionary(store.terms.map { ($0.key, $0.id) }) { first, _ in first }
        var taken = Set(store.terms.flatMap { $0.aliases.map(VocabularyText.key) })
        let written = Set(store.terms.map { $0.text.lowercased() })
        func fits(_ text: String) -> Bool { !VocabularyText.key(text).isEmpty && text.count <= 200 && !text.contains(where: \.isNewline) }
        let words = file.words.filter { fits($0.text) }
        let coming = Set(words.map { VocabularyText.key($0.text) })
        for word in words {
            let key = VocabularyText.key(word.text)
            let isHere = texts[key]
            guard isHere != nil || !taken.contains(key) else { continue }
            var forms = mergeAliases([], word.misheard.filter(fits), excluding: word.text).filter { spelling in
                let form = VocabularyText.key(spelling)
                return !written.contains(spelling.lowercased()) && (form == key || texts[form] == nil && !coming.contains(form) && !taken.contains(form)) && !store.personal.isRefused(spelling, for: word.text)
            }
            if let id = isHere {
                // The same word twice in one file adds nothing the second time.
                guard let term = store.terms.first(where: { $0.id == id }) else { continue }
                let all = mergeAliases(term.aliases, forms, excluding: term.text)
                forms = Array(all.dropFirst(mergeAliases(term.aliases, [], excluding: term.text).count))
                if !forms.isEmpty { brought.misheard[id] = forms }
            } else {
                var term = VocabularyTerm(text: word.text, aliases: forms, source: word.source, enabled: word.isOn, createdAt: now, fixCase: word.fixCase, kind: word.kind)
                term.pack = word.pack
                if word.pinned { term.pinned = true }
                brought.words.append(term)
                texts[key] = term.id
            }
            taken.formUnion(forms.map(VocabularyText.key))
        }
    }

    /// Keys for shortcuts that are as Sotto came, and that no other one of Sotto's has.
    private static func newShortcuts(_ file: WordsFile) -> [String: BroughtWords.Keys] {
        let names = (ShortcutKeys.first + ShortcutKeys.added).map(\.name)
        var now = Dictionary(uniqueKeysWithValues: names.map { ($0.rawValue, numbers(ShortcutKeys.keyboard.get($0))) })
        let before = now
        for name in names where before[name.rawValue] == numbers(name.defaultShortcut) {
            if let new = file.shortcuts[name.rawValue], new.isEmpty || keys(new) != nil { now[name.rawValue] = new }
        }
        // Whoever brings keys that another one has goes back, until all of them are apart.
        while let clash = names.first(where: { name in
            let own = now[name.rawValue] ?? []
            return own != before[name.rawValue] && !own.isEmpty && names.contains { $0 != name && now[$0.rawValue] == own }
        }) { now[clash.rawValue] = before[clash.rawValue] }
        return now.filter { $0.value != before[$0.key] }.reduce(into: [:]) { $0[$1.key] = .init(new: $1.value, old: before[$1.key] ?? []) }
    }

    private static func set(_ shortcuts: [String: [Int]], _ settings: AppSettings) {
        guard !shortcuts.isEmpty else { return }
        for (name, _) in ShortcutKeys.first + ShortcutKeys.added {
            if let new = shortcuts[name.rawValue] { ShortcutKeys.keyboard.set(name, keys(new)) }
        }
        ShortcutKeys.settle(settings)
        settings.objectWillChange.send()
    }

    // MARK: And back

    /// Takes out what the last file added. What the owner has changed since is theirs and stays.
    static func takeBack(_ store: Store, _ settings: AppSettings) {
        let personal = store.personal
        guard let brought = personal.brought else { return }
        store.finishRemoving()
        let here = Dictionary(store.terms.map { ($0.id, $0) }) { first, _ in first }
        // Nobody said Never to them: they may be brought in again.
        store.deleteTerms(Set(brought.words.filter { here[$0.id] == $0 }.map(\.id)), forgettingVoices: false)
        store.saveTerms(brought.misheard.compactMap { id, forms in
            guard var term = here[id] else { return nil }
            term.aliases.removeAll(where: forms.contains)
            return term == here[id] ? nil : term
        })
        let snippets = personal.snippets.filter { one in !brought.snippets.contains { $0.id == one.id && $0.phrase == one.phrase && $0.text == one.text } }
        if snippets != personal.snippets { personal.save(snippets) }
        var choices = settings[.appChoices]
        for (group, style) in brought.groups where choices.groups[group] == style { choices.groups[group] = nil }
        for (app, style) in brought.apps where choices.apps[app] == style { (choices.apps[app], choices.places[app]) = (nil, nil) }
        if choices != settings[.appChoices] { settings[.appChoices] = choices }
        for setting in CarriedSetting.all {
            if let value = brought.settings[setting.name], same(setting.chosen(settings), value) { setting.clear(settings) }
        }
        let names = Dictionary(uniqueKeysWithValues: (ShortcutKeys.first + ShortcutKeys.added).map { ($0.name.rawValue, $0.name) })
        set(brought.shortcuts.filter { name, keys in names[name].map { numbers(ShortcutKeys.keyboard.get($0)) == keys.new } ?? false }.mapValues(\.old), settings)
        personal.setBrought(nil)
    }

    /// The same value, whatever the order it was written in.
    private static func same(_ one: Data?, _ two: Data) -> Bool {
        guard let one, let a = try? JSONSerialization.jsonObject(with: one, options: .fragmentsAllowed) as? NSObject,
            let b = try? JSONSerialization.jsonObject(with: two, options: .fragmentsAllowed) as? NSObject
        else { return false }
        return a == b
    }
}

extension AppSettings {
    /// Whether anything was ever chosen here, by the owner or a file. What Sotto comes with does not count.
    func isStored(_ name: String) -> Bool {
        let domain = Practice.isOn ? Practice.bundleID : AppModel.isSelfTest ? Self.selfTestSuite : Bundle.main.bundleIdentifier
        return domain.flatMap { defaults.persistentDomain(forName: $0)?[name] } != nil
    }
}

private extension AppSettings.CleanupStyle {
    var rawValueForFile: String {
        get { rawValue }
        set { self = Self(rawValue: newValue) ?? self }
    }
}
