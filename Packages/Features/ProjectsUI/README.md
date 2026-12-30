# ProjectsUI

**The window.**

Projects down the side; for the open project, the coordinator's chat beside the
Overview, which groups threads by what they need from you, or shows one thread
with its checklist. Also the model picker, the new-project and settings sheets,
Settings (API keys, the local server, which CLIs were found), the update sheet,
and the demo project `--snapshot` draws.

`ProjectsModel` is the one piece of state: it opens a `ProjectEngine` per
project, starts its tool bridge for CLI agents, and copies the engine's state
onto the main actor whenever it changes. Views never call the engine directly.

## Depends on

- `ProjectKit`
- `DesignSystem`
- `UpdateKit`

## Files

- `ProjectsModel.swift` — the state the window reads
- `Credentials.swift` — API keys in the keychain
- `RootView.swift` — the window, sidebar, update sheet
- `ProjectView.swift` — one project: chat and Overview
- `ChatView.swift` — a conversation, decision cards, the composer
- `OverviewPane.swift` — threads grouped, and one thread
- `ThreadTerminal.swift` — a thread's terminal drawer (⌘J), in its worktree
- `ModelPicker.swift` — every model, searchable
- `ProjectSheets.swift` — new project and project settings
- `AppSettingsView.swift` — OpenConvoy ▸ Settings
- `Components.swift`, `Demo.swift`

## Tests

None as a suite: the logic is in `ProjectKit`. CI draws the window with
`OpenConvoy --snapshot` and attaches the pictures to each build.
