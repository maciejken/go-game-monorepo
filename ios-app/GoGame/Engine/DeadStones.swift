import Foundation

// Which stones on a finished board the main KataGo network thinks are dead.
//
// The network predicts, for every point, who will own it when the game is
// played out. A chain whose own stones are mostly on points the other side
// is predicted to own is, to the network, already lost. This reads that off
// one position at a time; it makes and suggests no moves. It is only ever a
// suggestion for the person to take or change.
//
// The network is asked twice for each of the board's symmetries, once with
// each colour to play, and the answers averaged: a finished board has no
// side to move, and one reading of a single orientation is noisier than it
// needs to be.
enum DeadStones {
    struct Settings {
        // 1 to 8: how many of the board's rotations and reflections are averaged.
        var symmetries = 8
        // Whether the position is presented as one after two passes in a row,
        // which is what the end of a game is, rather than as a board in the
        // middle of play.
        var endOfGame = true
        // KataGo scores territory by charging a point for each stone played; with
        // no record of the moves, the stones on the board stand in for them.
        var adjustKomi = true
    }

    /// One chain on the board and what the network thinks of it.
    struct Chain {
        let colour: KataColour
        let stones: [Int]
        /// The average of the network's ownership at the chain's own stones, from the
        /// chain's own side: +1 is the side's own, -1 is the other's. Negative is dead.
        let ownership: Float
        /// The same at the stone that looks the most alive.
        let best: Float
    }

    // Where the lines are drawn, from what the network read on the boards it was
    // measured on (scripts/katago/dead-stones-experiment.sh): below this a chain
    // is dead (no live chain was killed at it), and up to the second figure the
    // network is not sure either way, which is where nearly all its mistakes were.
    static let deadBelow: Float = -0.6
    static let uncertainBelow: Float = 0.4

    /// Which points the network would mark dead, and which stones it is unsure of.
    struct Suggestion {
        var dead: [Int] = []
        var uncertain: [Int] = []
    }

    static func suggestion(from chains: [Chain]) -> Suggestion {
        var result = Suggestion()
        for chain in chains {
            if chain.ownership < deadBelow {
                result.dead += chain.stones
            } else if chain.ownership < uncertainBelow {
                result.uncertain += chain.stones
            }
        }
        return result
    }

    /// Where the board's eight symmetries send a point.
    static func transform(_ k: Int, _ p: Int, size n: Int) -> Int {
        let x = p % n, y = p / n
        let (a, b): (Int, Int)
        switch k {
        case 0: (a, b) = (x, y)
        case 1: (a, b) = (n - 1 - x, y)
        case 2: (a, b) = (x, n - 1 - y)
        case 3: (a, b) = (n - 1 - x, n - 1 - y)
        case 4: (a, b) = (y, x)
        case 5: (a, b) = (n - 1 - y, x)
        case 6: (a, b) = (y, n - 1 - x)
        default: (a, b) = (n - 1 - y, n - 1 - x)
        }
        return b * n + a
    }

    /// The network's ownership of every point, from White's side (+1 is White's).
    static func ownershipWhite(
        cells: [KataColour], size n: Int, komi: Float, using network: KataEvaluating, settings: Settings = Settings()
    ) throws -> [Float] {
        let black = cells.filter { $0 == kBlack }.count
        let white = cells.filter { $0 == kWhite }.count
        let komiSeen = komi + (settings.adjustKomi ? Float(black - white) : 0)
        var sum = [Float](repeating: 0, count: n * n)
        var readings: Float = 0
        for k in 0..<max(1, min(8, settings.symmetries)) {
            var board = KataBoard(size: n)
            for p in 0..<(n * n) { board.cells[transform(k, p, size: n)] = cells[p] }
            for next in [kBlack, kWhite] {
                // Presented as the end of a game: the side that did not move last has passed, and so has the last.
                let history = settings.endOfGame
                    ? [KataMove(colour: next, point: nil), KataMove(colour: kOpponent(next), point: nil)]
                    : []
                let input = KataEncoder.encode(
                    board: board, previous: [], history: history, next: next, komi: komiSeen, rank: 14
                )
                let output = try network.evaluate(input, board: board, next: next)
                for p in 0..<(n * n) {
                    let mine = output.ownership[transform(k, p, size: n)]
                    sum[p] += next == kWhite ? mine : -mine
                }
                readings += 1
            }
        }
        return sum.map { $0 / readings }
    }

    /// The chains of stones on the board with the network's opinion of each.
    static func chains(cells: [KataColour], size n: Int, ownershipWhite: [Float]) -> [Chain] {
        var board = KataBoard(size: n)
        board.cells = cells
        var seen = Set<Int>()
        var chains: [Chain] = []
        for p in 0..<(n * n) where cells[p] != kEmpty && !seen.contains(p) {
            let chain = board.chain(at: p)
            chain.stones.forEach { seen.insert($0) }
            let sign: Float = cells[p] == kWhite ? 1 : -1
            let own = chain.stones.map { sign * ownershipWhite[$0] }
            chains.append(Chain(
                colour: cells[p], stones: chain.stones.sorted(),
                ownership: own.reduce(0, +) / Float(own.count), best: own.max() ?? 0
            ))
        }
        return chains
    }
}
