#!/usr/bin/env bash
# Rebuilds the screenshots in Docs/ from the demo project built into the app.
#
#   ./Scripts/make-shots.sh
#
# Nothing here touches your own projects: `--snapshot` loads a made-up project
# (ProjectsUI's Demo) into a scratch library, draws the window, and exits.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/dist/Meshvy.app/Contents/MacOS/Meshvy"
[ -x "$APP" ] || { echo "build it first: ./Scripts/build-app.sh" >&2; exit 1; }

echo "==> project"
"$APP" --snapshot "$ROOT/Docs/project.png"
echo "==> thread"
"$APP" --snapshot "$ROOT/Docs/thread.png" --thread t-audit
echo "==> settings"
"$APP" --snapshot-settings "$ROOT/Docs/settings.png"
echo "done: Docs/project.png, Docs/thread.png, Docs/settings.png"
