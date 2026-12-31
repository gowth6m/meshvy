import Foundation
import ProcessKit

/// Gives each thread its own git worktree, so threads working in parallel
/// never edit the same checkout, and each works on a branch of its own.
///
/// A project with one repository gives a thread one worktree. A project with
/// several gives it a folder holding a worktree of each, named after the
/// repository. Folders that are not git repositories can't be isolated, so a
/// thread works in them directly.
public struct WorktreeFolders: ThreadFolderProvider {
    /// `~/.openconvoy/projects/<project>/threads`
    public var root: String

    public init(root: String) {
        self.root = root
    }

    public static func root(forProject id: String) -> String {
        NSHomeDirectory() + "/.openconvoy/projects/\(id)/threads"
    }

    public func folder(forThread id: String, title: String, settings: ProjectSettings) async throws -> String? {
        var repositories: [String] = []
        for folder in settings.folders {
            // A GitHub repository added from the picker: clone it if that
            // hasn't happened yet, else bring it up to date, so the thread
            // starts from the newest default branch.
            if let fullName = GitHubRepositories.fullName(ofFolder: folder) {
                if await Self.isRepository(folder) {
                    await GitHubRepositories.update(folder)
                } else {
                    try await GitHubRepositories.clone(fullName)
                }
            }
            if await Self.isRepository(folder) { repositories.append(folder) }
        }
        guard !repositories.isEmpty else { return settings.folders.first }

        let branch = Self.branch(title: title, id: id)
        let threadFolder = (root as NSString).appendingPathComponent(id)
        if repositories.count == 1 {
            try await Self.addWorktree(of: repositories[0], at: threadFolder, branch: branch)
            return threadFolder
        }
        try FileManager.default.createDirectory(atPath: threadFolder, withIntermediateDirectories: true)
        var used: Set<String> = []
        for repository in repositories {
            var name = (repository as NSString).lastPathComponent
            while used.contains(name) { name += "-2" }
            used.insert(name)
            try await Self.addWorktree(of: repository, at: (threadFolder as NSString).appendingPathComponent(name), branch: branch)
        }
        return threadFolder
    }

    /// `openconvoy/fix-login-bug-k3j9`: readable, and unique per thread.
    public static func branch(title: String, id: String) -> String {
        let slug = title.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
            .reduce(into: "") { out, character in
                if character == "-" && (out.isEmpty || out.hasSuffix("-")) { return }
                out.append(character)
            }
        let trimmed = String(slug.prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let suffix = String(id.split(separator: "_").last ?? Substring(id)).prefix(4)
        return "openconvoy/\(trimmed.isEmpty ? "thread" : trimmed)-\(suffix)"
    }

    static func isRepository(_ folder: String) async -> Bool {
        await Shell.runAsync(Shell.gitPath, ["-C", folder, "rev-parse", "--is-inside-work-tree"], cwd: nil, timeout: 10).ok
    }

    static func addWorktree(of repository: String, at path: String, branch: String) async throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let result = await Shell.runAsync(Shell.gitPath, ["-C", repository, "worktree", "add", "-b", branch, path, "HEAD"], cwd: nil, timeout: 60)
        guard result.ok else {
            throw ToolInputError("Could not make a worktree of \(repository): \(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }
}
