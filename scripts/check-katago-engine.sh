#!/bin/bash
# Compiles the on-device KataGo engine with its checks and runs them against
# shared/fixtures/katago-reference.json (positions with the outputs KataGo's
# own binary gives; regenerate with scripts/katago/make-reference.py).
#
# The groups that need the real networks run when they are in
# ios-app/GoGame/KataGoModels (scripts/fetch-katago-models.sh puts them there) and are
# skipped, with a message, when they are not. No Xcode target involved.
set -e
cd "$(dirname "$0")/.."
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
swiftc -O \
  ios-app/GoGame/Models/BoardTypes.swift \
  ios-app/GoGame/Models/Scoring.swift \
  ios-app/GoGame/Models/Rules.swift \
  ios-app/GoGame/Models/ClockRules.swift \
  ios-app/GoGame/Models/GameFlow.swift \
  ios-app/GoGame/Models/OfflineGameStore.swift \
  ios-app/GoGame/Models/QuickGamePreset.swift \
  ios-app/GoGame/Models/GameState.swift \
  ios-app/GoGame/Models/GameHistory.swift \
  ios-app/GoGame/Models/GameSummary.swift \
  ios-app/GoGame/Networking/GameTransport.swift \
  ios-app/GoGame/Networking/LocalTransport.swift \
  ios-app/GoGame/Engine/KataBoard.swift \
  ios-app/GoGame/Engine/KataLadders.swift \
  ios-app/GoGame/Engine/KataEncoder.swift \
  ios-app/GoGame/Engine/DeadStones.swift \
  ios-app/GoGame/Engine/KataCoreMLNetwork.swift \
  ios-app/GoGame/Engine/KataPlayer.swift \
  ios-app/GoGame/Engine/KataLevel.swift \
  ios-app/GoGame/Engine/KataReview.swift \
  ios-app/GoGame/Engine/ComputerOpponent.swift \
  ios-app/Tests/KataEngine/main.swift \
  -o "$OUT/kata-engine-checks"
"$OUT/kata-engine-checks" shared/fixtures/katago-reference.json "${KATAGO_MODELS:-ios-app/GoGame/KataGoModels}"
