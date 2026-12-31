#!/bin/bash
# Compiles the app's rules files together with the fixture runner and runs
# them against shared/fixtures/rules.json. No Xcode target involved: the
# rules are plain Foundation code, so swiftc alone can build and check them.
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
  ios-app/GoGame/Models/GameReviewStore.swift \
  ios-app/GoGame/Models/GameSummary.swift \
  ios-app/GoGame/Models/ProgressSeries.swift \
  ios-app/GoGame/Models/ProgressTrend.swift \
  ios-app/GoGame/Engine/KataBoard.swift \
  ios-app/GoGame/Engine/KataLadders.swift \
  ios-app/GoGame/Engine/KataEncoder.swift \
  ios-app/GoGame/Engine/DeadStones.swift \
  ios-app/GoGame/Engine/KataCoreMLNetwork.swift \
  ios-app/GoGame/Engine/KataPlayer.swift \
  ios-app/GoGame/Engine/KataLevel.swift \
  ios-app/GoGame/Engine/KataReview.swift \
  ios-app/GoGame/Engine/ComputerOpponent.swift \
  ios-app/GoGame/Networking/GameTransport.swift \
  ios-app/GoGame/Networking/LocalTransport.swift \
  ios-app/GoGame/Networking/PeerProtocol.swift \
  ios-app/GoGame/Networking/PeerHostService.swift \
  ios-app/GoGame/Networking/PeerTransport.swift \
  ios-app/Tests/main.swift \
  -o "$OUT/rule-fixtures"
"$OUT/rule-fixtures" shared/fixtures/rules.json
