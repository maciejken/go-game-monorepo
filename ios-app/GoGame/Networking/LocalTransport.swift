import Foundation

// A game the device referees for itself: the store holds the log, GameFlow
// derives the state, and nothing leaves the phone.
//
// It answers in exactly the shapes ServerTransport does, because the board
// screen is written against those and shouldn't care which kind of game it
// is showing. shared/fixtures/game-flow.json is the agreement between the
// two, driven through this by ios-app/Tests.
struct LocalTransport: GameTransport {
    let store: OfflineGameStore
    // Where the computer's moves come from. The real one runs the networks;
    // checks hand in one that plays a script.
    let computer: any ComputerPlaying

    init(store: OfflineGameStore = .shared, computer: any ComputerPlaying = ComputerOpponent.shared) {
        self.store = store
        self.computer = computer
    }

    // MARK: - Reading

    func state(gameId: String) async throws -> GameState {
        let record = try charged(try store.load(gameId))
        let flow = GameFlow.replay(record.gameEvents, configuration: record.configuration)
        return gameState(record: record, flow: flow)
    }

    func history(gameId: String) async throws -> GameHistoryResponse {
        let record = try store.load(gameId)
        let configuration = record.configuration
        var entries: [HistoryEntry] = []
        var replayed: [GameEvent] = []

        // The server synthesises a START entry for move 0 so review mode can
        // step back to the empty board; a handicap game's placement takes
        // that slot instead.
        let events = record.gameEvents
        if !events.contains(where: { if case .handicap = $0 { return true } else { return false } }) {
            entries.append(
                HistoryEntry(
                    moveNumber: 0,
                    board: createEmptyBoard(size: record.size),
                    eventType: "START",
                    color: nil,
                    point: nil,
                    capturedPoints: []
                )
            )
        }

        for (index, event) in events.enumerated() {
            replayed.append(event)
            let flow = GameFlow.replay(replayed, configuration: configuration)
            let previous = GameFlow.replay(Array(replayed.dropLast()), configuration: configuration)
            let captured = capturedPoints(before: previous.board, after: flow.board, event: event)

            switch event {
            case .handicap:
                entries.append(HistoryEntry(moveNumber: 0, board: flow.board, eventType: "HANDICAP", color: nil, point: nil, capturedPoints: []))
            case let .move(colour, point):
                entries.append(HistoryEntry(moveNumber: index + 1, board: flow.board, eventType: "MOVE", color: colour, point: point, capturedPoints: captured))
            case let .pass(colour):
                entries.append(HistoryEntry(moveNumber: index + 1, board: flow.board, eventType: "PASS", color: colour, point: nil, capturedPoints: []))
            case let .resign(colour):
                entries.append(HistoryEntry(moveNumber: index + 1, board: flow.board, eventType: "RESIGN", color: colour, point: nil, capturedPoints: []))
            }
        }

        return GameHistoryResponse(size: record.size, moves: entries)
    }

    // MARK: - Playing

    func validateMove(gameId: String, x: Int, y: Int, color: StoneColor) async throws -> ValidateMoveResponse {
        let record = try store.load(gameId)
        let flow = GameFlow.replay(record.gameEvents, configuration: record.configuration)
        do {
            _ = try GameFlow.move(Point(x: x, y: y), as: color, in: flow, configuration: record.configuration)
            return ValidateMoveResponse(valid: true, error: nil)
        } catch {
            return ValidateMoveResponse(valid: false, error: (error as? LocalizedError)?.errorDescription)
        }
    }

    func makeMove(gameId: String, x: Int, y: Int, color: StoneColor) async throws -> MoveResponse {
        var record = try charged(try store.load(gameId))
        guard record.timedOut == nil else { throw GameFlowError.notInProgress }
        let configuration = record.configuration
        let before = GameFlow.replay(record.gameEvents, configuration: configuration)
        let event = try GameFlow.move(Point(x: x, y: y), as: color, in: before, configuration: configuration)

        record.events.append(StoredGameEvent(event))
        record.clock = Self.restarted(record.clock)
        try store.save(record)

        let after = GameFlow.replay(record.gameEvents, configuration: configuration)
        return MoveResponse(
            board: after.board,
            capturedPoints: capturedPoints(before: before.board, after: after.board, event: event),
            nextColor: after.currentColor,
            captures: after.captures
        )
    }

    func pass(gameId: String, color: StoneColor) async throws -> PassResponse {
        var record = try charged(try store.load(gameId))
        guard record.timedOut == nil else { throw GameFlowError.notInProgress }
        let configuration = record.configuration
        let event = try GameFlow.pass(as: color, in: GameFlow.replay(record.gameEvents, configuration: configuration))

        record.events.append(StoredGameEvent(event))
        record.clock = Self.restarted(record.clock)
        try store.save(record)

        let after = GameFlow.replay(record.gameEvents, configuration: configuration)
        return PassResponse(status: after.status.rawValue, result: nil, nextColor: after.currentColor)
    }

    func resign(gameId: String, color: StoneColor) async throws -> ResignResponse {
        // A clock that ran out while the board was open has already ended
        // the game, and there is nothing left to resign.
        var record = try charged(try store.load(gameId))
        guard record.timedOut == nil else { throw GameFlowError.notInProgress }
        let configuration = record.configuration
        let event = try GameFlow.resign(as: color, in: GameFlow.replay(record.gameEvents, configuration: configuration))

        record.events.append(StoredGameEvent(event))
        try store.save(record)

        let after = GameFlow.replay(record.gameEvents, configuration: configuration)
        return ResignResponse(status: after.status.rawValue, result: after.shortResult)
    }

    // MARK: - Scoring

    func finalizeScoring(
        gameId: String,
        deadPoints: [Point],
        sekiPoints: [Point]
    ) async throws -> FinalizeScoringResponse {
        var record = try store.load(gameId)
        let configuration = record.configuration
        let flow = GameFlow.replay(record.gameEvents, configuration: configuration)
        let (effective, adjusted) = applyDeadStones(flow.board, flow.captures, deadPoints)
        let score = scoreBoard(effective, adjusted, komi: configuration.komi, declaredSekiPoints: sekiPoints)

        record.deadPoints = deadPoints
        record.sekiPoints = sekiPoints
        record.scoredResult = GameFlow.shortResult(forScore: score)
        record.scoredBlack = score.black
        record.scoredWhite = score.white
        try store.save(record)

        return FinalizeScoringResponse(
            status: GameStatus.finished.rawValue,
            result: record.scoredResult,
            captures: adjusted
        )
    }

    // Local games reopen straight away: the negotiation the server runs
    // exists so one player can't reopen a finished game behind the other's
    // back, and here both players are this device.
    func reopenScoring(gameId: String) async throws -> ReopenScoringResponse {
        var record = try store.load(gameId)
        record.scoredResult = nil
        record.scoredBlack = nil
        record.scoredWhite = nil
        try store.save(record)
        return ReopenScoringResponse(action: "confirmed", pendingReopenBy: nil, status: GameStatus.scoring.rawValue)
    }

    // MARK: - Continuing

    // Not for a game shared with a nearby device: the other player is tied
    // to the finished one, and a copy would be theirs in name only.
    func continueGame(gameId: String, moveNumber: Int) async throws -> String {
        let record = try store.load(gameId)
        let flow = GameFlow.replay(record.gameEvents, configuration: record.configuration)
        // storedResult rather than the log: a game that ended on time ended
        // on nobody's move, so there is no event in the log that says so.
        guard record.storedResult != nil || flow.status == .finished else {
            throw GameTransportError.unsupported("Only a finished game can be continued")
        }
        guard record.hostColor == nil else {
            throw GameTransportError.unsupported("A nearby game can't be continued.")
        }
        var next = try store.create(
            size: record.size,
            handicap: record.handicap,
            komi: record.komi,
            title: record.title,
            blackName: record.blackName,
            whiteName: record.whiteName,
            computer: record.computer
            // And no clock: see the server's own continue, which drops it
            // for the same reason.
        )
        next.events = GameFlow.continuationEvents(record.gameEvents, upTo: moveNumber).map(StoredGameEvent.init)
        next.continuedFrom = record.id
        next.continuedFromMove = moveNumber
        try store.save(next)
        return next.id
    }

    // A game the server holds against KataGo, carried on from here: the
    // computer on this phone plays the new game, so it doesn't depend on the
    // server still running KataGo. Handicap games stay with the server (the
    // encoder is only checked on even games).
    static func canContinueOnDevice(_ game: GameState) -> Bool {
        guard let rank = game.katagoRank, KataEncoder.inverseRank(rank) != nil else { return false }
        return canSpar(game)
    }

    /// Whether a game the server keeps could be carried on here against
    /// KataGo, whoever it was played against: a side of your own to take,
    /// and no handicap — the stones a handicap lays out belong to the start
    /// of a game, and a continuation starts in the middle of one.
    static func canSpar(_ game: GameState) -> Bool {
        game.handicap == 0 && (game.myColor == .black || game.myColor == .white)
    }

    /// Carries a game the server keeps on as a game this phone keeps,
    /// against KataGo. `rank` names who to play on against: left out, the
    /// rank the game was already played against; given, any rank at all,
    /// which is how a game against a person is carried on as practice.
    func continueServerGame(
        _ game: GameState,
        history: GameHistoryResponse,
        moveNumber: Int,
        against rank: String? = nil
    ) throws -> String {
        guard Self.canSpar(game), let rank = rank ?? game.katagoRank,
              KataEncoder.inverseRank(rank) != nil else {
            throw GameTransportError.unsupported("This game can't be continued on this device.")
        }
        let mine: StoneColor = game.myColor == .black ? .black : .white
        guard game.status == "finished" else {
            throw GameTransportError.unsupported("Only a finished game can be continued")
        }
        let played: [GameEvent] = history.moves.sorted { $0.moveNumber < $1.moveNumber }.compactMap { entry in
            switch (entry.eventType, entry.color) {
            case let ("MOVE", colour?): return entry.point.map { .move(color: colour, point: $0) }
            case let ("PASS", colour?): return .pass(color: colour)
            case let ("RESIGN", colour?): return .resign(color: colour)
            default: return nil
            }
        }
        let computerName = KataGo.label(rank)
        let myName = (mine == .black ? game.blackUsername : game.whiteUsername) ?? ""
        var next = try store.create(
            size: game.size,
            handicap: 0,
            komi: game.komi,
            title: game.title,
            blackName: mine == .black ? myName : computerName,
            whiteName: mine == .white ? myName : computerName,
            computer: ComputerSeat(rank: rank, colour: mine == .black ? .white : .black)
        )
        next.events += GameFlow.continuationEvents(played, upTo: moveNumber).map(StoredGameEvent.init)
        next.continuedFrom = game.id
        next.continuedFromMove = moveNumber
        try store.save(next)
        return next.id
    }

    // MARK: - Housekeeping

    func deleteGame(gameId: String) async throws {
        try store.delete(gameId)
    }

    func sgf(gameId: String) async throws -> String {
        let record = try store.load(gameId)
        return offlineSgf(record)
    }

    func respondToInvite(gameId: String, accept: Bool) async throws {
        throw GameTransportError.unsupported("An offline game has nobody to invite.")
    }

    func recomputeAiMove(gameId: String) async throws {
        throw GameTransportError.unsupported("An offline game has no computer opponent.")
    }

    // The computer's move, when it is the computer's turn. Called by the board
    // after every move of the person's and when a game is opened, so being
    // asked out of turn is normal and answered by doing nothing.
    func playComputerTurn(gameId: String) async throws {
        let record = try store.load(gameId)
        guard let seat = record.computer, let level = KataLevel(label: seat.rank) else { return }
        let configuration = record.configuration
        let flow = GameFlow.replay(record.gameEvents, configuration: configuration)
        guard flow.status == .inProgress, flow.currentColor == seat.colour else { return }

        let choice = try await computer.choose(
            events: record.gameEvents, configuration: configuration, level: level
        ) { point in
            (try? GameFlow.move(point, as: seat.colour, in: flow, configuration: configuration)) != nil
        }

        // Thinking takes a moment, in which the person may have resigned or
        // left and come back. A move chosen for a position that is gone is
        // dropped, not played into the one that replaced it.
        //
        // Charged on the way in, so the moment it spent thinking comes off
        // its own clock rather than the person's: it is the computer's turn
        // until the move below lands. In practice it answers in a second or
        // two and never runs out, which is the point — the clock is the
        // same for both sides and needs no exception for this one.
        var latest = try charged(try store.load(gameId))
        guard latest.events.count == record.events.count, latest.timedOut == nil else { return }
        let event: GameEvent
        switch choice {
        case let .move(point):
            event = try GameFlow.move(point, as: seat.colour, in: flow, configuration: configuration)
        case .pass:
            event = try GameFlow.pass(as: seat.colour, in: flow)
        }
        latest.events.append(StoredGameEvent(event))
        latest.clock = Self.restarted(latest.clock)
        try store.save(latest)
    }

    // MARK: - The clock

    /// Brings a kept clock up to the present and saves it: the time the side
    /// to move has spent on this turn comes off their clock, and their turn
    /// starts again from now. Every read and every event goes through this,
    /// so the stored numbers are always what the clock actually says and
    /// nothing else has to reason about elapsed time. Charging twice in a
    /// row costs nothing the second time, which is what lets it sit on the
    /// read path.
    ///
    /// Because it runs on the way *in* to playing an event, the time always
    /// lands on the side that was thinking: the person's own move charges
    /// the person, and the computer's move, charged when it has finished
    /// choosing, charges the computer.
    ///
    /// A parked clock spends nothing, however long it was away — see
    /// StoredClock.
    private func charged(_ record: OfflineGameRecord) throws -> OfflineGameRecord {
        var record = record
        guard var clock = record.clock, let startedAt = clock.startedAt, record.storedResult == nil,
              let preset = resolveTimeControl(clock.timeControl.rawValue) else { return record }
        let flow = GameFlow.replay(record.gameEvents, configuration: record.configuration)
        guard flow.status == .inProgress else { return record }

        // One reading of the clock for both the deduction and the new start,
        // so the moment between them is not time that nobody paid for.
        let now = Self.now()
        let mover = flow.currentColor
        let spent = max(0, now - startedAt)
        let state = mover == .black ? clock.black : clock.white
        if hasTimedOut(state, byoyomiSeconds: preset.byoyomiSeconds, elapsedMs: spent) {
            record.timedOut = mover
            clock.startedAt = nil
            clock.periodUsedMs = nil
        } else {
            let left = deductClock(state, byoyomiSeconds: preset.byoyomiSeconds, elapsedMs: spent)
            if mover == .black { clock.black = left } else { clock.white = left }
            // Forward by what was taken, not to this moment. A byoyomi
            // period only counts once it has elapsed in full, so a charge
            // in the middle of one takes nothing for it — and moving the
            // start to now would throw that part-used period away and hand
            // out a fresh one. Charging happens on every read, so that
            // turned each glance at the board into another full period.
            // Left where it is, the part already used is still (now -
            // startedAt), which is what both the deduction and the display
            // go on counting from.
            clock.startedAt = startedAt + Self.chargedMs(from: state, to: left, byoyomiSeconds: preset.byoyomiSeconds)
        }
        record.clock = clock
        try store.save(record)
        return record
    }

    /// Starts the clock, for a board that has just been opened. Whatever
    /// time was spent away from it is not charged: the clock was parked,
    /// and this is where it begins again.
    func resumeClock(gameId: String) throws {
        var record = try store.load(gameId)
        guard var clock = record.clock, clock.startedAt == nil, record.storedResult == nil else { return }
        guard GameFlow.replay(record.gameEvents, configuration: record.configuration).status == .inProgress else { return }
        // Backdated by the part of the period already used, so the clock
        // takes that period up where it was left.
        clock.startedAt = Self.now() - (clock.periodUsedMs ?? 0)
        clock.periodUsedMs = nil
        record.clock = clock
        try store.save(record)
    }

    /// Parks it, for a board being left or an app going to the background.
    /// The turn's time so far is charged first, so putting the phone down
    /// mid-turn costs the thinking that was actually done.
    /// Brings the stored clock up to the present without otherwise
    /// touching the game: what the side to move has spent so far comes off
    /// their clock, and their turn restarts from this moment.
    ///
    /// It changes nothing anyone can see — the pair of numbers it writes
    /// reads as the same time left, which is why the board can call it on
    /// a tick without the clock stuttering. What it buys is the gap at the
    /// end: should the app die without being told (a crash, a flat
    /// battery), the clock has already been paid up to a few seconds ago
    /// instead of owing everything since the turn began.
    /// What a deduction actually took: the main time spent, plus whatever
    /// byoyomi periods elapsed in full. Never the period being used right
    /// now — that one is unpaid until it runs out or the move lands.
    private static func chargedMs(from before: ClockState, to after: ClockState, byoyomiSeconds: Int) -> Int {
        (before.remainingMs - after.remainingMs)
            + (before.periodsLeft - after.periodsLeft) * byoyomiSeconds * 1000
    }

    /// A move resets byoyomi: the period part-used when it landed is not
    /// charged and not carried over, and the next turn begins a fresh one.
    /// That is what makes the periods an allowance per move rather than a
    /// bank, and this is the one moment a part-used period is dropped —
    /// charged(_:) keeps it, because a glance at the board is not a move.
    private static func restarted(_ clock: StoredClock?) -> StoredClock? {
        guard var clock, clock.startedAt != nil else { return clock }
        clock.startedAt = now()
        clock.periodUsedMs = nil
        return clock
    }

    func saveClock(gameId: String) throws {
        _ = try charged(try store.load(gameId))
    }

    func parkClock(gameId: String) throws {
        var record = try charged(try store.load(gameId))
        guard var clock = record.clock, let startedAt = clock.startedAt else { return }
        // Whatever charging left behind is the part of a byoyomi period
        // already used — nothing at all while there is main time, since
        // every millisecond of that is taken as it goes. Keeping it is what
        // makes leaving the board a pause: the period picks up where it was
        // rather than starting again, which would make every trip away a
        // free period.
        clock.periodUsedMs = max(0, Self.now() - startedAt)
        clock.startedAt = nil
        record.clock = clock
        try store.save(record)
    }

    private static func now() -> Int { Int(Date().timeIntervalSince1970 * 1000) }

    // MARK: - Building the shapes the board expects

    private func gameState(record: OfflineGameRecord, flow: GameFlowState) -> GameState {
        let ended = record.storedResult
        let status = ended != nil ? GameStatus.finished : flow.status
        let clock = record.clock
        let preset = clock.flatMap { resolveTimeControl($0.timeControl.rawValue) }
        let lastEvent = lastEvent(for: record.gameEvents.last, board: flow.board, configuration: record.configuration, events: record.gameEvents)

        return GameState(
            id: record.id,
            size: record.size,
            handicap: record.handicap,
            title: record.title,
            status: status.rawValue,
            board: flow.board,
            blackUsername: displayName(record.blackName, colour: .black),
            whiteUsername: displayName(record.whiteName, colour: .white),
            blackUserId: nil,
            whiteUserId: nil,
            currentColor: flow.currentColor,
            captures: flow.captures,
            myColor: record.myColor,
            pendingInviteResponse: false,
            lastMove: lastMovePoint(record.gameEvents),
            lastEvent: lastEvent,
            result: nil,
            shortResult: ended ?? flow.shortResult,
            resultBreakdown: record.scoredBlack.map { black in
                ResultBreakdown(black: black, white: record.scoredWhite ?? 0)
            },
            pendingReopenBy: nil,
            isAiOpponent: record.computer != nil,
            aiStalled: nil,
            katagoRank: record.computer?.rank,
            continuedFrom: record.continuedFrom,
            continuedFromMove: record.continuedFromMove,
            // Scanned rather than kept: a phone holds tens of games, not
            // thousands, and an index would be another thing to keep true.
            continuations: store.all()
                .filter { $0.continuedFrom == record.id }
                .map {
                    GameLink(
                        id: $0.id, title: $0.title, createdAt: $0.createdAt,
                        continuedFromMove: $0.continuedFromMove
                    )
                },
            komi: record.komi,
            createdAt: record.createdAt,
            tags: record.tagList,
            // Which of them is the arena. Easy to leave out and silent when
            // it is: an optional var defaults to nil in the memberwise
            // initializer, so the game simply reported no arena and every
            // tag on it was drawn as an ordinary one — however plainly the
            // record said otherwise.
            arena: record.arena,
            starred: false,
            // The same shape a server game reports, so the footer draws
            // these clocks without knowing whose they are. A game with no
            // clock answers nil to all of it, which is how the footer knows
            // to leave the row out.
            timeControl: clock?.timeControl,
            mainTimeSeconds: preset?.mainTimeSeconds,
            byoyomiSeconds: preset?.byoyomiSeconds,
            byoyomiPeriods: preset?.byoyomiPeriods,
            blackTimeRemainingMs: clock?.black.remainingMs,
            whiteTimeRemainingMs: clock?.white.remainingMs,
            blackPeriodsLeft: clock?.black.periodsLeft,
            whitePeriodsLeft: clock?.white.periodsLeft,
            // nil while the clock is parked, which is what stops the
            // display ticking: computeLiveClock reads it as "not running".
            turnStartedAt: clock?.startedAt
        )
    }

    private func lastMovePoint(_ events: [GameEvent]) -> Point? {
        for event in events.reversed() {
            if case let .move(_, point) = event {
                return point
            }
            // A pass or resignation leaves the previous stone marked, same
            // as the server does.
            if case .pass = event { continue }
            if case .resign = event { continue }
        }
        return nil
    }

    private func lastEvent(
        for event: GameEvent?,
        board: Board,
        configuration: GameConfiguration,
        events: [GameEvent]
    ) -> LastEvent? {
        guard let event else { return nil }
        let previous = GameFlow.replay(Array(events.dropLast()), configuration: configuration)
        switch event {
        case .handicap:
            return LastEvent(eventType: "HANDICAP", color: nil, point: nil, capturedPoints: [])
        case let .move(colour, point):
            return LastEvent(
                eventType: "MOVE",
                color: colour,
                point: point,
                capturedPoints: capturedPoints(before: previous.board, after: board, event: event)
            )
        case let .pass(colour):
            return LastEvent(eventType: "PASS", color: colour, point: nil, capturedPoints: [])
        case let .resign(colour):
            return LastEvent(eventType: "RESIGN", color: colour, point: nil, capturedPoints: [])
        }
    }

    // Whatever disappeared between the two boards, minus the stone just
    // played — cheaper than threading capture lists through the replay, and
    // a board comparison can't disagree with the board.
    private func capturedPoints(before: Board, after: Board, event: GameEvent) -> [Point] {
        guard case .move = event else { return [] }
        var captured: [Point] = []
        for y in before.indices {
            for x in before[y].indices where before[y][x] != nil && after[y][x] == nil {
                captured.append(Point(x: x, y: y))
            }
        }
        return captured
    }
}

// A minimal SGF for an offline game: enough for another program to read the
// game back, which is the whole point of being able to export one.
private func offlineSgf(_ record: OfflineGameRecord) -> String {
    func coordinate(_ point: Point) -> String {
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        return "\(letters[point.x])\(letters[point.y])"
    }

    var root = "GM[1]FF[4]CA[UTF-8]SZ[\(record.size)]KM[\(record.komi)]"
    if record.handicap >= 2 {
        root += "HA[\(record.handicap)]"
    }
    if let title = record.title, !title.isEmpty {
        root += "GN[\(title.replacingOccurrences(of: "]", with: "\\]"))]"
    }
    // Including a win on time, which is what SGF's own +T is for.
    if let result = record.storedResult {
        root += "RE[\(result)]"
    }

    var body = ""
    for event in record.gameEvents {
        switch event {
        case let .handicap(points):
            root += "AB" + points.map { "[\(coordinate($0))]" }.joined()
        case let .move(colour, point):
            body += ";\(colour == .black ? "B" : "W")[\(coordinate(point))]"
        case let .pass(colour):
            body += ";\(colour == .black ? "B" : "W")[]"
        case .resign:
            break
        }
    }

    return "(;\(root)\(body))\n"
}
