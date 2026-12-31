// Ladder detection for the network's planes 14-17: a port of KataGo's
// Board::searchIsLadderCaptured and its helpers (cpp/game/board.cpp) and of
// iterLadders (cpp/neuralnet/nninputs.cpp), written as a recursion over
// value-type boards instead of KataGo's explicit stack and undo records.

extension KataBoard {
    func libertyCount(_ p: Int) -> Int { chain(at: p).liberties.count }

    func immediateLiberties(_ p: Int) -> Int { neighbours(p).filter { cells[$0] == kEmpty }.count }

    func isAdjacent(_ a: Int, _ b: Int) -> Bool { neighbours(a).contains(b) }

    /// Points where the owner of the chain at `loc` captures an adjacent enemy chain that is in atari.
    func libertyGainingCaptures(of loc: Int) -> [Int] {
        let me = chain(at: loc)
        let enemy = kOpponent(cells[loc])
        var heads = Set<Int>()
        var out: [Int] = []
        for s in me.stones {
            for n in neighbours(s) where cells[n] == enemy && !heads.contains(n) {
                let c = chain(at: n)
                if c.liberties.count == 1 {
                    heads.formUnion(c.stones)
                    for l in c.liberties where !out.contains(l) { out.append(l) }
                }
            }
        }
        return out
    }

    func hasLibertyGainingCaptures(_ loc: Int) -> Bool {
        let enemy = kOpponent(cells[loc])
        for s in chain(at: loc).stones {
            for n in neighbours(s) where cells[n] == enemy && libertyCount(n) == 1 { return true }
        }
        return false
    }

    func boundLibertiesAfterPlay(_ p: Int, _ colour: KataColour) -> (lower: Int, upper: Int) {
        let enemy = kOpponent(colour)
        var immediate = 0, caps = 0, potentialFromCaps = 0, connection = 0, maxConnection = 0
        for n in neighbours(p) {
            if cells[n] == kEmpty { immediate += 1 }
            else if cells[n] == enemy {
                let c = chain(at: n)
                if c.liberties.count == 1 { caps += 1; potentialFromCaps += c.stones.count }
            } else {
                let libs = chain(at: n).liberties.count
                connection += libs - 1
                maxConnection = max(maxConnection, libs - 1)
            }
        }
        return (caps + max(maxConnection, immediate), immediate + potentialFromCaps + connection)
    }

    func wouldBeKoCapture(_ p: Int, _ colour: KataColour) -> Bool {
        guard cells[p] == kEmpty else { return false }
        let enemy = kOpponent(colour)
        var capturable = -1
        for n in neighbours(p) {
            if cells[n] != enemy { return false }
            if libertyCount(n) == 1 {
                if capturable != -1 { return false }
                capturable = n
            }
        }
        return capturable != -1 && chain(at: capturable).stones.count == 1
    }

    func libertiesAfterPlay(_ p: Int, _ colour: KataColour, max cap: Int) -> Int {
        var b = self
        b.cells[p] = colour
        b.play(colour, p)
        guard b.cells[p] == colour else { return 0 }
        return min(cap, b.chain(at: p).liberties.count)
    }

    func heuristicConnectionLibertiesX2(_ p: Int, _ colour: KataColour) -> Int {
        var total = 0
        for n in neighbours(p) where cells[n] == colour {
            let libs = libertyCount(n)
            if libs > 1 { total += libs * 2 - 3 }
        }
        return total
    }
}

final class KataLadderSearcher {
    private var nodes = 0
    private var aborted = false
    private let budget = 25000
    private let stackLimit: Int

    init(size: Int) { stackLimit = size * size * 3 / 2 + 1 }

    /// True if the chain at `loc` is captured by a ladder (the attacker needs the chain to start with 1 liberty
    /// when `defenderFirst`, otherwise 2).
    func captured(_ board: KataBoard, loc: Int, defenderFirst: Bool) -> Bool {
        let colour = board.cells[loc]
        guard colour != kEmpty else { return false }
        let libs = board.libertyCount(loc)
        if libs > 2 || (defenderFirst && libs > 1) { return false }
        var b = board
        if defenderFirst { b.ko = -1 }  // assume every ko works for the defender at the root
        nodes = 0
        aborted = false
        let r = search(b, loc, colour, defenderFirst, 0)
        return aborted ? false : r
    }

    /// For a chain with 2 liberties: does the attacker capture it by playing first? Returns the working moves.
    func capturedAttackerFirst(_ board: KataBoard, loc: Int) -> (Bool, [Int]) {
        let colour = board.cells[loc]
        let chain = board.chain(at: loc)
        guard colour != kEmpty, chain.liberties.count == 2 else { return (false, []) }
        let attacker = kOpponent(colour)
        var working: [Int] = []
        for m in chain.liberties where board.isLegal(attacker, m) {
            var b = board
            b.play(attacker, m)
            if captured(b, loc: loc, defenderFirst: true) { working.append(m) }
        }
        return (!working.isEmpty, working)
    }

    private func search(_ b: KataBoard, _ loc: Int, _ pla: KataColour, _ defenderFirst: Bool, _ depth: Int) -> Bool {
        if depth >= stackLimit - 1 { return true }
        if nodes >= budget { aborted = true; return false }
        if b.cells[loc] != pla { return true }  // the group is gone
        let opp = kOpponent(pla)
        let isDefender = (defenderFirst && depth % 2 == 0) || (!defenderFirst && depth % 2 == 1)
        let target = b.chain(at: loc)
        let libs = target.liberties.count

        if !isDefender && libs <= 1 { return true }
        if !isDefender && libs >= 3 { return false }
        if isDefender && libs >= 2 { return false }
        if isDefender && b.ko != -1 { return false }  // do not call ladders that depend on a ko

        var moves: [Int]
        if isDefender {
            moves = b.libertyGainingCaptures(of: loc)
            for l in target.liberties where !moves.contains(l) { moves.append(l) }
            let bound = b.boundLibertiesAfterPlay(target.liberties[0], pla)
            if bound.lower >= 3 { return false }
            if moves.count == 1 && bound.upper <= 1 { return true }
        } else {
            moves = target.liberties
            guard moves.count == 2 else { return false }
            let libs0 = b.immediateLiberties(moves[0]), libs1 = b.immediateLiberties(moves[1])
            if libs0 == 0 && libs1 == 0 && b.wouldBeKoCapture(moves[0], opp) && b.wouldBeKoCapture(moves[1], opp) {
                if b.libertiesAfterPlay(moves[0], pla, max: 3) <= 2 && b.libertiesAfterPlay(moves[1], pla, max: 3) <= 2 {
                    if !b.hasLibertyGainingCaptures(loc) { return true }
                }
            }
            if !b.isAdjacent(moves[0], moves[1]) {
                if libs0 >= 3 && libs1 >= 3 { return false }
                else if libs0 >= 3 { moves = [moves[0]] }
                else if libs1 >= 3 { moves = [moves[1]] }
            }
            if moves.count > 1 {
                let h0 = libs0 * 2 + b.heuristicConnectionLibertiesX2(moves[0], pla)
                let h1 = libs1 * 2 + b.heuristicConnectionLibertiesX2(moves[1], pla)
                if h1 > h0 { moves.swapAt(0, 1) }
            }
        }

        let mover = isDefender ? pla : opp
        for m in moves {
            guard b.isLegal(mover, m) else { continue }  // an illegal move simply fails
            var nb = b
            nb.play(mover, m)
            nodes += 1
            let r = search(nb, loc, pla, defenderFirst, depth + 1)
            if aborted { return false }
            if isDefender && !r { return false }
            if !isDefender && r { return true }
        }
        return isDefender
    }
}

struct KataLadderGroup {
    var stones: [Int]
    var colour: KataColour
    var libs: Int
    var workingMoves: [Int]
}

enum KataLadders {
    /// Every chain with 1 or 2 liberties that is caught in a ladder (or can be put into one).
    static func find(_ board: KataBoard) -> [KataLadderGroup] {
        let searcher = KataLadderSearcher(size: board.size)
        var seen = Set<Int>()
        var out: [KataLadderGroup] = []
        for p in 0..<(board.size * board.size) where board.cells[p] != kEmpty && !seen.contains(p) {
            let c = board.chain(at: p)
            seen.formUnion(c.stones)
            let libs = c.liberties.count
            guard libs == 1 || libs == 2 else { continue }
            if libs == 1 {
                if searcher.captured(board, loc: p, defenderFirst: true) {
                    out.append(KataLadderGroup(stones: c.stones, colour: board.cells[p], libs: 1, workingMoves: []))
                }
            } else {
                let (ok, working) = searcher.capturedAttackerFirst(board, loc: p)
                if ok { out.append(KataLadderGroup(stones: c.stones, colour: board.cells[p], libs: 2, workingMoves: working)) }
            }
        }
        return out
    }
}
