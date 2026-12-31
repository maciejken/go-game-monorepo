import Foundation

// What the networks have worked out about one game, kept so that opening the
// review of a game already looked at costs nothing.
//
// The numbers are the expensive part: a score lead is one evaluation of the
// main network per position, and an assessed move is about ten. Both are
// worth keeping, because neither can change — a position's lead is a fact
// about that position, not about who is reviewing it or when.
//
// Only the raw numbers are stored, never a verdict. Whether a move counts as
// a mistake or as a good one depends on the level the person is measured
// against, which can change between one review and the next; KataReview
// works the verdict out from these each time it is shown.

struct AssessedMove: Codable, Equatable {
    /// Points given away against the best of the main network's favourites.
    let pointsLost: Float
    /// The better move, and nil for both when passing was the better choice.
    let betterX: Int?
    let betterY: Int?
    /// How likely a player of each rank was to play the move, by KataGo's
    /// rank number as a string, since that is what JSON can key on.
    let humanChoice: [String: Float]

    var better: KataChoice {
        guard let betterX, let betterY else { return .pass }
        return .move(Point(x: betterX, y: betterY))
    }

    init(pointsLost: Float, better: KataChoice, humanChoice: [Int: Float]) {
        self.pointsLost = pointsLost
        switch better {
        case let .move(point):
            betterX = point.x
            betterY = point.y
        case .pass:
            betterX = nil
            betterY = nil
        }
        self.humanChoice = Dictionary(uniqueKeysWithValues: humanChoice.map { (String($0.key), $0.value) })
    }

    /// The verdict for this move, at the level the person is measured
    /// against. nil when that level was not among the ones asked about, which
    /// is how a changed preset falls back to working the move out again.
    func verdict(size: Int, reference: Int) -> MoveVerdict? {
        var choices: [Int: Float] = [:]
        for (rank, probability) in humanChoice {
            if let number = Int(rank) { choices[number] = probability }
        }
        let verdict = KataReview.verdict(
            pointsLost: pointsLost, better: better, humanChoice: choices, size: size, reference: reference
        )
        // A mistake is decided by the points alone, so it needs no level and
        // always stands. `.ordinary` is both "nothing to say about this move"
        // and what the rule falls to when it could not ask about the
        // person's level, so only that one is worth measuring again.
        if verdict == .ordinary, !KataReview.ranks(for: reference).allSatisfy({ choices[$0] != nil }) {
            return nil
        }
        return verdict
    }
}

struct GameReview: Codable, Equatable {
    /// Points from Black's side: `leads[0]` is the position before the first
    /// move and `leads[k]` the position once move k has been played, so a
    /// game with every position measured has one more of these than it has
    /// moves. Filled in from the front, whether a move at a time as a game is
    /// played or in one pass over a finished one.
    var leads: [Float] = []
    /// The person's own moves, by move number. Sparse: the opponent's moves
    /// are not assessed.
    var moves: [String: AssessedMove] = [:]
    /// The moves these numbers were worked out from. A move taken back makes
    /// everything from that point on wrong, and a game that no longer starts
    /// this way is how that is noticed.
    var fingerprint: String = ""
    /// How many of the game's events the fingerprint covers. Counted in
    /// events and not in moves, because the two differ: a handicap game
    /// opens with a placement that is nobody's move, so comparing one
    /// against the other threw every handicap game's measurements away.
    var eventsCovered: Int = 0
    /// What each of the person's own moves gave away, in the order they
    /// were played. Nil until the leads reach far enough in to say.
    ///
    /// Kept here because the chart wants a number for every game of a
    /// series at once and cannot work one out: the leads are stored, but
    /// which of them fall across the person's own moves is a fact about
    /// the game's history, which is not.
    ///
    /// The moves themselves rather than a summary of them. The first
    /// version stored one number, and the first time the question changed
    /// — from what a typical move costs to how often a move costs a lot —
    /// every game had to be measured again to answer it. A hundred floats
    /// a game is nothing, and it answers the next question too.
    var losses: [Float]?

    /// Where the lead is known up to: the number of moves covered.
    var movesCovered: Int { max(leads.count - 1, 0) }

    /// The first sixty of the person's own moves. A whole-game average
    /// partly measures how long the game ran; sixty keeps 93-98% of games
    /// whole.
    static let window = 60
    /// What counts as giving a lot away.
    ///
    /// Ten and not the three the review calls a mistake, because the two
    /// questions are different: the review asks which moves are worth
    /// looking at, and this asks how often a game went badly wrong. Swept
    /// over the back catalogue, every threshold from about five to fifteen
    /// reads the same improvement, strongest around ten — a plateau rather
    /// than a spike, so the number is not fitted to that data. Below four
    /// the count becomes most of the moves and stops telling games apart;
    /// above sixteen it is too rare to measure.
    static let bigMistake: Float = 10

    /// How many of the person's own moves gave a lot away, per sixty.
    ///
    /// A count rather than the middle move's cost, because that is where
    /// the improvement is: over the same 46 games the median fell 46% and
    /// this fell 61%, and only this one cleared the bar comfortably. It is
    /// also the number a person can picture, which the median is not.
    ///
    /// Scaled to a full window so a game that ran short is not flattered
    /// by having had fewer chances to go wrong. Nil under thirty moves,
    /// where a single bad fight is the whole number.
    var bigMistakes: Float? {
        guard let losses else { return nil }
        let taken = losses.prefix(Self.window)
        guard taken.count >= 30 else { return nil }
        let count = taken.filter { $0 >= Self.bigMistake }.count
        return Float(count) * Float(Self.window) / Float(taken.count)
    }

    func lead(after moveNumber: Int) -> Float? {
        leads.indices.contains(moveNumber) ? leads[moveNumber] : nil
    }

    func move(_ moveNumber: Int) -> AssessedMove? { moves[String(moveNumber)] }

    mutating func setMove(_ assessed: AssessedMove, at moveNumber: Int) {
        moves[String(moveNumber)] = assessed
    }

    /// The moves worth marking on the graph: the three costliest mistakes,
    /// and at most one for any one suggestion.
    ///
    /// A fight often goes wrong the same way for several turns running — the
    /// same better move answers move 126, 128, 130, 132 and 134 — and marking
    /// each of them puts five dots on top of each other that all say the same
    /// thing. Keeping the worst of them and moving on turns five marks into
    /// five separate things to learn: over 30 games it leaves no repeated
    /// suggestion at all, where marking every one repeated 33 of them, and it
    /// spreads the marks from two moves apart to twelve.
    func biggestMistakes(size: Int, reference: Int, limit: Int = 3) -> Set<Int> {
        var candidates: [(number: Int, lost: Float, better: KataChoice)] = []
        for (key, assessed) in moves {
            guard let number = Int(key),
                  case let .mistake(lost, better)? = assessed.verdict(size: size, reference: reference)
            else { continue }
            candidates.append((number, lost, better))
        }
        var marked: Set<Int> = []
        var suggested: [KataChoice] = []
        // Ties broken by move number, so the same game always marks the same
        // moves rather than shuffling them between one visit and the next.
        for candidate in candidates.sorted(by: { ($0.lost, $1.number) > ($1.lost, $0.number) }) {
            guard marked.count < limit, !suggested.contains(candidate.better) else { continue }
            suggested.append(candidate.better)
            marked.insert(candidate.number)
        }
        return marked
    }

    /// The moves worth praising, at most as many as there are mistakes
    /// marked, the clearest of them.
    ///
    /// A good move is one a strong player finds and the person's own level
    /// usually doesn't, so the clearest is the one where those two disagree
    /// most: the strong network's confidence in it less the person's own.
    /// Ranking them by how much they lost would sort by nothing — a good
    /// move has given away half a point at most, and the differences down
    /// there are noise.
    ///
    /// One turns up about once a game, where a long game can hold
    /// thirty-five mistakes, so the cap rarely binds; it is there for the
    /// game that went unusually well, where a dozen green marks would say
    /// "look everywhere" and so point at nothing.
    func goodMoves(size: Int, reference: Int, limit: Int = 3) -> Set<Int> {
        let strongest = KataReview.ranks(for: reference).last
        var candidates: [(number: Int, separation: Float)] = []
        for (key, assessed) in moves {
            guard let number = Int(key),
                  assessed.verdict(size: size, reference: reference) == .good
            else { continue }
            let mine = assessed.humanChoice[String(reference)] ?? 0
            let strong = strongest.flatMap { assessed.humanChoice[String($0)] } ?? 0
            candidates.append((number, strong - mine))
        }
        // Ties broken by move number, as the mistakes are, so the same game
        // always marks the same moves rather than shuffling them between one
        // visit and the next.
        return Set(
            candidates
                .sorted { ($0.separation, $1.number) > ($1.separation, $0.number) }
                .prefix(limit)
                .map(\.number)
        )
    }

    /// A stand-in for the moves played, so a game whose moves have changed
    /// under us is not read from the cache. Spelled out rather than hashed
    /// with Hasher, whose seed changes from one run of the app to the next.
    static func fingerprint(_ events: [GameEvent]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func eat(_ byte: UInt8) {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        for event in events {
            switch event {
            case let .move(colour, point):
                eat(colour == .black ? 1 : 2)
                eat(UInt8(truncatingIfNeeded: point.x))
                eat(UInt8(truncatingIfNeeded: point.y))
            case let .pass(colour):
                eat(colour == .black ? 3 : 4)
            case let .resign(colour):
                eat(colour == .black ? 5 : 6)
            case let .handicap(points):
                // The stones a game starts from are part of what the leads
                // were measured on, as much as the moves are.
                eat(7)
                for point in points {
                    eat(UInt8(truncatingIfNeeded: point.x))
                    eat(UInt8(truncatingIfNeeded: point.y))
                }
            }
        }
        return String(hash, radix: 36)
    }

    /// The record to go on with for a game that now reads `events`: this one
    /// when the moves still match, and an empty one when they do not.
    func carriedForward(to events: [GameEvent]) -> GameReview {
        let covered = Array(events.prefix(eventsCovered))
        guard !leads.isEmpty, covered.count == eventsCovered,
              Self.fingerprint(covered) == fingerprint
        else { return GameReview() }
        return self
    }
}

// One file per game, beside the offline games, written whole the way
// OfflineGameStore writes a game: these are small, and a half-written one
// should fall back to measuring the game again rather than draw a curve with
// a hole in it.
final class GameReviewStore {
    static let shared = GameReviewStore()

    private let directory: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.directory = base.appendingPathComponent("GameReviews", isDirectory: true)
        }
        encoder.outputFormatting = [.sortedKeys]
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    private func url(for gameId: String) -> URL {
        // A game id reaches this from a server as well as from here, so the
        // file name it builds is not taken on trust.
        let safe = gameId.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ".", with: "_")
        return directory.appendingPathComponent("\(safe).json")
    }

    /// What is known about the game, kept only if its moves still match
    /// `events`. Never throws: a review that cannot be read is one to work
    /// out again, not an error to show anybody.
    func review(for gameId: String, matching events: [GameEvent]) -> GameReview {
        guard let data = try? Data(contentsOf: url(for: gameId)),
              let stored = try? decoder.decode(GameReview.self, from: data)
        else { return GameReview() }
        return stored.carriedForward(to: events)
    }

    /// Just the game's own score, for a caller holding a list of games and
    /// not their moves.
    ///
    /// The moves are not checked against the fingerprint here, as `review`
    /// checks them: the progress chart knows which games are in the series
    /// and nothing about what was played in them. The games it asks about
    /// are finished ones, whose moves are not going to change under it.
    func bigMistakes(for gameId: String) -> Float? {
        guard let data = try? Data(contentsOf: url(for: gameId)),
              let stored = try? decoder.decode(GameReview.self, from: data)
        else { return nil }
        return stored.bigMistakes
    }

    func save(_ review: GameReview, for gameId: String) {
        guard let data = try? encoder.encode(review) else { return }
        let destination = url(for: gameId)
        let temporary = destination.appendingPathExtension("writing")
        guard (try? data.write(to: temporary, options: .atomic)) != nil else { return }
        _ = try? FileManager.default.replaceItemAt(destination, withItemAt: temporary)
    }

    /// Kept under a second name, for a game published to the server: the
    /// server gives the copy an id of its own, and a file named after the
    /// id it had here is a file the published game will never look for.
    /// The moves are the same moves, so every number in it still stands.
    func keep(_ gameId: String, alsoAs other: String) {
        guard let data = try? Data(contentsOf: url(for: gameId)) else { return }
        try? data.write(to: url(for: other), options: .atomic)
    }

    /// Dropped when its game is, so a deleted game leaves nothing behind.
    func delete(_ gameId: String) {
        try? FileManager.default.removeItem(at: url(for: gameId))
    }
}
