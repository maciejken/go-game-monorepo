import Foundation

// What the computer plays like, for a level the app offers: the human
// network's rank, and how loosely it draws from what the network suggests.
// Ranks 20k to 9d are the network's own. The beginner levels are the 20k
// player made less careful, in two ways (KataPlayer): a hotter temperature,
// and drawing only among the network's few favourite moves, which keeps the
// moves plausible while no longer picking the best of them.
//
// There were six of these, and the weakest of them were not weak players
// but random ones. Measured on 9x9, 40 games each by
// scripts/katago/beginner-experiment.sh:
//
//   setting             vs plain 20k   vs a random mover   fills own eye
//   x4                      -8.1           +59.9               2.5%
//   x16 top 3              -20.9           +66.9               3.0%
//   x64 top 3              -33.0           +62.5               4.7%
//   x1000 top 5  (old b4)  -42.2           +57.5               3.5%
//   x1000 top 14 (old b2)  -63.7           +17.9               9.8%
//   x1000 top 25 (old b1)  -66.6           -11.5              10.0%
//
// The random mover plays any legal point that is not its own eye. Old b1
// lost to it. At a temperature of x1000 the draw among the candidates is
// uniform, so the cap is the only thing keeping a bad move out of the
// pick — and in an endgame, where fewer points are legal than the cap
// allows, it keeps out nothing. That is the eye-filling: not weak play,
// but a coin toss among whatever is left, one's own eyes included.
//
// So the three here keep the network's own ranking, with the scale
// quartering at each step, and sit near the 2.5% of own-eye moves that
// plain x4 — and therefore the 20k network itself — already has. Weakness
// here is randomness, so the two trade off: about -33 is as weak as this
// gets without the blunders coming back.

struct KataLevel: Equatable {
    var rank: Int
    var temperatureScale = 1.0
    var candidates: Int?

    /// nil for a label that is not a level.
    init?(label: String) {
        if let rank = KataEncoder.inverseRank(label) {
            self.init(rank: rank)
            return
        }
        let weakest = KataEncoder.weakestRank
        switch Self.retired[label] ?? label {
        case "b3": self.init(rank: weakest, temperatureScale: 4)
        case "b2": self.init(rank: weakest, temperatureScale: 16, candidates: 3)
        case "b1": self.init(rank: weakest, temperatureScale: 64, candidates: 3)
        default: return nil
        }
    }

    /// The levels that are no longer offered, read as the nearest one that
    /// is. A game already being played names its opponent's rank, and
    /// LocalTransport takes a label it cannot read as "no computer here" —
    /// so a retired label would not weaken a game in progress, it would
    /// stop the computer moving in it at all.
    ///
    /// Nearest by what was measured, not by the number: old b6 is exactly
    /// b3, and old b5 at -32 is b1 at -33 to within the noise of 40 games.
    /// Old b4 was weaker than anything offered now, so it comes up to the
    /// weakest there is. Old b1 and b2 keep their labels and become real
    /// levels, which is a change of opponent for a game in progress — the
    /// only honest one, since what they were is the fault being fixed.
    private static let retired = ["b4": "b1", "b5": "b1", "b6": "b3"]

    init(rank: Int, temperatureScale: Double = 1, candidates: Int? = nil) {
        self.rank = rank
        self.temperatureScale = temperatureScale
        self.candidates = candidates
    }
}
