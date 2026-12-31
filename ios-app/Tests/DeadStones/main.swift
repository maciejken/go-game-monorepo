import CoreML
import Foundation

// Measures how well the main KataGo network's ownership finds dead stones,
// against boards whose correct answer is known (the online-go.com autoscore
// test boards, Apache-2.0: see scripts/katago/fetch-autoscore-boards.sh).
//
//   dead-stones-experiment BOARDS_DIR MODELS_DIR
//
// For every chain of stones on every board it compares what the network
// reads with what the board's own record says, at a range of thresholds, and
// for a few ways of presenting the position. A stone killed that was alive is
// the costly mistake: it is the one that changes who wins.

struct OGSBoard: Decodable {
    let board: [String]
    let correct_ownership: [String]
    let rules: String?
}

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    print("usage: dead-stones-experiment BOARDS_DIR MODELS_DIR")
    exit(2)
}
let boardsDirectory = URL(fileURLWithPath: arguments[1])
let modelsDirectory = URL(fileURLWithPath: arguments[2])

func modelURL(_ name: String) -> URL {
    let package = modelsDirectory.appendingPathComponent("\(name).mlpackage")
    return FileManager.default.fileExists(atPath: package.path) ? package : modelsDirectory.appendingPathComponent("\(name).mlmodelc")
}
let network = try KataCoreMLNetwork(url: modelURL("main19"), isHuman: false)

struct Position {
    let name: String
    let size: Int
    let cells: [KataColour]
    let komi: Float
    /// What the record says of each point: "B", "W", " " (neither), "*" (anything), "s" (to seal).
    let truth: [Character]
}

var positions: [Position] = []
let files = try FileManager.default.contentsOfDirectory(atPath: boardsDirectory.path).filter { $0.hasSuffix(".json") }.sorted()
for file in files {
    let data = try Data(contentsOf: boardsDirectory.appendingPathComponent(file))
    let parsed = try JSONDecoder().decode(OGSBoard.self, from: data)
    let size = parsed.board.count
    var cells = [KataColour](repeating: kEmpty, count: size * size)
    var truth = [Character](repeating: " ", count: size * size)
    for (y, row) in parsed.board.enumerated() {
        for (x, ch) in row.enumerated() {
            cells[y * size + x] = (ch == "b" || ch == "B") ? kBlack : ((ch == "w" || ch == "W") ? kWhite : kEmpty)
        }
    }
    for (y, row) in parsed.correct_ownership.enumerated() {
        for (x, ch) in row.enumerated() { truth[y * size + x] = ch }
    }
    positions.append(Position(name: String(file.dropLast(5)), size: size, cells: cells, komi: 6.5, truth: truth))
}
print("\(positions.count) boards")

enum Expectation { case alive, dead, neutral }

/// What the record says about one chain: the opinion of most of its stones that are decided.
func expectation(_ chain: DeadStones.Chain, in position: Position) -> Expectation? {
    var alive = 0, dead = 0, neutral = 0
    for p in chain.stones {
        let ch = position.truth[p]
        if ch == "*" || ch == "s" { continue }
        if ch == " " { neutral += 1 }
        else if (ch == "B") == (chain.colour == kBlack) { alive += 1 } else { dead += 1 }
    }
    let total = alive + dead + neutral
    if total == 0 { return nil }
    if dead * 2 > total { return .dead }
    if neutral * 2 > total { return .neutral }
    return .alive
}

struct Variant {
    let name: String
    let settings: DeadStones.Settings
}
let variants = [
    Variant(name: "8 symmetries, end of game, komi adjusted", settings: .init(symmetries: 8, endOfGame: true, adjustKomi: true)),
    Variant(name: "1 symmetry,  end of game, komi adjusted", settings: .init(symmetries: 1, endOfGame: true, adjustKomi: true)),
    Variant(name: "8 symmetries, mid-game,   komi adjusted", settings: .init(symmetries: 8, endOfGame: false, adjustKomi: true)),
    Variant(name: "8 symmetries, end of game, komi as set", settings: .init(symmetries: 8, endOfGame: true, adjustKomi: false)),
]
let thresholds: [Float] = [0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8]
let detail = ProcessInfo.processInfo.environment["DETAIL"].flatMap(Float.init)

for variant in variants {
    let started = Date()
    var perPosition: [(Position, [DeadStones.Chain], [Float])] = []
    for position in positions {
        let ownership = try DeadStones.ownershipWhite(
            cells: position.cells, size: position.size, komi: position.komi, using: network, settings: variant.settings
        )
        perPosition.append((position, DeadStones.chains(cells: position.cells, size: position.size, ownershipWhite: ownership), ownership))
    }
    if variant.name == variants[0].name {
        // How the three kinds of chain spread over what the network reads: where a line between them can go.
        var bins = [Expectation: [Int]]()
        for e in [Expectation.alive, .dead, .neutral] { bins[e] = [Int](repeating: 0, count: 10) }
        for (position, chains, _) in perPosition {
            for chain in chains {
                guard let e = expectation(chain, in: position) else { continue }
                let bin = min(9, max(0, Int((chain.ownership + 1) / 0.2)))
                bins[e]![bin] += 1
            }
        }
        print("\nwhat the network reads for chains the record calls alive / dead / neutral (-1 = the other side's, +1 = its own):")
        print("          " + (0..<10).map { String(format: "%+.1f..", -1 + 0.2 * Double($0)) }.joined(separator: " "))
        for (label, e) in [("alive  ", Expectation.alive), ("dead   ", .dead), ("neutral", .neutral)] {
            print("  " + label + (0..<10).map { String(format: "%5d ", bins[e]![$0]) }.joined(separator: "  "))
        }
    }
    print(String(format: "\n%@  (%.0f s)", variant.name, Date().timeIntervalSince(started)))
    print("  threshold | dead found | missed | live killed | neutral read dead / alive | boards with no mistake")
    for t in thresholds {
        var deadTotal = 0, found = 0, missed = 0, liveKilled = 0, neutralDead = 0, neutralAlive = 0, exact = 0
        for (position, chains, _) in perPosition {
            var exactHere = true
            for chain in chains {
                guard let e = expectation(chain, in: position) else { continue }
                let predictedDead = chain.ownership < -t
                let line = String(format: "    %@: %@ chain of %d at point %d reads %.2f", position.name,
                                  chain.colour == kBlack ? "black" : "white", chain.stones.count, chain.stones[0], chain.ownership)
                switch e {
                case .dead:
                    deadTotal += 1
                    if predictedDead { found += 1 } else {
                        missed += 1; exactHere = false
                        if detail == t { print(line + " (record: dead, read as alive)") }
                    }
                case .alive:
                    if predictedDead {
                        liveKilled += 1; exactHere = false
                        if detail == t { print(line + " (record: alive, read as dead)") }
                    }
                case .neutral:
                    // The record has no owner for the point: a dead stone in a dame area, or one in seki. Neither answer is a mistake.
                    if predictedDead { neutralDead += 1 } else {
                        neutralAlive += 1
                        if detail == t { print(line + " (record: neutral, read as alive)") }
                    }
                }
            }
            if exactHere { exact += 1 }
        }
        print(String(format: "  %9.1f | %4d/%-5d | %6d | %11d | %12d / %-11d | %d/%d", t, found, deadTotal, missed, liveKilled, neutralDead, neutralAlive, exact, perPosition.count))
    }
}
