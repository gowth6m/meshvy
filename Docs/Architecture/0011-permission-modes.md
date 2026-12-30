# 11. Permission modes and approval cards

Accepted · 2026-12-29

## Context

Until 1.5.0 every thread ran with permissions bypassed: Claude Code with
`bypassPermissions`, Antigravity with `--dangerously-skip-permissions`, Grok
Build with `--always-approve`, and API threads could edit and run anything in
their folder. The only control was a project toggle, "API threads may run
commands". Other agent apps (T3 Code, Claude Code itself) let the person pick
how much an agent does on its own. OpenConvoy already has the pieces for the
person to answer from anywhere in the window: decision cards and the
waiting bar.

## Decision

**Three modes, per project and per thread.** `PermissionMode` is
`supervised` (reads are free; edits and commands ask), `acceptEdits` (edits
are free; commands and anything else ask) and `fullAccess` (nothing asks).
`ProjectSettings.permissionMode` is the project's; `Conversation.permissionMode`
overrides it for one thread, and nil follows the project. New projects start
at Auto-accept edits. A project saved before this keeps doing what it did:
Full access, or Auto-accept edits if commands were turned off.

**An approval is a decision card that holds the tool call open.** When a tool
needs the person's OK, `ProjectEngine.approve` posts a card carrying a
`ToolApproval` (the tool, the command or path, the edit as a diff) and awaits
a continuation. The turn keeps running; the thread shows as Waiting on you,
so the card is in the waiting bar. The person's pick resumes the tool in the
same turn, with no wake: Allow runs it once, "Allow and switch" raises the
thread's own mode to the least one that allows it, Deny returns an error to
the model. Changing a thread's or the project's mode lets any waiting tool
the new mode allows go ahead. Stopping the turn, the turn ending, or the app
quitting expires open cards, which then show that they didn't run.

**Where approvals come from, per runtime.**

- API threads: OpenConvoy's own workspace tools check the mode before running.
- Claude Code: `--permission-mode default|acceptEdits` with
  `--permission-prompt-tool mcp__openconvoy__permission_prompt`. Claude Code sends
  each prompt to the `OpenConvoy mcp` server, which forwards it to the engine like
  any project tool and answers `{"behavior":"allow"|"deny"}`. The MCP server's
  config sets a 24-hour `timeout`, and the bridge waits as long, since the
  person may be away.
- Codex (`codex exec`), Antigravity and Grok Build have no way to hand a
  prompt to OpenConvoy in a headless run. They get their most restrictive mode
  that still allows the mode's free actions: Codex runs read-only under
  Supervised and in its workspace-write sandbox without network under
  Auto-accept edits; Antigravity accepts edits; Grok Build asks nobody and
  skips. The picker says so for those runtimes. An ACP runtime would give
  them real approvals.

## Consequences

- The mode is in each thread's brief, so a model knows a denied call is the
  person's answer and not to retry it as it was.
- Full access is still one click away and is drawn in the needs-you colour,
  so it reads as a choice, not a default.
- Plan mode is separate work that reuses the same kind of card.
