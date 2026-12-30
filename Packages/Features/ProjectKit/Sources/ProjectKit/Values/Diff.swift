import Foundation
import OpenConvoyCore

/// Which changes a diff shows.
public enum DiffScope: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    /// What one turn changed, from the snapshot taken as it began to the one
    /// taken as it ended.
    case turn
    /// The commits on the thread's branch since it left the base branch.
    case branch
    /// What is in the folder now that is not committed, new files included.
    case uncommitted

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .turn: return "This turn"
        case .branch: return "Branch"
        case .uncommitted: return "Uncommitted"
        }
    }

    /// How the comments' message names what was reviewed.
    var phrase: String {
        switch self {
        case .turn: return "the changes from your last turn"
        case .branch: return "your branch"
        case .uncommitted: return "your uncommitted changes"
        }
    }
}

/// One line of a hunk.
public struct DiffLine: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case context, added, removed
        /// "\ No newline at end of file"
        case note
    }

    public var kind: Kind
    public var text: String
    /// The line's number in the old file, for context and removed lines.
    public var oldNumber: Int?
    /// The line's number in the new file, for context and added lines.
    public var newNumber: Int?

    public init(kind: Kind, text: String, oldNumber: Int? = nil, newNumber: Int? = nil) {
        self.kind = kind
        self.text = text
        self.oldNumber = oldNumber
        self.newNumber = newNumber
    }
}

/// A run of changed lines and the context around them.
public struct DiffHunk: Hashable, Sendable {
    /// `@@ -12,7 +12,9 @@ func render()`
    public var header: String
    public var oldStart: Int
    public var newStart: Int
    public var lines: [DiffLine]

    public init(header: String, oldStart: Int, newStart: Int, lines: [DiffLine]) {
        self.header = header
        self.oldStart = oldStart
        self.newStart = newStart
        self.lines = lines
    }

    /// The function or section git found for the hunk, after the second @@.
    public var section: String {
        let parts = header.components(separatedBy: "@@")
        guard parts.count >= 3 else { return "" }
        return parts.dropFirst(2).joined(separator: "@@").trimmingCharacters(in: .whitespaces)
    }
}

/// One file's changes.
public struct FileDiff: Hashable, Sendable, Identifiable {
    public enum Status: String, Hashable, Sendable {
        case added, deleted, modified, renamed

        public var letter: String {
            switch self {
            case .added: return "A"
            case .deleted: return "D"
            case .modified: return "M"
            case .renamed: return "R"
            }
        }
    }

    /// The path before, nil for a new file.
    public var oldPath: String?
    /// The path after, nil for a deleted file.
    public var newPath: String?
    public var status: Status
    public var hunks: [DiffHunk]
    public var isBinary: Bool

    public init(oldPath: String?, newPath: String?, status: Status, hunks: [DiffHunk] = [], isBinary: Bool = false) {
        self.oldPath = oldPath
        self.newPath = newPath
        self.status = status
        self.hunks = hunks
        self.isBinary = isBinary
    }

    /// The path to show and to comment on: the new one, or the old one for a
    /// deleted file.
    public var path: String { newPath ?? oldPath ?? "" }
    public var id: String { path }

    public var additions: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .added }.count } }
    public var deletions: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .removed }.count } }

    /// The same file under a folder, for a thread whose folder holds several
    /// repositories: `shop-api/` + `cart/prices.go`.
    public func prefixed(_ folder: String) -> FileDiff {
        guard !folder.isEmpty else { return self }
        var copy = self
        copy.oldPath = oldPath.map { folder + "/" + $0 }
        copy.newPath = newPath.map { folder + "/" + $0 }
        return copy
    }
}

/// Lines added and removed, and files touched.
public struct DiffStat: Codable, Hashable, Sendable {
    public var files: Int
    public var additions: Int
    public var deletions: Int

    public init(files: Int = 0, additions: Int = 0, deletions: Int = 0) {
        self.files = files
        self.additions = additions
        self.deletions = deletions
    }

    public init(_ files: [FileDiff]) {
        self.init(files: files.count,
                  additions: files.reduce(0) { $0 + $1.additions },
                  deletions: files.reduce(0) { $0 + $1.deletions })
    }

    public var isEmpty: Bool { files == 0 }

    public static func + (a: DiffStat, b: DiffStat) -> DiffStat {
        DiffStat(files: a.files + b.files, additions: a.additions + b.additions, deletions: a.deletions + b.deletions)
    }
}

/// The folder a turn ran in, before and after: for each repository in it, a
/// commit holding everything in the working tree, untracked files included.
public struct TurnChanges: Codable, Hashable, Sendable {
    public struct Repository: Codable, Hashable, Sendable {
        /// Where the repository sits in the thread's folder; empty when the
        /// folder is the repository.
        public var path: String
        public var before: String
        public var after: String

        public init(path: String, before: String, after: String) {
            self.path = path
            self.before = before
            self.after = after
        }
    }

    public var repositories: [Repository]
    public var stat: DiffStat

    public init(repositories: [Repository], stat: DiffStat) {
        self.repositories = repositories
        self.stat = stat
    }
}

/// The working tree of each repository in a folder at one moment.
public struct FolderSnapshot: Hashable, Sendable {
    /// Repository path in the folder ("" for the folder itself) to the
    /// snapshot commit.
    public var commits: [String: String]

    public init(commits: [String: String]) {
        self.commits = commits
    }

    public var isEmpty: Bool { commits.isEmpty }

    /// The repositories both snapshots saw whose trees differ.
    public func changes(to after: FolderSnapshot) -> [TurnChanges.Repository] {
        commits.keys.sorted().compactMap { path in
            guard let before = commits[path], let end = after.commits[path], before != end else { return nil }
            return TurnChanges.Repository(path: path, before: before, after: end)
        }
    }
}

/// A comment the person left on one line of a diff.
public struct DiffComment: Hashable, Sendable, Identifiable {
    public enum Side: String, Hashable, Sendable {
        /// A line as it is now: added or context.
        case new
        /// A line that was removed.
        case old
    }

    public var id: String
    public var path: String
    public var line: Int
    public var side: Side
    /// The line it is on, so the thread sees what the person saw.
    public var code: String
    public var text: String

    public init(id: String = Identifier.make("c"), path: String, line: Int, side: Side, code: String, text: String) {
        self.id = id
        self.path = path
        self.line = line
        self.side = side
        self.code = code
        self.text = text
    }

    /// `src/a.ts:12`, or `src/a.ts:12 (removed line)`.
    public var location: String {
        "\(path):\(line)" + (side == .old ? " (removed line)" : "")
    }

    /// The message the comments go to the thread as: the person's own words,
    /// so the thread treats them as a request.
    public static func message(_ comments: [DiffComment], scope: DiffScope, note: String = "") -> String {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let sorted = comments.sorted { ($0.path, $0.line) < ($1.path, $1.line) }
        var parts: [String] = []
        let count = sorted.count == 1 ? "a comment" : "\(sorted.count) comments"
        parts.append("I reviewed \(scope.phrase) and left \(count). Please address \(sorted.count == 1 ? "it" : "each one").")
        if !note.isEmpty { parts.append(note) }
        for comment in sorted {
            let code = comment.code.trimmingCharacters(in: .whitespaces)
            var block = "**`\(comment.location)`**"
            if !code.isEmpty {
                let fence = code.contains("```") ? "~~~" : "```"
                block += "\n\(fence)\n\(comment.side == .old ? "- " : "")\(code)\n\(fence)"
            }
            block += "\n" + comment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            parts.append(block)
        }
        return parts.joined(separator: "\n\n")
    }
}

/// Reads `git diff` output.
public enum UnifiedDiff {
    public static func parse(_ text: String) -> [FileDiff] {
        var files: [FileDiff] = []
        var file: FileDiff?
        var hunk: DiffHunk?
        var oldLine = 0
        var newLine = 0
        // Lines the hunk header says are still to come, so a context line
        // whose single space was stripped still counts as one.
        var remaining = 0

        func closeHunk() {
            if let current = hunk { file?.hunks.append(current) }
            hunk = nil
        }
        func closeFile() {
            closeHunk()
            if let current = file { files.append(current) }
            file = nil
        }

        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.hasPrefix("diff --git ") {
                closeFile()
                let (old, new) = paths(fromHeader: String(line.dropFirst("diff --git ".count)))
                file = FileDiff(oldPath: old, newPath: new, status: .modified)
                continue
            }
            guard file != nil else { continue }

            if hunk != nil, line.isEmpty, remaining > 0 {
                hunk?.lines.append(DiffLine(kind: .context, text: "", oldNumber: oldLine, newNumber: newLine))
                oldLine += 1
                newLine += 1
                remaining -= 2
                continue
            }
            if hunk != nil, let first = line.first, " +-\\".contains(first),
               remaining > 0 || first == "\\" {
                let body = String(line.dropFirst())
                switch first {
                case "+":
                    hunk?.lines.append(DiffLine(kind: .added, text: body, newNumber: newLine))
                    newLine += 1
                    remaining -= 1
                case "-":
                    hunk?.lines.append(DiffLine(kind: .removed, text: body, oldNumber: oldLine))
                    oldLine += 1
                    remaining -= 1
                case "\\":
                    hunk?.lines.append(DiffLine(kind: .note, text: body.trimmingCharacters(in: .whitespaces)))
                default:
                    hunk?.lines.append(DiffLine(kind: .context, text: body, oldNumber: oldLine, newNumber: newLine))
                    oldLine += 1
                    newLine += 1
                    remaining -= 2
                }
                continue
            }
            if line.hasPrefix("@@") {
                closeHunk()
                let ((old, oldCount), (new, newCount)) = ranges(fromHunkHeader: line)
                oldLine = old
                newLine = new
                remaining = oldCount + newCount
                hunk = DiffHunk(header: line, oldStart: old, newStart: new, lines: [])
                continue
            }
            // Extended header lines, before the first hunk.
            closeHunk()
            if line.hasPrefix("new file mode") {
                file?.status = .added
                file?.oldPath = nil
            } else if line.hasPrefix("deleted file mode") {
                file?.status = .deleted
                file?.newPath = nil
            } else if line.hasPrefix("rename from ") {
                file?.status = .renamed
                file?.oldPath = unquote(String(line.dropFirst("rename from ".count)))
            } else if line.hasPrefix("rename to ") {
                file?.status = .renamed
                file?.newPath = unquote(String(line.dropFirst("rename to ".count)))
            } else if line.hasPrefix("Binary files ") || line.hasPrefix("GIT binary patch") {
                file?.isBinary = true
            } else if line.hasPrefix("--- ") {
                let path = String(line.dropFirst(4))
                if path != "/dev/null", file?.status != .added { file?.oldPath = strip(unquote(path), "a/") }
            } else if line.hasPrefix("+++ ") {
                let path = String(line.dropFirst(4))
                if path != "/dev/null", file?.status != .deleted { file?.newPath = strip(unquote(path), "b/") }
            }
        }
        closeFile()
        return files
    }

    /// Each side's start and length from `@@ -12,7 +12,9 @@ …`. A length
    /// left out is 1.
    static func ranges(fromHunkHeader header: String) -> ((Int, Int), (Int, Int)) {
        let fields = header.split(separator: " ")
        func range(_ prefix: Character) -> (Int, Int) {
            guard let field = fields.dropFirst().first(where: { $0.first == prefix }) else { return (1, 1) }
            let numbers = field.dropFirst().split(separator: ",").map { Int($0) ?? 1 }
            return (numbers.first ?? 1, numbers.count > 1 ? numbers[1] : 1)
        }
        return (range("-"), range("+"))
    }

    /// `a/x b/y`, split where the new path starts. Paths with spaces are why
    /// this looks for " b/" rather than the middle space; quoted paths are
    /// read as git writes them.
    static func paths(fromHeader header: String) -> (String?, String?) {
        if header.hasPrefix("\"") {
            let parts = header.components(separatedBy: "\" ")
            if parts.count >= 2 {
                return (strip(unquote(parts[0] + "\""), "a/"), strip(unquote(parts.dropFirst().joined(separator: "\" ")), "b/"))
            }
        }
        if let range = header.range(of: " b/") {
            return (strip(String(header[..<range.lowerBound]), "a/"), String(header[range.upperBound...]))
        }
        return (header, header)
    }

    private static func strip(_ path: String, _ prefix: String) -> String {
        path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    /// Git quotes paths with unusual characters: `"a/caf\303\251.txt"`.
    static func unquote(_ path: String) -> String {
        guard path.count >= 2, path.hasPrefix("\""), path.hasSuffix("\"") else { return path }
        var bytes: [UInt8] = []
        var characters = Array(path.dropFirst().dropLast().utf8)[...]
        while let byte = characters.popFirst() {
            guard byte == UInt8(ascii: "\\"), let next = characters.popFirst() else {
                bytes.append(byte)
                continue
            }
            switch next {
            case UInt8(ascii: "n"): bytes.append(10)
            case UInt8(ascii: "t"): bytes.append(9)
            case UInt8(ascii: "\""), UInt8(ascii: "\\"): bytes.append(next)
            case UInt8(ascii: "0")...UInt8(ascii: "7"):
                var value = Int(next - UInt8(ascii: "0"))
                for _ in 0..<2 {
                    guard let digit = characters.first, (UInt8(ascii: "0")...UInt8(ascii: "7")).contains(digit) else { break }
                    characters.removeFirst()
                    value = value * 8 + Int(digit - UInt8(ascii: "0"))
                }
                bytes.append(UInt8(truncatingIfNeeded: value))
            default:
                bytes.append(next)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
