import Foundation

// The board the neural network is fed from. It is the encoder's own, not the
// app's `Board`: the network's input needs liberty counts for every chain and
// a ladder search that plays and undoes hundreds of moves, which want a flat
// array and value semantics more than the app's array of optional colours.
// The game itself is still refereed by Rules.swift and GameFlow.swift; this
// only ever replays moves those have already accepted.
//
// Points are `y * size + x` with (0, 0) at the top-left, like the app's.

typealias KataColour = UInt8
let kEmpty: KataColour = 0
let kBlack: KataColour = 1
let kWhite: KataColour = 2

@inline(__always) func kOpponent(_ colour: KataColour) -> KataColour { colour == kBlack ? kWhite : kBlack }

struct KataChain {
    var stones: [Int]
    var liberties: [Int]
}

struct KataBoard {
    let size: Int
    var cells: [KataColour]
    // The point the next player may not play at once (simple ko), -1 if none.
    // This is the network's ko plane; the app's situational superko is
    // enforced separately, by the referee, on whatever move is chosen.
    var ko: Int = -1

    init(size: Int) {
        self.size = size
        cells = [KataColour](repeating: kEmpty, count: size * size)
    }

    func neighbours(_ p: Int) -> [Int] {
        let x = p % size, y = p / size
        var out: [Int] = []
        out.reserveCapacity(4)
        if y > 0 { out.append(p - size) }
        if x > 0 { out.append(p - 1) }
        if x < size - 1 { out.append(p + 1) }
        if y < size - 1 { out.append(p + size) }
        return out
    }

    func chain(at start: Int) -> KataChain {
        let colour = cells[start]
        var seen = Set<Int>([start])
        var stack = [start]
        var stones: [Int] = []
        var liberties = Set<Int>()
        while let p = stack.popLast() {
            stones.append(p)
            for n in neighbours(p) {
                if cells[n] == kEmpty {
                    liberties.insert(n)
                } else if cells[n] == colour, !seen.contains(n) {
                    seen.insert(n)
                    stack.append(n)
                }
            }
        }
        return KataChain(stones: stones, liberties: Array(liberties))
    }

    /// Plays a move without checking ko or suicide (use `isLegal` first).
    /// Returns false if it turned out to be suicide, in which case the stones
    /// are removed again.
    @discardableResult
    mutating func play(_ colour: KataColour, _ p: Int) -> Bool {
        cells[p] = colour
        var captured = Set<Int>()
        for n in neighbours(p) where cells[n] == kOpponent(colour) && !captured.contains(n) {
            let c = chain(at: n)
            if c.liberties.isEmpty { captured.formUnion(c.stones) }
        }
        for s in captured { cells[s] = kEmpty }
        let mine = chain(at: p)
        if mine.liberties.isEmpty {
            for s in mine.stones { cells[s] = kEmpty }
            ko = -1
            return false
        }
        ko = (captured.count == 1 && mine.stones.count == 1 && mine.liberties.count == 1) ? captured.first! : -1
        return true
    }

    /// Legal under simple ko and no suicide, which is how the network itself
    /// masks its policy.
    func isLegal(_ colour: KataColour, _ p: Int) -> Bool {
        if cells[p] != kEmpty || p == ko { return false }
        // An empty neighbour is a liberty, so the move can't be suicide.
        for n in neighbours(p) where cells[n] == kEmpty { return true }
        var copy = self
        return copy.play(colour, p)
    }
}
