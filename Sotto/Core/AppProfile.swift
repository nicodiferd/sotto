import Foundation

/// How texts are treated in one app, or one kind of app.
struct AppProfile: Codable, Equatable, Sendable {
    enum Cleanup: String, Codable, CaseIterable, Identifiable, Sendable {
        /// As set for all apps.
        case usual, off, tidy, rewrite
        var id: String { rawValue }
        var title: String {
            switch self {
            case .usual: return "As in Settings"
            case .off: return "Off"
            case .tidy: return "Tidy"
            case .rewrite: return "Rewrite"
            }
        }
    }

    var cleanup = Cleanup.usual
    /// Off: the period at the end of a short message is left out.
    var finalPeriod = true
    /// Off: a list comes out as a sentence.
    var lists = true

    var style: AppSettings.CleanupStyle? {
        switch cleanup {
        case .tidy: return .tidy
        case .rewrite: return .rewrite
        default: return nil
        }
    }

    /// "Tidy, no final period"
    func summary(usual: String) -> String {
        var parts = [cleanup == .usual ? usual : cleanup == .off ? "No cleanup" : cleanup.title]
        if !finalPeriod { parts.append("no final period") }
        if !lists { parts.append("no lists") }
        return parts.joined(separator: ", ")
    }

    // MARK: What the text needs after cleanup

    /// Leaves the last period out of a short message, and turns lists into
    /// sentences, as chosen. Everything else stays.
    func finish(_ text: String, said: String) -> String {
        var text = text
        if !lists, !said.contains("\n") { text = Self.withoutLists(text) }
        if !finalPeriod { text = Self.withoutFinalPeriod(text) }
        return text
    }

    static func withoutFinalPeriod(_ text: String) -> String {
        guard text.hasSuffix("."), !text.hasSuffix(".."), !text.contains("\n") else { return text }
        let body = text.dropLast()
        let sentences = body.split { ".!?".contains($0) }.count
        guard sentences <= 3, let last = body.split(separator: " ").last?.lowercased() else { return text }
        // "at 5 p.m." and "etc." keep theirs.
        if last.contains(".") || ["etc", "inc", "ltd", "jr", "sr", "co", "approx", "min", "vs"].contains(last) { return text }
        return String(body)
    }

    static func withoutLists(_ text: String) -> String {
        let marker = try! NSRegularExpression(pattern: #"^\s*(?:[-*\x{2022}]|\d{1,2}[.)])\s+"#)
        var result: [String] = []
        var items: [String] = []
        func close() {
            guard !items.isEmpty else { return }
            let joined = items.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " .,;")) }.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
            if let before = result.last, before.hasSuffix(":") || before.hasSuffix(",") {
                result[result.count - 1] = before + " " + joined + "."
            } else {
                result.append(joined + ".")
            }
            items = []
        }
        for line in text.components(separatedBy: "\n") {
            let range = NSRange(line.startIndex..., in: line)
            if let match = marker.firstMatch(in: line, range: range), let end = Range(match.range, in: line)?.upperBound {
                items.append(String(line[end...]))
            } else if !(line.trimmingCharacters(in: .whitespaces).isEmpty && !items.isEmpty) {
                close()
                result.append(line)
            }
        }
        close()
        return result.joined(separator: "\n")
    }
}

/// Kinds of apps that start with the same choices.
enum AppGroup: String, Codable, CaseIterable, Identifiable, Sendable {
    case agents, chat, mail, notes, other
    var id: String { rawValue }

    init(_ kind: AppKind?) {
        switch kind {
        case .assistant, .code, .terminal: self = .agents
        case .chat: self = .chat
        case .mail: self = .mail
        case .notes: self = .notes
        default: self = .other
        }
    }

    var title: String {
        switch self {
        case .agents: return "Coding agents and terminals"
        case .chat: return "Chat"
        case .mail: return "Mail"
        case .notes: return "Notes and documents"
        case .other: return "Everything else"
        }
    }

    var start: AppProfile {
        self == .chat ? AppProfile(finalPeriod: false) : AppProfile()
    }
}

/// An app, or a website when the browser says which one it shows.
struct AppPlace: Codable, Equatable, Hashable, Identifiable, Sendable {
    /// The bundle id, or "site:" and its name.
    var id: String
    var name: String
    var kind: AppKind

    init(id: String, name: String, kind: AppKind) { (self.id, self.name, self.kind) = (id, name, kind) }

    init?(_ context: DictationContext) {
        guard let bundle = context.bundleID else { return nil }
        let kind = context.appKind ?? AppKind(bundleID: bundle)
        if kind == .browser, let site = Self.site(title: context.windowTitle, address: context.document) {
            self = site
        } else {
            self.init(id: bundle, name: context.appName ?? bundle, kind: kind)
        }
    }

    /// Sites with a clear purpose, by what stands in the title or the address.
    static func site(title: String?, address: String?) -> AppPlace? {
        let host = address.flatMap { URL(string: $0.contains("://") ? $0 : "https://" + $0)?.host()?.lowercased() }
        for site in sites {
            if let host {
                if site.hosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return AppPlace(id: "site:" + site.name, name: site.name, kind: site.kind) }
                continue
            }
            // A title ends with the site's name: "Inbox (3) - Gmail", "general | Team - Slack - Google Chrome".
            let parts = (title ?? "").components(separatedBy: CharacterSet(charactersIn: "|\u{2022}\u{00B7}"))
                .flatMap { $0.components(separatedBy: " - ") }.flatMap { $0.components(separatedBy: " \u{2013} ") }
                .flatMap { $0.components(separatedBy: " \u{2014} ") }.map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.suffix(3).contains(where: { $0.caseInsensitiveCompare(site.name) == .orderedSame }) || parts.count == 1 && parts[0] == site.name {
                return AppPlace(id: "site:" + site.name, name: site.name, kind: site.kind)
            }
        }
        return nil
    }

    private static let sites: [(name: String, kind: AppKind, hosts: [String])] = [
        ("Gmail", .mail, ["mail.google.com"]),
        ("Outlook", .mail, ["outlook.live.com", "outlook.office.com", "outlook.office365.com"]),
        ("Slack", .chat, ["app.slack.com", "slack.com"]),
        ("Discord", .chat, ["discord.com"]),
        ("WhatsApp", .chat, ["web.whatsapp.com"]),
        ("Messenger", .chat, ["messenger.com"]),
        ("Microsoft Teams", .chat, ["teams.microsoft.com", "teams.live.com"]),
        ("ChatGPT", .assistant, ["chatgpt.com"]),
        ("Claude", .assistant, ["claude.ai"]),
        ("Gemini", .assistant, ["gemini.google.com"]),
        ("Notion", .notes, ["notion.so"]),
        ("Google Docs", .notes, ["docs.google.com"]),
    ]
}

/// What the owner chose, and which profile that makes for a place.
struct AppChoices: Codable, Equatable {
    var groups: [String: AppProfile] = [:]
    var apps: [String: AppProfile] = [:]
    /// Names and kinds of the apps above, to list them.
    var places: [String: AppPlace] = [:]

    func profile(_ group: AppGroup) -> AppProfile { groups[group.rawValue] ?? group.start }
    func profile(_ place: AppPlace) -> AppProfile { apps[place.id] ?? profile(AppGroup(place.kind)) }

    mutating func set(_ profile: AppProfile?, for place: AppPlace) {
        apps[place.id] = profile
        places[place.id] = profile == nil ? nil : place
    }

    mutating func set(_ profile: AppProfile, for group: AppGroup) { groups[group.rawValue] = profile == group.start ? nil : profile }
}

extension SettingKey where Value == AppChoices {
    static let appChoices = SettingKey("personal.apps", AppChoices())
}

/// The cleanup choices the owner made by hand, per app, to offer to keep one.
struct AppHabits: Codable, Equatable {
    /// How often in a row the same choice was made, by place.
    struct Run: Codable, Equatable { var cleanup: AppProfile.Cleanup; var times: Int }
    var runs: [String: Run] = [:]
    static let enough = 3

    /// True when this is the third time.
    mutating func chose(_ cleanup: AppProfile.Cleanup, in place: String) -> Bool {
        var run = runs[place] ?? Run(cleanup: cleanup, times: 0)
        run = run.cleanup == cleanup ? Run(cleanup: cleanup, times: run.times + 1) : Run(cleanup: cleanup, times: 1)
        runs[place] = run
        return run.times == Self.enough
    }

    mutating func forget(_ place: String) { runs[place] = nil }
}
