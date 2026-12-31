import CoreML
import Foundation

// The on-device half of the review experiment (scripts/katago/review-experiment.py):
// what the phone's networks say about every move of "mine" in a set of games,
// through KataReview, one JSON line per move for the script to set beside
// KataGo searching.
//
//   review-raw GAMES.json MODELS_DIR OUT.jsonl FIRST LAST
//
// Only games FIRST..<LAST, so the script can run a few per process: Core ML
// gives its GPU buffers back only when the process ends.

struct GameRecord: Decodable {
    struct Move: Decodable {
        let c: String
        let x: Int?
        let y: Int?
    }
    let id: String
    let size: Int
    let komi: Double
    let handicap: Int
    let moves: [Move]
    /// "black", "white" or "both": whose moves are assessed.
    let mine: String
}

let arguments = CommandLine.arguments
guard arguments.count == 6, let first = Int(arguments[4]), let last = Int(arguments[5]) else {
    print("usage: review-raw GAMES.json MODELS_DIR OUT.jsonl FIRST LAST")
    exit(2)
}
let games = try JSONDecoder().decode([GameRecord].self, from: Data(contentsOf: URL(fileURLWithPath: arguments[1])))
let modelsDirectory = URL(fileURLWithPath: arguments[2])
func modelURL(_ name: String) -> URL {
    let package = modelsDirectory.appendingPathComponent("\(name).mlpackage")
    return FileManager.default.fileExists(atPath: package.path) ? package : modelsDirectory.appendingPathComponent("\(name).mlmodelc")
}
let human = try KataCoreMLNetwork(url: modelURL("human19"), isHuman: true)
let main = try KataCoreMLNetwork(url: modelURL("main19"), isHuman: false)

FileManager.default.createFile(atPath: arguments[3], contents: nil)
let out = try FileHandle(forWritingTo: URL(fileURLWithPath: arguments[3]))

func json(_ choice: KataChoice) -> [String: Any] {
    switch choice {
    case let .move(p): return ["x": p.x, "y": p.y]
    case .pass: return ["pass": true]
    }
}

for game in games[min(first, games.count)..<min(last, games.count)] {
    let configuration = GameConfiguration(size: game.size, handicap: game.handicap, komi: game.komi)
    let opening = GameFlow.openingEvents(configuration: configuration)
    let events = opening + game.moves.map { m -> GameEvent in
        let colour: StoneColor = m.c == "black" ? .black : .white
        if let x = m.x, let y = m.y { return .move(color: colour, point: Point(x: x, y: y)) }
        return .pass(color: colour)
    }
    let started = Date()
    var assessed = 0
    for (turn, move) in game.moves.enumerated() where game.mine == "both" || move.c == game.mine {
        // A loop with no run loop in it never lets go of what Core ML hands
        // back per call; the pool does.
        let assessment = try autoreleasepool {
            try KataReview.assess(
                events: events, at: opening.count + turn, configuration: configuration, main: main, human: human
            )
        }
        guard let assessment else { continue }
        var playedChoice: [String: Float] = [:]
        for (rank, p) in assessment.humanChoice { playedChoice[String(rank)] = p }

        // How likely a player of every rank, 20k up to 9d, was to pick each
        // of the options — not just the one played. One evaluation per rank
        // answers for all of them at once, since it returns the whole policy.
        // This is what says whether a suggestion is within reach of a player
        // a little stronger than the person reviewing.
        let size = game.size
        let before = Array(events[..<(opening.count + turn)])
        var byRank: [String: [Float]] = [:]
        try autoreleasepool {
            let encoding = KataEncoder.encode(events: before, configuration: configuration, rank: KataEncoder.weakestRank)
            for rank in KataEncoder.strongestRank...KataEncoder.weakestRank {
                var input = encoding.input
                input.meta = KataEncoder.metadata(rank: rank, area: size * size)
                let mover: KataColour = move.c == "black" ? kBlack : kWhite
                let output = try human.evaluate(input, board: encoding.board, next: mover)
                byRank[String(rank)] = assessment.options.map { option in
                    switch option.choice {
                    case let .move(p): return output.policy[p.y * size + p.x]
                    case .pass: return output.pass
                    }
                }
            }
        }
        let row: [String: Any] = [
            "game": game.id,
            "turn": turn,
            "c": move.c,
            "played": json(assessment.played),
            "leadBefore": assessment.leadBefore,
            "leadAfter": assessment.leadAfter,
            "pointsLost": assessment.pointsLost,
            "best": json(assessment.best.choice),
            "options": assessment.options.map { json($0.choice).merging(["lead": $0.lead]) { a, _ in a } },
            "mainChoice": assessment.mainChoice,
            "human": playedChoice,
            // Per rank, one probability for each entry of "options", in order.
            "optionsByRank": byRank,
        ]
        out.write(try JSONSerialization.data(withJSONObject: row))
        out.write("\n".data(using: .utf8)!)
        assessed += 1
    }
    print(String(format: "%@: %d moves in %.1f s", game.id, assessed, Date().timeIntervalSince(started)))
    fflush(stdout)
}
try out.close()
