import Foundation

// The computer opponent's decision: given a game, either a move or a pass.
// No search. Two networks and a little arithmetic, which is what the
// experiments showed is enough to play like the KataGo opponent the server
// runs (about 44% against it over 220 games on 19x19, i.e. level within the
// noise of that many games):
//
//  1. Ask the main network whether to pass. The human network is not
//     reliable about that, and a computer that never passes can never end a
//     game. It passes when passing is its favourite move.
//  2. Otherwise draw a move from the human network's policy, sharpened by a
//     temperature that falls as the game goes on: loose in the opening where
//     people vary most, nearly the favourite later. The schedule is KataGo's
//     own default for the move it chooses, which is what the server's
//     opponent follows.
//
// The rank is the human network's input for how strong a person it should
// imitate, 20 kyu to 9 dan.

enum KataChoice: Equatable {
    case move(Point)
    case pass
}

struct KataPlayer {
    let human: KataEvaluating
    let main: KataEvaluating
    /// KataGo's inverse rank, 9d = 1 ... 20k = 29.
    let rank: Int
    /// Multiplies the temperature below: 1 is KataGo's own, more is looser and
    /// so weaker, as a way to play below 20k, the lowest rank the network knows.
    var temperatureScale = 1.0
    /// Draws only from the network's favourite `candidates` legal moves, so a
    /// weak player still plays moves a person would consider, just not the
    /// best of them. nil is every move.
    var candidates: Int?

    /// KataGo's default chooseMoveTemperature schedule: 0.5 at the start,
    /// settling to 0.1, halving the gap every `size` moves.
    static func temperature(movesPlayed: Int, size: Int) -> Double {
        0.1 + 0.4 * pow(0.5, Double(movesPlayed) / Double(size))
    }

    /// `isLegal` is the referee's word on a point (superko included). The
    /// networks only know simple ko, so a move they like can still be refused,
    /// in which case the next best is drawn instead.
    func choose(
        events: [GameEvent],
        configuration: GameConfiguration,
        isLegal: (Point) -> Bool,
        using generator: inout some RandomNumberGenerator
    ) throws -> KataChoice {
        let encoding = KataEncoder.encode(events: events, configuration: configuration, rank: rank)
        let next: KataColour = encoding.next == .black ? kBlack : kWhite
        let size = configuration.size

        let mainOutput = try main.evaluate(encoding.input, board: encoding.board, next: next)
        let bestMove = mainOutput.policy.max() ?? 0
        if mainOutput.pass > bestMove { return .pass }

        let humanOutput = try human.evaluate(encoding.input, board: encoding.board, next: next)
        let sharpen = 1 / (Self.temperature(movesPlayed: encoding.movesPlayed, size: size) * temperatureScale)
        var weights = humanOutput.policy.map { $0 > 0 ? pow(Double($0), sharpen) : 0 }

        if let candidates {
            var kept = Set<Int>()
            for index in weights.indices.sorted(by: { weights[$0] > weights[$1] }) where weights[index] > 0 {
                if isLegal(Point(x: index % size, y: index / size)) { kept.insert(index) }
                if kept.count == candidates { break }
            }
            for index in weights.indices where !kept.contains(index) { weights[index] = 0 }
        }

        while true {
            let total = weights.reduce(0, +)
            guard total > 0 else { return .pass }  // nothing the referee will take
            var target = Double.random(in: 0..<total, using: &generator)
            var chosen = weights.count - 1
            for (index, weight) in weights.enumerated() where weight > 0 {
                chosen = index
                if target < weight { break }
                target -= weight
            }
            let point = Point(x: chosen % size, y: chosen / size)
            if isLegal(point) { return .move(point) }
            weights[chosen] = 0
        }
    }
}
