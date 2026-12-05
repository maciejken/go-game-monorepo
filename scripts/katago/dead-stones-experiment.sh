#!/bin/bash
# Runs the dead-stone experiment: how well the main KataGo network's ownership
# finds dead stones on boards with a known answer (ios-app/Tests/DeadStones).
#
#   scripts/katago/dead-stones-experiment.sh [BOARDS_DIR] [MODELS_DIR]
#
# Boards come from fetch-autoscore-boards.sh, models from
# scripts/fetch-katago-models.sh. DETAIL=0.5 also lists the chains it gets wrong at that threshold.
set -euo pipefail
cd "$(dirname "$0")/../.."
BOARDS=${1:-scripts/katago/autoscore-boards}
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
  ios-app/GoGame/Engine/DeadStones.swift \
  ios-app/Tests/DeadStones/main.swift \
  -o "$OUT/dead-stones-experiment"
"$OUT/dead-stones-experiment" "$BOARDS" "$MODELS"
