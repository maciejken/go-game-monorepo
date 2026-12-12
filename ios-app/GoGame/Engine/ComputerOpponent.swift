import Foundation

// What LocalTransport asks for when it is the computer's turn. A protocol so
// the checks can hand in a computer that plays a script, without Core ML.
protocol ComputerPlaying {
    /// `isLegal` is the referee's word on a point, superko included.
    func choose(
        events: [GameEvent],
        configuration: GameConfiguration,
        level: KataLevel,
        isLegal: (Point) -> Bool
    ) async throws -> KataChoice
}

enum ComputerOpponentError: LocalizedError {
    case modelsMissing

    var errorDescription: String? {
        switch self {
        case .modelsMissing:
            return "The computer opponent is not part of this build."
        }
    }
}

// The real one: the two networks, loaded the first time a move is wanted and
// kept until `unload`. An actor because the networks are not thread-safe and
// a move is tens to hundreds of milliseconds of work that must stay off the
// main thread; being one also means two games can't use them at once.
actor ComputerOpponent: ComputerPlaying {
    static let shared = ComputerOpponent()

    typealias ModelLocations = (human: URL, main: URL)

    private let locate: () -> ModelLocations?
    private var networks: (human: KataCoreMLNetwork, main: KataCoreMLNetwork)?

    init(locate: @escaping () -> ModelLocations? = ComputerOpponent.bundledModels) {
        self.locate = locate
    }

    /// The compiled networks Xcode puts in the app, if this build has them.
    static func bundledModels() -> ModelLocations? {
        guard
            let human = Bundle.main.url(forResource: "human19", withExtension: "mlmodelc"),
            let main = Bundle.main.url(forResource: "main19", withExtension: "mlmodelc")
        else { return nil }
        return (human, main)
    }

    /// Whether this build can play at all; the new-game screen offers the
    /// computer only if it can.
    static var isAvailable: Bool { bundledModels() != nil }

    /// Loads the networks now rather than at the first move.
    func prepare() throws {
        _ = try loaded()
    }

    /// Lets go of the networks' memory (60 to 200 MB). Loading them again is
    /// quick once the device has prepared them once.
    func unload() {
        networks = nil
    }

    private func loaded() throws -> (human: KataCoreMLNetwork, main: KataCoreMLNetwork) {
        if let networks { return networks }
        guard let urls = locate() else { throw ComputerOpponentError.modelsMissing }
        let loaded = (
            human: try KataCoreMLNetwork(url: urls.human, isHuman: true),
            main: try KataCoreMLNetwork(url: urls.main, isHuman: false)
        )
        // The device prepares each model for its GPU the first time it is
        // used (about twenty seconds on a first run, under a second after).
        // Whether that lands in loading or in the first answer, one
        // throwaway question here keeps it all in `prepare`, not in the
        // middle of somebody's game.
        let opening = KataEncoder.encode(
            events: [], configuration: GameConfiguration(size: 9, handicap: 0, komi: 6.5), rank: 14
        )
        _ = try loaded.human.evaluate(opening.input, board: opening.board, next: kBlack)
        _ = try loaded.main.evaluate(opening.input, board: opening.board, next: kBlack)
        networks = loaded
        return loaded
    }

    /// Which stones on a board where play has ended the main network thinks are
    /// dead, and which it is not sure of. A suggestion for the person to take
    /// or change; the network makes and suggests no moves here.
    func suggestDeadStones(cells: [KataColour], size: Int, komi: Double) throws -> DeadStones.Suggestion {
        let networks = try loaded()
        let ownership = try DeadStones.ownershipWhite(
            cells: cells, size: size, komi: Float(komi), using: networks.main
        )
        return DeadStones.suggestion(from: DeadStones.chains(cells: cells, size: size, ownershipWhite: ownership))
    }

    /// What the networks say about the move `events[index]`, for the review
    /// of a game (see KataReview). nil when that event is not a move.
    func assess(
        events: [GameEvent], at index: Int, configuration: GameConfiguration, ranks: [Int]
    ) throws -> MoveAssessment? {
        let networks = try loaded()
        return try KataReview.assess(
            events: events, at: index, configuration: configuration,
            main: networks.main, human: networks.human, ranks: ranks
        )
    }

    /// The score lead once `events` have been played, from Black's side, for
    /// the graph of a game (see KataReview.lead).
    func lead(after events: [GameEvent], configuration: GameConfiguration) throws -> Float {
        try KataReview.lead(after: events, configuration: configuration, main: try loaded().main)
    }

    func choose(
        events: [GameEvent],
        configuration: GameConfiguration,
        level: KataLevel,
        isLegal: (Point) -> Bool
    ) throws -> KataChoice {
        let networks = try loaded()
        let player = KataPlayer(
            human: networks.human, main: networks.main, rank: level.rank,
            temperatureScale: level.temperatureScale, candidates: level.candidates
        )
        var generator = SystemRandomNumberGenerator()
        return try player.choose(events: events, configuration: configuration, isLegal: isLegal, using: &generator)
    }
}
