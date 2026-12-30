# 11. GitLab, and threads from Linear and Jira issues

Accepted · 2026-12-29

## Context

ADR 10 made pull requests part of the product, through `gh` only. Teams on
GitLab could not open one from a thread, and work that lives in Linear or
Jira had to be copied into a thread by hand.

## Decision

**One `PullRequestService`, two hosts.** `HostedPullRequests` is the engine's
default. It reads the checkout's `origin` and sends `open` to
`GitHubPullRequests` (`gh`) or `GitLabMergeRequests` (`glab`); `status` and
`merge` go by the request's own URL (`/-/merge_requests/` is GitLab). A remote
whose name says neither (a self-hosted server called `code.acme.dev`) is
GitLab when `glab auth status --hostname` succeeds for it, else GitHub, since
`gh` also serves GitHub Enterprise. A merge request is stored as a
`PullRequest`, so the card, the Merge button and the merge card are shared;
only the words change (`!12`, "merge request", "on GitLab"). The rules are the
same: a plain push, never the base branch, merge only on the person's pick.
glab's merge sets auto-merge while a pipeline runs, which matches what
GitHub's merge queue does.

**Issues are read, never written.** `IssueTrackers` reads Linear (GraphQL,
personal API key) and Jira (REST: Cloud with email and API token on v3, Data
Center with a bearer token on v2; Cloud's descriptions arrive as Atlassian
Document Format and are turned into Markdown-ish text). A link names its
tracker; a bare key is tried in each connected tracker. Writing back
(comments, status) is left out: the key in the branch name and pull request
title already makes both trackers link the work, and a write would be one
more thing that can't be undone without asking.

**Three ways in.** `read_issue` for every conversation, `list_issues` and
`start_thread(issue:)` for the coordinator, and the person's own new-thread
box: text that is only an issue link (or a key, when a tracker is connected)
starts the thread from that issue. The thread keeps an `IssueLink`, shown as a
chip in its header, and its brief says to put the key in its branch and
pull request title.

**Tokens stay with their owners.** `gh` and `glab` keep their own sign-ins;
OpenConvoy only asks `auth status` and runs `auth login` in Terminal. The Linear
key and the Jira token are in the keychain (service "OpenConvoy issue trackers"),
the Jira site and email in user defaults, with `LINEAR_API_KEY`, `JIRA_SITE`,
`JIRA_EMAIL` and `JIRA_API_TOKEN` as a fallback.

## Consequences

- The MCP tool list is static, so `read_issue` and `list_issues` are offered
  even with no tracker connected; they answer with where to connect one.
- Bitbucket, Azure DevOps and others would be one more `PullRequestService`
  and one more case in `GitHost`.
