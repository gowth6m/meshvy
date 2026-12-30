# Contributing to OpenConvoy

Thanks for looking. This is a macOS app for Claude-style projects, a
coordinator and threads, where each one can run on a different model, and the quickest way to be useful is to use it for
a day first — most of the good issues come from that rather than from reading
the code.

## Getting it running

You need macOS 14 or later and the Swift toolchain. **Xcode is optional** —
the Command Line Tools are enough to build and run:

```sh
git clone https://github.com/gowth6m/openconvoy.git
cd openconvoy
swift build              # ~35s cold, a few seconds after that
swift run OpenConvoy
```

For a real `.app` bundle (what the release ships):

```sh
./Scripts/build-app.sh   # UNIVERSAL=0 for a faster native-only build
open dist/OpenConvoy.app
```

To run a turn you need a model: a signed-in `claude`, `codex` or `agy`, or an
API key in Settings. The engine itself needs none of that to test.

### Tests

```sh
swift test                              # everything
swift test --filter ProjectKitTests     # one module
```

One caveat: `swift test` needs **full Xcode** to actually run. The Command Line
Tools ship swift-testing's framework but not a working runner, so on a
CLT-only machine the suites compile and then execute nothing — silently, exit
code 0. `Package.swift` has a comment explaining the search paths involved.

`ProjectKit`, `ProcessKit` and `OpenConvoyCore` have no AppKit in them, so their
suites also run on Linux with a Swift 6 toolchain. That is the quickest way to
test the engine: the model clients, the CLI runtimes' event parsing, the MCP
bridge and the turn scheduling all run against fakes.

### Self-tests

```sh
BIN=dist/OpenConvoy.app/Contents/MacOS/OpenConvoy   # or .build/debug/OpenConvoy

$BIN --mcptest                          # OpenConvoy mcp, end to end over the socket
$BIN --snapshot out.png [--thread ID]   # the window on the demo project
```

CI runs both, and attaches the snapshots to the build.

## How the code is laid out

```text
Apps/macOS/                  the app: entry point, menus, OpenConvoy mcp, harnesses
Packages/
  Foundation/OpenConvoyCore/     lenient decoding, formatting
  Platform/ProcessKit/       running a subprocess without blocking
  Platform/TerminalKit/      a shell on a pseudo-terminal, through SwiftTerm
  DesignSystem/              palette, type, the mark, sheet chrome
  Features/
    UpdateKit/               finding and installing a new OpenConvoy
    ProjectKit/              the engine: a coordinator and threads on any model
    ProjectsUI/              the window
Docs/
  Architecture/              ADRs: why it is this way
  signing.md                 certificates and notarisation
Tools/                       architecture check, formatting
```

Every module has a `README.md` saying what it is for, what it depends on, and
how to test it. Start there.

### The one rule

**A module may depend only on lower tiers.**

```text
OpenConvoyCore
  └─ ProcessKit · DesignSystem
       └─ UpdateKit · ProjectKit
            └─ ProjectsUI
                 └─ OpenConvoy
```

Plus one consequence worth stating on its own: **`ProjectKit` has no UI and no
AppKit.** Everything a project does, from scheduling turns to talking to each
provider, lives there and is tested without a window. If the engine needs
something from the app, pass it in (see `ThreadFolderProvider` and
`CredentialSource`).

Checked in CI, and locally:

```sh
python3 Tools/check-architecture.py
```

SwiftPM already rejects an undeclared dependency and a cycle. What it has no
opinion about is *direction* — nothing in a manifest stops `ProjectsUI` turning
up in `OpenConvoyCore`'s dependencies. That script is the part SwiftPM will not do
for you. Same-tier edges live in its `ALLOWED_PEERS`, each with a reason; if
you add one, add the reason.

### Where does my change go?

- **A new model provider** — a client in `ProjectKit/LLM`, its model list in
  `ModelCatalog`, its key in `CredentialSource`.
- **A new agent CLI** — a runtime next to `ClaudeCodeRuntime` in
  `ProjectKit/Runtime/CLIRuntimes.swift`, which shows how a CLI's event stream
  becomes a turn and how it is given `OpenConvoy mcp`.
- **A new project tool** — its spec in `ProjectTools`, its handling in
  `ProjectEngine.handleTool`. Every runtime gets it at once.
- **A view two screens need** — `DesignSystem`.
- **A new module** — open an issue first. The bar is in
  [ADR 1](Docs/Architecture/0001-modular-monolith.md); roughly, a
  nameable owner, a public surface narrower than its internals, and a test
  suite that makes sense on its own. Then add it to `TIERS` in
  `Tools/check-architecture.py`, or the check will tell you to.

## Style

Follow the file you are in. Concretely:

- **4 spaces**, no tabs. Lines under ~120 columns.
- `swift format` is configured in `.swift-format` and runs via
  `./Tools/format.sh`. **The repository is not formatted yet** — the config
  matches the house style but the pretty-printer still wants layout changes.
  That reformat is worth doing as its own reviewed
  commit; please do not fold it into a change that also moves code.
- One primary type per file, named after it. Extensions in `Type+Concern.swift`.
- `@Observable` for state, `async`/`await` and actors for concurrency. No new
  singletons; pass dependencies in. **Never block a thread inside Swift
  concurrency**: use `Shell.runAsync` or `ProcessStream`, not `Shell.run`, from
  async code. Blocking the cooperative pool once hung CI for four hours.
- **Comments say why, not what.** This is the strongest convention in the
  codebase and the most useful thing to copy. `Shell.run` explains why git gets
  `GIT_TERMINAL_PROMPT=0`. A comment restating the code is worse than none.
- Public API on a module boundary gets a doc comment. Internal code gets one
  when the reason is not obvious.

## Pull requests

1. Branch off `main`.
2. `swift build` clean — **CI fails on any warning in `Packages/` or `Apps/`**.
3. `python3 Tools/check-architecture.py` clean.
4. `swift test` for what you touched, and `--mcptest` if you touched the MCP
   bridge.
5. Describe what changed and why. If you made a trade-off, say so — a note in
   the PR about what you decided against is worth more than a tidy diff.
6. Behaviour change to anything persisted? Say so explicitly. A project someone
   cannot open is the worst bug this app has.

Architectural changes want an ADR in `Docs/Architecture/`, in the
style of the existing ones: context, decision, what was rejected and why, and a
concrete trigger for revisiting it.

## Reporting things

- **Bug** — what you did, what happened, what you expected. macOS version, and
  whether the build is from a release or from source.
- **Crash** — the macOS crash report, if you can get it.
- **Security** — not an issue, please. See [SECURITY.md](SECURITY.md).
