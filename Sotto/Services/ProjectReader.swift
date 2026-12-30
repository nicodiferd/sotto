import Foundation

/// Reads the names of one git project. Only on this Mac, only by asking git
/// and looking into a few files, and nothing of it is kept on disk.
enum ProjectReader {
    struct Repo: Equatable, Hashable, Sendable {
        var root: URL
        /// The folder that holds HEAD: `.git`, or for a second checkout a folder inside the first one's.
        var git: URL
        /// The project's own name, also for a second checkout with a name of its own.
        var name: String
        var touched: Date

        var folder: String { root.lastPathComponent }
    }

    // MARK: Finding

    private static let skipped: Set<String> = ["node_modules", "build", "dist", "vendor", "archive", "Pods", "DerivedData", "Library"]

    /// Projects up to three folders down, and their other checkouts wherever
    /// those are, the last touched first.
    static func repos(in folders: [URL]) -> [Repo] {
        let fm = FileManager.default
        var found: [String: Repo] = [:]
        func add(_ root: URL, git: URL, name: String) {
            let path = root.standardizedFileURL.path
            guard found[path] == nil, fm.fileExists(atPath: git.appendingPathComponent("HEAD").path) else { return }
            found[path] = Repo(root: URL(fileURLWithPath: path, isDirectory: true), git: git, name: name, touched: touched(git))
        }
        func open(_ root: URL) {
            let git = root.appendingPathComponent(".git")
            var isFolder: ObjCBool = false
            guard fm.fileExists(atPath: git.path, isDirectory: &isFolder) else { return }
            if isFolder.boolValue {
                add(root, git: git, name: root.lastPathComponent)
                let others = git.appendingPathComponent("worktrees")
                for one in (try? fm.contentsOfDirectory(at: others, includingPropertiesForKeys: nil)) ?? [] {
                    // The file names the ".git" inside the other checkout.
                    guard let line = line(one.appendingPathComponent("gitdir")) else { continue }
                    let there = URL(fileURLWithPath: line).deletingLastPathComponent()
                    // Looking into these makes macOS ask for permission, for nothing the owner chose.
                    guard !isGuarded(there, folders) else { continue }
                    if fm.fileExists(atPath: there.path) { add(there, git: one, name: root.lastPathComponent) }
                }
            } else if let line = line(git), line.hasPrefix("gitdir: ") {
                let there = URL(fileURLWithPath: String(line.dropFirst(8)), relativeTo: root).standardizedFileURL
                guard !isGuarded(there, folders) else { return }
                let parts = there.pathComponents
                let name = parts.lastIndex(of: "worktrees").flatMap { $0 >= 2 ? parts[$0 - 2] : nil } ?? root.lastPathComponent
                add(root, git: there, name: name)
            }
        }
        func walk(_ url: URL, _ depth: Int) {
            guard depth <= 3, let children = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)
            else { return }
            for child in children where !isGuarded(child, folders) && (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                if fm.fileExists(atPath: child.appendingPathComponent(".git").path) {
                    open(child)
                } else if !skipped.contains(child.lastPathComponent) {
                    walk(child, depth + 1)
                }
            }
        }
        for folder in folders {
            if fm.fileExists(atPath: folder.appendingPathComponent(".git").path) { open(folder) } else { walk(folder, 1) }
        }
        return found.values.sorted { ($0.touched, $1.root.path) > ($1.touched, $0.root.path) }
    }

    /// Places macOS asks about before an app may look, and disks that may not
    /// answer: other volumes and cloud folders. Only looked at when a folder the
    /// owner added is in there.
    static func isGuarded(_ url: URL, _ folders: [URL]) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let places = ["Documents", "Desktop", "Downloads", "Library", "Movies", "Music", "Pictures"].map { "\(home)/\($0)" } + ["/Volumes", "/Network"]
        func isIn(_ path: String, _ place: String) -> Bool { path == place || path.hasPrefix(place + "/") }
        let path = url.standardizedFileURL.path
        guard let place = places.first(where: { isIn(path, $0) }) else { return false }
        return !folders.contains { isIn($0.standardizedFileURL.path, place) && isIn(path, $0.standardizedFileURL.path) }
    }

    private static func line(_ file: URL) -> String? {
        (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The last commit, checkout or added file.
    static func touched(_ git: URL) -> Date {
        ["index", "HEAD", "logs/HEAD"].compactMap {
            try? FileManager.default.attributesOfItem(atPath: git.appendingPathComponent($0).path)[.modificationDate] as? Date
        }.max() ?? .distantPast
    }

    static func branch(_ repo: Repo) -> String? {
        guard let line = line(repo.git.appendingPathComponent("HEAD")), line.hasPrefix("ref: refs/heads/") else { return nil }
        return String(line.dropFirst(16))
    }

    // MARK: Choosing

    /// The project a window title or a document path names, or nil. An
    /// everyday word ("web") only counts where projects are worked on.
    static func named(in context: DictationContext, _ repos: [Repo], isEveryday: (String) -> Bool) -> Repo? {
        // What is open says it best: a path inside the project.
        let title = [context.document.map { $0.hasPrefix("file://") ? URL(string: $0)?.path ?? $0 : $0 }, context.windowTitle].compactMap { $0 }.joined(separator: "\n")
        guard !title.isEmpty else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        func inside(_ repo: Repo) -> Bool {
            let path = repo.root.path
            let short = path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
            return [path, short].contains { place in
                guard let range = title.range(of: place) else { return false }
                return range.upperBound == title.endIndex || !(title[range.upperBound].isLetter || title[range.upperBound].isNumber || "-_".contains(title[range.upperBound]))
            }
        }
        if let found = repos.filter(inside).max(by: { $0.root.path.count < $1.root.path.count }) { return found }
        let isCoding = AppGroup(context.appKind) == .agents
        guard isCoding || context.appKind == .browser else { return nil }
        // "sotto" is in "sotto - Claude" and "me/sotto: main", not in "sotto-website".
        func hasName(_ name: String) -> Bool {
            guard name.count >= 3, isCoding || !isEveryday(name) else { return false }
            let pattern = "(?<![\\p{L}\\p{N}_.\\-])" + NSRegularExpression.escapedPattern(for: name) + "(?![\\p{L}\\p{N}_\\-])"
            return title.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        // The checkout's own folder says more than the project's name. Then the last touched.
        let byFolder = repos.filter { hasName($0.folder) }
        if let found = byFolder.max(by: { ($0.folder.count, $0.touched) < ($1.folder.count, $1.touched) }) { return found }
        return repos.filter { hasName($0.name) }.max { ($0.name.count, $0.touched) < ($1.name.count, $1.touched) }
    }

    // MARK: Reading

    /// Runs git without letting the project's own settings start anything.
    private static func git(_ repo: Repo, _ arguments: [String], timeout: Double = 6) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        // No way out to a server, not even for a clone that left files there:
        // what is missing here is missing. And no signature program.
        let settings = [
            "protocol.allow=never", "core.fsmonitor=false", "core.untrackedCache=false", "core.hooksPath=/dev/null", "core.quotePath=false",
            "log.showSignature=false", "diff.renames=false", "gc.auto=0", "maintenance.auto=false", "credential.helper=",
        ]
        process.arguments = settings.flatMap { ["-c", $0] } + ["-C", repo.root.path] + arguments
        process.environment = ["GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "", "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "GIT_PAGER": "cat", "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let watch = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watch)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watch.cancel()
        return String(decoding: data.prefix(4_000_000), as: UTF8.self)
    }

    /// git is only there with Apple's command line tools. Asking for it without
    /// them would open an install window.
    static let hasGit: Bool = {
        let folders = ["/Library/Developer/CommandLineTools/usr/bin/git", "/Applications/Xcode.app/Contents/Developer/usr/bin/git"]
        return folders.contains { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    /// Raw names, before everyday words are taken out.
    struct Raw: Sendable {
        var project: String
        var branch: String?
        /// Files, the most changed lately first.
        var files: [String] = []
        /// Types, in the same order.
        var types: [String] = []
        /// Headings and commit subjects.
        var prose = ""
        var headings = ""
        var subjects: [String] = []
    }

    private static let typePattern = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*(?:(?:export|default|public|private|internal|fileprivate|final|abstract|static|open|pub|data|sealed|indirect|nonisolated|@\w+)\s+)*(?:class|struct|enum|protocol|actor|interface|type|trait|object|def class)\s+([A-Z][A-Za-z0-9_]{2,50})"#)

    static func read(_ repo: Repo) -> Raw {
        var raw = Raw(project: repo.name, branch: branch(repo))
        guard hasGit else { return raw }
        // One question for both: subjects and the files of the last 200 commits.
        var counts: [String: Double] = [:]
        for (age, commit) in git(repo, ["log", "-200", "--no-merges", "--no-renames", "--no-show-signature", "--no-ext-diff", "--no-textconv", "--format=%x01%s", "--name-only"]).split(separator: "\u{1}").enumerated() {
            let lines = commit.split(separator: "\n")
            if let subject = lines.first { raw.subjects.append(String(subject)) }
            // A commit that touches everything says nothing about one file.
            guard lines.count < 80 else { continue }
            for file in lines.dropFirst() { counts[String(file), default: 0] += pow(0.5, Double(age) / 60) }
        }
        let all = git(repo, ["ls-files", "--cached", "--others", "--exclude-standard"]).split(separator: "\n").prefix(20_000).map(String.init)
        let known = Set(all)
        // Being worked on now. (Asking git what changed would run the project's own filters.)
        for file in all.prefix(6_000) {
            guard let date = try? repo.root.appendingPathComponent(file).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                Date().timeIntervalSince(date) < 2 * 86_400
            else { continue }
            counts[file, default: 0] += 1
        }
        let sorted = all.enumerated().sorted { (counts[$0.element] ?? 0, -$0.offset) > (counts[$1.element] ?? 0, -$1.offset) }.map(\.element)
        var seen = Set<String>()
        raw.files = sorted.prefix(1_500).map { ($0 as NSString).lastPathComponent }.filter { seen.insert($0).inserted }

        let code: Set<String> = ["swift", "ts", "tsx", "js", "jsx", "py", "rs", "go", "java", "kt", "rb", "cs", "vue", "cpp", "h"]
        seen = []
        for file in sorted.filter({ code.contains(($0 as NSString).pathExtension.lowercased()) }).prefix(250) {
            guard let text = text(repo, file) else { continue }
            for match in typePattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let range = Range(match.range(at: 1), in: text), seen.insert(String(text[range])).inserted { raw.types.append(String(text[range])) }
            }
        }
        var prose = raw.subjects.joined(separator: "\n")
        for file in ["README.md", "CLAUDE.md", "AGENTS.md"] where known.contains(file) {
            guard let text = text(repo, file) else { continue }
            prose += "\n" + text
            raw.headings += text.split(separator: "\n").filter { $0.hasPrefix("#") }.joined(separator: "\n") + "\n"
        }
        raw.prose = prose
        return raw
    }

    /// A tracked file of ordinary size. A link that leads out of the project is not followed.
    private static func text(_ repo: Repo, _ file: String) -> String? {
        let url = repo.root.appendingPathComponent(file).resolvingSymlinksInPath()
        guard url.path.hasPrefix(repo.root.resolvingSymlinksInPath().path + "/"),
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 300_000
        else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// The names worth listening for: the project's own words that are not
    /// everyday English, the ones used most first. Only the spell checker is
    /// asked on the main thread, a word at a time.
    @MainActor
    static func words(_ raw: Raw) async -> ProjectWords {
        let (found, asked) = await Task.detached(priority: .utility) { () -> ([Found], Set<String>) in
            let found = candidates(raw)
            let parts = raw.types.prefix(600).flatMap(ProjectWords.parts) + found.flatMap { ProjectWords.parts($0.word) } + found.map { $0.word.lowercased() }
            return (found, Set(parts.filter { $0.contains(where: \.isLetter) }))
        }.value
        let known = await English.lookUp(asked.sorted())
        return await Task.detached(priority: .utility) {
            func isEveryday(_ word: String) -> Bool { known[word.lowercased()] ?? false }
            var scores: [String: (text: String, score: Double)] = [:]
            for one in found where !isEveryday(one.word) {
                let key = VocabularyText.key(one.word)
                let there = scores[key]
                // A spelling with a capital inside says more than one without.
                let text = there.map { $0.text.dropFirst().contains(where: \.isUppercase) || $0.text != $0.text.lowercased() ? $0.text : one.word } ?? one.word
                scores[key] = (text, (there?.score ?? 0) + one.score)
            }
            let listen = scores.values.filter { $0.score >= 1 }.sorted { ($0.score, $1.text) > ($1.score, $0.text) }.map(\.text)
            return ProjectWords(
                project: raw.project, branch: raw.branch, listen: listen, types: Array(raw.types.prefix(600)), files: Array(raw.files.prefix(800)),
                prose: raw.prose, isEveryday: isEveryday)
        }.value
    }

    private struct Found: Sendable { var word: String; var score: Double }

    private static func candidates(_ raw: Raw) -> [Found] {
        var found: [Found] = []
        func add(_ word: String, _ score: Double) {
            let key = VocabularyText.key(word)
            guard key.count >= 4, word.first?.isLetter == true, word.filter(\.isNumber).count * 2 < word.count,
                !VocabularyMiner.isShorthand(key), !fileWords.contains(key)
            else { return }
            found.append(Found(word: word, score: score))
        }
        for part in raw.project.split(whereSeparator: { "-_. ".contains($0) }) { add(String(part), 50) }
        for part in (raw.branch ?? "").split(whereSeparator: { "-_./ ".contains($0) }) { add(String(part), 8) }
        // "ZadarmaClient": the unusual part is what the speech model gets wrong.
        for (place, type) in raw.types.prefix(300).enumerated() {
            for part in ProjectWords.pieces(type) { add(part, 6 * pow(0.5, Double(place) / 80)) }
        }
        for (place, file) in raw.files.prefix(300).enumerated() {
            for part in ProjectWords.pieces((file as NSString).deletingPathExtension) { add(part, 4 * pow(0.5, Double(place) / 80)) }
        }
        for token in VocabularyMiner.tokens(in: raw.headings) { add(token.word, 4) }
        for (age, subject) in raw.subjects.enumerated() {
            for token in VocabularyMiner.tokens(in: subject) { add(token.word, 3 * pow(0.5, Double(age) / 60)) }
        }
        return found
    }

    /// Files every project has.
    private static let fileWords: Set<String> = ["changelog", "readme", "dockerfile", "makefile", "gitignore", "package", "tsconfig", "claude", "agents"]
}
