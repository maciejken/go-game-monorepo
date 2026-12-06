import Foundation

// What the computer plays like, for a level the app offers: the human
// network's rank, and how loosely it draws from what the network suggests.
// Ranks 20k to 9d are the network's own. The beginner levels are the 20k
// player made less careful, in two ways (KataPlayer): a hotter temperature,
// and drawing only among the network's few favourite moves, which keeps the
// moves plausible while no longer picking the best of them.
//
// Measured on 9x9, 30 to 40 games each against the plain 20k, by
// scripts/katago/beginner-experiment.sh (mean margin; a random mover loses
// to 20k by 66): b6 -8, b5 -27, b4 -38, b3 -50, b2 -63, b1 -65, about as
// strong as a mover choosing any legal point at random.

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
        switch label {
        case "b6": self.init(rank: weakest, temperatureScale: 4)
        case "b5": self.init(rank: weakest, temperatureScale: 1000, candidates: 3)
        case "b4": self.init(rank: weakest, temperatureScale: 1000, candidates: 5)
        case "b3": self.init(rank: weakest, temperatureScale: 1000, candidates: 8)
        case "b2": self.init(rank: weakest, temperatureScale: 1000, candidates: 14)
        case "b1": self.init(rank: weakest, temperatureScale: 1000, candidates: 25)
        default: return nil
        }
    }

    init(rank: Int, temperatureScale: Double = 1, candidates: Int? = nil) {
        self.rank = rank
        self.temperatureScale = temperatureScale
        self.candidates = candidates
    }
}
