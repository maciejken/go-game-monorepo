#!/bin/bash
# Fetches the online-go.com autoscore test boards (github.com/online-go/goban,
# test/autoscore_test_files, Apache-2.0): positions at the end of a game with
# the correct owner of every point, which is what the dead-stone experiment
# (scripts/katago/dead-stones-experiment.sh) measures against. They are kept
# out of the repository, in scripts/katago/autoscore-boards (git-ignored).
set -euo pipefail
cd "$(dirname "$0")"
DEST=autoscore-boards
mkdir -p "$DEST"
LIST=$(curl -fsSL "https://api.github.com/repos/online-go/goban/contents/test/autoscore_test_files" \
  | python3 -I -c 'import json,sys; print("\n".join(f["name"] for f in json.load(sys.stdin) if f["name"].endswith(".json")))')
for f in $LIST; do
  curl -fsSL "https://raw.githubusercontent.com/online-go/goban/main/test/autoscore_test_files/$f" -o "$DEST/$f"
done
echo "$(ls "$DEST" | wc -l | tr -d ' ') boards in scripts/katago/$DEST"
