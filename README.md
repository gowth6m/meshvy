<img src="Docs/mark.png" width="72" alt="">

# OpenConvoy

**Claude-style projects, on any model.** You talk to a coordinator; it starts a
thread for each piece of work and tells you how each one went. The coordinator
and every thread can run on a different model: Claude, GPT, Gemini, anything on
OpenRouter, or a model on your own machine. A native macOS app.

It follows the design of projects in Claude Code:

- **The project chat** is where you talk to the **coordinator**. It answers
  quick questions itself, and starts a **thread** for anything that changes
  files or takes more than a few steps.
- **Threads** each get their own git worktree of the project's folders, a
  checklist you can watch, and a model picked for the task: the project's
  default, one you name ("use GPT for this"), or one from the project's list of
  allowed models that the coordinator chooses.
- **The Overview** groups threads by what they need from you: *Waiting on you*,
  *Ready for review*, *Working*, *Idle*, *Resolved*. A thread that asks a
  question shows a decision card with a recommended option.
- **Plan mode** makes a thread post its plan as a card to approve before it
  changes anything, for every new thread or just the ones you pick.
- **Memory**, **instructions** and a **goal** belong to the project, and every
  turn starts from them, whichever model runs it.
- **Scheduled tasks** wake the coordinator at set times ("every weekday at 9,
  triage new issues"). Ask the coordinator in the chat, or add them under
  Project settings → Scheduled. They run while OpenConvoy is open.

![A project: the coordinator's chat, and its threads grouped by what they need](Docs/project-dark.png)

![A thread asking a question, with its checklist](Docs/thread-light.png)

Both pictures are the app drawing itself on a demo project, in the dark and light themes (Settings → Appearance)
(`./Scripts/make-shots.sh`); CI attaches the same two to every build.

## Install

One command, and nothing to sign in to:

```sh
curl -fsSL https://raw.githubusercontent.com/gowth6m/openconvoy/main/Scripts/install.sh | bash
```

It downloads the latest release, checks it against the published SHA-256,
installs to `/Applications` and clears the quarantine flag. Run it again to
update, or `PREFIX=~/Applications` to install somewhere else.

Or grab the `.dmg` from
[Releases](https://github.com/gowth6m/openconvoy/releases), open it, and drag
OpenConvoy to Applications. Universal — Apple Silicon and Intel. **macOS 14+.**

Then connect at least one account in **OpenConvoy → Settings → Accounts**: sign
in to Claude, OpenAI, Gemini or Grok through the lab's own CLI
([Claude Code](https://claude.com/claude-code), Codex, Antigravity or Grok
Build) with your subscription, or add an API key.

OpenConvoy never handles a subscription sign-in itself. Anthropic, Google and xAI
don't allow other apps to offer their sign-in, so OpenConvoy opens each CLI's own
sign-in in Terminal, which finishes on the lab's page, and then runs that CLI
unmodified.

Releases are signed with a Developer ID and notarised by Apple, so a download
opens without a warning. Check for yourself:

```sh
./Scripts/verify-release.sh /Applications/OpenConvoy.app
```

> **Before 0.10.1** builds were unsigned, and macOS refused the first launch
> with *“Apple could not verify OpenConvoy is free of malware”*. If you are still
> on one, update — or clear the flag it was downloaded with:
> `xattr -dr com.apple.quarantine /Applications/OpenConvoy.app`.

Once installed, OpenConvoy updates itself — see [Updating](#updating).

## Uninstall

**OpenConvoy → Uninstall OpenConvoy…**, or run the script that ships inside the app:

```sh
/Applications/OpenConvoy.app/Contents/Resources/uninstall.sh --dry-run   # look first
/Applications/OpenConvoy.app/Contents/Resources/uninstall.sh
```

It removes the app, `~/Library/Application Support/OpenConvoy` (projects, chats and
memory), the keychain entries, and the thread worktrees under `~/.openconvoy`.

The worktrees are the part worth care. They are not ordinary folders — each is
a `git worktree` registered inside your real repository, so deleting them with
`rm` would leave every source repo pointing at a checkout that no longer
exists. The uninstaller hands each one back with `git worktree remove` and
prunes the origin, and **leaves alone any checkout holding uncommitted or
unpushed work**, telling you which and why. Nothing in your own repositories is
touched.

| Flag | |
|---|---|
| `--dry-run` | print the plan, change nothing |
| `--keep-worktrees` | remove the app but leave `~/.openconvoy` alone |
| `--force` | also remove checkouts with unsaved work |
| `--yes` | skip the confirmation |

## Models

OpenConvoy runs a model one of two ways, and both get the same project tools
(`post_message`, `request_decision`, `start_thread`, `update_checklist`,
`memory_write` and the rest):

| Runtime | What runs | Needs |
|---|---|---|
| Claude Code | `claude -p --output-format stream-json` | the `claude` CLI, signed in |
| Codex | `codex exec --json` | the `codex` CLI, signed in |
| Antigravity | `agy -p --output-format stream-json` | the `agy` CLI, signed in |
| Grok Build | `grok -p --output-format streaming-json` | the `grok` CLI, signed in |
| API | OpenConvoy's own agent loop, with file, search and command tools | a key for Anthropic, OpenAI, Google, xAI or OpenRouter, or a local OpenAI-compatible server |

A CLI uses your own subscription and its own tools for editing and running
code. It reaches the project tools through `OpenConvoy mcp`, a small MCP server
inside the app binary that forwards each call to the app over a Unix socket.

The model picker lists every model those can run, merged from each provider's
own model list (OpenRouter alone offers several hundred with tool use). Models
without tool use are left out: they could not start a thread or edit a file.
Keys are kept in your login keychain; a key in the environment
(`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `GEMINI_API_KEY`, `OPENROUTER_API_KEY`)
works too.

## Other apps

OpenConvoy is also an MCP server for other apps. Turn on **Settings ▸ Other
apps ▸ Let other apps start threads**, then add OpenConvoy to Claude Code, Codex,
Claude Desktop, Cursor or anything else that speaks MCP; the page shows the
exact command or JSON to paste. For Claude Code:

```sh
claude mcp add --scope user openconvoy -- /Applications/OpenConvoy.app/Contents/MacOS/OpenConvoy mcp --external
```

That app can then `list_projects`, `start_thread`, `thread_status`,
`list_threads` and `message_thread`. Threads it starts are yours, like the
ones you start from the Threads panel, with a note saying which app started
them. It can't answer a thread's question or merge a pull request; those stay
in the window. OpenConvoy has to be open. See
[ADR 11](Docs/Architecture/0011-mcp-for-other-apps.md).

## Coming from Meshvy

OpenConvoy was called Meshvy up to 1.7, and Meshvy can't update itself to
OpenConvoy. Install OpenConvoy as above and delete `Meshvy.app`. To keep
your projects, quit both apps and move Meshvy's folders across before the
first launch:

```sh
mv ~/Library/Application\ Support/Meshvy ~/Library/Application\ Support/OpenConvoy
mv ~/.meshvy ~/.openconvoy && ln -s ~/.openconvoy ~/.meshvy   # existing worktrees keep their paths
```

API keys and settings have to be entered again. Rename a project's
`meshvy.json` to `openconvoy.json`.

## Coming from 0.13

The first launch turns each 0.13 workspace into a project, with its
repositories as the project's folders and its notes as instructions. The board,
terminals and browser are gone; the coordinator and threads they hosted are
what a project now is.

## Updating

OpenConvoy checks GitHub Releases on launch. When a newer version exists a sheet
shows the release notes and **Install and Restart**,
which downloads the zip, checks it against the published SHA-256, validates the
bundle and swaps itself. Also **OpenConvoy → Check for Updates…**

The repository is public, so neither the listing nor the download needs a
token. Were it ever made private again, OpenConvoy would ask the `gh` CLI you are
already signed in to (`gh auth token`), or use `GITHUB_TOKEN` — the same code
path either way. Development builds never offer updates.

A running bundle cannot replace itself, so a detached helper waits for OpenConvoy
to quit, swaps the two, clears the quarantine flag and relaunches. If the swap
fails it puts the old bundle back, so a failed update never leaves you with
nothing installed.

## Build

Requires macOS 14+ and a Swift 6 toolchain. **Xcode is not needed** — the Swift
compiler and macOS SDK from the Command Line Tools are enough:

```sh
xcode-select --install     # if you don't already have the tools
./Scripts/build-app.sh     # -> dist/OpenConvoy.app
open dist/OpenConvoy.app
```

`build-app.sh` produces a universal binary by cross-compiling each slice and
`lipo`-ing them together — SwiftPM's own `--arch a --arch b` needs Xcode's
`xcbuild`, which the Command Line Tools do not ship. `UNIVERSAL=0` gives a
faster native-only build while developing.

The one package dependency is [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm),
the terminal emulator behind each thread's terminal drawer. Brand assets are in `Resources/brand/`;
`./Scripts/make-icon.sh` rebuilds the icon from `app-icon.png`.

## Releasing

`VERSION` is the source of truth. To release, merge a pull request that bumps
`VERSION` and adds a matching `## [x.y.z]` section to `CHANGELOG.md`. That is
all: once CI passes on that commit of `main`, `.github/workflows/release.yml`
sees that `vX.Y.Z` does not exist yet, builds a universal app, packages a DMG
and a zip with checksums, signs and notarises them, and publishes the GitHub
Release, which creates the tag. Merges that leave `VERSION` alone, or bump it
without a changelog section, publish nothing.

The manual routes still work: `./Scripts/release.sh 0.9.0` and push the tag,
draft a release on GitHub, or run the Release workflow from the Actions tab
with **publish** ticked. `ci.yml` builds every push, checks the module graph,
runs the tests and the self-tests, and fails on warnings in `Packages/` or
`Apps/`.

To build artifacts locally without tagging: `./Scripts/package-release.sh`.

### Signing and notarisation

Releases are signed and notarised; `Scripts/verify-release.sh` says whether a
given build really is, and the release workflow runs it as a gate rather than
trusting that the secrets were set. The six secrets, how to issue a new
certificate or notarisation key without Xcode, and what expires when are in
[Docs/signing.md](Docs/signing.md).

The workflow still skips cleanly when the secrets are absent — a fork builds
an unsigned release, and its notes say so.

## Layout

```
Apps/macOS/Sources/OpenConvoy   entry point, menus, OpenConvoy mcp, --mcptest and --snapshot
Packages/
  Foundation/OpenConvoyCore     lenient decoding, formatting
  Platform/ProcessKit       running processes without blocking
  Platform/TerminalKit      a shell on a pseudo-terminal (SwiftTerm), for thread terminals
  DesignSystem              palette, type, the mark, sheet chrome
  Features/UpdateKit        self-update from GitHub Releases
  Features/ProjectKit       the engine: projects, runtimes, model clients, tools,
                            the catalog, the MCP bridge (no UI; tested on Linux)
  Features/ProjectsUI       the window
Docs/Architecture           decisions, newest last
```

`Tools/check-architecture.py` keeps the tiers in order, and CI runs it first.
How the engine works is in
[ADR 9](Docs/Architecture/0009-projects-on-any-model.md).

## Branches and pull requests

Each thread works in its own worktree on a `openconvoy/…` branch, so threads never
trip over each other or your own checkout. When a thread's work is ready, it
pushes that branch and opens a pull request, which shows on the thread with
its checks. You merge it with the **Merge** button, or by picking Merge when
the thread asks. OpenConvoy uses each host's own CLI with your own sign-in: the
GitHub CLI (`gh auth login`) for GitHub, and the GitLab CLI
(`glab auth login`) for gitlab.com or a self-hosted GitLab, where the thread
opens a merge request instead. Which one is read from the repository's
`origin`. Settings ▸ Connections shows where each stands.

## Issues from Linear and Jira

Connect Linear (a personal API key) or Jira (your site and an API token, or a
Data Center personal access token) in Settings ▸ Connections. Then paste an
issue link, or a key such as `ENG-123`, into a new thread and it starts with
the issue's text, linked on the thread. Or ask the coordinator to "pick up my
Linear issues": it lists your open issues and starts one thread per issue.
Tokens stay in your keychain; OpenConvoy only reads issues.

OpenConvoy never force-pushes, never pushes to your default branch, and never
merges unless you say so.

## Setup and actions (`openconvoy.json`)

A `openconvoy.json` at the root of a project folder tells OpenConvoy how to set up a
thread's new worktree and which buttons to show on every thread:

```json
{
  "setup": ["npm ci", "cp \"$OPENCONVOY_REPOSITORY/.env\" .env"],
  "test": "npm test",
  "lint": "npm run lint",
  "run": "npm run dev",
  "actions": [{ "name": "Storybook", "command": "npm run storybook", "icon": "book" }]
}
```

- **setup** (a command or a list) runs in each new worktree before the
  thread's first turn. If it fails, the thread is told what failed and starts
  anyway. `$OPENCONVOY_REPOSITORY` is your main checkout, so setup can copy files
  git doesn't track; `$OPENCONVOY_WORKTREE` and `$OPENCONVOY_THREAD_ID` are set too.
- **test**, **lint**, **build** and **run** are buttons under the thread's
  header; **actions** adds your own (`icon` is an SF Symbol). Each runs in
  your login shell in the thread's worktree, with its output below the
  buttons and a note in the thread when it ends. A failed run can be sent to
  the thread to fix. Run, Dev, Start, Serve and Watch keep going until you
  stop them; stopping one stops everything it started.
- Threads are told the checks so they run them before opening a pull
  request.

Project settings › Environment shows each folder's file, and **Create**
writes a starter one guessed from the folder (npm, pnpm, yarn, bun, Swift,
Cargo, Go, Python, Make). A project with several repositories reads each
repository's own file.

## Reviewing changes

Every turn that changes files shows **Review changes** with its line counts,
and a thread's header and pull request card open the same diff. It shows
**This turn** (what the turn changed), **Branch** (its commits since the base
branch) or **Uncommitted** (what isn't committed yet, new files included).
Hover any line and press **+** to comment on it; **Send to thread** sends all
your comments as one message, with each file, line and the code it is about,
and the thread picks them up as your request.

Before and after each turn OpenConvoy writes the thread's working tree into a
snapshot commit through a scratch index, so your staging and branch are left
alone. Snapshots are kept under `refs/openconvoy/snapshots/` so `git gc` never
takes an old turn's diff away.

## Licence

Source-available, not open source — see [LICENSE](LICENSE). You may run OpenConvoy
and fork or modify it for your own use, including at work. You may not
redistribute it or a derivative, or offer it to others as a service.
Gowtham Ravindrathas retains ownership; contributions are assigned to him.
