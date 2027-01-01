# Changelog

## [Unreleased]

## [2.1.1] - 2027-01-01

- **Install and Restart quits by itself.** After an update downloaded, the
  app could stay open until you closed its window, and only then restart.
  It now closes the update sheet, quits, and reopens on the new version
  without a click. If quitting stalls, it finishes shutting down on its own
  after a few seconds. (The update that brings this still needs one manual
  close, since the old version does the quitting.)
- **Quitting no longer loses waiting work.** Messages waiting for a turn,
  the turn that was running, a failed turn's **Retry** and turns waiting for
  a usage limit to reset are now saved in the project's `project.json`.
  When OpenConvoy opens again, a turn that was cut off runs again first,
  told that it may have done part of the work already; waiting messages
  follow as usual, and a usage-limit wait is scheduled again.
- **Faster, safer project saves.** Each conversation now has its own file
  under the project's `conversations/` folder, and a save writes only the
  ones that changed, so long chats no longer slow every save down. Projects
  saved as one `project.json` by 2.1 load as before and are split at their
  next save.
- **Backups and visible errors.** Every project file keeps the copy it
  replaced as `.bak`, and a damaged file is read from it. A project that
  still can't be read is reported instead of silently missing from the
  list, and its files are left alone. A save that fails (a full disk, say)
  now says so; before, it failed with no sign.
- **Memory can't lose an edit.** Memory files are written atomically.
  `memory_read` gives a version, and `memory_write` with `if_version` is
  refused if another thread changed the file since, with its new text to
  merge. Every change, by agents or by you in Project settings ▸ Memory, is
  kept in a git history inside the memory folder, with who made it.

## [2.1.0] - 2026-12-31

- **Add GitHub repositories to a project.** Like Claude projects, pick
  repositories from your GitHub account instead of finding a checkout on
  disk: **+ ▸ Add GitHub Repositories…** in New project, or **Add ▸ GitHub
  Repository…** in Project settings ▸ Environment. The list comes from `gh`
  (yours, ones you collaborate on, and your organizations'), newest push
  first, and you can search it or paste `owner/repo` or a GitHub link.
  OpenConvoy clones each one once into `~/.openconvoy/repos` and fetches it
  before every new thread, so each thread's worktree starts from the newest
  default branch. The coordinator now moves to the first folder when a
  project that had none gets one.
- **Sign in with GitHub, no `gh` needed.** On a Mac without the GitHub CLI,
  Settings ▸ Connections and the repository picker offer **Sign in with
  GitHub**: enter the code it shows on github.com and approve. The sign-in
  stays in your keychain, and the picker, clones, fetches and pull requests
  (open, checks, merge, reviews) all work through GitHub's API with it.
  Macs with `gh` keep using `gh`. See `Docs/github-sign-in.md`.
- Pull request reviews and comments now reach PR Watch; they were dropped on
  the way from GitHub to the thread.

- **Threads open in the main column.** Opening a thread puts it where the
  project chat was, with the full width, instead of squeezing a second chat
  into the side panel. The project's name in the thread's header leads back.
  The side panel stays the thread list, with the open thread marked.
- **One header row for a thread.** Its pull request is a chip (number and
  checks) beside **Merge…**; click the chip for the full card. Test, Lint,
  Run and the other `openconvoy.json` actions are one **Run** menu, and their
  output opens in a popover under it. The terminal, plan mode, Reveal in
  Finder and Resolve are in the **⋯** menu.

- **A simpler screen.** A first pass at removing clutter:
  - Threads use the same four words everywhere: **Working**, **Needs you**,
    **Ready for review** and **Done**. Cards say NEEDS YOU, whatever they ask.
  - The waiting bar over the project chat is gone. Threads that need you
    are in the sidebar badge, the threads panel and ⌘K.
  - Messages name their model only when it changes, and lose the READY FOR
    YOU and RESULT tags. Copy and the time show on hover.
  - Effort moved into the model picker. The stash button only shows when
    something is stashed; stash with `/stash`.
  - The token line under the threads panel is gone; usage is in Settings.
  - Plugins moved from the sidebar to **Settings ▸ Tools**.
  - A model switch says "It starts from a summary of this thread", with
    **Show summary** for the text the new model got.

## [2.0.1] - 2026-12-31

- **Resizing is smooth now.** Resizing the window or dragging the sidebar or
  threads divider was slow because the message box worked out which layout
  of its controls (model, effort, permissions) fits by measuring three copies
  of them on every step. It now keeps one copy and picks the layout from the
  room it has: about 5 to 10 times less work per resize step.
- **A resize benchmark for developers.** `OpenConvoy --resize-bench 120`
  times window resizes and divider drags on the demo project, and CI runs it
  on every build.

## [2.0.0] - 2026-12-30

- **New logo and accent colour.** The icon is now an O linked with a C, the O
  trailing off into a convoy of dots. Cobalt (`#5B7CFA`, `#3D5FE0` in light
  mode) replaces Claude's clay as the accent across the app; clay stays only
  on Anthropic's model badge.
- **Meshvy is now OpenConvoy.** The app, its menus, the website and the
  release downloads use the new name, and so does everything underneath:
  the bundle id (`dev.gowtham.openconvoy`), the repository
  (`gowth6m/openconvoy`), the keychain items, `~/Library/Application
  Support/OpenConvoy`, `~/.openconvoy` for thread worktrees, `openconvoy/`
  branches, the `openconvoy` MCP server, `openconvoy.json` and the
  `OPENCONVOY_` variables.
  - This is a clean break. Meshvy 1.7 and earlier can't update to it: install
    OpenConvoy fresh, then delete Meshvy.app. Projects, settings and saved
    keys don't carry over automatically (see the README for moving your
    projects folder by hand), and a project's `meshvy.json` needs renaming
    to `openconvoy.json`.

## [1.7.0] - 2026-12-30

- **Smoother resizing.** Dragging the sidebar or threads divider, or
  resizing the window with threads open, no longer lags. Column widths are
  saved once when you let go instead of on every mouse step, a project
  redraws at most about 30 times a second while turns stream, and parsed
  markdown, previews and file icons are cached instead of rebuilt on every
  redraw.
- **A slimmer thread checklist.** The checklist at the top of a thread is now
  one slim row with a progress ring, the step being worked on and a "2/4"
  count. Click it to see every step in a popover, with proper icons, so the
  list never takes height from the chat.

## [1.6.0] - 2026-12-29

- **A terminal in every thread.** The terminal button in a thread's header,
  or ⌘J, opens a drawer under the chat with your login shell already in
  that thread's worktree, so you can run the app, look at a diff or try a
  command on the thread's branch without leaving Meshvy. Drag its top edge
  to resize it. Hiding the drawer or switching threads keeps the shell
  running (a dot on the button says so); Restart, Stop and Open in
  Terminal are on the drawer's bar, and every shell is hung up when Meshvy
  quits.
- **Scheduled tasks.** A project's coordinator can now be woken on a
  schedule, once, hourly, daily, on weekdays or weekly, with a prompt such as
  "triage new GitHub issues and post a summary". Ask the coordinator in the
  project chat ("every Monday at 9, summarise last week's pull requests") and
  it sets the task up itself, or add, edit, pause, run and delete tasks under
  Project settings → Scheduled. Each run shows in the project chat, and the
  coordinator answers or starts threads as it would for a message. Tasks run
  while Meshvy is open; a run missed while it was closed or the Mac slept
  happens once when it can. A task the coordinator set up isn't your approval
  for anything that can't be undone until you edit it yourself.
- **Setup and actions with `meshvy.json`.** A `meshvy.json` in a project
  folder sets up each thread's new worktree (install dependencies, copy
  `.env` from your checkout) before the thread's first turn, and gives every
  thread Test, Lint, Build, Run and your own buttons. Runs show their output
  under the buttons, leave a note in the thread, and a failed one can be sent
  to the thread to fix. Stopping Run stops the dev server too. Project
  settings › Environment shows each folder's file and can create a starter
  one.
- **Permission modes.** Pick how much threads do without asking you:
  Supervised (asks before every edit and command), Auto-accept edits (edits
  on its own, asks before commands) or Full access (never asks). Set it for
  the project in Project settings ▸ Environment, or for one thread from its
  message box, next to the model. When a thread needs your OK, a card shows
  the command or the edit, in the thread and in the waiting bar above the
  project chat: Allow, Allow and switch modes, or Deny. Claude Code threads
  ask through Meshvy; Codex, Antigravity and Grok Build can't ask from a
  headless run, so they run more restricted instead. New projects start on
  Auto-accept edits; existing projects keep Full access until you change it.
- **PR Watch.** A thread now wakes on its own when its pull request's checks
  fail, a reviewer comments or requests changes, or the pull request is
  merged or closed on GitHub. It gets the failing checks with links, or the
  review comments with file and line, and a line in its chat says why it
  woke. Each failure is reported once per push, bot chatter is skipped, and
  a resolved thread reopens. Turn it off under Project settings > General >
  Watch pull requests. An eye on the pull request card shows it's on.
- **Other apps can start threads.** Meshvy is now an MCP server for apps
  such as Claude Code, Claude Desktop and Cursor: turn on Settings ▸ Other
  apps, paste the command or JSON it shows, and that app can list your
  projects, start a thread, message it and read its status. Off by default.
- **Plan mode for threads.** A thread in plan mode reads and explores, then
  posts its plan as a card with Approve and Change. It can't edit files, run
  commands that change things, commit or open a pull request until you
  approve. Turn it on for every new thread in Project settings (New threads
  plan first), tick Plan first when you start a thread yourself, or let the
  coordinator ask for it on large or risky work. Claude Code, Antigravity and
  Codex run in their own plan or read-only modes while planning; Grok Build
  and API models get read-only tools. Writing back to the thread, or Change,
  asks for a new plan; the Plan mode chip in the thread's header turns it off.
- **Review a thread's changes and comment on them.** A turn that changed
  files now shows its line counts and **Review changes**; the thread header
  and its pull request card open the same diff. Switch between what this turn
  changed, the whole branch, and what isn't committed yet. Hover a line and
  press + to leave a comment, then **Send to thread**: the comments reach the
  thread as one message from you, each with its file, line and code. Unsent
  comments are kept if you close the diff.
- **Slash commands in the message box.** Type `/` for a menu. `/fork` copies
  a thread into a new one that carries on from here (add words after it to
  send them as the fork's first message), while the original stays as it
  is. `/compact` has the model summarize the conversation so far and start
  afresh from the summary, which frees a long thread's context on every
  runtime; the summary stays in the chat, folded. `/effort high` and
  `/stash` do what the two new buttons do.
- **Reasoning effort picker** beside the model picker: Default, Low, Medium,
  High or Max, for models Meshvy can pass an effort to (Claude Code, Codex,
  Antigravity, and the Anthropic, OpenAI and OpenRouter APIs). It carries
  over when you switch to another model that takes one.
- **Prompt stash.** The tray button puts the message you're writing aside,
  attachments and all, and lists what you've stashed to put one back in the
  box. The stash is shared by every chat and kept across launches.
- **Usage pooled by lab.** Settings ▸ Usage adds up every project's turns
  per lab (Anthropic, OpenAI, Google, xAI, others, local), whichever way the
  model was reached: a Claude Code thread, an Anthropic API thread and an
  OpenRouter thread on a Claude model all count toward Anthropic. Pick 5
  hours, 24 hours, 7 days, 30 days or All. Each lab shows its models, real
  spend on API keys and OpenRouter, and what plan usage would cost at API
  list prices.
- **Subscription limits in one place.** Claude Code's five-hour and weekly
  windows show as bars with when they reset, pooled across projects, since
  every thread on one plan shares them. A turn stopped by any lab's limit
  shows "A limit stopped a turn" with when it lifts.
- Project settings ▸ Usage gains a By lab section with cost estimates.
- **GitLab.** Threads in a repository on gitlab.com or a self-hosted GitLab
  push their branch and open a merge request with the GitLab CLI (`glab`),
  shown on the thread like a pull request, with its pipeline as the checks
  and the same Merge button and card. Meshvy picks GitHub or GitLab from the
  repository's `origin`.
- **Start threads from Linear and Jira issues.** Paste an issue link or key
  into a new thread and it starts with the issue's title, status, labels and
  description, and shows the issue's key on the thread. The coordinator can
  list your open issues (`list_issues`), read one (`read_issue`) and start a
  thread for an issue (`start_thread` with `issue`); threads are told to put
  the key in their branch and pull request title so the tracker links them.
- **Settings ▸ Connections** shows whether `gh` and `glab` are installed and
  signed in, with a Sign in button that runs the CLI's own sign-in in
  Terminal, and connects Linear and Jira with a token kept in the keychain.
- **Turn checkpoints: edit an earlier message and the files go back too.**
  Each turn now starts by noting where the conversation stands, and a thread
  with its own worktree also snapshots its files as a hidden git commit
  (`refs/meshvy/checkpoints/<thread>/<turn>`, never a branch, never pushed).
  The pencil on any message you sent now edits it in place. Send takes the
  chat and the model's history back to just before that message and, with
  "Put the files back" ticked, restores the thread's files: edits undone,
  new files removed, deleted files back, ignored files left alone, and
  commits it hasn't pushed undone. CLI sessions that can't be cut back start
  again with the earlier chat retold.
- **Switch a thread's model mid-conversation.** Picking another model in a
  thread's message box now says what happens: within the same app or API the
  new model keeps the conversation; moving to another (say Claude Code to
  Codex) starts its next turn with a handoff summary of the thread, which you
  can read under the switch note. The coordinator can move a thread to
  another model too, and changing the coordinator's own model works the same
  way.
- **Threads can delegate.** A thread can hand a sub-task to another model,
  such as a cheaper one for tests or another lab's for a second opinion. The
  delegate shows as its own thread, works in the same folder, and reports
  back to the thread that started it.

## [1.5.0] - 2026-12-23

- **Answer questions from the project chat.** Threads waiting on you now
  show above the project chat's message box, one at a time with ‹ › to step
  through them. A thread's question shows its options, so one click answers
  it; any other wait shows the thread's last words and an Open thread button.
- **Statuses are icons and words, not dots.** A thread's status (Needs you,
  Working, Ready, Idle, Resolved) is now an icon, and a labelled chip on the
  thread links in the project chat and the open thread's header. Coloured
  dots now only ever mean a model's lab. Thread links also show their pull
  request number.
- **Waiting on you comes first** in the Threads panel. Artifacts sit under it
  as a compact row of the newest two, with View all.
- **Proper icons for folders and files** in the Context tab and Artifacts,
  even when the path isn't on this Mac (a folder icon, a JSON icon), instead
  of a blank page.
- **A clearer pull request card.** The state (Open, Merged) is a label and
  Open on GitHub is an icon, so neither looks like the other. Merge is the
  one filled button, and it asks before squash-merging since it can't be
  undone. "Checks passed" no longer wraps.
- The checklist no longer repeats the thread's title, the project header
  keeps only the gear (right-click it for Memory, Usage and Archive), and
  Edit and Remove on queued messages use the app's colours instead of
  system blue.
- **Replies read like Claude's.** Lists, headings, quotes, tables and code
  blocks in a reply are drawn as such instead of showing `-`, `#` and
  backticks. Each code block names its language and has a **Copy** button.
- **The chat stays where you're reading.** New messages only pull the chat
  down when you're already at the bottom. Otherwise a "new messages" pill
  over the message box takes you there.
- **See what a turn did.** A turn that ran commands or touched files gets a
  folded line above its reply ("Ran 2 commands, edited 3 files · 4m 12s")
  that opens to each step. While a turn runs, the live line shows how many
  steps it has taken and for how long.
- **Message actions.** Hover a message to copy it; hover one of yours to
  edit it and send it again. A turn that failed has **Retry**, which runs it
  again with the same messages.
- **Clean previews.** Thread previews and notifications show plain words, not
  `**` and backticks.
- **Projects fill the page.** Project cards stretch to fill each row instead
  of leaving half the page empty, and the second New project button in the
  header is replaced by a sort menu (Recent activity, Name, Waiting on you).
  New project stays in the sidebar, in ⌘K and on ⇧⌘N.
- **Tidier Accounts.** Each lab shows at most two buttons: one for the
  subscription and one for the API key. Add key and Change open a small
  sheet with the field, a link to get a key, and Remove. Connected labs fold
  to one line saying how they are connected; click to open one.
- **See and choose models.** Settings ▸ Models now lists every model, grouped
  by how it runs, with a search and Ready to run, All and Hidden views. A
  switch on each model hides it from the model picker (search still finds
  it). New **Defaults for new projects** pick the coordinator and thread
  models every new project starts on.
- **⌘K starts with what's waiting.** With an empty search, Search now opens on
  the threads waiting on you (and project chats with a question), then
  recent threads and projects, with quick actions last.

## [1.4.0] - 2026-12-23

- **Settings looks like Project settings.** Settings (⌘,) now opens as a
  dialog over the window, with the same title bar, close button and sidebar
  of pages as Project settings, instead of a separate window. Its pages are
  **Appearance** (theme and text size), **Accounts** (each lab's
  subscription and API key) and **Models** (OpenRouter, local models and the
  model list). Escape or a click outside closes it.
- **Text starts a little bigger.** The default text size is now 110%, the
  middle of the Text size slider, instead of 100%. Reset and Actual Text
  Size (⌘0) go back to 110%; 100% is still one step smaller.

## [1.3.0] - 2026-12-23

- **A new Search (⌘K).** It floats over the window on glass instead of
  opening as a sheet: a field on top, then **Quick actions** with their
  shortcuts (New project, Next thread waiting on me, Project settings, Toggle
  sidebar, Settings and more), your **Projects**, and **Recent threads**. The
  filters along the bottom (All, Projects, Threads, Actions) narrow it, and
  Tab moves between them. Escape, ⌘K again or a click outside closes it.
- **Liquid Glass on macOS 26.** The search panel, the message box and error
  banners are drawn in Apple's Liquid Glass, and the message box now floats
  over the chat, which scrolls on under it. The sidebar sits on the system
  sidebar material, so the desktop shows through it faintly as in Apple's
  own apps. On macOS 14 and 15 the same places use frosted materials.
- Builds now use Xcode 26 (the `macos-26` runner), which has the Liquid
  Glass SDK. Meshvy still runs on macOS 14 and later.
- **A title bar like the Claude and Codex apps.** The Meshvy logo is gone
  from the top of the sidebar. Beside the traffic lights sit the sidebar
  button, then **Back** and **Forward** (⌘[ and ⌘]), which step through the
  projects, threads and pages you opened. In full screen they move to the
  left edge, where the traffic lights were.
- The lines between the sidebar, the chat and the threads panel light up in
  the accent colour when you hover or drag them.
- **Install and Restart comes back to the front.** The updated app did
  relaunch, but it could open behind whatever you were using (a full-screen
  app, say), so it looked as if it had quit. The old copy now hands focus to
  the new one, which brings itself forward, or bounces in the Dock if macOS
  will not let it. The installer also always reopens an app, even when it
  cannot install (the old version then), checks that the relaunch took, cleans
  up its temporary files, and writes what it did to
  `~/Library/Logs/Meshvy/update.log`.
- **⌘B opens and closes the sidebar**, as in Claude and Codex (it was ⌃⌘S).
  More shortcuts: ⌥⌘B shows or hides the Threads and Context panel, ⌘T
  starts a thread, ⌘1 to ⌘9 open your recent projects, and ⌘/ lists every
  shortcut (Help > Keyboard Shortcuts).
- **Every icon button has a tooltip.** Hover one to see what it does, with
  its shortcut where it has one.
- **Click outside a dialog to close it.** New project, Search, Project
  settings, Keyboard shortcuts, the update window and All artifacts now close
  when you click the window behind them, or press Escape.
- **Text size.** Settings ▸ Appearance has a Text size slider, from 80% to
  140%, that scales every bit of text in the app as you drag it. View ▸ Make
  Text Bigger (⌘+), Make Text Smaller (⌘−) and Actual Text Size (⌘0) do the
  same from the keyboard. The size is remembered.

## [1.2.0] - 2026-12-23

- **A new sidebar.** The Meshvy logo sits at the top with a button beside it
  that closes the sidebar (⌃⌘S); a button beside the traffic lights opens it
  again. Below are **New project**, **Search** (⌘K: find any project or
  thread by name and open it), **Projects** (every project as a card,
  archived ones included), **Plugins** and **Settings**, then **Recents**,
  your projects with the most recently active first.
- **Plugins** shows what the coordinator and threads can use: Meshvy's own
  tools, grouped by what they are for, and the MCP servers you added to
  Claude Code or Codex, which threads on that CLI load too.
- **Every column resizes.** Drag the line between the sidebar, the project
  chat and the threads panel; the widths are remembered.
- **Two headers, side by side.** The project chat has its own header (the
  project's name, a menu, and a Project settings button), and the Threads and
  Context tabs have theirs; the line between the chat and the panel runs to
  the top of the window. An open thread's back button and title sit under
  the tabs.
- **No empty strip at the top of the window.** The sidebar's logo row and the
  project header now sit in the title bar, level with the traffic lights.
- **Threads and Context panel.** The panel beside the project chat now has
  two tabs:
  - **Threads**: search threads, filter them by status or model, see the
    project's artifacts (pull requests and attached files) as cards with a
    View all list, and keep resolved threads folded under "Resolved · N".
  - **Context**: the project's goal, instructions, folders, context files
    and memory at a glance, each with an Edit link to Project settings.
  - **+** starts a thread yourself, on the project's thread model, with your
    task as its first message.
  - Expand the panel over the chat, or close it and bring it back from the
    project header.

## [1.1.0] - 2026-12-23

- **Project settings, rebuilt.** One window with a page for each part of a
  project, and every change saves as you make it:
  - **General**: name and icon, project instructions (up to 32,768
    characters), the coordinator and thread models with a one-click "Use
    default", continue threads automatically when a usage limit resets, let
    projects message each other, archive, and delete.
  - **Notifications**: macOS notifications when a thread needs you, is ready
    for review, or finishes, or when the coordinator replies. Clicking one
    opens the thread.
  - **Memory**: the initial goal, and every memory file with its summary and
    when it changed. Open one to read, edit or delete it, or tell the
    coordinator what to change.
  - **Environment**: the folders every thread works in (shown as
    `owner/repo` for GitHub checkouts), context files, commands and how many
    threads run at once.
  - **Usage**: threads done, pull requests, lines changed, memory files and
    files, tokens split into input, output, cache write and cache read, and
    each thread's share.
  - **Advanced**: other models threads may use, the project folder and ID.
- **New project window.** A name and icon, what you want to work on (sent to
  the coordinator as its first message), and a context box you can drop files
  and folders into.
- **Archive projects.** An archived project moves to a collapsed Archived list
  and starts no turns until you restore it.
- **Continue after usage limits.** A turn a plan or rate limit stopped runs
  again when the limit resets, using the reset time the CLI reports, with the
  messages it was answering.
- **Projects can message each other.** With it on in both projects, a
  coordinator can list the other projects and send one a note
  (`list_projects`, `message_project`).
- Token counts now include prompt-cache reads and writes, and pull requests
  record lines added and removed.
- **Pointer cursor on anything you can press.** Buttons, rows, links, menus,
  toggles and the model picker now show the pointing-hand cursor on hover.
  Disabled controls keep the arrow.
- **Return sends.** Press Return in the message box to send, and Shift+Return
  for a new line, as in Claude. Cmd+Return still sends too.

## [1.0.0] - 2026-12-23

Meshvy is now Claude-style projects on any model. The board is gone.

- **New app icon colours.** The icon now uses the app's warm charcoal, off-white
  and clay instead of the old navy and mint. Same mark. The inverse variant is
  now `app-icon-clay`.

- **Pull requests.** A thread pushes its branch and opens a pull request when
  its work is ready, and the pull request shows on the thread with its state
  and CI checks, and as a badge in the Overview. Press **Merge** to merge it,
  or let the thread ask you on a Merge card. Meshvy uses the GitHub CLI with
  your own sign-in, never force-pushes, never pushes the default branch, and
  only merges when you say so.
- **Accounts in Settings.** Connect Claude, OpenAI, Gemini and Grok from one
  place: sign in with your subscription through each lab's own app (Claude
  Code, Codex, Antigravity, Grok Build), or add an API key, with a link to
  where each key is made. Each card shows whether you are signed in and with
  which plan, and Meshvy checks again when you come back from signing in.
- **Grok.** Threads can run on Grok through the Grok Build CLI on a SuperGrok
  or X Premium+ sign-in, or through xAI's API with a key.

- **Projects, with a coordinator and threads.** You talk to a coordinator in
  the project chat. It answers quick questions itself and starts a thread for
  each piece of work. Threads report back, ask you questions on decision cards
  with a recommended option, and keep a checklist you can watch. The Overview
  groups them as *Waiting on you*, *Ready for review*, *Working*, *Idle* and
  *Resolved*. Each project has a goal, instructions and a memory that every
  turn starts from.
- **Any model, per conversation.** The coordinator and each thread can run on
  a different model. You pick from every model Meshvy can reach: Claude Code,
  Codex and Antigravity through their own signed-in CLIs, or Anthropic, OpenAI,
  Google, OpenRouter (hundreds of models) and local OpenAI-compatible servers
  through their APIs. A project lists the models the coordinator may choose
  for a thread by itself, and you can switch any thread's model at any time.
- **One set of project tools for every model.** CLI agents reach them through
  `Meshvy mcp`, an MCP server built into the app binary; API models get them
  directly.
- **A worktree per thread.** Each thread works in its own git worktree of the
  project's folders, on a `meshvy/…` branch, so threads never share a
  checkout.
- **Your 0.13 workspaces become projects** the first time 1.0 starts, with
  their repositories as folders and their notes as instructions.
- **Removed:** the canvas, terminals, the browser, the command palette, and
  the modules behind them. Meshvy no longer depends on SwiftTerm.
- **Settings** keep API keys in your login keychain, set the local server's
  address, and show which agent CLIs were found.
- **The uninstaller** also hands back thread worktrees under
  `~/.meshvy/projects`, and removes saved model keys.

See [ADR 9](Docs/Architecture/0009-projects-on-any-model.md).

## [0.13.1] - 2026-10-30

- **Moving, resizing and selecting on the board are dependable again.**
  - **Resizing follows the pointer.** Dragging a handle used to draw a dashed
    outline and leave the node where it was until you let go, which read as a
    resize that was not working. The node now takes its new size as you drag;
    a terminal inside it keeps its grid until the release and reflows once, so
    the agent in it is still only redrawn one time.
  - **The board can no longer stop answering the pointer.** A drag SwiftUI
    dropped without ending (a handle that stopped fitting, a tool changed
    mid-draw) left the board ignoring every move, hover and click after it.
    The next press, or the first hover with the button up, now finishes it.
  - **A node with nothing live in it can be picked up anywhere.** The
    workspace node showing its start prompt, and a terminal with no session,
    could only be moved by a seven-point strip around the edge.
  - **Link handles stay put under the pointer.** The hover let go of a node
    before the pointer reached the outer half of its `+`, so the handle
    flickered off as you went to grab it.
  - **Clicking one node of a group selects just that node**, once the click
    does not turn into a drag. A drag from it still moves the whole group.
  - A node smaller than its minimum (a shell drawn small) no longer jumps
    when a handle is first dragged, and a node drawn with a tool now starts
    at least as big as it can be resized to.

## [0.13.0] - 2026-10-22

- **A workspace works the way a project does in Claude Code.** The agent on the
  workspace node is now the **coordinator**: the main chat where you ask for
  things. It hands each piece of work to a **thread** — a titled agent with its
  own terminal — sends follow-ups to the thread that owns the work, and reports
  back in a line or two. See [ADR 8](Docs/Architecture/0008-coordinator-and-threads.md).
  - **Threads report back on their own.** When a thread finishes a turn or
    needs a decision, Meshvy types a one-line `[meshvy]` note into the
    coordinator, so it no longer has to block on `meshvy wait` to find out.
  - **One thread per piece of work, not per repository.** `meshvy thread
    "<title>" "<task>" [--repo <repo>]` starts one in a repository or at the
    workspace root. `meshvy threads`, `meshvy resolve` are new; `spawn` and
    `status` still work.
  - **The sidebar is the project.** Coordinator first, then Threads with where
    each one stands — Needs you, Ready, Working, Idle, Stopped — sorted by
    what wants you, then Resolved folded away. Shells have their own short
    list. `+` on Threads starts one you drive yourself, named by the first
    thing you ask it.
  - **Resolve a finished thread** from the sidebar, the inspector or its
    card's menu. Nothing stops and nothing is deleted; writing to it again
    reopens it.
  - "Orchestrator" is "Coordinator" and "Agent" is "Thread" everywhere you can
    see them. Saved boards decode unchanged.

## [0.12.0] - 2026-10-20

- **The board works the way a canvas works.** Every node — a session card, a
  sub-agent, a terminal, a browser, the workspace itself — can now be moved,
  resized and linked by the same gestures, and what each gesture does is
  visible before you make it:
  - **Resize anything.** Eight handles on whatever is selected, the same on
    every kind. They replace three bespoke corner grips, each with its own
    minimum size kept in its own file, one of which was invisible unless an
    orchestrator happened to be running — and session and sub-agent cards,
    which could not be resized at all. Card sizes are saved with the rest of
    the layout. Dragging a handle draws the new size as an outline and applies
    it when you let go: a terminal that followed the pointer would send
    `SIGWINCH` to the process in it sixty times a second, and a full-screen
    agent repaints on every one.
  - **Link by hovering an edge.** Come within reach of any node's side and a
    `+` appears on each of its four edges; drag one onto another node. It
    needed the node to be selected first before, and there was one handle, on
    the right, which is why nothing about a node said it could be linked. The
    line you drew can be taken off again from the node's own menu — `unlink`
    existed and was reachable from nowhere.
  - **Move anything, by its header or by the band just inside its edge.** One
    rule for all five kinds, and the number it is measured against is now the
    same one the node lays its own header out with. Everything inside a
    terminal or a page stays the node's own: its clicks, its text selection and
    its keyboard.
  - **Several at once.** Drag a box across empty board to select a group, ⇧ to
    add to it, then move, nudge or close all of it together. Dragging a node
    lines it up with its neighbours and draws the guide; ⌘ turns that off.
  - **A tool palette.** Select, hand, and one each for an agent, a shell and a
    browser — with `V H A S B` on the tools themselves. Drawing a new agent
    used to be a ⌘-drag nobody could discover, and a shell or a browser could
    only be made from a menu two levels deep.
  - **Whatever you last touched is on top.** Cards and terminals were two
    separate layers, so a card could never be in front of a terminal however
    recently you had used it.
  - **The scroll dwell is gone.** A terminal took the wheel after the pointer
    rested on it for half a second, announced by a floating "hold still to
    scroll". The node you clicked into keeps the wheel; the board pans
    everywhere else.
  - ⌘⌫ closes what is selected — never plain ⌫, which belongs to whatever you
    are typing into. Arrows nudge, ⌘2 frames the selection, esc goes back to
    the select tool. Closing several at once asks **once**, naming how many
    and how many are running: the obvious shape — let each node ask for
    itself — would have raised four questions, kept the last, and closed one
    of the four.
- **Corners are one ramp, and concentric.** Every surface had picked its own
  radius — a node rounded by 12 except the workspace node, which rounded by 14;
  a palette by 11; a popover by 10 — and the selection frame held a flat 16
  against a node drawing 12 × the zoom, so at 60% it was twice as round as the
  thing it was hugging and the two curves pulled apart at every corner while
  staying parallel down the sides. There are now two values and a rule:
  a surface rounds by about a fifth of its shorter side, and anything drawn
  around or inside another shape takes that shape's radius plus or minus the
  gap between them. Nodes round by 10 and the frame around one by 10 × the zoom
  plus its 4pt offset; the palette rounds by 8 and the tools inside it by 5.
- **A node's header no longer prints over itself when zoomed out.** Geometry
  follows the zoom exactly and type does not, so below about 40% the workspace
  node's name was laid over its own branch line and the repository chips.
  Bands that hold type are now at least as tall as the type in them.

- **Nothing you could lose goes without a question.** "Delete and discard
  changes" removed every checkout with `--force` and ran `git branch -D` in
  each repository — one click deep in a context menu, unpushed commits and all.
  It asks now, and says exactly that. So do Delete worktrees, closing a
  workspace (which offers to archive it instead), closing a terminal with an
  agent running in it, stopping the orchestrator, and removing a repository
  with terminals running in it. Every path to the same action asks the same
  question from one place: the toolbar's archive button was the only one that
  asked about running agents, while the menu item, ⌥⌘A and the palette stopped
  them without a word. The quiet cases still take one click — a shell, an idle
  board.
- **Banners can undo what they announce.** Archiving and removing a repository
  leave a banner with **Undo**, and an agent the orchestrator starts comes with
  **Show**.
- **Removing a repository stops its agents.** Its terminals were dropped from
  the board but their processes were left running, still editing a checkout
  that was no longer in the workspace, with nothing on the board to show for it.
- **A new shell came up already exited.** A plain shell ran as a login shell
  with nothing left to do once it had cleared the screen, so ⌘T, Open shell
  here and the inspector's Shell button each opened a terminal marked
  "exited". It is an interactive login shell in the same folder now.
- **Placeholders no longer look typed.** SwiftUI draws a plain field's
  placeholder in near-white whatever it is told — #D8DBDF, against #D6DEEB for
  real text — so an empty search box read as a search, and New workspace opened
  with "Payments revamp" apparently filled in beside a Create button that would
  not press. Placeholders are drawn by hand, in the tertiary colour. Snapshots
  never showed it: they draw a field as plain text.
- **The workspace switcher shows its branch.** The toolbar's menus handed their
  labels to AppKit, which keeps one icon and one line of text: the switcher was
  a chevron and a name, and the model pill lost its outline. They are drawn as
  designed now, which is how the screenshots always showed them.
- **New workspace takes GitHub URLs on their own.** Create stayed greyed out
  until a local folder was added, however many URLs were. A URL pasted but never
  confirmed with Add is no longer dropped on submit, the footer says what Create
  is waiting for, the name field has focus when the sheet opens, and
  repositories can be dropped onto it from Finder.
- Remotes are cloned before the workspace is built, not alongside it. Whichever
  finished first decided where a clone went, so a quick one was added to
  whichever workspace had been open before. Two additions in flight at once no
  longer drop each other's repositories either.
- **An agent that dies on launch says why.** One that exits within seconds of
  starting — most often because `claude` is not on the PATH a login shell sees —
  leaves a banner with the last lines it printed. The orchestrator's node folds
  back to its start prompt when its process ends, which took the error with it.
  The exit status is decoded too: SwiftTerm hands over the raw wait status, so
  "command not found" arrived as 32512 rather than 127.
- Meshvy says when Claude Code is not installed — on the first-run screen and
  on the workspace node, with a link to get it — and checks again whenever it
  comes back to the front.
- A terminal whose process ends is drawn as exited straight away. Nothing
  announced it — no hook fires, and a session's state is not observed — so a
  dead terminal went on looking live until something unrelated redrew the board.
- **The update pill appears.** It was written and never placed, so a new
  release only reached anyone who thought to open Check for Updates… themselves.
- **⌘F puts the cursor in the search box.** It showed the sidebar and stopped
  there, which with the sidebar already open was nothing at all. Esc clears the
  search and hands the board back, and the match count frames the matches.
- Every icon-only button has a tooltip. The inspector's offered their SF Symbol
  names — "xmark", "folder", "arrow.clockwise" — and VoiceOver read them out
  the same way. Buttons in the inspector are outlined at rest so they read as
  buttons, and closing a terminal from there is labelled rather than a bare ✕.
- The palette shows each action's shortcut, and ↓ keeps the highlighted row in
  view instead of walking it off the bottom of the list.
- "N changed" in the status bar opens every changed file in the inspector; it
  was drawn like a link and did nothing.
- The first-run screen says what happens in three steps instead of one
  paragraph, under the mark rather than an icon that was not an SF Symbol and
  drew nothing. The inspector's empty state says what each kind of node shows.
- **Tertiary text is easier to read.** Night Owl's `muted` measured 3.9:1 on the
  canvas and 2.5:1 on the palette. Lifted a fifth of the way to the foreground
  it clears 5:1 on the canvas, and still sits well below secondary text.
- Show Ended Sessions and Invert Scroll Direction carry a checkmark in the View
  menu, the sidebar's agent rows have a context menu, and the scroll hint says
  "hold still", since "hold" read as press-and-hold. The shortcut list covers
  right-click and Esc, and no longer cuts "⏎ in the address bar" short.

- **The app is nineteen library modules plus the app, instead of one target.**
  Same code, same
  behaviour, but `Packages/` now holds a module per feature and capability with
  its dependencies declared, so `internal` finally means something smaller than
  "all 16,700 lines" and the compiler is what stops the inspector reaching into
  the canvas. The layout is organised by what a thing is for rather than by
  what kind of thing it is — `CanvasUI` is the canvas, `AgentKit` is everything
  about driving an agent — and every module has a README saying what it owns.
  `Docs/Architecture/` records why, including what was deliberately
  not done.
- Splitting it surfaced a circular dependency the single target had hidden: the
  agent command line advertised the browser's tools while the browser bridge
  read the agent bridge's directory paths. Those four paths were never the
  agent bridge's — they are a convention about where a workspace keeps its own
  plumbing — so they moved onto `Workspace`, which owns the directory. Three
  subsystems now share one definition instead of two of them agreeing by
  coincidence.
- `Notifier` no longer reaches for `MeshvyStore.shared` to act on a clicked
  notification; the board hands it a callback. It was the one place a service
  called back up into application state, and it made that half of the agent
  plumbing impossible to test without the whole store.
- `MeshvyStore` is eleven files instead of one of 1,930 lines, split along the
  concerns it was already marked up with — no logic moved. It is still one
  type, and still the app's one real bottleneck; the ADR says why splitting it
  into per-feature stores is its own change rather than a free one.
- **Tests, for the first time.** 141 assertions across eight modules, over the
  parts that are pure functions of their inputs: the canvas camera, zoom
  thresholds, formatting, node ids and slugs, the byte scanner, the process
  runner, the layout store, prompt cleaning, agent argv, and git discovery
  against real throwaway checkouts. Writing them turned up that `SavedLayout`
  decodes strictly where everything else we persist decodes leniently, so a
  file from an older build loses your camera and panel widths; that one is
  documented rather than changed, because it is a behaviour change and this was
  not.
- `scripts/` and `docs/` are now `Scripts/` and `Docs/`, matching `Packages/`,
  `Apps/`, `Tools/` and `Resources/`. The ADRs are `Docs/Architecture/`. Entries
  under released versions below still say the old names, because that is what
  they were called at the time. One thing to know: the install one-liner in the
  README points at `main`, so it only resolves once this lands there.

- CI now checks the module graph before it builds anything, runs the tests, and
  runs the self-tests against the binary it just built. The warning gate was
  scoped to `Sources/Meshvy`, a path that no longer exists — it would have
  silently stopped checking anything.

- **⌘-drag on empty board draws a new agent where you drew it.** The rectangle
  is the node: where it sits and how big it is. One repository in the workspace
  answers for itself, more than one asks which — an agent has to work
  somewhere, and a rectangle cannot say where. Which of pan or draw a drag is
  gets decided when it starts and held for the whole of it, so letting go of ⌘
  halfway finishes the rectangle rather than lurching into a pan.
- **Links you draw between nodes.** Selecting a node puts a handle on its right
  edge; drag that onto another node and the two are linked. Every other edge on
  the board is derived — a terminal owns the checkout it runs in, the
  orchestrator dispatched the agent it spawned — so this is the one the board
  cannot work out for itself, and it is stored on the workspace and drawn
  dashed to say so.
- A link hands the target what the source is: which folder it is working in and
  what it was asked to do, typed into its session so two agents share a frame
  of reference without being told about each other by hand. Only an agent is
  told — a paragraph of prose at a bash prompt is just a failed command — and a
  link whose far end is not running stays on the board as a note to you.
- **All files, not only the changed ones.** The panel for a node with a
  directory now opens on a tree of what that directory actually holds —
  directories first, lazily, each one read the first time you open it, so a
  `node_modules` or a `.build` costs nothing until it is asked for. Picking a
  file reads it below, in the place the diff sits on the other tab. A changed
  list can only ever answer "what has been touched", which is nothing at all
  until an agent has done something; "what is this agent working on" is the
  question you have before that.
- **An agent's panel shows what it has changed.** Selecting a terminal node
  gave you its role, its folder and its session id — everything about the
  agent except the thing you actually want while watching one work, which is
  what it has touched. It now carries the same file list and diff a repository
  does, scoped to the directory the node was opened in: an agent working in a
  repository shows that repository, and a shell at the workspace root shows
  every repository beneath it, grouped under their names. Answering "what has
  this one done" used to mean selecting the repository separately and
  remembering which agent was in it.
- `--snapshot --select terminal` frames a shot on an agent with its files
  open, and `--shell <repo>` (or `--shell root`) puts one on the board to be
  framed. The panel had no way to be photographed for the documentation
  otherwise.

## [0.11.0] - 2026-10-13

- **Repositories are no longer nodes on the board.** Every workspace hung a
  small card per repository beneath its node, wired to it — a second copy of
  the chips the node already carries, under a branch name the whole workspace
  shares. The board is for what runs in them: agents, sessions and browsers.
  A repository lives on its chip now. Click it for the changes and the diff,
  exactly as the card did; right-click it to open an agent, a shell or a
  browser there, or to open it in your editor. The sidebar row does the same,
  and brings the workspace node into view.
- Past sessions still sit in a row beneath the workspace node, a column per
  repository that has any, and their edges run to the workspace itself — as do
  a browser's and an agent's you opened by hand. Every edge on the board now
  has the workspace node at one end.

## [0.10.5] - 2026-10-13

- **Nothing could be dragged above the workspace node, and which nodes would
  move at all depended on where they were sitting.** A terminal, browser or
  workspace node is moved by its chrome, so its body keeps text selection —
  but the test for "is this the chrome?" was re-asked on every step of the
  drag, against the node's *current* top. That top falls as the node is
  dragged upwards, so a node on its way up eventually failed a test it had
  already passed and stopped dead, part of the way there. The test is settled
  once now, when the drag begins.
- The same comparison measured a drag's start in the gesture's local space
  against an edge in the board's, so whether a node could be picked up at all
  came down to where it happened to be: a node low on the board could be
  dragged by its whole body, and one whose top had scrolled above the canvas
  could not be dragged anywhere. The board's coordinate space is named now,
  and both sides of the comparison are taken in it.
- The grab area matches each kind's actual chrome. Every kind was given the
  28pt of a terminal's header, which left most of a workspace node's 78pt of
  header and repository strip, and most of a browser's address bar, looking
  draggable and not being. Both the drag and the scroll wheel read the same
  measurement now, so they cannot disagree about where a card's own surface
  begins.
- Workspace and browser nodes no longer have an invisible second copy of
  themselves laid on top. The card layer skipped only terminals, so it also
  drew an empty, node-sized view over every workspace and browser — carrying
  a drag with no chrome test, two tap gestures and a context menu, all
  competing for the same clicks as the real node underneath.
- **"The request timed out" when installing an update.** The downloader read
  the asset one byte at a time out of `URLSession.AsyncBytes`, appending each
  to a `Data` — about 140 KB/s on an idle machine, so a five-megabyte update
  the network had already delivered in under a second took 38 seconds to
  collect, against a 30-second timeout. Worse, every member of `UpdateService`
  is on the main actor, so that loop ran on the main thread, behind the canvas
  and every terminal redrawing on it: the connection sat waiting to be read
  until the request gave up. It streams straight to a file now, off the main
  thread, which is 1.7 seconds for the same asset. The transfer also has a
  budget of its own — `timeoutInterval` on a request is the gap between
  packets, which never said anything about how long the whole download may
  take.
- The progress bar moves while an update downloads. It was fed by counting
  bytes through the loop above; the replacement reports from the session's own
  delegate, which has to belong to the session rather than the task — a
  task-level delegate is never sent `didWriteData` on Darwin, and the bar
  would have sat at nothing until it jumped to done.
- Checking for updates no longer blocks the main thread. `gh auth token` was
  shelled out to, synchronously with an eight-second timeout, on the main
  actor, for every request the updater made.

## [0.10.4] - 2026-10-13

- **An orchestrator that exited left its workspace node with nothing to press.**
  The node chose between the terminal and the start prompt on whether a session
  existed, not on whether it was still running — and a session whose process
  ends on its own (`/exit`, Ctrl-D, a crash) stays in the registry, so the last
  screen of an agent remains readable. The board had meanwhile collapsed the
  node to its idle height and the header had dropped its stop button, so what
  was left was a blank panel: no terminal to read and no way to start another
  agent from the node. It shows the start prompt again as soon as the process
  ends.
- **The board no longer pans behind the ⌘K palette.** The canvas takes the
  scroll wheel through an app-wide event monitor gated on a hover flag, and
  that flag only changes when the pointer moves — so a palette opened from the
  keyboard, over a pointer that then stayed where it was, scrolled the board
  underneath it and swallowed the wheel the palette's own result list wanted.
  Anything drawn over the board — the palette, the shortcut list, a sheet —
  now keeps the wheel while it is up.
- **Installing no longer needs the `gh` CLI.** The repository is public, so the
  one-liner fetches the script with `curl` and there is nothing to sign in to.
  `install.sh` already preferred `gh` only when it was there; the README and the
  script's own header said the opposite of what is now true, and now do not.
- **New brand artwork, and mint `#64FFDA` as the primary colour.** The icon and
  the mark were still drawn in the old brand purple `#6E56F8` on cream, which
  had nothing to do with the Night Owl board behind them. Both are redrawn in
  the theme's own colours — `#011627` ground, `#D6DEEB` mark — with mint on the
  lit node, and mint takes over from Night Owl's blue as the accent: selection,
  primary actions, and the edges between a workspace and its repositories. The
  toolbar mark now matches the shipped artwork exactly instead of substituting
  purple for the lit node. Status colours stay independent, as before. There is
  a new `app-icon-mint` variant, the inverse of the shipped icon.
- **New screenshots, of the build that actually ships.** The old ones predated
  the browser, the agent settings on every card and archiving, and showed a
  board of two repositories with nothing running on it. The hero is now a real
  delegated run: three repositories on one branch, an agent in flight in two of
  them, the orchestrator waiting on both, and the app they are changing open on
  the board beside them. There is a new shot of a browser node and its console,
  and the rest have been retaken.
- `scripts/make-shots.sh` builds the board the images are taken against instead
  of using whatever happens to be on the author's machine — three throwaway
  repositories from `docs/demo/`, a workspace cut across them, a dev server,
  and an orchestrator run that delegates. It puts the worktrees, the scratch
  repositories and your own board back afterwards. The shots are reproducible,
  and a public README no longer depends on private work being open.
- **A browser draws its real page in a documentation shot.** `ImageRenderer`
  cannot draw a `WKWebView` at all, so every shot with a browser in it showed a
  grey globe. The session now captures a still — in an offscreen window, since
  a view with no window snapshots to nothing — and the snapshot twin draws
  that, the same trick the terminals already use for their screen buffer.
- `--snapshot` waits on the agent's own hooks rather than on the word "esc to
  interrupt" being on screen. The CLI rotates that hint, so a shot timed on it
  landed on half-written answers. It also refreshes git before rendering and
  waits for the read to finish, so the repository cards are not caught empty,
  and it frames and selects what the shot is actually about: `--select
  workspace|browser|repo`, and `--zoom` now centres on the selection rather
  than always on the workspace node.
- `--snapshot --browser` and `--snapshot --orchestrator` can be used together.
  The browser was opened after the orchestrator branch had already returned, so
  asking for both silently gave you neither.
- A diff in a documentation shot had its left-hand gutter cut off, line numbers
  and all. The stand-in for a `ScrollView` was given `.top` alignment, which
  says nothing about the horizontal, so anything wider than its panel — a diff,
  which deliberately does not wrap — was centred and clipped at both ends.
- Every screenshot opened with 78pt of nothing in the top left. The bar keeps
  that much clear for the traffic lights, and `WindowChrome` can only answer
  for a window — an `ImageRenderer` pass has none, so it kept saying the lights
  were there and the gutter was held for buttons that could not be drawn. A
  snapshot now takes the same 12pt inset the app uses in full screen, where
  there are no lights either. Nothing changes in a window.
- **The app still said `~/.forge` in three places** — the empty state, the New
  workspace sheet and the path preview under every repository you pick — four
  releases after the rename. Workspaces have been checked out under `~/.meshvy`
  since 0.7.0, so the one place that told you where your repositories were
  going was naming a directory that does not exist.
- `--selftest` takes `--name` and `--branch`, which is how `make-shots.sh`
  builds its board: the same path a person takes, so the shots are of a
  workspace made the way workspaces are made.

## [0.10.3] - 2026-10-12

No change to the app itself — this one is about what surrounds it.

- **Stapling now checks that it took.** 0.10.2 never shipped: `stapler staple`
  reported success on the app, and two steps later the ticket was not there.
  It was never reproduced, and Gatekeeper accepted the build regardless because
  it can look a ticket up online — but a stapled ticket is the entire point of
  stapling, since it is what lets the app open on a machine that is offline or
  behind a filter. Both the staple and the ticket fetch are idempotent and cost
  nothing, so it now validates after stapling and retries rather than shipping
  a build that is notarised in name only.
- `verify-release.sh` repeats what stapler actually said instead of reporting
  every failure as "no notarisation ticket". The generic message is what made
  the above take an hour to pin down: it hid the difference between a ticket
  that was never fetched and one that could not be checked.

- **Release pages carry the changelog.** They listed how to install and the
  checksums, and said nothing about what had changed; the prose only ever
  existed in `CHANGELOG.md`. The publish step now lifts the section for the
  version being tagged, so the page and the repository cannot drift apart.
- `scripts/release.sh` was advising that the branch and the tag be pushed in
  one go, which is how 0.10.0 came to fail on the release runner after CI had
  reported success: the tag starts the build, the sign, the notarisation and
  the publish before anything has checked the commit. It now gives the order
  and the reason.
- The README no longer tells people releases are unsigned, since they are not.
  The old advice survives as one line for anyone still on an earlier build —
  those stay unsigned forever and will go on being refused.

## [0.10.1] - 2026-10-12

- **Signed and notarised.** Releases carry a Developer ID signature and an
  Apple notarisation ticket, so a download opens without *“Apple could not
  verify Meshvy is free of malware”* and without anyone having to clear a
  quarantine flag by hand. The install script and the in-app updater were
  already free of the warning — quarantine is only attached by the app doing
  the downloading — so this was the DMG's problem alone, and now it is nobody's.
- `scripts/verify-release.sh` says what Apple makes of a build and why: whether
  the signature verifies, whether it is a Developer ID or the ad-hoc one a
  local build gets, whether the hardened runtime and secure timestamp Apple
  requires are present, whether a ticket is stapled, and what Gatekeeper
  actually answers. Run it against `dist/` or against an installed copy.
- The release workflow takes the Gatekeeper warning in its notes from that
  verdict rather than from whether a secret happens to be set, and stops
  outright if credentials are present but the build came out unsigned. A
  release that claims to be signed while macOS refuses it is worse than one
  that admits it is not.
- Three things in the signing path that would each have bitten the first time
  a certificate was added: the app was signed with `--deep`, which Apple's own
  guidance says is for verifying rather than signing; the disk image was never
  signed, only the app inside it, though Gatekeeper judges the container
  separately; and the zip's notarisation and the app's stapling were both
  `|| true`, so a failure produced a half-notarised release that still shipped.
- The Gatekeeper advice in the README and in every release body was telling
  people to Control-click and choose **Open** — a bypass macOS 15 removed, so
  the first thing a new user was told to try could not work.
- `docs/signing.md` records where the key material lives, how to issue a new
  certificate or notarisation key without Xcode, and what expires when.

## [0.10.0] - 2026-10-12

- **A browser on the board.** A workspace gives you the repositories and the
  agents; what they are building is a running application, and until now the
  only way to look at one was to leave Meshvy. A browser node is a real page on
  the canvas — ⌘B, or right-click a repository — pointed at your dev server,
  sitting next to the agent writing it. It keeps cookies between launches and
  reopens where you left it.
- **Agents can drive it.** Every session Meshvy starts is given a `browser_*`
  tool set over MCP with no setup: `browser_snapshot` returns the page's text
  and every control with a CSS selector, and `browser_click`, `browser_type`,
  `browser_eval`, `browser_wait_for`, `browser_console` and
  `browser_screenshot` act on what it hands back. Typing fires the `input` and
  `change` events a framework listens for, so React and Vue forms see it.
  Agents are told to read the console before claiming a web change works, and
  the errors a page throws come back attached to the action that caused them.
  Tools rather than a shell helper, because driving a page is dozens of calls
  each with a structured result — which is what tools are for. The engine is
  WebKit rather than Chromium: it is what macOS can host inside a canvas node.
- **Model, effort and permission mode in one menu**, on the toolbar pill and on
  every agent card, and remembered for the next agent you open. On a card it
  retunes that session where the CLI allows it — `/model` and `/effort` take
  effect straight away; the permission mode is fixed at launch, so that one
  says to use ⇧⇥ or restart rather than pretending. `--effort` and the
  `dontAsk` permission mode are both new to the CLI and both now offered.
- **Archiving.** The three destructive paths — close, delete worktrees, delete
  and discard — all ask you to think. Most of the time what you want is
  neither: the branch is merged and you would like it out of the switcher.
  ⌥⌘A, or the box in the toolbar. Nothing on disk is touched; restore it from
  the workspace menu or the foot of the sidebar.
- **The top bar's traffic-light gutter.** In full screen the lights are parked
  in a title bar that slides over the content, so the 78pt the bar keeps clear
  for them is a gap in the corner with nothing in it. The bar used to hold its
  own copy of whether the lights were there, pushed to it once per change by a
  probe view — which had two ways to go wrong and no way to recover from
  either: the probe registered its observers on a delayed hop and gave up
  silently if its view had no window yet, and the push was de-duplicated at the
  sending end, so a copy that ever disagreed would never be told again. The
  state now lives in one shared `WindowChrome` the bar reads on every render,
  with observers registered for every window at first access rather than for
  one window once it exists. It cannot hold a stale answer, and any resize, app
  switch or key change re-syncs it.
  The gutter also has to survive a sheet: while **New workspace…** is up the key
  window is the sheet, which has no traffic lights of its own, and asking it
  would slide the bar under the real window's buttons.
- A browser node's address bar follows the canvas zoom like everything else on
  a card, and both it and the page give way to the header below half scale.
- **Adding a field no longer empties your board.** Swift's synthesised
  `Codable` ignores a property's default and insists on the key, so shipping
  one new field would have made every existing `workspaces.json` unreadable and
  the board would have come up blank. Workspaces, terminals and browsers now
  decode leniently, and `--formattest` reads a 0.9.0 board to prove it.
- `--browsertest` drives a real page in a real engine, speaks JSON-RPC to the
  generated MCP server as Claude Code does, and serves its own tool calls
  through the app. `--chrometest` measures the toolbar's gutter off the
  rendered window, sheet and all. `--chromeprobe <dir>` does the same against
  the window the app itself makes, in real full screen — it has to be launched
  through LaunchServices (`open -a Meshvy --args --chromeprobe /tmp/probe`),
  since macOS will not keep a window full screen for an app that is not
  frontmost, and it writes a report and corner crops rather than printing.
  `--snapshot --browser <url>` puts a browser on a docs shot.

## [0.9.0] - 2026-10-11

- **Install and uninstall in one command.** `scripts/install.sh` fetches the
  latest release, verifies its checksum, installs to `/Applications` and clears
  the quarantine flag; run it again to update.
- `scripts/uninstall.sh` removes the app, its settings, the keychain entry and
  the workspaces — and ships inside the bundle, reachable from
  **Meshvy → Uninstall Meshvy…**, so someone who installed from a DMG has it
  without a checkout. Workspaces under `~/.meshvy` are git worktrees registered
  in real repositories, so each is handed back with `git worktree remove` and
  the origin pruned rather than deleted; a checkout holding uncommitted or
  unpushed work is kept and reported unless `--force`. It also declines to
  remove the root while it holds a workspace Meshvy has no record of, and
  leaves a development build in a checkout alone.

- Documentation rewritten around what the app actually does now, with fresh
  screenshots of the board, the changes panel, the command palette and the
  empty state.
- Snapshots render honestly. `ImageRenderer` cannot draw an embedded terminal
  or an AppKit control, so a documentation shot used to show a blank card and
  yellow blocks where the search field and menus are. Terminals now draw their
  real screen buffer as text, and each control has a static twin, both behind
  the `meshvySnapshotMode` flag — the live app is untouched.
- `--snapshot --orchestrator "<task>"` starts an agent, answers Claude Code's
  first-run prompts and waits for a reply before rendering, so the hero shot
  shows a real exchange rather than an empty terminal.

## [0.8.0] - 2026-10-11

- **In-app updates.** Meshvy checks GitHub Releases on launch, shows a pill in
  the toolbar when there is a newer version, and installs it on request:
  download, SHA-256 check against the published list, bundle validation, then a
  detached helper swaps the app and relaunches it. It restores the old bundle
  if the swap fails. The repository is private, so the token comes from the
  `gh` CLI you are already signed in to; a public repository needs none.
  Development builds never offer updates.
- **Delegated agents are real terminals.** The orchestrator used Claude's Agent
  tool, whose sub-agents run inside the parent process with no pid and no pty —
  nothing a terminal could attach to, so the board could only draw them as
  cards. Delegation now goes through a `meshvy` helper on the agent's PATH
  (`spawn`, `wait`, `send`, `list`), and every agent it starts is a real Claude
  Code session with its own terminal node, linked back to the workspace.
- `Bash(meshvy:*)` is pre-approved, since `acceptEdits` does not cover Bash and
  an orchestrator that stops to ask permission for every spawn never gets going.
- **Type and geometry zoom on different curves.** Scaled linearly, card text was
  mush at 45% and shouted at 160%. Cards still scale with the canvas; type
  follows `sqrt(zoom)` clamped to 0.8–1.3, with the padding around text on the
  same curve so pills keep their proportions.
- **Terminals magnify instead of reflowing.** Their glyphs were a fixed 11.5pt
  at every zoom — the one thing on the board that ignored the zoom control.
  Scaling the container's coordinate system and leaving the terminal's frame
  alone means the text scales while the grid stays put, so a running program is
  not redrawn on each zoom step.
- One store per process; the scene and the headless harnesses were each making
  their own, racing for the same agent-bridge requests.

**Agents say what they are doing.**

- Every session Meshvy starts is handed a settings file whose hooks call a tiny
  `meshvy-hook` script, so status comes from the agent itself rather than from
  reading its screen. Four states — working, waiting, blocked, done — collapse
  into the two words that matter on a header: a pulsing **RUNNING**, or
  **NEEDS YOU** when something is stopped on a question only you can answer.
- A node that has an agent in it carries a status strip under its header: the
  tool in flight and what it is pointed at (`Edit  Sources/Theme.swift`), the
  permission being asked for, or the first line of what the agent said when it
  finished. The strip is always there — one that appeared and vanished with each
  tool call would resize the terminal under it, and SwiftTerm reflows its whole
  grid on a resize.
- An agent that changes state while you are looking elsewhere is marked unread:
  a dot on its header and in the sidebar, a count on the Dock icon, and — if you
  turn notifications on — a notification that focuses the window and centres the
  node when clicked. Nothing is posted until you ask for it.
- The one dialog no hook can report is the one Claude Code shows *before* a
  session exists: the trust prompt for a folder it has not seen, or the offer to
  carry on when `settings.json` will not parse. An agent stopped on one used to
  look like it was thinking. Those two are read off the screen, narrowly, and
  only while a session has never reported.
- `⌥⌘N` walks you through the agents waiting on you; the count in the toolbar
  does the same with the mouse.
- The sidebar's "Running" list is now **Agents** — orchestrator included,
  ordered by how much each one wants your attention, with its live line
  underneath.

**⌘K.**

- One box for starting an agent in any repository, switching workspace, jumping
  to any node by name, branch or path, and changing the permission mode.
- It also searches *inside* your terminals: with three characters or more it
  matches each live terminal's screen and shows the line it found, which is the
  one thing the canvas cannot tell you — which of a dozen terminals printed the
  error you half-remember.
- `⌘/` lists the keys, including the gestures a canvas cannot advertise.

**Permission modes.** New agents launch in a mode you pick — ask every time,
auto, accept edits, plan, or bypass — from the toolbar, the Agents menu or the
palette. It sets the starting mode only; ⇧⇥ still cycles it inside a running
session.

**The wheel stops fighting the terminals.** Scrolling panned the canvas
everywhere, which meant a terminal's scrollback was unreachable. Resting the
pointer on one for half a second hands it the wheel until the pointer leaves,
and the node says so while you wait. Zoom stays the canvas's.

**Agents can read each other.** The helper gains `meshvy context <id>`, which
prints what another agent has been doing without interrupting it, and
`meshvy status`, which lists every agent on the board and its current state —
pull, not push, so nothing is forced into anyone's context.

- `Meshvy --hooktest` runs a real `claude` against the installed hooks and
  checks what comes back. `--snapshot` gains `--palette`, `--shortcuts` and
  `--agent` so the chrome that only exists on a keystroke can be captured.

The board is **Night Owl**.

- `Theme` now holds the thirteen Night Owl values and derives everything else
  from them: the surface ramp (`#001122` chrome → `#011627` canvas → three card
  fills blended toward `#1D3B53`), the text ramp down to `#637777`, hairlines
  and hover fills, which are tinted with the palette's panel colour instead of
  white. No view hardcodes a colour any more.
- Blue `#82AAFF` carries selection and primary actions. Because every Night Owl
  accent is pastel, anything filled with it puts the background back on top
  (`Theme.onAccent`) to stay readable.
- Status: busy amber `#ECC48D`, idle teal, clean green, dirty orange, branches
  purple, sidechains pink. Failures split out of "dirty" into their own red
  `#FF6363` — a failed tool call, an unusable repository and a deleted line are
  red; a checkout with uncommitted work stays orange.
- Terminals are themed too: background, foreground, caret, selection and the
  sixteen ANSI slots, so what an agent prints on the canvas is Night Owl as
  well. Bright variants are lifted 22% toward the foreground.
- Repository tints are drawn from the palette's seven accents rather than the
  whole hue wheel, and system controls follow the accent instead of the user's
  macOS one.
- The mark keeps its shape and takes the palette's purple `#C792EA`; the
  shipped icon assets are unchanged.

The top bar is one row.

- The window's hidden title bar no longer leaves a 32pt strip above the bar
  with the traffic lights marooned in it: the bar runs to the top of the
  window and the lights are nudged onto its centre line, so every control in
  the chrome sits on one line. They are put back after the relayouts (resize,
  key changes, full screen) that reset them.
- The sidebar toggle moves left to sit just past the lights, and the inspector
  toggle ends the bar, so the two panel toggles read as its ends. Zoom and
  refresh group with the inspector toggle behind a divider, mirroring the
  sidebar toggle's. In full screen, where there are no lights, the bar takes
  their gutter back.
- The toggle stays in place, dimmed, when there is no workspace open, so the
  mark and workspace menu do not shift sideways when one opens.

## [0.7.0] - 2026-10-11

Renamed to **Meshvy**, with the brand applied.

- App, bundle (`dev.gowtham.meshvy`), binary, target and support directory are
  all Meshvy. State from any former name is migrated on first launch; new
  workspaces live under `~/.meshvy/`.
- The supplied app icon replaces the generated one, scaled onto Apple's grid
  so it matches other Dock icons rather than sitting oversized.
- The mark is drawn in SwiftUI from the SVG's own geometry, so it is crisp at
  any size and themed rather than bitmapped.
- Brand palette: purple `#6E56F8` takes over selection, primary actions and the
  structural edges between a workspace and its repositories; text moves to the
  mark's cream `#F3F3EE`; surfaces shift toward the icon's navy. Status colours
  stay independent — an agent at work is still amber, clean is still teal —
  and repository cards move to a neutral slate so purple stays the brand's.

## [0.6.1] - 2026-10-11

- Fixed a sub-agent whose dispatch carried neither a description nor a prompt
  being titled with an empty string. CI caught the dead `??` behind it — the
  local toolchain did not warn, the runner's did.

## [0.6.0] - 2026-10-11

Renamed to **Meshvy**, and set up for release.

- The app, bundle (`dev.gowtham.meshvy`), binary and support directory are
  all Meshvy now. State written under either former name is migrated on
  first launch rather than silently ignored. New workspaces live under
  `~/.meshvy/`; existing ones keep the root they were created with, since
  git stores absolute paths in its worktree registrations.
- A generated app icon, drawn by `scripts/make-icon.swift` rather than checked
  in as art.
- Universal builds. SwiftPM's `--arch` needs Xcode's `xcbuild`, which the
  Command Line Tools lack, so each slice is cross-compiled and `lipo`-ed.
- `scripts/package-release.sh` produces a DMG, a zip and SHA-256 checksums,
  signing and notarising when Apple credentials are present and saying so when
  they are not.
- `.github/workflows/release.yml` builds and publishes on a `v*` tag;
  `ci.yml` builds every push and fails on compiler warnings.

## [0.5.1] - 2026-10-11

A place to read code changes, resizable panels, and less chrome.

- **Diff viewer.** Selecting a repository lists every file it has touched
  against HEAD — modified, added, deleted, renamed and untracked — with per-file
  +/− counts and a unified diff showing both old and new line numbers.
  Untracked files are rendered as all-added. Selecting the workspace node shows
  the same list across every repository at once.
- **Resizable panels.** Both side panels drag from their inner edge, and the
  file list and diff have their own divider. Widths persist between launches.
- **Less chrome.** Dropped the Shell and Ended buttons from the toolbar (both
  still available from context menus and the View menu), replaced the canvas
  hint text in the status bar with a changed-file count, and cut the field grid
  from the repository panel down to a single state line.

## [0.5.0] - 2026-10-11

The workspace is now a node you can open, and sub-agents show up on the board.

- **The workspace node hosts Claude Code.** The workspace used to be a
  translucent background container with the orchestrator floating separately.
  It is now the parent node itself: it names the branch, lists the repositories
  that belong to it, and opens a real Claude Code PTY in its body. Edges run
  down to each repository.
- **Sub-agent nodes.** Every agent the orchestrator dispatches with the Agent
  tool appears as its own node linked back to the parent, with its task, agent
  type, running state, token count and result. Agent-tool sub-agents never
  register in `~/.claude/sessions` — they live inside the parent's transcript —
  so Forge tails that transcript and surfaces them from there.
- Verified end to end: an orchestrator asked to fan out across three repos
  produced three sub-agent nodes, each with its own result.

## [0.4.0] - 2026-10-07

Simplified to one concept, and terminals now live on the canvas.

- **A workspace is the worktrees.** Creating one is a single step: name it, pick
  repositories, choose a base branch. Forge cuts that branch in every repo and
  checks each out under `~/.forge/<workspace>/`. The separate "linked worktree"
  layer is gone — a workspace *is* the linked set.
- **Terminal nodes.** Real PTYs on the canvas, via SwiftTerm. An orchestrator
  runs `claude` at the workspace root with every repository as a subdirectory
  beneath it, briefed to dispatch a sub-agent per repo with the Agent tool; an
  agent terminal runs inside one checkout; a shell is just a shell. Drag by the
  title bar, resize from the corner.
- **The sidebar lists every workspace** with its repositories nested underneath,
  not just the open one.
- Terminals are owned by a registry rather than by the view, so panning and
  zooming no longer restarts the shell. They are not restored after a quit.

## [0.3.0] - 2026-10-07

Workspace-first, and a much faster inspector.

- **The workspace is the organising unit.** What was a "stack" is now a *linked
  worktree*: one branch checked out in every repo of the workspace. The board
  leads with the workspace and its linked worktrees; grouping by repository is
  still there as the second option.
- **Workspace-scoped agents.** An agent can now own the whole workspace — every
  repository and every linked worktree granted through `--add-dir` — not just
  one checkout. Verified across three repos.
- **Opening a session is ~4x faster.** The transcript reader decoded the entire
  file to show the most recent events; a 76 MB session took 265 ms before the
  panel could draw. It now decodes the last 24 MB and takes 62 ms whatever the
  length. Side panels also open without an animation (one relayout instead of
  one per frame), cards carry a shadow only when selected or hovered, and the
  canvas no longer renders through an extra offscreen pass.
- **Models come from the API.** A current built-in list (Opus 5 by default,
  Fable 5.1, Opus 4.8, Sonnet 5, Haiku 4.5) replaces the stale hardcoded one,
  and `GET /v1/models` supplies the live list when an API key is saved in the
  keychain. The key is only used for listing; agents use the CLI's own sign-in.
- Top bar reorganised around a single primary action, with grouping as a
  segmented control and zoom as one cluster.

## [0.2.0] - 2026-10-07

Forge is now a workspace manager, not just a viewer.

- **Workspaces.** The app starts empty. Add the repositories you work on
  together — from disk, or by pasting a GitHub URL to clone.
- **Stacks.** Cut one branch as a `git worktree` across every repo in the
  workspace at once; remove it the same way.
- **Agents.** Launch a real `claude` session into a stack, with sibling repos
  granted via `--add-dir`. Orchestrators are briefed to dispatch teammates with
  the Agent tool. Launched agents appear on the board automatically.
- Board groups by stack (default) or by repository.
- Fixed scroll direction: `isDirectionInvertedFromDevice` was being used to
  negate deltas AppKit had already adjusted, which inverted trackpad panning.
  Added **View → Invert Scroll Direction** for anyone who wants the opposite.
- Model labels read `Haiku 4.5` rather than `Haiku 4 5`.
- Forge's own brief to an agent no longer leaks into the session card's title.

## [0.1.0] - 2026-10-07

First release.

- Infinite canvas of Claude Code sessions and git worktrees, grouped by repository.
- Live status for running sessions, read from the CLI's own session registry.
- Incremental transcript index so a 400 MB history opens in well under a second.
- Transcript reader with tool-call, thinking and system filters.
- Git state per worktree: branch, dirty counts, upstream divergence, tip commit.
- Drag to arrange, search to filter, layout persisted between launches.
