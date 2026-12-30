import Foundation
import ProcessKit

/// Snapshots a thread's folder around each turn and reads its diffs. The app
/// uses git; tests can use a fake.
public protocol DiffService: Sendable {
    /// Every repository in the folder, as it is now, untracked files included.
    /// Empty when the folder holds no repository.
    func snapshot(folder: String) async -> FolderSnapshot
    /// What changed between two snapshots, counted.
    func stat(of changes: [TurnChanges.Repository], folder: String) async -> DiffStat
    /// The changes a scope covers. `turn` is needed for `.turn`; `base` names
    /// the branch `.branch` compares against, or nil to find the default one.
    func diff(_ scope: DiffScope, folder: String, turn: TurnChanges?, base: String?) async throws -> [FileDiff]
}

/// A service that sees no changes, for engines without folders to watch.
public struct NoDiffs: DiffService {
    public init() {}
    public func snapshot(folder: String) async -> FolderSnapshot { FolderSnapshot(commits: [:]) }
    public func stat(of changes: [TurnChanges.Repository], folder: String) async -> DiffStat { DiffStat() }
    public func diff(_ scope: DiffScope, folder: String, turn: TurnChanges?, base: String?) async throws -> [FileDiff] { [] }
}

/// Diffs through `git`, without touching the person's index, branch or
/// working tree.
///
/// A snapshot writes the whole working tree into a commit of its own through
/// a scratch index, so new files count as well, and keeps it alive under
/// `refs/openconvoy/snapshots/` so `git gc` never takes a turn's diff away.
public struct GitDiffs: DiffService {
    public init() {}

    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
    static let diffOptions = ["diff", "--no-color", "--no-ext-diff", "--no-textconv", "-M",
                              "--src-prefix=a/", "--dst-prefix=b/"]

    public func snapshot(folder: String) async -> FolderSnapshot {
        var commits: [String: String] = [:]
        for path in await Self.repositories(in: folder) {
            if let commit = try? await Self.snapshotCommit(in: Self.join(folder, path), keep: true) {
                commits[path] = commit
            }
        }
        return FolderSnapshot(commits: commits)
    }

    public func stat(of changes: [TurnChanges.Repository], folder: String) async -> DiffStat {
        var total = DiffStat()
        for change in changes {
            let output = (try? await Self.git(["diff", "--numstat", "-M", change.before, change.after],
                                              in: Self.join(folder, change.path))) ?? ""
            total = total + Self.numstat(output)
        }
        return total
    }

    public func diff(_ scope: DiffScope, folder: String, turn: TurnChanges?, base: String?) async throws -> [FileDiff] {
        var files: [FileDiff] = []
        switch scope {
        case .turn:
            for change in turn?.repositories ?? [] {
                let text = try await Self.git(Self.diffOptions + [change.before, change.after], in: Self.join(folder, change.path))
                files += UnifiedDiff.parse(text).map { $0.prefixed(change.path) }
            }
        case .branch:
            for path in await Self.repositories(in: folder) {
                let directory = Self.join(folder, path)
                guard let head = try? await Self.git(["rev-parse", "--verify", "-q", "HEAD"], in: directory),
                      !head.isEmpty else { continue }
                guard let start = try await Self.forkPoint(in: directory, base: base) else { continue }
                let text = try await Self.git(Self.diffOptions + [start, "HEAD"], in: directory)
                files += UnifiedDiff.parse(text).map { $0.prefixed(path) }
            }
        case .uncommitted:
            for path in await Self.repositories(in: folder) {
                let directory = Self.join(folder, path)
                let now = try await Self.snapshotCommit(in: directory, keep: false)
                let head = (try? await Self.git(["rev-parse", "--verify", "-q", "HEAD"], in: directory)) ?? ""
                let text = try await Self.git(Self.diffOptions + [head.isEmpty ? Self.emptyTree : "HEAD", now], in: directory)
                files += UnifiedDiff.parse(text).map { $0.prefixed(path) }
            }
        }
        return files
    }

    // MARK: Repositories

    /// "" when the folder is in a repository; otherwise the folders directly
    /// inside it that are, as a thread with several repositories has them.
    static func repositories(in folder: String) async -> [String] {
        let files = FileManager.default
        guard files.fileExists(atPath: folder) else { return [] }
        if await Shell.runAsync(Shell.gitPath, ["-C", folder, "rev-parse", "--is-inside-work-tree"], cwd: nil, timeout: 10).ok {
            return [""]
        }
        let names = (try? files.contentsOfDirectory(atPath: folder)) ?? []
        return names.sorted().filter { files.fileExists(atPath: join(folder, $0) + "/.git") }
    }

    /// Where the branch left `base`: the merge base with origin's copy when
    /// there is one, else with the local branch.
    static func forkPoint(in directory: String, base: String?) async throws -> String? {
        var candidates: [String] = []
        if let base, !base.isEmpty {
            candidates = ["origin/\(base)", base]
        } else {
            if let remoteHead = try? await git(["symbolic-ref", "--short", "-q", "refs/remotes/origin/HEAD"], in: directory),
               !remoteHead.isEmpty {
                candidates.append(remoteHead)
            }
            candidates += ["origin/main", "main", "origin/master", "master"]
        }
        for candidate in candidates {
            guard (try? await git(["rev-parse", "--verify", "-q", candidate + "^{commit}"], in: directory)) != nil else { continue }
            if let point = try? await git(["merge-base", candidate, "HEAD"], in: directory), !point.isEmpty {
                return point
            }
        }
        return nil
    }

    // MARK: Snapshots

    /// A commit of the working tree as it is, made through a copy of the
    /// index so the person's own staging is left alone.
    static func snapshotCommit(in directory: String, keep: Bool) async throws -> String {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("openconvoy-index-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        if let index = try? await git(["rev-parse", "--path-format=absolute", "--git-path", "index"], in: directory),
           FileManager.default.fileExists(atPath: index) {
            // A copy keeps git's file stat cache, so unchanged files aren't read again.
            try? FileManager.default.copyItem(atPath: index, toPath: scratch)
        }
        let environment = ["GIT_INDEX_FILE": scratch]
        _ = try await git(["add", "-A", "--", "."], in: directory, environment: environment, timeout: 120)
        let tree = try await git(["write-tree"], in: directory, environment: environment)
        let commit = try await git(["commit-tree", "--no-gpg-sign", tree, "-m", "OpenConvoy snapshot"], in: directory)
        if keep {
            _ = try? await git(["update-ref", "refs/openconvoy/snapshots/\(commit)", commit], in: directory)
        }
        return commit
    }

    // MARK: Reading output

    /// Totals of `git diff --numstat`; binary files count as a file only.
    static func numstat(_ output: String) -> DiffStat {
        var stat = DiffStat()
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 2)
            guard fields.count == 3 else { continue }
            stat.files += 1
            stat.additions += Int(fields[0]) ?? 0
            stat.deletions += Int(fields[1]) ?? 0
        }
        return stat
    }

    static func join(_ folder: String, _ path: String) -> String {
        path.isEmpty ? folder : (folder as NSString).appendingPathComponent(path)
    }

    static func git(_ arguments: [String], in directory: String, environment extra: [String: String] = [:],
                    timeout: TimeInterval = 60) async throws -> String {
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_PAGER"] = "cat"
        environment["LC_ALL"] = "C"
        // commit-tree needs a name even where the person never set one.
        environment["GIT_AUTHOR_NAME"] = "OpenConvoy"
        environment["GIT_AUTHOR_EMAIL"] = "openconvoy@localhost"
        environment["GIT_COMMITTER_NAME"] = "OpenConvoy"
        environment["GIT_COMMITTER_EMAIL"] = "openconvoy@localhost"
        for (key, value) in extra { environment[key] = value }
        let result = await Shell.runAsync(Shell.gitPath, ["-c", "core.quotepath=on"] + arguments,
                                          cwd: directory, timeout: timeout, environment: environment)
        guard result.ok else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ToolInputError("git \(arguments.first ?? "") failed: \(detail.isEmpty ? "exit \(result.status)" : detail)")
        }
        // Diffs keep their trailing spaces; everything else is one value.
        return arguments.first == "diff" ? result.stdout : result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
