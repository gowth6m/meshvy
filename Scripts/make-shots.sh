#!/usr/bin/env bash
# Rebuilds the screenshots in Docs/ from the demo project built into the app.
#
#   ./Scripts/make-shots.sh
#
# Nothing here touches your own projects: `--snapshot` loads a made-up project
# (ProjectsUI's Demo) into a scratch library, draws the window, and exits.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/dist/OpenConvoy.app/Contents/MacOS/Meshvy"
[ -x "$APP" ] || { echo "build it first: ./Scripts/build-app.sh" >&2; exit 1; }

for theme in dark light; do
  echo "==> $theme"
  "$APP" --snapshot "$ROOT/Docs/project-$theme.png" -meshvy.theme "$theme"
  "$APP" --snapshot "$ROOT/Docs/thread-$theme.png" --thread t-audit -meshvy.theme "$theme"
  "$APP" --snapshot "$ROOT/Docs/queue-$theme.png" --thread t-api -meshvy.theme "$theme"
  "$APP" --snapshot-settings "$ROOT/Docs/settings-$theme.png" -meshvy.theme "$theme"
done
echo "done: Docs/project-*.png, Docs/thread-*.png, Docs/settings-*.png"
