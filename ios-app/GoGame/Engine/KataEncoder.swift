import Foundation

// KataGo's network input for one position: a port of NNInputs::fillRowV7 and
// SGFMetadata::fillMetadataRow from KataGo's cpp/neuralnet (MIT-style licence,
// see scripts/katago/README.md), for the Japanese rules the app scores by
// (territory, simple ko, tax on seki) before any encore phase.
//
// This is checked against KataGo itself, not against a reading of its source:
// shared/fixtures/katago-reference.json holds positions with the outputs
// KataGo's own binary gives, and scripts/check-katago-engine.sh pushes the
// encoder and the real network through them. Two things in here were only
// found that way, because they are easy to get slightly wrong and the network
// does not complain: the ladder planes, and the per-move adjustment of the
// komi. Both are marked where they are.

struct KataMove {
    var colour: KataColour
    var point: Int?  // nil is a pass
}

struct KataInput {
    var spatial: [Float]  // 22 planes of size x size
    var global: [Float]   // 19
    var meta: [Float]     // 192; only the human network takes it
}

// What the encoder knows about the position it described, so the caller
// doesn't have to replay the game a second time.
struct KataEncoding {
    var input: KataInput
    var board: KataBoard
    var next: StoneColor
    // Moves and passes played so far; the temperature schedule counts these.
    var movesPlayed: Int
}

enum KataEncoder {
    /// The human network's levels, as KataGo numbers them: 9d = 1 ... 1d = 9,
    /// 1k = 10 ... 20k = 29.
    static let weakestRank = 29
    static let strongestRank = 1

    /// "5k" is 14, "1d" is 9: the app's labels in KataGo's numbering. nil for
    /// anything outside 20k...9d.
    static func inverseRank(_ label: String) -> Int? {
        guard let unit = label.last, let n = Int(label.dropLast()) else { return nil }
        switch unit {
        case "k" where (1...20).contains(n): return 9 + n
        case "d" where (1...9).contains(n): return 10 - n
        default: return nil
        }
    }

    static func encode(events: [GameEvent], configuration: GameConfiguration, rank: Int) -> KataEncoding {
        var board = KataBoard(size: configuration.size)
        var snapshots = [board]  // the board after each move or pass, the starting one first
        var history: [KataMove] = []
        var next: KataColour = kBlack
        // Under territory scoring KataGo charges a point for every stone played
        // (the stones themselves are not counted at the end): white's komi
        // goes up one for each black move and down one for each white one,
        // passes excepted. Handicap stones are black moves.
        var whiteBonus: Float = 0

        for event in events {
            switch event {
            case let .handicap(points):
                for p in points { board.cells[p.y * board.size + p.x] = kBlack }
                whiteBonus += Float(points.count)
                snapshots = [board]
                next = kWhite
            case let .move(colour, point):
                let c: KataColour = colour == .black ? kBlack : kWhite
                whiteBonus += c == kBlack ? 1 : -1
                board.play(c, point.y * board.size + point.x)
                history.append(KataMove(colour: c, point: point.y * board.size + point.x))
                snapshots.append(board)
                next = kOpponent(c)
            case let .pass(colour):
                let c: KataColour = colour == .black ? kBlack : kWhite
                board.ko = -1
                history.append(KataMove(colour: c, point: nil))
                snapshots.append(board)
                next = kOpponent(c)
            case .resign:
                break
            }
        }

        let before = Array(snapshots.dropLast().reversed().prefix(2))
        let input = encode(
            board: board, previous: before, history: history, next: next,
            komi: Float(configuration.komi) + whiteBonus, rank: rank
        )
        return KataEncoding(
            input: input, board: board, next: next == kBlack ? .black : .white, movesPlayed: history.count
        )
    }

    /// `previous` holds the board states before the last move and the one
    /// before that (most recent first), as far as they exist. `komi` is white's
    /// komi as KataGo sees it, including the per-move adjustment above.
    static func encode(
        board: KataBoard, previous: [KataBoard], history: [KataMove], next: KataColour, komi: Float, rank: Int
    ) -> KataInput {
        let size = board.size
        let area = size * size
        var spatial = [Float](repeating: 0, count: 22 * area)
        var global = [Float](repeating: 0, count: 19)
        let pla = next, opp = kOpponent(next)

        func set(_ plane: Int, _ p: Int) { spatial[plane * area + p] = 1 }

        // Liberties of every chain, computed once.
        var libs = [Int](repeating: 0, count: area)
        var done = [Bool](repeating: false, count: area)
        for p in 0..<area where board.cells[p] != kEmpty && !done[p] {
            let c = board.chain(at: p)
            for s in c.stones { libs[s] = c.liberties.count; done[s] = true }
        }

        for p in 0..<area {
            set(0, p)  // on the board
            let s = board.cells[p]
            if s == pla { set(1, p) } else if s == opp { set(2, p) }
            if s != kEmpty {
                if libs[p] == 1 { set(3, p) } else if libs[p] == 2 { set(4, p) } else if libs[p] == 3 { set(5, p) }
            }
        }
        if board.ko >= 0 { set(6, board.ko) }

        // The last five moves, as long as they alternate starting with the
        // opponent's; a pass is a flag among the global inputs, not a plane.
        let n = history.count
        let historyPlanes = [9, 10, 11, 12, 13]
        var included = 0
        for i in 0..<min(5, n) {
            let m = history[n - 1 - i]
            guard m.colour == (i % 2 == 0 ? opp : pla) else { break }
            included = i + 1
            if let p = m.point { set(historyPlanes[i], p) } else { global[i] = 1 }
        }

        // Ladders: plane 14 on this board, 15 and 16 on the two boards
        // before, 17 for the moves that make a ladder work. Without these the
        // network was visibly off in 19x19 middle games.
        for g in KataLadders.find(board) {
            for s in g.stones { set(14, s) }
            if g.colour == opp && g.libs > 1 { for m in g.workingMoves { set(17, m) } }
        }
        let prev1 = included < 1 || previous.isEmpty ? board : previous[0]
        let prev2 = included < 2 || previous.count < 2 ? prev1 : previous[1]
        for g in KataLadders.find(prev1) { for s in g.stones { set(15, s) } }
        for g in KataLadders.find(prev2) { for s in g.stones { set(16, s) } }

        // The komi from the mover's side, clamped the way KataGo clamps it.
        let limit = Float(area) + 20
        let whiteKomi = min(max(komi, -limit), limit)
        global[5] = (next == kWhite ? whiteKomi : -whiteKomi) / 20
        global[9] = 1  // territory scoring
        global[10] = 1  // tax on seki
        if let last = history.last, last.point == nil, last.colour == opp { global[14] = 1 }  // a pass would end it

        return KataInput(spatial: spatial, global: global, meta: metadata(rank: rank, area: area))
    }

    /// The human network's "who is playing" row for a `rank_Nk` profile, both
    /// seats the same level: a human playing byo-yomi on KGS in 2020, as
    /// KataGo's own profiles describe it.
    static func metadata(rank: Int, area: Int) -> [Float] {
        var m = [Float](repeating: 0, count: 192)
        m[0] = 1; m[1] = 1  // both human
        for i in 0..<min(rank, 34) { m[6 + i] = 1; m[6 + 34 + i] = 1 }
        m[74] = 0.5  // rated: unknown
        m[79] = 1  // byo-yomi
        let mainTime = 1200.0, period = 30.0
        m[82] = Float(0.4 * (log(mainTime + 60) - 6.5))
        m[83] = Float(0.3 * (log(period + 1) - 3))
        m[84] = Float(0.5 * (log(5 + 2.0) - 1.5))
        m[85] = Float(0.25 * (log(0 + 2.0) - 1.5))
        m[86] = Float(0.5 * log(Double(area) / 361))
        let days = 18322.0  // 2020-03-01, in days since 1970
        var p = 7.0
        let factor = pow(80000.0, 1.0 / 31)
        for i in 0..<32 {
            let revolutions = days / p
            m[87 + i * 2] = Float(cos(revolutions * 2 * .pi))
            m[87 + i * 2 + 1] = Float(sin(revolutions * 2 * .pi))
            p *= factor
        }
        m[151 + 2] = 1  // source: KGS
        return m
    }
}
