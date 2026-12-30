# 11. An MCP server for other apps

Accepted · 2026-12-29

## Context

OpenConvoy already speaks MCP, but only inwards: each CLI agent starts
`OpenConvoy mcp --socket … --conversation …` to reach its own project's tools.
Nothing outside OpenConvoy could hand it work. T3 Code offers an MCP endpoint so
other apps can drive it, and the ask is the same for OpenConvoy: let Claude
Desktop, Claude Code, Cursor, Raycast or a script start a thread and read how
it is going, without the person opening the window.

## Decision

**The same binary, one more mode.** `OpenConvoy mcp --external` is a stdio MCP
server another app starts. Like the per-project server it holds no state: it
forwards each `tools/call` over a Unix socket and prints the answer. The
socket is `/tmp/openconvoy-<uid>/app.sock`, beside the per-project ones, in the
folder only this user can open (0700, socket 0600).

**Five tools, answered against every open project** (`ExternalAPI` in
ProjectKit, so it is tested on Linux): `list_projects`, `list_threads`,
`start_thread`, `thread_status` and `message_thread`. A project is named by
id or name, and may be left out when there is only one. `thread_id
coordinator` reaches the project chat. Archived projects are listed nowhere
and take no work.

**Work from another app is the person's own.** A thread it starts goes
through `ProjectEngine.personStartsThread`, the same path as the Threads
panel's +, so the task is the person's first message and the thread runs on
the project's thread model unless a model spec is given. A note under it says
which app it came from (the MCP `clientInfo` title or name), so the person can
tell later.

**Off until the person turns it on.** The app only listens on the socket
while Settings ▸ Other apps ▸ "Let other apps start threads" is on
(`openconvoy.allowOtherApps`). Threads run with their CLI's permissions
bypassed, so a new way to start one should be a choice. With it off, or the
app closed, every call answers with how to turn it on.

## Consequences

- No new trust boundary: anything that can open the socket already runs as
  the person and could reach the per-project sockets. The switch is consent,
  not security.
- No way for another app to answer a decision card or merge a pull request.
  Those stay the person's, in the window. `message_thread` can still say
  anything as the person, which is what connecting the app means.
- The app must be open. A headless `openconvoy serve` (a separate piece of work)
  would answer on the same socket with the same `ExternalAPI`.
