#!/bin/bash
# The on-device half of the review experiment (see review-experiment.py): what
# the phone's networks say about every move of "mine" in DATA/games.json, into
# DATA/raw.jsonl. A few games per process, because Core ML gives its GPU
# buffers back only when the process ends.
#
#   scripts/katago/review-experiment.sh DATA [MODELS_DIR]
set -euo pipefail
cd "$(dirname "$0")/../.."
DATA=$1
MODELS=${2:-ios-app/GoGame/KataGoModels}
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
swiftc -O \
  ios-app/GoGame/Models/BoardTypes.swift \
  ios-app/GoGame/Models/Scoring.swift \
  ios-app/GoGame/Models/Rules.swift \
  ios-app/GoGame/Models/ClockRules.swift \
  ios-app/GoGame/Models/GameFlow.swift \
  ios-app/GoGame/Engine/KataBoard.swift \
  ios-app/GoGame/Engine/KataLadders.swift \
  ios-app/GoGame/Engine/KataEncoder.swift \
  ios-app/GoGame/Engine/KataCoreMLNetwork.swift \
  ios-app/GoGame/Engine/KataPlayer.swift \
  ios-app/GoGame/Engine/KataReview.swift \
  ios-app/Tests/Review/main.swift \
  -o "$OUT/review-raw"
COUNT=$(python3 -c "import json,sys; print(len(json.load(open(sys.argv[1]))))" "$DATA/games.json")
: > "$DATA/raw.jsonl"
for ((first = 0; first < COUNT; first += 3)); do
  "$OUT/review-raw" "$DATA/games.json" "$MODELS" "$OUT/part.jsonl" "$first" $((first + 3))
  cat "$OUT/part.jsonl" >> "$DATA/raw.jsonl"
done
echo "$(wc -l < "$DATA/raw.jsonl") moves in $DATA/raw.jsonl"
