# KataGo on the device

The app's computer opponent runs KataGo's networks itself, on the phone, with no
server and no search: `ios-app/GoGame/Engine/`. This folder holds the tools that
made it and that check it. Nothing here runs in the app or on a server.

## What the app runs

Two networks from KataGo, converted to Core ML (FP16, one 19x19 model per
network, which serves every board size):

| | what it does | size |
|---|---|---|
| `human19.mlpackage` | b18c384nbt-humanv0, trained on human games: chooses the move, with a rank 20k to 9d as input | 52 MB |
| `main19.mlpackage` | b10c384h6nbt, KataGo's own strength: decides when to pass | 32 MB |

`scripts/fetch-katago-models.sh` puts them in `ios-app/GoGame/KataGoModels` (not in
git). `scripts/check-katago-engine.sh` checks the Swift engine against KataGo.

## The tools

- `convert.sh`, `convert.cpp`, `CMakeLists.txt`: builds KataGo's own Core ML
  converter (it ships inside KataGo, `cpp/external/katagocoreml`) and makes
  the models. Needs cmake, pkgconf, protobuf and abseil from Homebrew.
- `make-reference.py`, `gtp.py`: plays KataGo against itself and records what
  its binary says about positions, into `shared/fixtures/katago-reference.json`.
  That file is what the Swift encoder and the converted networks are checked
  against. It needs the `katago` binary and the two networks the
  `katago-service` uses.

## What was measured, and so decided

On an iPhone 14 (A15) and an iPhone XR (A12, the oldest the app supports):

- **GPU only.** Compiling the networks for the Neural Engine did not finish in
  ten minutes on the A15, and on the A12 it ran four times slower than the GPU.
- **Speed:** a computer move takes about 43 ms on the iPhone 14 and 176 ms on the
  XR (both networks, 19x19). The first launch spends 20 s or so preparing the
  GPU; later launches load in under a second.
- **Heat:** from a cool start, three minutes of back-to-back moves (far more
  than a game asks for) stayed "nominal" on the iPhone 14 and "fair" on the XR.
- **Strength:** against the KataGo opponent the server runs, 220 games on
  19x19 gave 44% (±7), i.e. the same within noise, across 20k to 9d. Every
  game ended by two passes.
- **Accuracy:** the encoder and networks agree with KataGo's own outputs: the
  favourite move is identical in all 101 reference positions, and the pass
  decision too.

Two details of KataGo's input are easy to get wrong and are marked in
`KataEncoder.swift`: the ladder planes, and the territory-scoring komi (white's
komi rises by one for every black move and falls by one for every white move,
passes excepted).

## Licences

The networks are published by the KataGo project under its network licence,
https://katagotraining.org/network_license/ (MIT-style: the licence text has to
stay with them). KataGo itself is MIT-licensed (David J Wu). The converter is
by Chin-Chang Yang, with parts from Apple's coremltools (BSD-3-Clause). The app
should carry these notices in its acknowledgements before it ships.
