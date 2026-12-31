#!/bin/bash
# Runs the beginner experiment: how weak the on-device KataGo gets when its
# temperature is loosened (ios-app/Tests/Beginner), measured against the plain
# 20k, against a random mover, and with handicap stones.
#
#   scripts/katago/beginner-experiment.sh SIZE GAMES SCALES [HANDICAPS] [MODELS_DIR]
#
# e.g. scripts/katago/beginner-experiment.sh 9 40 1,4,16 2,3,4
set -euo pipefail
cd "$(dirname "$0")/../.."
SIZE=$1; GAMES=$2; SCALES=$3; HANDICAPS=${4:-}
MODELS=${5:-ios-app/GoGame/KataGoModels}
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
  ios-app/GoGame/Engine/DeadStones.swift \
  ios-app/Tests/Beginner/main.swift \
  -o "$OUT/beginner-experiment"
"$OUT/beginner-experiment" "$MODELS" "$SIZE" "$GAMES" "$SCALES" $HANDICAPS
