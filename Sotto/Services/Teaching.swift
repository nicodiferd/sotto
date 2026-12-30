import AppKit
import ApplicationServices
import Carbon.HIToolbox
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let teach = Self("teach", default: .init(.t, modifiers: [.control, .option]))
}

/// Teaching Sotto one word: the right spelling, the way it was misheard, and
/// the last dictation put right.
@MainActor
final class Teaching: ObservableObject {
    private let store: Store
    private let controller: DictationController

    /// What Sotto wrote, a word or a few.
    @Published var wrong = ""
    @Published var right = ""
    /// The dictation the wrong word is taken from.
    @Published private(set) var last: Dictation?

    init(store: Store, controller: DictationController) {
        self.store = store
        self.controller = controller
    }

    /// `selected` is what is selected in the app in front, if that could be read.
    func begin(selected: String?) {
        last = store.items.first { $0.status == .done && !$0.unreadable && !$0.deliveredText.isEmpty }
        let picked = selected?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // A whole paragraph is not a word.
        wrong = picked.wordCount <= 5 && picked.count <= 60 ? picked : ""
        right = ""
        if wrong.isEmpty, let last { wrong = Self.doubtful(in: last.deliveredText, terms: store.terms) ?? "" }
    }

    /// The word that most likely is the wrong one: not everyday English and not in the Directory.
    static func doubtful(in text: String, terms: [VocabularyTerm]) -> String? {
        let known = Set(terms.map(\.key))
        let words = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { $0.count >= 3 && !English.isEveryday($0) && !known.contains(VocabularyText.key($0)) }
        return Set(words.map(VocabularyText.key)).count == 1 ? words[0] : nil
    }

    /// An ordinary word cannot be replaced every time. Then only the word is
    /// learned, and only this text is corrected.
    var isOrdinary: Bool { !wrong.trimmingCharacters(in: .whitespaces).isEmpty && English.isEveryday(wrong) }

    /// Whether the wrong word is replaced from now on. Not when it is everyday
    /// English, or a name or spelling of another entry: that would lose somebody.
    var isRule: Bool {
        let (wanted, was) = (right.trimmingCharacters(in: .whitespaces), wrong.trimmingCharacters(in: .whitespaces))
        return FixRule.isRule(was, for: wanted, terms: store.terms, isEveryday: English.isEverydayWord)
    }

    /// The other entry the wrong word belongs to.
    var owner: String? {
        let key = VocabularyText.key(wrong)
        guard !key.isEmpty else { return nil }
        return store.terms.first { term in
            term.key != VocabularyText.key(right) && ([term.text] + term.aliases + (term.formerNames ?? [])).contains { spelling in
                VocabularyText.key(spelling) == key || term.kind == .person && spelling.split(separator: " ").contains { VocabularyText.key(String($0)) == key }
            }
        }?.text
    }

    var isInLast: Bool { last.map { Self.replace(wrong, right, in: $0.deliveredText) != nil } ?? false }

    var canSave: Bool {
        let (wanted, was) = (right.trimmingCharacters(in: .whitespaces), wrong.trimmingCharacters(in: .whitespaces))
        return VocabularyText.key(wanted).count >= 2 && wanted != was
    }

    /// Saves the word and puts the last dictation right. Returns what to tell.
    @discardableResult
    func save() -> String? {
        guard canSave else { return nil }
        let (wanted, was) = (right.trimmingCharacters(in: .whitespaces), wrong.trimmingCharacters(in: .whitespaces))
        let key = VocabularyText.key(wanted)
        var term = store.terms.first { $0.key == key } ?? VocabularyTerm(text: wanted, source: .corrections, fixCase: !English.isEveryday(wanted))
        term.enabled = true
        // Only another way to write the same letters is a new spelling of the entry.
        if term.text != wanted { term.rename(to: wanted) }
        if !was.isEmpty, isRule {
            term.aliases = mergeAliases(term.aliases, [was], excluding: wanted)
            store.personal.allow(was, for: wanted)
        }
        store.saveTerms([term])
        store.personal.startAgain(term.id)
        if let last, !was.isEmpty, let text = Self.replace(was, wanted, in: last.deliveredText) { controller.saveEdit(last.id, text: text) }
        return "Learned \u{201C}\(wanted)\u{201D}"
    }

    /// Every whole occurrence, or nil when there is none.
    static func replace(_ wrong: String, _ right: String, in text: String) -> String? {
        let words = wrong.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !words.isEmpty, let regex = try? NSRegularExpression(
            pattern: "(?<![\\p{L}\\p{N}])" + words.joined(separator: "\\s+") + "(?![\\p{L}\\p{N}])", options: .caseInsensitive)
        else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard regex.firstMatch(in: text, range: range) != nil else { return nil }
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: NSRegularExpression.escapedTemplate(for: right))
    }

    // MARK: The selection in another app

    /// The selected text, or nil. Asks the other app off the main thread, waits
    /// at most a quarter of a second, and never reads a password field.
    static func selection() async -> String? {
        guard !Practice.isOn, !AppModel.isSelfTest, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
            let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier != Bundle.main.bundleIdentifier
        else { return nil }
        guard ContextReader.mayRead(app.bundleIdentifier, AppSettings.shared) else { return nil }
        let pid = app.processIdentifier
        return await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
                    var result: CFTypeRef?
                    return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
                }
                let application = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(application, 0.12)
                guard let focused = value(application, kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() else {
                    return done.resume(returning: nil)
                }
                let field = focused as! AXUIElement
                AXUIElementSetMessagingTimeout(field, 0.12)
                if value(field, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole as String { return done.resume(returning: nil) }
                done.resume(returning: value(field, kAXSelectedTextAttribute) as? String)
            }
        }
    }
}
