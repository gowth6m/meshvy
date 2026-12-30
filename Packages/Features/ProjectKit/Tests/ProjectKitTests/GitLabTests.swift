import Foundation
import Testing

@testable import ProjectKit

@Suite("GitLab")
struct GitLabTests {
    @Test("reads glab's merge request JSON")
    func parse() throws {
        let json = """
        {"iid":12,"web_url":"https://gitlab.com/acme/shop/-/merge_requests/12","title":"fix: login","state":"opened",
         "draft":false,"source_branch":"openconvoy/fix-login","target_branch":"main","head_pipeline":{"status":"running"}}
        """
        let request = try GitLabMergeRequests.parse(Data(json.utf8), folder: "/tmp/x")
        #expect(request.number == 12)
        #expect(request.state == .open)
        #expect(request.checks == .pending)
        #expect(request.host == .gitlab)
        #expect(request.reference == "!12")
        #expect(request.summary.contains("openconvoy/fix-login → main"))

        let draft = try GitLabMergeRequests.parse(Data(json.replacingOccurrences(of: "\"draft\":false", with: "\"draft\":true").utf8), folder: "/tmp/x")
        #expect(draft.state == .draft)
        let merged = try GitLabMergeRequests.parse(Data(json.replacingOccurrences(of: "\"opened\"", with: "\"merged\"").utf8), folder: "/tmp/x")
        #expect(merged.state == .merged)
        #expect(throws: ToolInputError.self) { try GitLabMergeRequests.parse(Data("nope".utf8), folder: "/tmp/x") }
    }

    @Test("pipeline statuses become checks")
    func checks() {
        #expect(GitLabMergeRequests.checks(nil) == .none)
        #expect(GitLabMergeRequests.checks("success") == .passing)
        #expect(GitLabMergeRequests.checks("failed") == .failing)
        #expect(GitLabMergeRequests.checks("canceled") == .failing)
        #expect(GitLabMergeRequests.checks("waiting_for_resource") == .pending)
        #expect(GitLabMergeRequests.checks("skipped") == .none)
    }

    @Test("finds the merge request in glab's output, and its project")
    func output() {
        let output = """
        Creating merge request for openconvoy/fix-login into main in acme/shop

        !12 fix: login (openconvoy/fix-login)
         https://gitlab.example.com/acme/team/shop/-/merge_requests/12
        """
        let url = GitLabMergeRequests.requestURL(in: output)
        #expect(url == "https://gitlab.example.com/acme/team/shop/-/merge_requests/12")
        #expect(GitLabMergeRequests.number(of: url ?? "") == 12)
        #expect(GitLabMergeRequests.repository(of: url ?? "") == "https://gitlab.example.com/acme/team/shop")
    }

    @Test("tells GitHub and GitLab remotes apart")
    func hosts() async {
        #expect(GitHost.hostname(ofRemote: "git@gitlab.com:acme/shop.git") == "gitlab.com")
        #expect(GitHost.hostname(ofRemote: "ssh://git@code.acme.dev:2222/acme/shop.git") == "code.acme.dev")
        #expect(GitHost.guess(remote: "https://github.com/acme/shop.git") == .github)
        #expect(GitHost.guess(remote: "git@gitlab.acme.dev:acme/shop.git") == .gitlab)
        #expect(GitHost.guess(remote: "https://code.acme.dev/acme/shop.git") == nil)
        // A neutral name: GitLab only when glab is signed in to it.
        #expect(await HostedPullRequests.host(ofRemote: "https://code.acme.dev/acme/shop.git", glabKnows: { $0 == "code.acme.dev" }) == .gitlab)
        #expect(await HostedPullRequests.host(ofRemote: "https://code.acme.dev/acme/shop.git", glabKnows: { _ in false }) == .github)
        #expect(GitHost.of(requestURL: "https://github.com/acme/shop/pull/7") == .github)
    }

    @Test("status and merge go to the host the request lives on")
    func routing() async throws {
        let github = FakePullRequests()
        let gitlab = FakePullRequests()
        let hosted = HostedPullRequests(github: github, gitlab: gitlab, glabKnows: { _ in false })
        let request = PullRequest(url: "https://gitlab.com/acme/shop/-/merge_requests/3", number: 3, title: "x",
                                  branch: "b", base: "main", state: .open, folder: "/tmp/x")
        _ = try await hosted.merge(request, method: .squash)
        #expect(gitlab.merged.map(\.url) == [request.url])
        #expect(github.merged.isEmpty)
    }
}

@Suite("Git host sign-in")
struct GitHostStatusTests {
    @Test("reads gh and glab auth status")
    func parse() {
        let gh = """
        github.com
          ✓ Logged in to github.com account ada (keyring)
          - Active account: true
        """
        #expect(GitHostStatus.parse(gh, ok: true) == .signedIn("ada on github.com"))
        let glab = """
        gitlab.com
          ✓ Logged in to gitlab.com as ada (/Users/ada/.config/glab-cli/config.yml)
        code.acme.dev
          x code.acme.dev: API call failed: 401 Unauthorized
        """
        #expect(GitHostStatus.parse(glab, ok: false) == .signedIn("ada on gitlab.com"))
        #expect(GitHostStatus.parse("You are not logged into any GitHub hosts. To log in, run: gh auth login", ok: false) == .signedOut)
    }
}
