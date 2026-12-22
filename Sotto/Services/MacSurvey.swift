import Foundation

/// Finds the software this Mac's owner works with: installed apps, tools
/// installed on request with Homebrew, and what their projects depend on.
///
/// Only names are read (folder names, package names in manifests), on this
/// Mac, read-only. Nothing is copied and nothing leaves the Mac.
enum MacSurvey {
    struct Software: Identifiable, Hashable, Sendable {
        var id: String { key }
        let key: String
        var name: String
        var isApp = false
        var isTool = false
        /// How many of the user's projects depend on it.
        var projects = 0
        /// Dictations and Claude Code sessions that mention it.
        var said = 0
        var typed = 0
        /// Already in the Directory.
        var known = false

        var mentions: Int { said + typed }

        var evidence: String {
            var parts: [String] = []
            if isApp { parts.append("an app on this Mac") }
            if isTool { parts.append("installed with Homebrew") }
            if projects > 0 { parts.append("used in \(projects) project\(projects == 1 ? "" : "s")") }
            if said > 0 { parts.append("said in \(said) dictation\(said == 1 ? "" : "s")") }
            if typed > 0 { parts.append("typed in \(typed) Claude Code session\(typed == 1 ? "" : "s")") }
            return parts.joined(separator: " · ")
        }
    }

    // MARK: Reading (any thread)

    /// Everything found, by letters-only key. `folders` lets the self test point at a sample tree.
    static func read(
        projectsFolder: URL?,
        appFolders: [URL] = [
            URL(fileURLWithPath: "/Applications"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
        ],
        brewPrefixes: [URL] = [URL(fileURLWithPath: "/opt/homebrew"), URL(fileURLWithPath: "/usr/local")]
    ) -> [String: Software] {
        guard !Practice.isOn else { return [:] }
        var found: [String: Software] = [:]
        func note(_ raw: String, _ change: (inout Software) -> Void) {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = VocabularyText.key(name)
            guard key.count >= 3, key.count <= 40, key.contains(where: \.isLetter) else { return }
            var entry = found[key] ?? Software(key: key, name: name)
            // An app's own name is the best spelling there is.
            change(&entry)
            found[key] = entry
        }
        let fm = FileManager.default

        for folder in appFolders {
            for item in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where item.hasSuffix(".app") {
                let name = String(item.dropLast(4))
                note(name) {
                    $0.isApp = true
                    $0.name = name
                }
            }
        }

        for prefix in brewPrefixes {
            let casks = prefix.appendingPathComponent("Caskroom")
            for item in (try? fm.contentsOfDirectory(atPath: casks.path)) ?? [] where !item.hasPrefix(".") {
                note(packageName(item)) { $0.isTool = true }
            }
            // Formulae pulled in as dependencies are not something the user chose or talks about.
            let cellar = prefix.appendingPathComponent("Cellar")
            for item in (try? fm.contentsOfDirectory(atPath: cellar.path)) ?? [] where !item.hasPrefix(".") {
                let versions = (try? fm.contentsOfDirectory(atPath: cellar.appendingPathComponent(item).path)) ?? []
                let requested = versions.contains { version in
                    let receipt = cellar.appendingPathComponent(item).appendingPathComponent(version)
                        .appendingPathComponent("INSTALL_RECEIPT.json")
                    guard let data = try? Data(contentsOf: receipt),
                        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                    else { return false }
                    return json["installed_on_request"] as? Bool == true
                }
                if requested { note(packageName(item)) { $0.isTool = true } }
            }
        }

        if let projectsFolder {
            for names in projectDependencies(in: projectsFolder) {
                for name in names { note(name) { $0.projects += 1 } }
            }
        }
        return found
    }

    /// "postgresql@16" is "postgresql"; "@anthropic-ai/sdk" is "anthropic-ai".
    static func packageName(_ raw: String) -> String {
        var name = raw
        if name.hasPrefix("@") {
            name = String(name.dropFirst().split(separator: "/").first ?? "")
        } else if let slash = name.lastIndex(of: "/") {
            name = String(name[name.index(after: slash)...])
        }
        if let at = name.firstIndex(of: "@") { name = String(name[..<at]) }
        if let colon = name.firstIndex(of: ":") { name = String(name[..<colon]) }
        return name
    }

    private static let skippedFolders: Set<String> = [
        "node_modules", "build", "dist", "vendor", "archive", "Pods", "DerivedData", "target", "venv", "__pycache__",
    ]
    private static let skippedScopes: Set<String> = ["types"]

    /// One set of dependency names per project manifest found.
    static func projectDependencies(in folder: URL) -> [Set<String>] {
        let fm = FileManager.default
        var result: [Set<String>] = []
        func walk(_ url: URL, depth: Int) {
            guard depth <= 4, let children = try? fm.contentsOfDirectory(atPath: url.path) else { return }
            var names = Set<String>()
            for child in children {
                let path = url.appendingPathComponent(child)
                switch child {
                case "package.json":
                    names.formUnion(npmDependencies(path))
                case "requirements.txt":
                    names.formUnion(lines(path).compactMap(pythonRequirement))
                case "pyproject.toml":
                    names.formUnion(pyprojectDependencies(path))
                case "Package.swift", "project.yml":
                    names.formUnion(matches(#"https://github\.com/[\w.-]+/([\w.-]+?)(?:\.git)?["'\s]"#, in: path))
                case "Dockerfile":
                    names.formUnion(matches(#"(?m)^FROM\s+(\S+)"#, in: path).map(packageName))
                case "docker-compose.yml", "docker-compose.yaml", "compose.yml", "compose.yaml":
                    names.formUnion(matches(#"(?m)^\s*image:\s*["']?(\S+?)["']?\s*$"#, in: path).map(packageName))
                default:
                    var isDirectory: ObjCBool = false
                    if !child.hasPrefix("."), !skippedFolders.contains(child),
                        fm.fileExists(atPath: path.path, isDirectory: &isDirectory), isDirectory.boolValue
                    {
                        walk(path, depth: depth + 1)
                    }
                }
            }
            if !names.isEmpty { result.append(names) }
        }
        walk(folder, depth: 1)
        return result
    }

    private static func text(_ url: URL) -> String? {
        // A manifest is small. Anything large is not one worth reading.
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 400_000 else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    private static func lines(_ url: URL) -> [String] {
        (text(url) ?? "").split(whereSeparator: \.isNewline).map(String.init)
    }

    private static func matches(_ pattern: String, in url: URL) -> [String] {
        guard let text = text(url), let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            $0.numberOfRanges > 1 ? ns.substring(with: $0.range(at: 1)) : nil
        }
    }

    private static func npmDependencies(_ url: URL) -> [String] {
        guard let text = text(url), let data = text.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        var names: [String] = []
        for section in ["dependencies", "devDependencies"] {
            for name in (json[section] as? [String: Any] ?? [:]).keys {
                let short = packageName(name)
                if !skippedScopes.contains(short) { names.append(short) }
            }
        }
        return names
    }

    /// "requests>=2.0  # comment" is "requests". Options and links are skipped.
    static func pythonRequirement(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first, first.isLetter else { return nil }
        let name = trimmed.prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }
        return name.isEmpty ? nil : String(name)
    }

    private static func pyprojectDependencies(_ url: URL) -> [String] {
        matches(#"(?m)^\s*["']([A-Za-z][\w.-]*)\s*(?:[<>=!~\[;,]|["'])"#, in: url)
    }

    // MARK: Ranking

    /// The inventory, most talked about first. `counts` comes from
    /// `VocabularyMiner.count` over the user's own dictations and prompts.
    @MainActor
    static func rank(
        _ found: [String: Software], counts: VocabularyMiner.Counts, existing: [VocabularyTerm]
    ) -> [Software] {
        let known = Set(existing.map(\.key))
        var list: [Software] = []
        for var entry in found.values {
            let words = entry.name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
                .filter { $0.count >= 2 }
            let distinctive = words.filter { !English.isEverydayWord($0) }
            // A package called "next" or "wait-on" is made of ordinary words:
            // how often those were said tells nothing about the package, and
            // a speech model needs no help with them.
            if !entry.isApp, !entry.isTool, distinctive.isEmpty { continue }
            // Every counted word has to appear; the rarest one decides how often.
            let counted = distinctive.isEmpty ? words : distinctive
            entry.said = counted.map { counts.spoken[$0] ?? 0 }.min() ?? 0
            entry.typed = counted.map { counts.typed[$0] ?? 0 }.min() ?? 0
            if words.count == 1, let word = words.first, entry.mentions > 0, !entry.isApp {
                entry.name = VocabularyMiner.bestSpelling(word, counts: counts)
            }
            entry.known = known.contains(entry.key)
            list.append(entry)
        }
        return list.sorted {
            let a = $0.said * 3 + $0.typed
            let b = $1.said * 3 + $1.typed
            return a != b ? a > b : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Directory entries for the chosen software. Names a speech model
    /// already knows ("Notes", "Docker") need no entry of their own.
    static func terms(
        from chosen: [Software], existing: [VocabularyTerm], isEveryday: (String) -> Bool
    ) -> [VocabularyTerm] {
        let known = Set(existing.map(\.key))
        return chosen.filter { !known.contains($0.key) && !isEveryday($0.name) }.map {
            VocabularyTerm(text: $0.name, source: .survey, fixCase: true, kind: .software)
        }
    }
}

/// Builds the vocabulary that goes with one piece of software: its feature
/// names, commands and jargon, as the local language model knows them. A
/// model can be wrong, so every word is a suggestion for review, and the
/// ones the user has actually said or typed are marked.
enum WordPack {
    struct Entry: Identifiable, Hashable, Sendable {
        var id: String { software + "\u{1F}" + VocabularyText.key(text) }
        let software: String
        let text: String
        /// The user has said or typed this word themselves.
        let used: Bool
    }

    static let instructions = """
        You list the vocabulary of one piece of software, for a speech recognizer's custom \
        word list. The user message names the software inside <software> tags.

        Output up to 15 terms a person who works with that software says out loud and that \
        are specific to it: its own feature names, components, commands, file names, and \
        the products or companies it is always mentioned with.

        Rules:
        - Exact official spelling and capitalization, such as "Dockerfile" or "pgAdmin".
        - One term per line. No numbering, no bullets, no explanations.
        - Only terms you are certain belong to this software. Fewer is better than wrong.
        - Skip ordinary English words and generic computing words such as "server" or "file".
        - Never make a term by putting the software's own name in front of a generic word.
        - If you do not know the software, output exactly: UNKNOWN
        """

    static func prompt(software: String) -> String { "<software>\(software)</software>" }

    /// The model's lines, cleaned: no bullets, nothing that is not a term.
    static func parse(_ output: String) -> [String] {
        guard !output.uppercased().contains("UNKNOWN") else { return [] }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " .-+#_/"))
        var seen = Set<String>()
        var result: [String] = []
        for raw in output.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            for marker in ["- ", "* ", "• "] where line.hasPrefix(marker) { line = String(line.dropFirst(2)) }
            if let dot = line.firstIndex(of: "."), line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty {
                line = String(line[line.index(after: dot)...])
            }
            line = line.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespaces)
            let key = VocabularyText.key(line)
            guard key.count >= 3, line.count <= 32, line.split(separator: " ").count <= 3,
                line.unicodeScalars.allSatisfy(allowed.contains), line.first?.isLetter == true,
                seen.insert(key).inserted
            else { continue }
            result.append(line)
        }
        return result
    }

    /// The pack for one piece of software. Everyday words and anything already
    /// in the Directory are left out. `counts` says what the user has used.
    @MainActor
    static func build(
        for software: String, existing: Set<String>, counts: VocabularyMiner.Counts, cleaner: Cleaner
    ) async -> [Entry] {
        let softwareKey = VocabularyText.key(software)
        let output = (try? await cleaner.respond(
            instructions: instructions, prompt: prompt(software: software), maxTokens: 220, timeout: 90)) ?? ""
        let softwareWords = Set(software.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        var entries: [Entry] = []
        for term in parse(output) {
            let key = VocabularyText.key(term)
            // What is left once the software's own name and ordinary words are
            // taken away. "Cloudflare Workers" leaves nothing: with Cloudflare
            // in the Directory, a speech model already gets both words right.
            let distinctive = term.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
                .filter { $0.count >= 3 && !softwareWords.contains($0) && !English.isEverydayWord($0) }
            guard key != softwareKey, !existing.contains(key), !distinctive.isEmpty else { continue }
            let used = distinctive.allSatisfy { (counts.spoken[$0] ?? 0) + (counts.typed[$0] ?? 0) > 0 }
            entries.append(Entry(software: software, text: term, used: used))
        }
        return entries
    }

    static func terms(from entries: [Entry]) -> [VocabularyTerm] {
        entries.map {
            VocabularyTerm(text: $0.text, source: .survey, fixCase: true, kind: .term, pack: $0.software)
        }
    }
}
