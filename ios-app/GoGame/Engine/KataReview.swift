import Foundation

// What the networks say about one move of a game, for the review: what it gave
// away, what would have kept more, and how likely players of each level were
// to choose it.
//
// No search, as everywhere on the phone. The main network values the position
// after the move played and after each of its own favourite moves by its score
// lead, and the best of those is what the move is measured against: a
// lookahead of one move. It can misjudge a fight whose outcome takes reading
// further; scripts/katago/review-experiment.py measures how often, against
// KataGo searching.

struct MoveAssessment: Equatable {
    struct Option: Equatable {
        let choice: KataChoice
        /// The mover's lead after this choice, as the main network sees it.
        let lead: Float
    }

    /// The mover's lead before the move.
    let leadBefore: Float
    /// The move played and the network's favourites, best first.
    let options: [Option]
    let played: KataChoice
    /// The main network's probability for the move played.
    let mainChoice: Float
    /// How likely a player of each rank (KataGo's numbering, 9d = 1 ... 20k
    /// = 29) was to play it.
    let humanChoice: [Int: Float]

    var leadAfter: Float { options.first { $0.choice == played }?.lead ?? leadBefore }
    var best: Option { options[0] }
    /// What the move gave away against the best option; 0 when it was the best.
    var pointsLost: Float { best.lead - leadAfter }
}

/// What the review says about a move, if anything.
enum MoveVerdict: Equatable {
    /// Barely anything given away, and a move stronger players find far more
    /// often than the player's own level does.
    case good
    case mistake(pointsLost: Float, better: KataChoice)
    case ordinary
}

enum KataReview {
    /// The levels the human network is asked about: 20k, 15k, 10k, 5k, 1k,
    /// 3d, 7d.
    static let ranks = [29, 24, 19, 14, 10, 7, 3]

    /// The reference level and 7d: the two the verdict needs. Asking about
    /// every level in between cost twice as much and found 21 good moves in
    /// place of 19, so it is not worth the wait on a phone.
    static func ranks(for reference: Int) -> [Int] {
        let strong = reference > 3 ? 3 : KataEncoder.strongestRank
        return [reference, strong]
    }

    /// From how many points given away the review calls a move a mistake.
    /// Measured against KataGo searching (scripts/katago/review-experiment.py,
    /// 2,018 moves of 30 games): at these thresholds four in five of the moves
    /// called mistakes had really lost that much, and nineteen in twenty had
    /// lost at least half of it, while nine in ten of the real ones were
    /// caught.
    static func mistakeThreshold(size: Int) -> Float { size <= 9 ? 2 : 3 }

    /// What to tell the player about one assessed move. `reference` is the
    /// level they are measured against, in KataGo's numbering.
    ///
    /// A good move has to be one their own level rarely finds, that 7d players
    /// do find, and at least twice as often as their level does. All 18 of the
    /// moves this picked in the measurement were within half a point of the
    /// best move by search, where a move of theirs taken at random was within
    /// half a point three times in ten; it picks about one a game, which is
    /// the point — praise for every third move would mean nothing. Dropping
    /// the floor on the stronger player found a handful more and let through
    /// moves that nobody plays at any level.
    static func verdict(_ assessment: MoveAssessment, size: Int, reference: Int) -> MoveVerdict {
        verdict(
            pointsLost: assessment.pointsLost, better: assessment.best.choice,
            humanChoice: assessment.humanChoice, size: size, reference: reference
        )
    }

    /// The same, from numbers that were worked out earlier and kept (see
    /// GameReviewStore): the verdict is not stored, because the level the
    /// person is measured against can change between one review and the next.
    static func verdict(
        pointsLost lost: Float, better: KataChoice, humanChoice: [Int: Float], size: Int, reference: Int
    ) -> MoveVerdict {
        if lost >= mistakeThreshold(size: size) {
            return .mistake(pointsLost: lost, better: better)
        }
        guard lost <= 0.5, let mine = humanChoice[reference], mine <= 0.20,
              let strong = ranks(for: reference).last.flatMap({ humanChoice[$0] }),
              strong >= 0.05, strong >= 2 * mine
        else { return .ordinary }
        return .good
    }

    /// The score lead once `events` have been played, in points from Black's
    /// side, whoever is to move next. One evaluation and nothing else: the
    /// graph of a game is this called once per position, which is why a whole
    /// game costs about what two assessed moves do.
    ///
    /// The caller passes a prefix of the game and keeps the answers, so the
    /// curve can be filled in move by move as a game is played or in one pass
    /// over a finished one, and either way it can stop part-way.
    static func lead(
        after events: [GameEvent], configuration: GameConfiguration, main: KataEvaluating
    ) throws -> Float {
        // The rank is the human network's business; the main network is not
        // given the metadata at all (KataCoreMLNetwork.evaluate).
        let encoding = KataEncoder.encode(
            events: events, configuration: configuration, rank: KataEncoder.weakestRank
        )
        let mover: KataColour = encoding.next == .black ? kBlack : kWhite
        let output = try main.evaluate(encoding.input, board: encoding.board, next: mover)
        return encoding.next == .black ? output.leadForMover : -output.leadForMover
    }

    /// `events[index]` is the move to assess. nil when it is not a move.
    static func assess(
        events: [GameEvent],
        at index: Int,
        configuration: GameConfiguration,
        main: KataEvaluating,
        human: KataEvaluating?,
        candidates: Int = 5,
        ranks: [Int] = ranks
    ) throws -> MoveAssessment? {
        guard events.indices.contains(index), case let .move(colour, point) = events[index] else { return nil }
        let size = configuration.size
        let before = Array(events[..<index])
        let rank = ranks.first ?? KataEncoder.weakestRank
        let encoding = KataEncoder.encode(events: before, configuration: configuration, rank: rank)
        guard encoding.next == colour else { return nil }
        let mover: KataColour = colour == .black ? kBlack : kWhite
        let now = try main.evaluate(encoding.input, board: encoding.board, next: mover)

        // The network's favourites, and passing when it ranks among them.
        let favourites = now.policy.indices.filter { now.policy[$0] > 0 }
            .sorted { now.policy[$0] > now.policy[$1] }
            .prefix(candidates)
        var choices: [KataChoice] = favourites.map { .move(Point(x: $0 % size, y: $0 / size)) }
        if now.pass > (favourites.last.map { now.policy[$0] } ?? 0) { choices.append(.pass) }
        let played = KataChoice.move(point)
        if !choices.contains(played) { choices.append(played) }

        let options = try choices.map { choice -> MoveAssessment.Option in
            let event: GameEvent
            switch choice {
            case let .move(p): event = .move(color: colour, point: p)
            case .pass: event = .pass(color: colour)
            }
            let after = KataEncoder.encode(events: before + [event], configuration: configuration, rank: rank)
            let output = try main.evaluate(after.input, board: after.board, next: kOpponent(mover))
            return MoveAssessment.Option(choice: choice, lead: -output.leadForMover)
        }
        .sorted { $0.lead > $1.lead }

        var humanChoice: [Int: Float] = [:]
        if let human {
            var input = encoding.input
            for rank in ranks {
                input.meta = KataEncoder.metadata(rank: rank, area: size * size)
                let output = try human.evaluate(input, board: encoding.board, next: mover)
                humanChoice[rank] = output.policy[point.y * size + point.x]
            }
        }

        return MoveAssessment(
            leadBefore: now.leadForMover,
            options: options,
            played: played,
            mainChoice: now.policy[point.y * size + point.x],
            humanChoice: humanChoice
        )
    }
}
