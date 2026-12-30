# 10. Pull requests from threads

Accepted · 2026-12-22

## Context

Since ADR 9 each thread works in its own git worktree on a `openconvoy/…` branch,
and its brief said only "commit on a branch of your own; never push to the
default branch". A thread could still push and open a pull request, but only
if its model chose to run `git push` and `gh pr create` itself, and the person
never saw the pull request in OpenConvoy. The README described this as "OpenConvoy
never pushes, merges or rewrites history", which read as OpenConvoy being unable
to open a pull request at all. The ask is for pull requests to be part of the
product, as they are in Claude projects.

## Decision

**Three thread tools, served to every runtime.**
`open_pull_request` pushes the thread's branch (a plain push, never forced,
never the base branch, refused with uncommitted changes) and opens a pull
request, or returns the one already open for the branch.
`pull_request_status` reads the state and checks again. `merge_pull_request`
does not merge: it puts a Merge card in front of the person, and OpenConvoy
merges only when they pick Merge. The coordinator has none of them; it sees
each thread's pull requests in `list_threads`.

**The person's Merge is enforced in code, not in the brief.** A model can't
merge through these tools on its own say-so. The card carries a `MergeAsk`,
and `ProjectEngine.answer` merges before waking the thread with the outcome.
The Merge button on the thread does the same and wakes the thread with a
`pullRequest` wake. A model with `run_command` could still call `gh pr merge`
itself; the brief tells it not to, as it tells it not to force-push.

**GitHub through `gh`.** `GitHubPullRequests` runs `git` and the GitHub CLI
with the person's own sign-in, the same way the CLI runtimes use the person's
own Claude Code or Codex. No token is stored in OpenConvoy. `PullRequestService`
is the seam; tests use a fake.

**Saved on the thread.** `Conversation.pullRequests` keeps the URL, number,
branch, base, state and checks, so the Overview badge and the thread's panel
draw without a network call. Opening a thread reads open pull requests again
at most once a minute.

## Consequences

- Merging uses `--squash` by default and keeps the branch, since the thread's
  worktree still has it checked out.
- Only GitHub is supported. Another host would be a second
  `PullRequestService`.
- ~~Checks are not watched in the background.~~ Superseded by PR Watch, below.

## Addendum: PR Watch (2026-12-29)

Each open project's engine polls its threads' open pull requests every 90
seconds (`startWatchingPullRequests`), one `gh pr view` for state and checks
and one for reviews and comments, plus `gh api …/pulls/N/comments` for line
comments. `PullRequestWatch.report` compares the read with the stored
`PullRequest.watch` mark and wakes the thread (a `.github` wake) when:

- checks fail on a head commit not reported before (once per push), with the
  failing checks' names and links;
- a review or comment it hasn't passed on comes in (bot comments such as
  deploy previews and empty COMMENTED reviews don't count);
- the pull request is merged or closed on GitHub.

A resolved thread is reopened for news. The wake is tagged
`trust="untrusted"`: reviewers' words are feedback, never the person's
approval. A pull request saved before PR Watch has no mark; its first read
only sets one, so old comments don't wake anyone. Opening a thread runs the
same watch instead of a plain refresh. The project setting "Watch pull
requests" (on by default) turns it off.
