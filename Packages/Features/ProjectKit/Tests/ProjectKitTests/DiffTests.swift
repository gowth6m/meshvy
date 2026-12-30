import Foundation
import Testing

@testable import ProjectKit
import ProcessKit

@Suite("Diffs")
struct DiffTests {
    static let sample = """
    diff --git a/src/checkout/PaymentStep.tsx b/src/checkout/PaymentStep.tsx
    index 3f2a1c0..8b9d4e2 100644
    --- a/src/checkout/PaymentStep.tsx
    +++ b/src/checkout/PaymentStep.tsx
    @@ -10,6 +10,8 @@ export function PaymentStep() {
       const cart = useCart()
    -  const methods = ["card"]
    +  const methods = supportsApplePay()
    +    ? ["apple_pay", "card"]
    +    : ["card"]
       return (
         <Step title="Payment">
    @@ -40,3 +42,3 @@ function Total() {
    -  return <b>{total}</b>
    +  return <strong>{total}</strong>
     }
    \\ No newline at end of file
    diff --git a/src/api/apple-pay/session.ts b/src/api/apple-pay/session.ts
    new file mode 100644
    index 0000000..1b2c3d4
    --- /dev/null
    +++ b/src/api/apple-pay/session.ts
    @@ -0,0 +1,2 @@
    +export async function session() {
    +}
    diff --git a/old name.txt b/new name.txt
    similarity 90%
    rename from old name.txt
    rename to new name.txt
    diff --git a/logo.png b/logo.png
    deleted file mode 100644
    index 1234567..0000000
    Binary files a/logo.png and /dev/null differ
    """

    @Test("a unified diff becomes files, hunks and numbered lines")
    func parse() throws {
        let files = UnifiedDiff.parse(Self.sample)
        #expect(files.map(\.path) == ["src/checkout/PaymentStep.tsx", "src/api/apple-pay/session.ts", "new name.txt", "logo.png"])
        #expect(files.map(\.status) == [.modified, .added, .renamed, .deleted])

        let payment = files[0]
        #expect(payment.hunks.count == 2)
        #expect(payment.additions == 4)
        #expect(payment.deletions == 2)
        #expect(payment.hunks[0].section == "export function PaymentStep() {")
        let first = payment.hunks[0].lines
        #expect(first[0] == DiffLine(kind: .context, text: "  const cart = useCart()", oldNumber: 10, newNumber: 10))
        #expect(first[1] == DiffLine(kind: .removed, text: "  const methods = [\"card\"]", oldNumber: 11))
        #expect(first[2] == DiffLine(kind: .added, text: "  const methods = supportsApplePay()", newNumber: 11))
        #expect(first.last == DiffLine(kind: .context, text: "    <Step title=\"Payment\">", oldNumber: 13, newNumber: 15))
        #expect(payment.hunks[1].lines.last?.kind == .note)

        #expect(files[1].oldPath == nil)
        #expect(files[1].hunks[0].lines.map(\.newNumber) == [1, 2])
        #expect(files[2].oldPath == "old name.txt")
        #expect(files[3].isBinary)
        #expect(files[3].newPath == nil)
        #expect(DiffStat(files) == DiffStat(files: 4, additions: 6, deletions: 2))
    }

    @Test("quoted paths are read as git writes them")
    func quoted() {
        #expect(UnifiedDiff.unquote("\"a/caf\\303\\251 \\\"x\\\".txt\"") == "a/café \"x\".txt")
        let files = UnifiedDiff.parse("diff --git \"a/caf\\303\\251.txt\" \"b/caf\\303\\251.txt\"\n--- \"a/caf\\303\\251.txt\"\n+++ \"b/caf\\303\\251.txt\"\n@@ -1 +1 @@\n-a\n+b\n")
        #expect(files.first?.path == "café.txt")
        #expect(files.first?.additions == 1)
    }

    @Test("a context line whose space was stripped still counts, by the hunk's lengths")
    func blankContext() {
        let files = UnifiedDiff.parse("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1,3 +1,3 @@\n x\n\n-y\n+z\n")
        let lines = files.first?.hunks.first?.lines ?? []
        #expect(lines.map(\.kind) == [.context, .context, .removed, .added])
        #expect(lines[3].newNumber == 3)
        let (old, new) = UnifiedDiff.ranges(fromHunkHeader: "@@ -5 +7,0 @@ f()")
        #expect(old == (5, 1) && new == (7, 0))
    }

    @Test("comments go to the thread with their file, line and code")
    func message() {
        let comments = [
            DiffComment(path: "src/b.ts", line: 3, side: .new, code: "  return x", text: "Return early instead."),
            DiffComment(path: "src/a.ts", line: 12, side: .old, code: "legacy()", text: "Why was this removed?"),
        ]
        let text = DiffComment.message(comments, scope: .turn, note: "Looks close.")
        #expect(text.hasPrefix("I reviewed the changes from your last turn and left 2 comments."))
        #expect(text.contains("Looks close."))
        let a = text.range(of: "src/a.ts:12 (removed line)")
        let b = text.range(of: "src/b.ts:3")
        #expect(a != nil && b != nil && a!.lowerBound < b!.lowerBound)
        #expect(text.contains("```\n- legacy()\n```\nWhy was this removed?"))
    }

    // MARK: Git

    static func git(_ arguments: [String], in folder: String) async -> String {
        let result = await Shell.runAsync(Shell.gitPath, ["-C", folder, "-c", "user.email=a@b", "-c", "user.name=a",
                                                          "-c", "commit.gpgsign=false"] + arguments, cwd: nil)
        #expect(result.ok, "git \(arguments) failed: \(result.stderr)")
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func repository() async throws -> String {
        let repo = temporaryFolder()
        _ = await git(["init", "-q", "-b", "main"], in: repo)
        try "one\ntwo\nthree\n".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        _ = await git(["add", "."], in: repo)
        _ = await git(["commit", "-q", "-m", "start"], in: repo)
        return repo
    }

    @Test("a turn's snapshots show what it changed, new files included, and leave the index alone")
    func turnSnapshots() async throws {
        let repo = try await Self.repository()
        let diffs = GitDiffs()
        try "staged\n".write(toFile: repo + "/staged.txt", atomically: true, encoding: .utf8)
        _ = await Self.git(["add", "staged.txt"], in: repo)

        let before = await diffs.snapshot(folder: repo)
        #expect(before.commits.keys.sorted() == [""])
        try "one\n2\nthree\n".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        try "new\n".write(toFile: repo + "/b.txt", atomically: true, encoding: .utf8)
        let after = await diffs.snapshot(folder: repo)

        let changes = before.changes(to: after)
        #expect(changes.count == 1)
        let stat = await diffs.stat(of: changes, folder: repo)
        #expect(stat == DiffStat(files: 2, additions: 2, deletions: 1))
        let files = try await diffs.diff(.turn, folder: repo, turn: TurnChanges(repositories: changes, stat: stat), base: nil)
        #expect(files.map(\.path) == ["a.txt", "b.txt"])
        #expect(files.map(\.status) == [.modified, .added])

        // The person's staging is as they left it, and nothing was committed.
        #expect(await Self.git(["diff", "--cached", "--name-only"], in: repo) == "staged.txt")
        #expect(await Self.git(["rev-list", "--count", "HEAD"], in: repo) == "1")
        #expect(await Self.git(["for-each-ref", "--format=%(refname)", "refs/openconvoy/snapshots"], in: repo).split(separator: "\n").count == 2)
    }

    @Test("the branch shows its commits since main; uncommitted shows the rest")
    func branchAndUncommitted() async throws {
        let repo = try await Self.repository()
        _ = await Self.git(["checkout", "-q", "-b", "openconvoy/feature"], in: repo)
        try "committed\n".write(toFile: repo + "/c.txt", atomically: true, encoding: .utf8)
        _ = await Self.git(["add", "."], in: repo)
        _ = await Self.git(["commit", "-q", "-m", "feature"], in: repo)
        try "loose\n".write(toFile: repo + "/d.txt", atomically: true, encoding: .utf8)

        let diffs = GitDiffs()
        #expect(try await diffs.diff(.branch, folder: repo, turn: nil, base: nil).map(\.path) == ["c.txt"])
        #expect(try await diffs.diff(.branch, folder: repo, turn: nil, base: "main").map(\.path) == ["c.txt"])
        #expect(try await diffs.diff(.uncommitted, folder: repo, turn: nil, base: nil).map(\.path) == ["d.txt"])
    }

    @Test("a folder of several repositories diffs each, under its name")
    func severalRepositories() async throws {
        let folder = temporaryFolder()
        let api = try await Self.repository()
        try FileManager.default.moveItem(atPath: api, toPath: folder + "/api")
        try "x\n".write(toFile: folder + "/api/new.txt", atomically: true, encoding: .utf8)
        let files = try await GitDiffs().diff(.uncommitted, folder: folder, turn: nil, base: nil)
        #expect(files.map(\.path) == ["api/new.txt"])
    }

    @Test("a thread's turn that edits files logs its changes, and comments reach it as the person's message")
    func engineTurn() async throws {
        let repo = try await Self.repository()
        let gemini = ModelChoice.api(.google, "gemini-3.1-pro")
        let thread = ScriptedClient { request in
            if request.lastWake.contains("from=\"person\"") && !request.afterTool {
                return call("write_file", ["path": "a.txt", "content": "one\nTWO\nthree\n"])
            }
            if request.afterTool && request.lastResults.first?.contains("Wrote") == true {
                return call("post_message", ["text": "Done.", "update_type": "result"])
            }
            return .assistant("")
        }
        let settings = ProjectSettings(name: "P", folders: [repo], coordinatorModel: gemini, threadModel: gemini)
        let engine = ProjectEngine(
            state: ProjectState(settings: settings),
            runtimes: ScriptedRuntimes(clients: [gemini.spec: thread]),
            memory: MemoryStore(folder: temporaryFolder())
        )
        let id = try await engine.personStartsThread("Capitalise two")
        await engine.waitUntilIdle()

        let log = try #require(await engine.latestChangedTurn(in: id))
        #expect(log.kind == .turnLog)
        #expect(log.changes?.stat == DiffStat(files: 1, additions: 1, deletions: 1))
        let files = try await engine.diff(.turn, in: id)
        #expect(files.first?.hunks.first?.lines.contains(DiffLine(kind: .added, text: "TWO", newNumber: 2)) == true)
        #expect(try await engine.diff(.uncommitted, in: id).map(\.path) == ["a.txt"])

        await engine.personComments([DiffComment(path: "a.txt", line: 2, side: .new, code: "TWO", text: "Lowercase is fine.")],
                                    scope: .turn, in: id)
        await engine.waitUntilIdle()
        let person = await engine.state.conversation(id)?.messages.last { $0.author.kind == .person }
        #expect(person?.text.contains("**`a.txt:2`**") == true)
        #expect(thread.requests.contains { $0.lastWake.contains("Lowercase is fine.") })
    }
}
