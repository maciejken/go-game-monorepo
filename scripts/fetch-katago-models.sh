#!/bin/bash
# Puts the two converted KataGo networks the app's computer opponent runs on
# into ios-app/GoGame/KataGoModels (git ignores it: 83 MB is too much for this repo,
# and the Pi and Mikrus deploys have no use for it).
#
# They are a GitHub release asset, checked against the checksum below. To make
# a new set (a different network, a new KataGo), run scripts/katago/convert.sh,
# zip the two .mlpackage folders, publish the zip as a release, and change TAG,
# ASSET and SHA256 here.
set -euo pipefail
cd "$(dirname "$0")/.."

REPO="maciejken/go-game-monorepo"
TAG="katago-models-v1"
ASSET="katago-models-v1.zip"
SHA256="6b2f6eee457f2c496c2ddc8d275a98f4cb10986f81e8a40df92e953ec320e4df"
DEST="ios-app/GoGame/KataGoModels"
# Kept beside the folder, not in it: whatever is in it goes into the app.
STAMP="ios-app/.katago-models.sha256"

if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$SHA256" ] \
   && [ -d "$DEST/human19.mlpackage" ] && [ -d "$DEST/main19.mlpackage" ]; then
  echo "KataGo models are up to date in $DEST"
  exit 0
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo "Downloading $ASSET from release $TAG ..."
if command -v gh >/dev/null 2>&1; then
  gh release download "$TAG" --repo "$REPO" --pattern "$ASSET" --dir "$WORK"
else
  curl -fL --progress-bar -o "$WORK/$ASSET" "https://github.com/$REPO/releases/download/$TAG/$ASSET"
fi

ACTUAL=$(shasum -a 256 "$WORK/$ASSET" | cut -d' ' -f1)
if [ "$ACTUAL" != "$SHA256" ]; then
  echo "Checksum mismatch: expected $SHA256, got $ACTUAL" >&2
  exit 1
fi

mkdir -p "$DEST"
rm -rf "$DEST/human19.mlpackage" "$DEST/main19.mlpackage"
unzip -q "$WORK/$ASSET" -d "$DEST"
echo "$SHA256" > "$STAMP"
echo "KataGo models are in $DEST"
