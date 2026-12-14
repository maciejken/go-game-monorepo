import CoreML
import Foundation

// How weak can the on-device KataGo be made by loosening its temperature?
// The human network stops at 20k, so below that the only knob is how loosely
// it draws from its own policy (KataPlayer.temperatureScale). This plays a
// loosened 20k against the plain 20k, against a mover that picks any legal
// point that is not its own eye, and with handicap stones, and reports how
// often and by how much it loses, to place each setting on a scale.
//
//   beginner-experiment MODELS_DIR SIZE GAMES SCALES [HANDICAPS]
//
//   SCALES      e.g. 1,4,16: the temperature multipliers to try
//   HANDICAPS   e.g. 2,3,4: stones for the loosened player as Black against
//               the plain 20k as White (komi 0.5), as well as the even games
//
// Games are scored the way the app scores them: two passes, then the main
// network's suggestion of dead stones, then the rules' count.

let arguments = CommandLine.arguments
guard arguments.count >= 5, let size = Int(arguments[2]), let games = Int(arguments[3]) else {
    print("usage: beginner-experiment MODELS_DIR SIZE GAMES SCALES [HANDICAPS]")
    exit(2)
}
let modelsDirectory = URL(fileURLWithPath: arguments[1])
// "16" is a temperature ×16; "100/3" is ×100 among the three favourite moves.
let settings: [(scale: Double, candidates: Int?)] = arguments[4].split(separator: ",").compactMap { spec in
    let parts = spec.split(separator: "/")
    guard let scale = parts.first.flatMap({ Double($0) }) else { return nil }
    return (scale, parts.count > 1 ? Int(parts[1]) : nil)
}
let handicaps = arguments.count > 5 ? arguments[5].split(separator: ",").compactMap { Int($0) } : []

func modelURL(_ name: String) -> URL {
    let package = modelsDirectory.appendingPathComponent("\(name).mlpackage")
    return FileManager.default.fileExists(atPath: package.path) ? package : modelsDirectory.appendingPathComponent("\(name).mlmodelc")
}
let human = try KataCoreMLNetwork(url: modelURL("human19"), isHuman: true)
let main = try KataCoreMLNetwork(url: modelURL("main19"), isHuman: false)
let weakest = 29  // 20k

struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// Somebody who has learned the rules and nothing else: any legal point that
// is not filling its own eye, a pass when there is none.
enum Mover {
    case kata(KataPlayer)
    case random
}

func isOwnEye(_ board: [[StoneColor?]], _ x: Int, _ y: Int, _ colour: StoneColor) -> Bool {
    for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
        let nx = x + dx, ny = y + dy
        if nx < 0 || ny < 0 || nx >= board.count || ny >= board.count { continue }
        if board[ny][nx] != colour { return false }
    }
    return true
}

struct Outcome {
    let blackWins: Bool
    let margin: Double  // the winner's, in points
    let moves: Int
    let events: [GameEvent]
}

/// How a mover's stones look: the share of its moves on the first line, that
/// leave their own chain in atari, or fill one of its own eyes.
struct Habits {
    var moves = 0, edge = 0, selfAtari = 0, eyeFills = 0
}

func liberties(_ board: [[StoneColor?]], _ x: Int, _ y: Int) -> Int {
    guard let colour = board[y][x] else { return 0 }
    var seen = Set<Int>([y * board.count + x]), stack = [(x, y)], free = Set<Int>()
    while let (cx, cy) = stack.popLast() {
        for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
            let nx = cx + dx, ny = cy + dy
            if nx < 0 || ny < 0 || nx >= board.count || ny >= board.count { continue }
            if board[ny][nx] == nil { free.insert(ny * board.count + nx) }
            else if board[ny][nx] == colour, seen.insert(ny * board.count + nx).inserted { stack.append((nx, ny)) }
        }
    }
    return free.count
}

func habits(of events: [GameEvent], configuration: GameConfiguration, mover colour: StoneColor) -> Habits {
    var result = Habits()
    var played: [GameEvent] = []
    var before = GameFlow.replay(played, configuration: configuration)
    for event in events {
        played.append(event)
        let after = GameFlow.replay(played, configuration: configuration)
        if case let .move(c, p) = event, c == colour {
            result.moves += 1
            if p.x == 0 || p.y == 0 || p.x == size - 1 || p.y == size - 1 { result.edge += 1 }
            if isOwnEye(before.board, p.x, p.y, colour) { result.eyeFills += 1 }
            if liberties(after.board, p.x, p.y) == 1 { result.selfAtari += 1 }
        }
        before = after
    }
    return result
}

func play(black: Mover, white: Mover, handicap: Int, komi: Double, seed: UInt64) throws -> Outcome {
    let configuration = GameConfiguration(size: size, handicap: handicap, komi: komi)
    var events = GameFlow.openingEvents(configuration: configuration)
    var state = GameFlow.replay(events, configuration: configuration)
    var generator = SplitMix64(state: seed)
    while state.status == .inProgress && events.count < size * size * 3 {
        let colour = state.currentColor
        switch colour == .black ? black : white {
        case let .kata(player):
            // A loop with no run loop in it never lets go of what Core ML hands
            // back per call; without this the GPU runs out of buffers.
            let choice = try autoreleasepool {
                try player.choose(
                    events: events, configuration: configuration,
                    isLegal: { (try? GameFlow.move($0, as: colour, in: state, configuration: configuration)) != nil },
                    using: &generator
                )
            }
            switch choice {
            case let .move(point):
                events.append((try? GameFlow.move(point, as: colour, in: state, configuration: configuration)) ?? .pass(color: colour))
            case .pass:
                events.append(.pass(color: colour))
            }
        case .random:
            var options: [Point] = []
            for y in 0..<size {
                for x in 0..<size where state.board[y][x] == nil && !isOwnEye(state.board, x, y, colour) {
                    if (try? GameFlow.move(Point(x: x, y: y), as: colour, in: state, configuration: configuration)) != nil {
                        options.append(Point(x: x, y: y))
                    }
                }
            }
            if let point = options.randomElement(using: &generator) {
                events.append((try? GameFlow.move(point, as: colour, in: state, configuration: configuration)) ?? .pass(color: colour))
            } else {
                events.append(.pass(color: colour))
            }
        }
        state = GameFlow.replay(events, configuration: configuration)
    }
    let cells: [KataColour] = state.board.flatMap { $0.map { $0 == .black ? kBlack : ($0 == .white ? kWhite : kEmpty) } }
    // In a pool for the same reason the move above is: Core ML holds on to
    // what it returns until one drains. This one call is per game rather
    // than per move, which is why it was missed — and why it took a couple
    // of hundred games to exhaust the buffers and abort the run.
    let suggestion = try autoreleasepool {
        let ownership = try DeadStones.ownershipWhite(cells: cells, size: size, komi: Float(komi), using: main)
        return DeadStones.suggestion(from: DeadStones.chains(cells: cells, size: size, ownershipWhite: ownership))
    }
    let (effective, captures) = applyDeadStones(state.board, state.captures, suggestion.dead.map { Point(x: $0 % size, y: $0 / size) })
    let score = scoreBoard(effective, captures, komi: komi)
    return Outcome(blackWins: score.winner == .black, margin: score.margin, moves: events.count, events: events)
}

func kata(_ scale: Double, _ candidates: Int? = nil) -> Mover {
    .kata(KataPlayer(human: human, main: main, rank: weakest, temperatureScale: scale, candidates: candidates))
}

/// `games` games of `subject` against `opponent`, the subject on each colour in turn.
func match(_ label: String, subject: Mover, opponent: Mover, handicap: Int = 0, subjectBlackOnly: Bool = false) throws {
    let komi = handicap > 0 ? 0.5 : 6.5
    var wins = 0, total = 0.0, moves = 0, n = 0
    var mine = Habits()
    let started = Date()
    for g in 0..<games {
        let subjectIsBlack = subjectBlackOnly || g % 2 == 0
        let outcome = try play(
            black: subjectIsBlack ? subject : opponent, white: subjectIsBlack ? opponent : subject,
            handicap: handicap, komi: komi, seed: UInt64(1000 + g)
        )
        let subjectWon = outcome.blackWins == subjectIsBlack
        wins += subjectWon ? 1 : 0
        total += subjectWon ? outcome.margin : -outcome.margin
        moves += outcome.moves
        n += 1
        let h = habits(of: outcome.events, configuration: GameConfiguration(size: size, handicap: handicap, komi: komi), mover: subjectIsBlack ? .black : .white)
        mine.moves += h.moves; mine.edge += h.edge; mine.selfAtari += h.selfAtari; mine.eyeFills += h.eyeFills
    }
    let per = { (x: Int) in 100 * Double(x) / Double(max(mine.moves, 1)) }
    print(String(format: "%dx%d %@: wins %d/%d (%.0f%%), mean margin %+.1f, %d moves a game | its moves: %.0f%% on the edge, %.0f%% self-atari, %.1f%% fill own eye | %.0f s",
                 size, size, label, wins, n, 100 * Double(wins) / Double(n), total / Double(n), moves / n,
                 per(mine.edge), per(mine.selfAtari), per(mine.eyeFills), Date().timeIntervalSince(started)))
    fflush(stdout)
}

for (scale, candidates) in settings {
    let name = scale == 1 && candidates == nil ? "plain 20k" : "20k x\(Int(scale))" + (candidates.map { " top \($0)" } ?? "")
    try match("\(name) vs plain 20k", subject: kata(scale, candidates), opponent: kata(1))
    try match("\(name) vs random", subject: kata(scale, candidates), opponent: .random)
    for h in handicaps {
        try match("\(name) as Black with \(h) stones vs plain 20k", subject: kata(scale, candidates), opponent: kata(1), handicap: h, subjectBlackOnly: true)
    }
}
