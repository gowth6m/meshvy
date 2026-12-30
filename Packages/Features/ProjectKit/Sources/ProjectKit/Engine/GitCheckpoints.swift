import Foundation
import ProcessKit

/// Snapshots and restores a conversation's files at turn checkpoints. The
/// app supplies one that uses git; the default keeps no files, so editing an
/// earlier message only rewinds the chat.
public protocol CheckpointService: Sendable {
    /// Snapshots every repository in `folder`. Empty when there is nothing
    /// to snapshot, such as a folder that isn't a git repository.
    func capture(folder: String, conversation: String, turn: Int) async throws -> [FileSnapshot]
    /// Puts the files back as they were in the snapshots.
    func restore(_ snapshots: [FileSnapshot]) async throws
    /// Forgets snapshots that can no longer be gone back to.
    func discard(_ snapshots: [FileSnapshot]) async
}

public struct NoCheckpoints: CheckpointService {
    public init() {}
    public func capture(folder: String, conversation: String, turn: Int) async throws -> [FileSnapshot] { [] }
    public func restore(_ snapshots: [FileSnapshot]) async throws {}
    public func discard(_ snapshots: [FileSnapshot]) async {}
}

/// Turn checkpoints as hidden git commits, the way T3 Code keeps them.
///
/// Capturing stages the whole working tree (tracked changes and new files,
/// not ignored ones) into a throwaway index, writes it as a commit on top of
/// HEAD, and points `refs/openconvoy/checkpoints/<conversation>/<turn>` at it.
/// The person's own index, branch and files are never touched, and the ref
/// is not a branch, so it shows in no branch list and is never pushed.
///
/// Restoring reads that commit's tree back into the working tree with a
/// throwaway index holding everything there now, so files made after the
/// checkpoint are removed too. Ignored files (build output, node_modules)
/// are left alone both ways. If the thread committed after the checkpoint
/// and hasn't pushed those commits, the branch goes back as well; pushed
/// commits stay, and only the files go back.
public struct GitCheckpoints: CheckpointService {
    public init() {}

    public static func ref(conversation: String, turn: Int) -> String {
        "refs/openconvoy/checkpoints/\(conversation)/\(turn)"
    }

    public func capture(folder: String, conversation: String, turn: Int) async throws -> [FileSnapshot] {
        var snapshots: [FileSnapshot] = []
        for repository in await Self.repositories(in: folder) {
            snapshots.append(try await Self.capture(repository, ref: Self.ref(conversation: conversation, turn: turn)))
        }
        return snapshots
    }

    public func restore(_ snapshots: [FileSnapshot]) async throws {
        for snapshot in snapshots { try await Self.restore(snapshot) }
    }

    public func discard(_ snapshots: [FileSnapshot]) async {
        for snapshot in snapshots {
            _ = await Self.git(["update-ref", "-d", snapshot.ref], in: snapshot.repository)
        }
    }

    // MARK: - Steps

    /// The folder itself when it is a repository's top level; otherwise the
    /// repositories directly inside it, as a multi-repository thread has.
    static func repositories(in folder: String) async -> [String] {
        if let top = await topLevel(folder) {
            return [top]
        }
        let children = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        var found: [String] = []
        for name in children.sorted() where !name.hasPrefix(".") {
            let path = (folder as NSString).appendingPathComponent(name)
            if let top = await topLevel(path) { found.append(top) }
        }
        return found
    }

    /// The path, when it is the top of a git working tree.
    private static func topLevel(_ path: String) async -> String? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        let result = await git(["rev-parse", "--show-toplevel"], in: path)
        guard result.ok else { return nil }
        let top = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = { (p: String) in URL(fileURLWithPath: p).resolvingSymlinksInPath().standardizedFileURL.path }
        return resolved(top) == resolved(path) ? path : nil
    }

    static func capture(_ repository: String, ref: String) async throws -> FileSnapshot {
        let head = await revision("HEAD", in: repository)
        let index = try await scratchIndex(for: repository)
        defer { try? FileManager.default.removeItem(atPath: index) }
        let environment = ["GIT_INDEX_FILE": index]
        try await run(["add", "-A"], in: repository, environment: environment, timeout: 120)
        let tree = try await run(["write-tree"], in: repository, environment: environment)
        var arguments = ["commit-tree", "--no-gpg-sign", tree, "-m", "OpenConvoy checkpoint \(ref)"]
        if let head { arguments += ["-p", head] }
        let commit = try await run(arguments, in: repository)
        try await run(["update-ref", ref, commit], in: repository)
        return FileSnapshot(repository: repository, ref: ref, commit: commit, head: head)
    }

    static func restore(_ snapshot: FileSnapshot) async throws {
        let repository = snapshot.repository
        guard FileManager.default.fileExists(atPath: repository) else {
            throw ToolInputError("The folder \(repository) is gone, so its files can't go back.")
        }
        // Files first: everything there now goes into a scratch index, so
        // reading the checkpoint's tree over it also removes what is new.
        let index = try await scratchIndex(for: repository)
        defer { try? FileManager.default.removeItem(atPath: index) }
        let environment = ["GIT_INDEX_FILE": index]
        try await run(["add", "-A"], in: repository, environment: environment, timeout: 120)
        try await run(["read-tree", "-u", "--reset", snapshot.commit], in: repository, environment: environment, timeout: 120)

        // Then the branch, when only local commits came after.
        if let base = snapshot.head, let head = await revision("HEAD", in: repository), head != base,
           await git(["merge-base", "--is-ancestor", base, "HEAD"], in: repository).ok {
            let after = await count(["rev-list", "--count", "\(base)..HEAD"], in: repository)
            let unpushed = await count(["rev-list", "--count", "\(base)..HEAD", "--not", "--remotes"], in: repository)
            if after > 0, after == unpushed {
                try await run(["reset", "--soft", base], in: repository)
            }
        }
        // The real index now matches HEAD, so every change since HEAD shows
        // as unstaged, which is how a thread's work usually looks.
        if await revision("HEAD", in: repository) != nil {
            try await run(["read-tree", "HEAD"], in: repository)
        }
    }

    // MARK: - git

    /// A copy of the repository's index, so git can reuse its file stats
    /// instead of hashing every file again.
    private static func scratchIndex(for repository: String) async throws -> String {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("openconvoy-index-\(UUID().uuidString)").path
        let path = try await run(["rev-parse", "--path-format=absolute", "--git-path", "index"], in: repository)
        if FileManager.default.fileExists(atPath: path) {
            try FileManager.default.copyItem(atPath: path, toPath: scratch)
        }
        return scratch
    }

    private static func revision(_ name: String, in repository: String) async -> String? {
        let result = await git(["rev-parse", "--verify", "--quiet", name + "^{commit}"], in: repository)
        let value = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.ok && !value.isEmpty ? value : nil
    }

    private static func count(_ arguments: [String], in repository: String) async -> Int {
        Int(await git(arguments, in: repository).stdout.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
    }

    @discardableResult
    private static func run(_ arguments: [String], in repository: String,
                            environment: [String: String] = [:], timeout: TimeInterval = 30) async throws -> String {
        let result = await git(arguments, in: repository, environment: environment, timeout: timeout)
        guard result.ok else {
            let reason = result.timedOut ? "timed out" : result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ToolInputError("git \(arguments.first ?? "") failed in \(repository): \(reason)")
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func git(_ arguments: [String], in repository: String,
                    environment extra: [String: String] = [:], timeout: TimeInterval = 30) async -> Shell.Result {
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_PAGER"] = "cat"
        environment["LC_ALL"] = "C"
        // A checkpoint commit needs a name even where git has none set up.
        // It never leaves the machine, so a fixed one is fine.
        environment["GIT_AUTHOR_NAME"] = environment["GIT_AUTHOR_NAME"] ?? "OpenConvoy"
        environment["GIT_AUTHOR_EMAIL"] = environment["GIT_AUTHOR_EMAIL"] ?? "checkpoints@openconvoy.local"
        environment["GIT_COMMITTER_NAME"] = environment["GIT_COMMITTER_NAME"] ?? "OpenConvoy"
        environment["GIT_COMMITTER_EMAIL"] = environment["GIT_COMMITTER_EMAIL"] ?? "checkpoints@openconvoy.local"
        environment.merge(extra) { _, new in new }
        return await Shell.runAsync(Shell.gitPath, ["-C", repository] + arguments, cwd: nil, timeout: timeout, environment: environment)
    }
}
