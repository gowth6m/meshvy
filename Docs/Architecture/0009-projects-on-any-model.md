# 9. Projects on any model

Accepted · 2026-12-21

## Context

ADR 8 made a workspace follow Claude Code's projects: a coordinator that
starts threads. It did so with machinery built for one vendor: every agent
was a `claude` in a PTY on the board, threads were started through a CLI of
OpenConvoy's own, and they reported back by OpenConvoy typing a line into the
coordinator's terminal.

The ask now is for OpenConvoy to be that project experience as an app, laid out
like Claude projects (a coordinator chat, an Overview of threads, shared
instructions and memory), with the difference that the coordinator and each
thread can run on any model: Claude, OpenAI, Gemini, or any of the hundreds
on OpenRouter. The workspace map (PR #13) was dropped in the same decision.

ADR 6 said where a second provider would plug in and to build the seam only
once one was asked for. It has been.

## Decision

A new module, **ProjectKit**, owns the project model and runs it. The board
of terminals is replaced by a chat UI in later changes.

**One way to drive every model: wakes and project tools.** A turn starts from
one or more wakes (the person's message, a coordinator note, a thread's
report, a decision answered), rendered as tagged text so the model can tell
the person's words from another agent's. Agents reach the person and each
other only through the project tools: `post_message`, `request_decision`,
`start_thread`, `message_thread`, `message_coordinator`, `update_checklist`,
`resolve_thread`, memory and a few more. These mirror the tools Claude has
inside a Claude project. Because every model talks only to OpenConvoy, a Gemini
thread and a Claude coordinator cooperate without knowing about each other.

**Two kinds of runtime behind one protocol** (`AgentRuntime`):

- **Vendor CLIs**: Claude Code (`claude -p --output-format stream-json`),
  Codex (`codex exec --json`) and Antigravity (`agy -p --output-format
  stream-json`). They run on the person's own sign-in and bring their own file
  and shell tools; they reach the project tools through `OpenConvoy mcp`. Gemini
  CLI is not one of them: Google replaced it with Antigravity CLI for
  individual accounts on 2026-06-18.
- **The API runtime**: OpenConvoy's own agent loop (`APIRuntime`) over Anthropic
  Messages, Chat Completions (OpenAI, OpenRouter, Ollama, LM Studio) or the
  Gemini API, with OpenConvoy's own file and shell tools confined to the thread's
  folder.

The API runtime came first; the CLI runtimes and `OpenConvoy mcp` followed in
the same pull request.

**The catalog is every provider's own list.** OpenRouter's needs no key and
says which models take tools (427 of 484 on 2026-12-21), so the catalog can
always show the full set. Direct providers are added when their key is
present. A model that can't call tools is never offered, since it could
neither start a thread nor edit a file.

**State is derived, as in ADR 8.** `ThreadState` (Waiting on you, Ready for
review, Working, Idle, Resolved) comes from whether a turn is running, an
unanswered decision, the last update type, a failure, and `resolvedAt`.

## Consequences

- **Turn input is the same for every runtime.** Swapping a thread's model is
  `setModel`; a change of runtime drops the CLI session id, because one
  runtime can't resume another's session.
- **A model that answers in plain text still reaches the person.** If a turn
  ends with text and no `post_message`, the engine posts the text. Weaker
  models often skip the tool.
- **Commands run without asking** in API threads, inside the thread's folder,
  when the project allows commands (the default). Claude projects ask per
  tool call instead; a permission prompt needs the chat UI and comes with it.
- **The engine is testable without a Mac or a network.** Scripted clients
  drive the full coordinator-thread round trip in the test suite.
- **The board is gone.** Once the chat UI (`ProjectsUI`) was in, the canvas,
  terminals, browser, `AppState`, `AppShell` and the twelve modules behind
  them were removed, along with the SwiftTerm dependency. A 0.13 workspace is
  carried over once, as a project whose folders are its repositories
  (`ProjectLibrary.migrateWorkspaces`); its old worktrees are left where they
  are, and the uninstaller still hands them back.
- **Each thread gets a worktree.** `WorktreeFolders` cuts one per thread on a
  `openconvoy/<title>-<id>` branch under `~/.openconvoy/projects/<project>/threads`,
  one subfolder per repository when the project has several. Two threads
  editing the same repository never share a checkout.
