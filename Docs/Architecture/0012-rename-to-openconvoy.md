# 12. Meshvy is renamed OpenConvoy

## Context

Meshvy lost search results to a similarly named product, so the app was
renamed OpenConvoy in 1.8. Copies already installed update themselves in
place, through the updater in UpdateKit, and only accept an update that is
recognisably the same app.

## Decision

Everything a person sees says OpenConvoy: the app and bundle file name, menus,
window, briefs, the MCP server (`openconvoy`, so tools are
`mcp__openconvoy__…`), branch prefix (`openconvoy/`), the actions file
(`openconvoy.json`), environment variables (`OPENCONVOY_…`), release assets
and docs.

Some identifiers keep the old name on purpose:

- **Bundle identifier `dev.gowtham.meshvy`.** Updaters before 1.8 refuse any
  other, and the keychain items, user defaults and notification permission
  are filed under it. It is never shown.
- **Executable `Contents/MacOS/Meshvy`.** Updaters before 1.8 check for it
  and look for it with `pgrep` to confirm the relaunch. SwiftPM builds the
  `OpenConvoy` product and `Scripts/build-app.sh` copies it in under that name.
- **Keychain service names** (`Meshvy model keys`, `Meshvy issue trackers`),
  so saved keys are found.
- **Internal names nobody sees**: Swift modules and types (`MeshvyCore`,
  `MeshvyApp`), user-defaults keys (`meshvy.*`), notification names, socket
  paths under `/tmp/meshvy-<uid>/`, and checkpoint refs under `refs/meshvy/`
  in people's repositories.
- **The GitHub repository** `gowth6m/meshvy`, which the updater reads. GitHub
  redirects a renamed repository, so it can be renamed later without
  breaking updates; change `UpdateService`'s repository when it is.

## Migration

- `LegacyBundle` (app target): a copy launched as an Applications folder's
  `Meshvy.app` moves itself to `OpenConvoy.app` and relaunches before
  anything caches its path. If the relaunch can't start, it moves back.
- `LegacyFolders` (ProjectKit): Application Support, `~/.meshvy` and the logs
  folder move to their new names once, leaving a symlink at each old path,
  because thread worktree paths are saved in `project.json` and in git's
  worktree records.
- `meshvy.json`, the `MESHVY_` variables and a Grok config's old
  `[mcp_servers.meshvy]` table are still read or cleaned up.
