# 11. Plan mode for threads

Accepted · 2026-12-29

## Context

Threads carry work through by themselves, which is the point of OpenConvoy, but
for large or risky changes the person wants to see the approach before any
file changes. T3 Code and Claude Code both offer a plan mode. OpenConvoy runs four
CLI agents and its own API loop, and only some of them have a plan mode of
their own, so the approval has to live in OpenConvoy, not in any one agent.

## Decision

**Plan mode is a flag on the thread** (`Conversation.planning`), set when the
thread starts: from Project settings > General ("New threads plan first",
`ProjectSettings.planFirst`), from the Plan first box when the person starts a
thread, or by the coordinator with `start_thread`'s `plan_first`. The person
can turn it on or off from the thread's menu or its header chip.

**A plan is a decision card with the plan attached** (`Decision.plan`), posted
by a new thread tool, `submit_plan`. Its options are fixed: Approve and
Change. Approve clears `planning` and wakes the thread to carry the plan out.
Change, or any message the person writes while the card waits, closes the
card without a turn of its own, so the thread revises from the person's words.
A new plan closes a waiting one. Turning plan mode off while a plan waits
counts as approving it. Only the person can end plan mode; there is no tool
for a thread to leave it.

**OpenConvoy enforces it, and each agent's own mode backs it up.**
- API threads are offered only `read_file`, `list_files` and `search`, and
  the engine refuses every other workspace tool, `open_pull_request` and
  `merge_pull_request` while `planning` is set.
- Claude Code runs with `--permission-mode plan` and `ExitPlanMode`
  disallowed, since the plan goes through `submit_plan`.
- Codex runs with `--sandbox read-only`.
- Antigravity runs with `--mode plan` and without
  `--dangerously-skip-permissions`, so edits wait on an approval nobody gives
  in a headless run.
- Grok Build has no plan mode flag; it runs with `--tools` limited to its
  read-only tools and without `--always-approve`.
- The brief gains a "Plan mode is on" section telling the thread to explore,
  call `submit_plan` and stop.

## Consequences

- The flag takes effect at the start of a turn for CLI agents, whose flags
  are fixed per process; the engine's own refusals apply at once.
- A CLI shell command that passes its agent's read-only checks can still
  write (Claude Code says as much about plan mode); OpenConvoy does not sandbox
  CLIs beyond their own modes.
- Permission modes (a separate change) also decide CLI flags. Plan mode wins
  while it is on.
