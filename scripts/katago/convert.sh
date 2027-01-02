#!/bin/bash
# Builds the converter and turns the two KataGo networks into the Core ML
# models the app bundles. Needs: cmake, pkgconf, protobuf and abseil
# (brew install cmake pkgconf protobuf abseil) and Xcode's command line tools.
#
#   scripts/katago/convert.sh MAIN.bin.gz HUMAN.bin.gz OUTDIR
#
# The networks are the ones katago-service uses: the main network (b10c384h6nbt
# at the time of writing) and the human-supervised-learning network
# (b18c384nbt-humanv0). They are published under KataGo's network licence,
# https://katagotraining.org/network_license/ , which asks that the licence
# text stays with them; see scripts/katago/README.md.
set -euo pipefail
cd "$(dirname "$0")"
MAIN=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
HUMAN=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")
mkdir -p "$3"
OUT=$(cd "$3" && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

git clone --depth 1 https://github.com/lightvector/KataGo.git "$WORK/KataGo"
cmake -S . -B "$WORK/build" -DKATAGO_SRC="$WORK/KataGo"
cmake --build "$WORK/build" -j8

"$WORK/build/convert" "$MAIN" "$OUT/main19.mlpackage" 19 FLOAT16
"$WORK/build/convert" "$HUMAN" "$OUT/human19.mlpackage" 19 FLOAT16

# The licence goes out with them, every time, rather than being something
# to remember when the zip is made. The networks landed in the app once
# without it.
cp NETWORK-LICENSE.txt "$OUT/KataGo-Neural-Network-License.txt"

echo "Models are in $OUT"
