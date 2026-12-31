import Foundation
import ProcessKit

/// A repository on GitHub the person can reach, as the repository picker
/// lists it.
public struct GitHubRepository: Codable, Hashable, Sendable, Identifiable {
    /// `owner/name`.
    public var fullName: String
    public var description: String
    public var isPrivate: Bool
    public var isFork: Bool
    public var isArchived: Bool
    public var defaultBranch: String
    public var pushedAt: Date?

    public var id: String { fullName }
    public var owner: String { String(fullName.split(separator: "/").first ?? "") }
    public var name: String { String(fullName.split(separator: "/").last ?? "") }

    public init(fullName: String, description: String = "", isPrivate: Bool = false, isFork: Bool = false,
                isArchived: Bool = false, defaultBranch: String = "main", pushedAt: Date? = nil) {
        self.fullName = fullName
        self.description = description
        self.isPrivate = isPrivate
        self.isFork = isFork
        self.isArchived = isArchived
        self.defaultBranch = defaultBranch
        self.pushedAt = pushedAt
    }
}

/// GitHub repositories added to a project, like Claude projects' repository
/// picker. The person picks `owner/name`; OpenConvoy clones it once into
/// `~/.openconvoy/repos/<owner>/<name>` and that clone becomes one of the
/// project's folders, so worktrees, actions and pull requests work on it
/// like on any checkout. Before a thread cuts its worktree the clone is
/// fetched, so every thread starts from the newest default branch.
///
/// It goes through `gh` when it is installed, signed in as the person, and
/// otherwise through the token from Sign in with GitHub (`GitHubAccess`).
public enum GitHubRepositories {
    /// `~/.openconvoy/repos`
    public static var root: String { NSHomeDirectory() + "/.openconvoy/repos" }

    /// Where the clone of `owner/name` lives.
    public static func folder(for fullName: String, root: String = GitHubRepositories.root) -> String {
        (root as NSString).appendingPathComponent(fullName)
    }

    /// The `owner/name` of a folder OpenConvoy cloned, or nil for a folder
    /// the person chose themselves.
    public static func fullName(ofFolder folder: String, root: String = GitHubRepositories.root) -> String? {
        let path = (folder as NSString).expandingTildeInPath
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let rest = path.dropFirst(prefix.count).split(separator: "/")
        guard rest.count == 2 else { return nil }
        return rest.joined(separator: "/")
    }

    /// `owner/name` from what a person types or pastes: `owner/name`, a
    /// github.com URL, or an ssh remote. Nil when it is none of those.
    public static func fullName(from input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "ssh://", "git@", "www."] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        if text.lowercased().hasPrefix("github.com") {
            text = String(text.dropFirst("github.com".count))
            guard text.hasPrefix("/") || text.hasPrefix(":") else { return nil }
            text = String(text.dropFirst())
        } else if text.contains(":") || text.contains(".com/") {
            return nil
        }
        let parts = text.split(separator: "/", omittingEmptySubsequences: true).prefix(2).map(String.init)
        guard parts.count == 2 else { return nil }
        var name = parts[1]
        if name.hasSuffix(".git") { name = String(name.dropLast(4)) }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let owner = parts[0]
        guard !owner.isEmpty, !name.isEmpty,
              owner.unicodeScalars.allSatisfy(allowed.contains), name.unicodeScalars.allSatisfy(allowed.contains),
              !owner.hasPrefix("."), !name.hasPrefix(".") else { return nil }
        return "\(owner)/\(name)"
    }

    // MARK: Listing

    /// Every repository the signed-in account can reach: its own, ones it
    /// collaborates on, and its organizations', most recently pushed first.
    public static func list() async throws -> [GitHubRepository] {
        let path = "user/repos?sort=pushed&affiliation=owner,collaborator,organization_member"
        switch GitHubAccess.mode() {
        case .cli(let gh):
            let result = await Shell.runAsync(gh, ["api", "--paginate", path + "&per_page=100"], cwd: nil, timeout: 90,
                                              environment: GitHubPullRequests.environment)
            guard result.ok else { throw failure(result, doing: "list your repositories") }
            return try parse(result.stdout)
        case .token(let token):
            let pages = try await GitHubAPI(token: token).pages(path)
            return try parse(pages.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n"))
        case .none:
            throw notConnected
        }
    }

    static let notConnected = ToolInputError(
        "OpenConvoy isn't connected to GitHub. Sign in with GitHub under Settings ▸ Connections, or install the GitHub CLI.")

    private struct Fields: Decodable {
        var full_name: String
        var description: String?
        var `private`: Bool?
        var fork: Bool?
        var archived: Bool?
        var default_branch: String?
        var pushed_at: String?
    }

    /// Reads `gh api --paginate user/repos`: one JSON array per page, the
    /// pages written one after another.
    static func parse(_ text: String) throws -> [GitHubRepository] {
        let formatter = ISO8601DateFormatter()
        var seen: Set<String> = []
        var out: [GitHubRepository] = []
        for chunk in jsonValues(in: text) {
            let page: [Fields]
            do {
                page = try JSONDecoder().decode([Fields].self, from: Data(chunk.utf8))
            } catch {
                throw ToolInputError("Could not read the repository list from gh: \(String(chunk.prefix(300)))")
            }
            for item in page where seen.insert(item.full_name.lowercased()).inserted {
                out.append(GitHubRepository(
                    fullName: item.full_name,
                    description: item.description ?? "",
                    isPrivate: item.private ?? false,
                    isFork: item.fork ?? false,
                    isArchived: item.archived ?? false,
                    defaultBranch: item.default_branch ?? "main",
                    pushedAt: item.pushed_at.flatMap(formatter.date(from:))
                ))
            }
        }
        return out.sorted { ($0.pushedAt ?? .distantPast) > ($1.pushedAt ?? .distantPast) }
    }

    /// Splits text holding JSON values back to back (`[…][…]` or one per
    /// line) into each value.
    static func jsonValues(in text: String) -> [String] {
        var values: [String] = []
        var depth = 0
        var inString = false
        var escaped = false
        var start: String.Index?
        for index in text.indices {
            let character = text[index]
            if inString {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                continue
            }
            switch character {
            case "\"": inString = true
            case "[", "{":
                if depth == 0 { start = index }
                depth += 1
            case "]", "}":
                depth -= 1
                if depth == 0, let begin = start {
                    values.append(String(text[begin...index]))
                    start = nil
                }
            default: break
            }
        }
        return values
    }

    // MARK: Cloning

    /// Clones `owner/name` if it isn't yet, and returns its folder. A clone
    /// that is already there is fetched instead. A clone that fails leaves
    /// nothing behind.
    @discardableResult
    public static func clone(_ fullName: String, root: String = GitHubRepositories.root) async throws -> String {
        let folder = folder(for: fullName, root: root)
        if await WorktreeFolders.isRepository(folder) {
            await update(folder)
            return folder
        }
        let mode = GitHubAccess.mode()
        if case .none = mode { throw notConnected }
        let parent = (folder as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        // Into a side folder first, so a half-done clone is never mistaken
        // for the repository.
        let partial = folder + ".cloning-\(UUID().uuidString.prefix(6))"
        defer { try? FileManager.default.removeItem(atPath: partial) }
        let result: Shell.Result
        if case .cli(let gh) = mode {
            result = await Shell.runAsync(gh, ["repo", "clone", fullName, partial], cwd: parent, timeout: 900,
                                          environment: GitHubPullRequests.environment)
        } else {
            result = await GitHubAccess.git(["clone", "https://github.com/\(fullName).git", partial], cwd: parent, timeout: 900)
        }
        guard result.ok else { throw failure(result, doing: "clone \(fullName)") }
        if FileManager.default.fileExists(atPath: folder) {
            try FileManager.default.removeItem(atPath: folder)
        }
        try FileManager.default.moveItem(atPath: partial, toPath: folder)
        return folder
    }

    /// Fetches a clone OpenConvoy made and moves its checkout up to what was
    /// fetched, when that is a fast-forward. Nobody edits these clones by
    /// hand (threads work in worktrees), so this only fails offline, and a
    /// failure leaves the clone as it was.
    public static func update(_ folder: String) async {
        let fetched = await GitHubAccess.git(["-C", folder, "fetch", "--prune", "origin"], cwd: nil, timeout: 120)
        guard fetched.ok else { return }
        _ = await Shell.runAsync(Shell.gitPath, ["-C", folder, "merge", "--ff-only", "@{upstream}"], cwd: nil, timeout: 60,
                                 environment: GitHubPullRequests.environment)
    }

    private static func failure(_ result: Shell.Result, doing what: String) -> ToolInputError {
        let detail = (result.stderr.isEmpty ? result.stdout : result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        if result.timedOut { return ToolInputError("gh timed out trying to \(what).") }
        if detail.contains("auth login") || detail.contains("not logged") {
            return ToolInputError("GitHub isn't signed in. Sign in under Settings ▸ Connections, then try again.")
        }
        if detail.contains("Could not resolve to a Repository") || detail.contains("Not Found") {
            return ToolInputError("GitHub has no repository by that name that your account can see.")
        }
        return ToolInputError("Could not \(what): \(detail)")
    }
}
