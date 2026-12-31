import Foundation
import Testing

@testable import ProjectKit

@Suite("GitHub repositories")
struct GitHubRepositoriesTests {
    static let claude = ModelChoice.api(.anthropic, "claude-opus-5-5")

    @Test("owner/name comes out of what a person pastes", arguments: [
        ("acme/shop-web", "acme/shop-web"),
        ("  acme/shop-web  ", "acme/shop-web"),
        ("https://github.com/acme/shop-web", "acme/shop-web"),
        ("https://github.com/acme/shop-web.git", "acme/shop-web"),
        ("https://github.com/acme/shop-web/pull/12", "acme/shop-web"),
        ("github.com/acme/shop.web", "acme/shop.web"),
        ("git@github.com:acme/shop-web.git", "acme/shop-web"),
        ("ssh://git@github.com/acme/shop-web", "acme/shop-web"),
    ])
    func pasted(input: String, expected: String) {
        #expect(GitHubRepositories.fullName(from: input) == expected)
    }

    @Test("text that isn't a GitHub repository reads as none", arguments: [
        "shop", "acme/", "/shop", "https://gitlab.com/acme/shop", "git@gitlab.com:acme/shop.git",
        "acme shop/web", "../etc", "acme/../x", "",
    ])
    func notPasted(input: String) {
        #expect(GitHubRepositories.fullName(from: input) == nil)
    }

    @Test("a clone's folder maps back to its owner/name, and other folders don't")
    func folders() {
        let root = "/Users/ada/.openconvoy/repos"
        let folder = GitHubRepositories.folder(for: "acme/shop-web", root: root)
        #expect(folder == "/Users/ada/.openconvoy/repos/acme/shop-web")
        #expect(GitHubRepositories.fullName(ofFolder: folder, root: root) == "acme/shop-web")
        #expect(GitHubRepositories.fullName(ofFolder: "/Users/ada/code/shop-web", root: root) == nil)
        #expect(GitHubRepositories.fullName(ofFolder: root + "/acme", root: root) == nil)
        #expect(GitHubRepositories.fullName(ofFolder: root + "/acme/shop/src", root: root) == nil)
    }

    @Test("pages from gh api --paginate are read back to back, newest push first, without repeats")
    func parsePages() throws {
        let text = """
        [{"full_name":"acme/shop-web","description":"Store [beta] {x}","private":true,"fork":false,"archived":false,"default_branch":"main","pushed_at":"2026-12-30T10:00:00Z"},
         {"full_name":"ada/dotfiles","description":null,"private":false,"fork":true,"archived":false,"default_branch":"master","pushed_at":"2026-12-01T10:00:00Z"}][{"full_name":"acme/shop-api","description":"say \\"hi\\" ]","private":true,"default_branch":"main","pushed_at":"2026-12-31T09:00:00Z"},
         {"full_name":"ACME/shop-web","private":true,"pushed_at":"2026-12-30T10:00:00Z"}]
        """
        let repositories = try GitHubRepositories.parse(text)
        #expect(repositories.map(\.fullName) == ["acme/shop-api", "acme/shop-web", "ada/dotfiles"])
        #expect(repositories[0].description == "say \"hi\" ]")
        #expect(repositories[1].isPrivate)
        #expect(repositories[1].description == "Store [beta] {x}")
        #expect(repositories[2].isFork)
        #expect(repositories[2].defaultBranch == "master")
        #expect(repositories[2].owner == "ada")
        #expect(repositories[2].name == "dotfiles")
    }

    @Test("an empty account reads as no repositories")
    func parseEmpty() throws {
        #expect(try GitHubRepositories.parse("[]").isEmpty)
        #expect(try GitHubRepositories.parse("").isEmpty)
    }

    @Test("a repository added after the project started becomes the coordinator's folder")
    func coordinatorFollowsFolders() async {
        let settings = ProjectSettings(name: "Shop", coordinatorModel: Self.claude, threadModel: Self.claude)
        let engine = ProjectEngine(state: ProjectState(settings: settings), runtimes: ScriptedRuntimes(clients: [:]),
                                   memory: MemoryStore(folder: temporaryFolder() + "/.memory"))
        #expect(await engine.state.coordinator.folder == nil)

        var next = settings
        next.folders = ["/repos/acme/shop-web", "/repos/acme/shop-api"]
        await engine.update(settings: next)
        #expect(await engine.state.coordinator.folder == "/repos/acme/shop-web")

        // Adding another keeps the coordinator where it is.
        next.folders.insert("/repos/acme/mobile", at: 0)
        await engine.update(settings: next)
        #expect(await engine.state.coordinator.folder == "/repos/acme/shop-web")

        // Removing its folder moves it to the first one left.
        next.folders.removeAll { $0 == "/repos/acme/shop-web" }
        await engine.update(settings: next)
        #expect(await engine.state.coordinator.folder == "/repos/acme/mobile")
    }
}
