# 11. Running headless, answered from a phone

Accepted · 2026-12-29

## Context

Threads run for a long time and stop to ask questions. With Meshvy only a
window on a laptop, a question asked while the person is away waits until
they are back at that laptop, and closing the lid stops every thread. The ask
is to run Meshvy on an always-on machine (a Mac mini, a VPS) and answer from a
phone.

## Decision

**A new module, ServeKit**, runs a library of projects with no UI and serves
an HTTP API plus a phone web app. It sits beside ProjectsUI as another surface
over ProjectKit and uses only Foundation and sockets, so it builds on Linux.

- **Same engine, no fork.** `ServeHost` opens each project exactly as
  `ProjectsModel.open` does: the same runtimes, worktrees, tool bridge and
  cross-project directory. Nothing about how a turn runs differs.
- **Two entry points.** The app binary answers `Meshvy serve` (keychain keys,
  macOS); a separate `meshvy-serve` product answers the same command on Linux
  (environment keys). Both also answer `mcp`, since CLI agents start the
  server's own binary to reach the project tools.
- **A web page, not a native app.** The phone client is one page served by
  the server, added to the home screen. Nothing to install or sign, and it
  works on any phone. A native client can use the same API later.
- **A small HTTP server of its own** over POSIX sockets, one request per
  connection plus long-lived server-sent event streams. Socket reads and
  writes stay on GCD queues, never on Swift concurrency threads (see the
  note in ADR 9 about blocking threads), and every socket has send and
  receive timeouts so a phone on a bad network can't hold anything.
- **Security is a pairing token plus a private network.** A 256-bit token,
  kept 0600 in `~/.meshvy/serve-token`, is delivered in a link's fragment and
  sent only as a bearer header. The server binds to loopback by default and
  the docs steer to Tailscale for reach and TLS rather than shipping a TLS
  stack. Wrong tokens are throttled per address. The page has a strict CSP
  (no inline script), and every message is rendered from escaped text.
- **Push through ntfy.** Real Web Push needs VAPID keys and per-browser
  subscriptions; posting to an ntfy topic (or anything that takes a POST)
  gives phone notifications with a click-through link and no keys. Alerts
  follow each project's existing notification settings.
- **One writer per project.** A lock file stops two servers on one library.
  The app and a server on the same library at once is documented as
  unsupported rather than detected, for now.

## Consequences

- The phone can answer, reply, start, stop, retry and resolve. Settings,
  models and new projects stay in the app.
- Moving projects to a server is copying their folders; paths in
  `project.json` must exist there.
- A later change could let the app attach to a running server as a client
  instead of running its own engines, which would lift the one-writer rule.
