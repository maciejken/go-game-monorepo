import Foundation

// Runs shared/fixtures/rules.json against the Swift engine, so the device's
// referee and the server's answer identically. Built and run by
// scripts/check-swift-rules.sh; no Xcode target, because the rules are
// plain functions over a board and compile on their own.
//
// Prints one line per failing case and exits non-zero, so it reads like a
// test report rather than a diff.

struct Fixtures: Decodable {
    let version: Int
    let moveSequences: [MoveSequence]
    let scoring: [ScoringCase]
    let handicap: [HandicapCase]
    let clocks: [ClockCase]
    let timeControls: [TimeControlCase]
}

struct MoveSequence: Decodable {
    let name: String
    let size: Int
    let steps: [Step]
    let finalBoard: [String]

    struct Step: Decodable {
        let color: String
        let x: Int
        let y: Int
        let valid: Bool
        let captured: [Point]?
        let error: String?
    }
}

struct ScoringCase: Decodable {
    let name: String
    let size: Int
    let board: [String]
    let captures: CaptureCounts
    let komi: Double
    let dead: [Point]
    let seki: [Point]
    let expect: Expectation

    struct CaptureCounts: Decodable {
        let black: Int
        let white: Int
    }

    struct Expectation: Decodable {
        let black: Double
        let white: Double
        let winner: String
        let margin: Double
        let blackTerritory: Int
        let whiteTerritory: Int
    }
}

struct ClockCase: Decodable {
    let name: String
    let state: State
    let byoyomiSeconds: Int
    let elapsedMs: Int
    let expect: Expectation

    struct State: Decodable {
        let remainingMs: Int
        let periodsLeft: Int
    }

    struct Expectation: Decodable {
        let timedOut: Bool
        let after: State
    }
}

struct TimeControlCase: Decodable {
    let name: String
    let preset: Preset?

    struct Preset: Decodable {
        let mainTimeSeconds: Int
        let byoyomiSeconds: Int
        let byoyomiPeriods: Int
    }
}

struct HandicapCase: Decodable {
    let size: Int
    let handicap: Int
    let points: [Point]
    let komi: Double
}

struct FlowFixtures: Decodable {
    let version: Int
    let cases: [FlowCase]
}

struct FlowCase: Decodable {
    let name: String
    let size: Int
    let handicap: Int
    let opening: Opening
    let actions: [Action]

    struct Opening: Decodable {
        let currentColor: String
        let status: String
    }

    struct Action: Decodable {
        let type: String
        let color: String
        let x: Int?
        let y: Int?
        let expect: Expectation
    }

    struct Expectation: Decodable {
        let status: String?
        let currentColor: String?
        let shortResult: String?
        let rejected: String?
        let endReason: String?
        let captures: CaptureCounts?

        struct CaptureCounts: Decodable {
            let black: Int
            let white: Int
        }
    }
}

func parseBoard(_ rows: [String]) -> Board {
    rows.map { row in
        row.map { character -> StoneColor? in
            switch character {
            case "B": return .black
            case "W": return .white
            default: return nil
            }
        }
    }
}

func renderBoard(_ board: Board) -> [String] {
    board.map { row in
        String(row.map { stone in
            switch stone {
            case .black: return "B"
            case .white: return "W"
            case nil: return "."
            }
        })
    }
}

var failures: [String] = []
var checked = 0

func expect(_ condition: Bool, _ describe: @autoclosure () -> String) {
    checked += 1
    if !condition {
        failures.append(describe())
    }
}

let fixturePath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "shared/fixtures/rules.json"
guard let data = FileManager.default.contents(atPath: fixturePath) else {
    FileHandle.standardError.write("cannot read \(fixturePath)\n".data(using: .utf8)!)
    exit(2)
}
let fixtures = try JSONDecoder().decode(Fixtures.self, from: data)
guard fixtures.version == 1 else {
    FileHandle.standardError.write("fixtures are version \(fixtures.version); this runner understands 1\n".data(using: .utf8)!)
    exit(2)
}

for sequence in fixtures.moveSequences {
    var board = createEmptyBoard(size: sequence.size)
    var history: [PositionRecord] = []
    var moveNumber = 1

    for (index, step) in sequence.steps.enumerated() {
        let colour: StoneColor = step.color == "black" ? .black : .white
        let result = validateMove(
            board,
            Point(x: step.x, y: step.y),
            colour,
            moveNumber: moveNumber,
            history: history
        )
        let where_ = "\(sequence.name) [step \(index + 1): \(step.color) (\(step.x),\(step.y))]"

        expect(result.isValid == step.valid, "\(where_): expected valid=\(step.valid), got \(result.isValid)")

        if step.valid {
            let expected = step.captured ?? []
            expect(
                Set(result.capturedPoints.map { "\($0.x),\($0.y)" }) == Set(expected.map { "\($0.x),\($0.y)" }),
                "\(where_): captured \(result.capturedPoints.count), expected \(expected.count)"
            )
            if let next = result.board {
                history.append(PositionRecord(board: next, nextColor: opposite(colour)))
                board = next
                moveNumber += 1
            }
        } else {
            expect(
                result.error == step.error,
                "\(where_): error was \(result.error ?? "nil"), expected \(step.error ?? "nil")"
            )
        }
    }

    expect(
        renderBoard(board) == sequence.finalBoard,
        "\(sequence.name): final board differs\n     got: \(renderBoard(board).joined(separator: "/"))\n     want: \(sequence.finalBoard.joined(separator: "/"))"
    )
}

for testCase in fixtures.scoring {
    let board = parseBoard(testCase.board)
    let captures = Captures(black: testCase.captures.black, white: testCase.captures.white)
    let (effective, adjusted) = applyDeadStones(board, captures, testCase.dead)
    let result = scoreBoard(effective, adjusted, komi: testCase.komi, declaredSekiPoints: testCase.seki)

    expect(result.black == testCase.expect.black, "\(testCase.name): black \(result.black), expected \(testCase.expect.black)")
    expect(result.white == testCase.expect.white, "\(testCase.name): white \(result.white), expected \(testCase.expect.white)")
    expect(result.winner.rawValue == testCase.expect.winner, "\(testCase.name): winner \(result.winner.rawValue), expected \(testCase.expect.winner)")
    expect(result.margin == testCase.expect.margin, "\(testCase.name): margin \(result.margin), expected \(testCase.expect.margin)")
    expect(
        result.blackTerritoryPoints.count == testCase.expect.blackTerritory,
        "\(testCase.name): black territory \(result.blackTerritoryPoints.count), expected \(testCase.expect.blackTerritory)"
    )
    expect(
        result.whiteTerritoryPoints.count == testCase.expect.whiteTerritory,
        "\(testCase.name): white territory \(result.whiteTerritoryPoints.count), expected \(testCase.expect.whiteTerritory)"
    )
}

// A seki the scorer recognises on its own, with nothing marked: the same
// position as the "a genuine seki with one-point eyes" case above, asked a
// question the shared fixtures have no answer for, because the TypeScript
// engine does not report this. Both groups are short of eyes and share the
// two dame between them, so both are in the seki and neither one-point eye
// counts — and the board needs to be able to show which stones those are.
do {
    let board = parseBoard([
        ".B.WW....",
        "BB.W.W...",
        "BBBWWW...",
        ".........",
        ".........",
        ".........",
        ".........",
        ".........",
        ".........",
    ])
    let result = scoreBoard(board, Captures(black: 0, white: 0), komi: 6.5)
    let keys = Set(result.sekiPoints.map { "\($0.x),\($0.y)" })
    expect(result.black == 0 && result.white == 6.5, "seki: neither eye is territory")
    expect(keys.count == 13, "seki: both groups are named, got \(keys.count) stones")
    expect(keys.contains("1,0") && keys.contains("2,2"), "seki: black's stones are among them")
    expect(keys.contains("4,0") && keys.contains("5,2"), "seki: white's stones are among them")

    // An ordinary finished position has no seki in it, so nothing is
    // spotlighted and Seki mode has nothing to say.
    let plain = parseBoard([
        "BBBWWW...",
        "BBBWWW...",
        "BBBWWW...",
        ".........",
        ".........",
        ".........",
        ".........",
        ".........",
        ".........",
    ])
    expect(scoreBoard(plain, Captures(black: 0, white: 0), komi: 6.5).sekiPoints.isEmpty,
           "seki: a position without one names nobody")
}

for testCase in fixtures.handicap {
    let points = handicapPoints(size: testCase.size, handicap: testCase.handicap)
    let label = "handicap \(testCase.size)x\(testCase.size) h\(testCase.handicap)"
    expect(
        points == testCase.points,
        "\(label): placed \(points.map { "(\($0.x),\($0.y))" }.joined(separator: " ")), expected \(testCase.points.map { "(\($0.x),\($0.y))" }.joined(separator: " "))"
    )
    expect(
        defaultKomi(forHandicap: testCase.handicap) == testCase.komi,
        "\(label): komi \(defaultKomi(forHandicap: testCase.handicap)), expected \(testCase.komi)"
    )
}

for testCase in fixtures.clocks {
    let state = ClockState(remainingMs: testCase.state.remainingMs, periodsLeft: testCase.state.periodsLeft)
    let timedOut = hasTimedOut(state, byoyomiSeconds: testCase.byoyomiSeconds, elapsedMs: testCase.elapsedMs)
    let after = deductClock(state, byoyomiSeconds: testCase.byoyomiSeconds, elapsedMs: testCase.elapsedMs)
    let expected = ClockState(remainingMs: testCase.expect.after.remainingMs, periodsLeft: testCase.expect.after.periodsLeft)

    expect(timedOut == testCase.expect.timedOut, "clock \(testCase.name): timedOut \(timedOut), expected \(testCase.expect.timedOut)")
    expect(after == expected, "clock \(testCase.name): left \(after), expected \(expected)")
}

for testCase in fixtures.timeControls {
    let preset = resolveTimeControl(testCase.name)
    if let expected = testCase.preset {
        expect(
            preset?.mainTimeSeconds == expected.mainTimeSeconds
                && preset?.byoyomiSeconds == expected.byoyomiSeconds
                && preset?.byoyomiPeriods == expected.byoyomiPeriods,
            "time control \(testCase.name): resolved to \(String(describing: preset)), expected \(expected)"
        )
    } else {
        expect(preset == nil, "time control \(testCase.name): resolved to \(String(describing: preset)), expected nothing")
    }
}

// The state machine, against the same cases the server is driven through
// by scripts/check-server-flow.mjs.
let flowPath = (fixturePath as NSString).deletingLastPathComponent + "/game-flow.json"
if let flowData = FileManager.default.contents(atPath: flowPath) {
    let flowFixtures = try JSONDecoder().decode(FlowFixtures.self, from: flowData)
    for testCase in flowFixtures.cases {
        let configuration = GameConfiguration(size: testCase.size, handicap: testCase.handicap)
        var events = GameFlow.openingEvents(configuration: configuration)
        var state = GameFlow.replay(events, configuration: configuration)

        expect(
            state.currentColor.rawValue == testCase.opening.currentColor,
            "\(testCase.name) [opening]: currentColor \(state.currentColor.rawValue), expected \(testCase.opening.currentColor)"
        )
        expect(
            state.status.rawValue == testCase.opening.status,
            "\(testCase.name) [opening]: status \(state.status.rawValue), expected \(testCase.opening.status)"
        )

        for (index, action) in testCase.actions.enumerated() {
            let where_ = "\(testCase.name) [action \(index + 1): \(action.type) \(action.color)]"
            let colour: StoneColor = action.color == "black" ? .black : .white
            var thrown: String?
            do {
                let event: GameEvent
                switch action.type {
                case "move":
                    event = try GameFlow.move(
                        Point(x: action.x ?? -1, y: action.y ?? -1),
                        as: colour,
                        in: state,
                        configuration: configuration
                    )
                case "pass":
                    event = try GameFlow.pass(as: colour, in: state)
                default:
                    event = try GameFlow.resign(as: colour, in: state)
                }
                events.append(event)
                state = GameFlow.replay(events, configuration: configuration)
            } catch {
                thrown = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }

            if let rejected = action.expect.rejected {
                expect(thrown == rejected, "\(where_): refused with \(thrown ?? "nothing"), expected \(rejected)")
            } else {
                expect(thrown == nil, "\(where_): unexpectedly refused with \(thrown ?? "")")
            }
            if let status = action.expect.status {
                expect(state.status.rawValue == status, "\(where_): status \(state.status.rawValue), expected \(status)")
            }
            if let colourExpected = action.expect.currentColor {
                expect(
                    state.currentColor.rawValue == colourExpected,
                    "\(where_): currentColor \(state.currentColor.rawValue), expected \(colourExpected)"
                )
            }
            if let shortResult = action.expect.shortResult {
                expect(
                    state.shortResult == shortResult,
                    "\(where_): shortResult \(state.shortResult ?? "nil"), expected \(shortResult)"
                )
            }
            if let endReason = action.expect.endReason {
                expect(
                    state.endReason?.rawValue == endReason,
                    "\(where_): endReason \(state.endReason?.rawValue ?? "nil"), expected \(endReason)"
                )
            }
            if let captures = action.expect.captures {
                expect(
                    state.captures.black == captures.black && state.captures.white == captures.white,
                    "\(where_): captures b\(state.captures.black)/w\(state.captures.white), expected b\(captures.black)/w\(captures.white)"
                )
            }
        }
    }
    print("game-flow cases checked: \(flowFixtures.cases.count)")
}

// The same cases again, but through LocalTransport: store on disk, replay
// from the log, answer in the server's shapes. This is what an offline game
// actually does, so it is checked the way the server is — by playing it.
func runBlocking<T>(_ work: @escaping () async throws -> T) throws -> T {
    let semaphore = DispatchSemaphore(value: 0)
    var outcome: Result<T, Error>!
    Task {
        do { outcome = .success(try await work()) } catch { outcome = .failure(error) }
        semaphore.signal()
    }
    semaphore.wait()
    return try outcome.get()
}

if let flowData = FileManager.default.contents(atPath: flowPath) {
    let flowFixtures = try JSONDecoder().decode(FlowFixtures.self, from: flowData)
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("offline-games-\(UUID().uuidString)")
    let transport = LocalTransport(store: OfflineGameStore(directory: scratch))
    defer { try? FileManager.default.removeItem(at: scratch) }

    for testCase in flowFixtures.cases {
        // Reported, not thrown: a store that cannot create or read a game is
        // a failing case like any other, and crashing here would hide every
        // case after it.
        guard
            let record = try? transport.store.create(
                size: testCase.size,
                handicap: testCase.handicap,
                komi: nil as Double?,
                title: testCase.name
            ),
            let opening = try? runBlocking({ try await transport.state(gameId: record.id) })
        else {
            expect(false, "LocalTransport/\(testCase.name): could not create or read the game back")
            continue
        }
        let gameId = record.id
        let label = "LocalTransport/\(testCase.name)"

        expect(
            opening.currentColor.rawValue == testCase.opening.currentColor,
            "\(label) [opening]: currentColor \(opening.currentColor.rawValue), expected \(testCase.opening.currentColor)"
        )
        expect(
            opening.status == testCase.opening.status,
            "\(label) [opening]: status \(opening.status), expected \(testCase.opening.status)"
        )

        for (index, action) in testCase.actions.enumerated() {
            let where_ = "\(label) [action \(index + 1): \(action.type) \(action.color)]"
            let colour: StoneColor = action.color == "black" ? .black : .white
            var thrown: String?
            do {
                switch action.type {
                case "move":
                    _ = try runBlocking {
                        try await transport.makeMove(gameId: gameId, x: action.x ?? -1, y: action.y ?? -1, color: colour)
                    }
                case "pass":
                    _ = try runBlocking { try await transport.pass(gameId: gameId, color: colour) }
                default:
                    _ = try runBlocking { try await transport.resign(gameId: gameId, color: colour) }
                }
            } catch {
                thrown = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }

            if let rejected = action.expect.rejected {
                expect(thrown == rejected, "\(where_): refused with \(thrown ?? "nothing"), expected \(rejected)")
            } else {
                expect(thrown == nil, "\(where_): unexpectedly refused with \(thrown ?? "")")
            }

            // Re-read from the store every time, so this checks what was
            // persisted rather than anything held in memory.
            guard let state = try? runBlocking({ try await transport.state(gameId: gameId) }) else {
                expect(false, "\(where_): the game could not be read back from the store")
                continue
            }
            if let status = action.expect.status {
                expect(state.status == status, "\(where_): status \(state.status), expected \(status)")
            }
            if let colourExpected = action.expect.currentColor {
                expect(
                    state.currentColor.rawValue == colourExpected,
                    "\(where_): currentColor \(state.currentColor.rawValue), expected \(colourExpected)"
                )
            }
            if let shortResult = action.expect.shortResult {
                expect(
                    state.shortResult == shortResult,
                    "\(where_): shortResult \(state.shortResult ?? "nil"), expected \(shortResult)"
                )
            }
            if let captures = action.expect.captures {
                expect(
                    state.captures.black == captures.black && state.captures.white == captures.white,
                    "\(where_): captures b\(state.captures.black)/w\(state.captures.white), expected b\(captures.black)/w\(captures.white)"
                )
            }
        }
    }
    print("LocalTransport checked against the same \(flowFixtures.cases.count) cases")
}

// "Continue playing" on the device: a new game from a chosen move of a
// finished one. Mirrors scripts/check-server-continue.mjs.
do {
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("offline-continue-\(UUID().uuidString)")
    let transport = LocalTransport(store: OfflineGameStore(directory: scratch))
    defer { try? FileManager.default.removeItem(at: scratch) }

    func refused(_ id: String, _ moveNumber: Int) -> Bool {
        (try? runBlocking { try await transport.continueGame(gameId: id, moveNumber: moveNumber) }) == nil
    }
    func carriedOn(_ id: String, _ moveNumber: Int) throws -> (state: GameState, moves: [HistoryEntry]) {
        let next = try runBlocking { try await transport.continueGame(gameId: id, moveNumber: moveNumber) }
        expect(next != id, "continue: no new game was made")
        return (
            try runBlocking { try await transport.state(gameId: next) },
            try runBlocking { try await transport.history(gameId: next) }.moves
        )
    }

    let game = try transport.store.create(size: 9, handicap: 0, komi: 5.5, title: "Branch me", blackName: "Ada")
    _ = try runBlocking { try await transport.makeMove(gameId: game.id, x: 2, y: 2, color: .black) }
    _ = try runBlocking { try await transport.makeMove(gameId: game.id, x: 6, y: 6, color: .white) }
    _ = try runBlocking { try await transport.makeMove(gameId: game.id, x: 4, y: 4, color: .black) }
    expect(refused(game.id, 3), "continue: an unfinished game was continued")
    _ = try runBlocking { try await transport.resign(gameId: game.id, color: .white) }
    let original = try runBlocking { try await transport.history(gameId: game.id) }.moves

    let fromEnd = try carriedOn(game.id, 4)
    expect(fromEnd.state.status == "in_progress", "continue: after dropping the resignation: \(fromEnd.state.status)")
    expect(fromEnd.state.board == original[3].board, "continue: not the position before the resignation")
    expect(fromEnd.state.currentColor == .white && fromEnd.moves.count == 4, "continue: turn or moves differ")
    expect(
        fromEnd.state.komi == 5.5 && fromEnd.state.title == "Branch me" && fromEnd.state.blackUsername == "Ada",
        "continue: the settings were not kept"
    )
    expect(try runBlocking { try await transport.history(gameId: game.id) }.moves.count == 5, "continue: the original changed")
    let middle = try carriedOn(game.id, 1)
    expect(middle.state.board == original[1].board && middle.state.currentColor == .white, "continue: from move 1")
    let blank = try carriedOn(game.id, 0)
    expect(blank.moves.count == 1 && blank.state.currentColor == .black, "continue: from the start")

    // Handicap stones are not a move, and the passes that ended play go.
    let counted = try transport.store.create(size: 9, handicap: 2, komi: 0.5, title: nil)
    _ = try runBlocking { try await transport.makeMove(gameId: counted.id, x: 4, y: 4, color: .white) }
    _ = try runBlocking { try await transport.pass(gameId: counted.id, color: .black) }
    _ = try runBlocking { try await transport.pass(gameId: counted.id, color: .white) }
    _ = try runBlocking { try await transport.finalizeScoring(gameId: counted.id, deadPoints: [], sekiPoints: []) }
    let replayable = try carriedOn(counted.id, 3)
    expect(
        replayable.state.status == "in_progress" && replayable.state.currentColor == .black && replayable.moves.count == 2,
        "continue: after the passes: \(replayable.state.status)/\(replayable.moves.count)"
    )
    let onePass = try carriedOn(counted.id, 2)
    expect(onePass.state.currentColor == .white && onePass.moves.count == 3, "continue: after one pass")
    let placed = try carriedOn(counted.id, 0)
    expect(placed.moves.count == 1 && placed.state.currentColor == .white, "continue: the handicap stones")

    let nearby = try transport.store.create(size: 9, handicap: 0, komi: 6.5, title: nil, hostColor: .black)
    _ = try runBlocking { try await transport.resign(gameId: nearby.id, color: .black) }
    expect(refused(nearby.id, 0), "continue: a nearby game was continued")

    // A game the server played against KataGo goes on with the computer on
    // this device. Stand-in: a finished computer game, read back as a
    // server would give it (its state and its history).
    let served = try transport.store.create(
        size: 9, handicap: 0, komi: 6.5, title: "Served", blackName: "Ada", whiteName: "KataGo 5k",
        computer: ComputerSeat(rank: "5k", colour: .white)
    )
    _ = try runBlocking { try await transport.makeMove(gameId: served.id, x: 2, y: 2, color: .black) }
    _ = try runBlocking { try await transport.makeMove(gameId: served.id, x: 6, y: 6, color: .white) }
    _ = try runBlocking { try await transport.makeMove(gameId: served.id, x: 4, y: 4, color: .black) }
    _ = try runBlocking { try await transport.resign(gameId: served.id, color: .white) }
    let servedState = try runBlocking { try await transport.state(gameId: served.id) }
    let servedHistory = try runBlocking { try await transport.history(gameId: served.id) }
    expect(LocalTransport.canContinueOnDevice(servedState), "continue on device: not offered for a KataGo game")
    let taken = try runBlocking { try transport.continueServerGame(servedState, history: servedHistory, moveNumber: 4) }
    let takenRecord = try transport.store.load(taken)
    expect(
        takenRecord.computer == ComputerSeat(rank: "5k", colour: .white) && takenRecord.myColor == .black,
        "continue on device: the computer's seat"
    )
    expect(takenRecord.gameEvents.count == 3 && takenRecord.title == "Served", "continue on device: the moves or title")
    expect(
        takenRecord.blackName == "Ada" && takenRecord.whiteName == "KataGo 5k",
        "continue on device: the names \(takenRecord.blackName ?? "-")/\(takenRecord.whiteName ?? "-")"
    )
    let earlier = try runBlocking { try transport.continueServerGame(servedState, history: servedHistory, moveNumber: 1) }
    expect(try transport.store.load(earlier).gameEvents.count == 1, "continue on device: from move 1")
    expect(!LocalTransport.canContinueOnDevice(try runBlocking { try await transport.state(gameId: game.id) }), "continue on device: a plain game was offered")
}

// A quick game for a preset played on the phone: offline, nearby, the computer.
do {
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("offline-preset-\(UUID().uuidString)")
    let store = OfflineGameStore(directory: scratch)
    defer { try? FileManager.default.removeItem(at: scratch) }

    var preset = QuickGamePreset.fallback
    preset.size = 13
    preset.komi = 5.5
    expect(!preset.isOnDevice, "preset: the default mode is a server one")
    expect(QuickGamePreset.deviceModes.allSatisfy { mode in var p = preset; p.mode = mode; return p.isOnDevice }, "preset: device modes")
    expect(["local", "remote", "katago"].allSatisfy { mode in var p = preset; p.mode = mode; return !p.isOnDevice }, "preset: server modes")

    // The quick game offered to somebody who never saved one: it has to be
    // a game this phone can start by itself, and one worth starting.
    let standing = QuickGamePreset.deviceFallback
    expect(standing.isOnDevice, "preset: the phone's default is a game it plays itself")
    // A small board, and otherwise the settings the web client's own form
    // opens on (server.ts's DEFAULT_QUICK_GAME_PRESET): the two clients
    // differ in the mode and nothing else. The clock among them is never
    // kept — a game on the phone has nowhere to hold one — which is why
    // neither form offers it for these modes.
    expect(standing.size == 9 && standing.handicap == 0 && standing.komi == 6.5
            && standing.timeControl == "standard" && standing.color == "black",
           "preset: the phone's default is a small board on the web client's settings")
    expect(standing.katagoRank == KataGo.weakestRank && KataGo.ranks.contains(KataGo.weakestRank),
           "preset: the phone's default plays the weakest rank there is")
    expect(!standing.shakeToPlay, "preset: a default nobody saved does not turn the gesture on")

    // The same default reached the other way: an account that never saved a
    // preset is answered with the server's own, and this app puts its own
    // game in place of the mode. Only the mode and the level it implies —
    // and in a build without the networks, not even those.
    var serverDefault = QuickGamePreset.fallback
    serverDefault.mode = "local"
    serverDefault.saved = false
    let appDefault = serverDefault.withThisAppsDefaultMode()
    if ComputerOpponent.isAvailable {
        expect(appDefault.mode == "computer" && appDefault.katagoRank == KataGo.weakestRank,
               "preset: the app's own default game is the computer on this phone")
    } else {
        expect(appDefault == serverDefault, "preset: without the networks the server's default stands")
    }
    expect(appDefault.size == serverDefault.size && appDefault.komi == serverDefault.komi
            && appDefault.handicap == serverDefault.handicap
            && appDefault.timeControl == serverDefault.timeControl
            && appDefault.color == serverDefault.color,
           "preset: the app's own default changes the mode and nothing else")

    preset.mode = "offline"
    let offline = try store.create(from: preset, myName: "Ada")
    expect(offline.size == 13 && offline.komi == 5.5 && offline.computer == nil && offline.hostColor == nil, "preset offline: settings")
    expect(offline.blackName == "Ada" && offline.whiteName == "Ada", "preset offline: both seats are the person")
    let unnamed = try store.create(from: preset, myName: nil)
    expect(unnamed.blackName == nil && unnamed.whiteName == nil, "preset offline: no name")

    preset.mode = "computer"
    preset.katagoRank = "3k"
    preset.color = "white"
    preset.handicap = 3
    let vsWhite = try store.create(from: preset, title: "Quick", myName: "Ada")
    expect(vsWhite.computer == ComputerSeat(rank: "3k", colour: .black) && vsWhite.myColor == .white, "preset computer: the person takes white")
    expect(vsWhite.handicap == 3 && vsWhite.title == "Quick", "preset computer: handicap or title")
    expect(vsWhite.gameEvents.count == 1 && { if case .handicap(let points) = vsWhite.gameEvents[0] { return points.count == 3 } else { return false } }(),
           "preset computer: a handicap game starts with its stones")
    expect(vsWhite.blackName == "KataGo 3k" && vsWhite.whiteName == "Ada", "preset computer: names")
    preset.color = "black"
    preset.katagoRank = nil
    let vsBlack = try store.create(from: preset, myName: "Ada")
    expect(vsBlack.computer == ComputerSeat(rank: KataGo.defaultRank, colour: .white), "preset computer: the default rank")
    preset.color = "random"
    var seen = Set<StoneColor>()
    for _ in 0..<40 {
        let game = try store.create(from: preset, myName: "Ada")
        let computer = game.computer!.colour
        seen.insert(computer)
        expect(
            (computer == .black ? game.blackName : game.whiteName) == "KataGo \(KataGo.defaultRank)"
                && (computer == .black ? game.whiteName : game.blackName) == "Ada",
            "preset computer: random colour and names disagree"
        )
    }
    expect(seen.count == 2, "preset computer: random never picked both colours in 40 games")

    preset.mode = "nearby"
    preset.color = "white"
    preset.handicap = 2
    let nearby = try store.create(from: preset, myName: "Ada")
    expect(nearby.hostColor == .white && nearby.whiteName == "Ada" && nearby.blackName == nil, "preset nearby: the host's seat")
    expect(nearby.handicap == 2 && nearby.computer == nil, "preset nearby: handicap or computer")

    // The arena the preset stamps on every game it starts has to still be
    // an arena once the game is read back, and not merely sit in the
    // record: the chip is drawn from what the transport answers.
    preset.arena = "KataGo 18k"
    let stamped = try store.create(from: preset, myName: "Ada")
    expect(stamped.tagList == ["KataGo 18k"] && stamped.arena == "KataGo 18k",
           "preset: the arena is stamped on the game it starts")
    let reread = try runBlocking { try await LocalTransport(store: store).state(gameId: stamped.id) }
    expect(reread.arena == "KataGo 18k" && reread.isArena("katago 18k"),
           "preset: and reaches the game's own view as an arena, not an ordinary tag")
    expect(reread.tagList == ["KataGo 18k"], "preset: the arena is among the tags too")
}

// A clock on a game this phone keeps: it starts full and parked, runs only
// while the board is open, charges the side that was thinking, and ends the
// game when a side's whole budget is gone.
do {
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("offline-clock-\(UUID().uuidString)")
    let store = OfflineGameStore(directory: scratch)
    let transport = LocalTransport(store: store)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let standard = timeControlPresets[.standard]!
    func now() -> Int { Int(Date().timeIntervalSince1970 * 1000) }

    var preset = QuickGamePreset.deviceFallback
    preset.mode = "offline"
    preset.size = 9
    preset.timeControl = "standard"
    let game = try store.create(from: preset, myName: "Ada")
    let fresh = try store.load(game.id).clock
    expect(
        fresh?.timeControl == .standard
            && fresh?.black.remainingMs == standard.mainTimeSeconds * 1000
            && fresh?.white.remainingMs == standard.mainTimeSeconds * 1000
            && fresh?.black.periodsLeft == standard.byoyomiPeriods,
        "device clock: both sides start on the whole time control"
    )
    expect(fresh?.startedAt == nil, "device clock: a new game's clock is parked")
    expect(try runBlocking { try await transport.state(gameId: game.id) }.turnStartedAt == nil,
           "device clock: a parked clock is not ticking")

    // Nothing was charged for the time the game sat there parked.
    try transport.resumeClock(gameId: game.id)
    expect(try store.load(game.id).clock?.startedAt != nil, "device clock: opening the board starts it")
    expect(try store.load(game.id).clock?.black.remainingMs == standard.mainTimeSeconds * 1000,
           "device clock: time spent away from the board is not charged")

    // Black has been thinking for a minute, and the minute is Black's.
    var thinking = try store.load(game.id)
    thinking.clock?.startedAt = now() - 60_000
    try store.save(thinking)
    _ = try runBlocking { try await transport.makeMove(gameId: game.id, x: 2, y: 2, color: .black) }
    let charged = try store.load(game.id).clock
    let spent = standard.mainTimeSeconds * 1000 - (charged?.black.remainingMs ?? 0)
    expect(spent >= 60_000 && spent < 62_000, "device clock: the mover is charged their own thinking, not the other side (\(spent)ms)")
    expect(charged?.white.remainingMs == standard.mainTimeSeconds * 1000, "device clock: the side that was waiting pays nothing")

    // Parking charges the turn so far and stops.
    var midTurn = try store.load(game.id)
    midTurn.clock?.startedAt = now() - 30_000
    try store.save(midTurn)
    try transport.parkClock(gameId: game.id)
    let parked = try store.load(game.id).clock
    let whiteSpent = standard.mainTimeSeconds * 1000 - (parked?.white.remainingMs ?? 0)
    expect(parked?.startedAt == nil, "device clock: leaving the board parks it")
    expect(whiteSpent >= 30_000 && whiteSpent < 32_000, "device clock: parking charges the turn so far (\(whiteSpent)ms)")

    // Paying as it goes: charging mid-turn moves what is owed onto the
    // clock without changing what the clock reads, so the board can do it
    // on a tick and an app that dies owes only the last few seconds.
    try transport.resumeClock(gameId: game.id)
    var running = try store.load(game.id)
    let beforeSaving = running.clock?.white.remainingMs ?? 0
    running.clock?.startedAt = now() - 20_000
    try store.save(running)
    try transport.saveClock(gameId: game.id)
    let saved = try store.load(game.id).clock
    let savedSpent = beforeSaving - (saved?.white.remainingMs ?? 0)
    expect(savedSpent >= 20_000 && savedSpent < 22_000,
           "device clock: a save charges the turn so far (\(savedSpent)ms)")
    expect(saved?.startedAt != nil, "device clock: and the turn goes on from this moment")
    let afterSaving = try runBlocking { try await transport.state(gameId: game.id) }
    let readsAs = (afterSaving.whiteTimeRemainingMs ?? 0) - (now() - (afterSaving.turnStartedAt ?? 0))
    expect(readsAs >= beforeSaving - 22_000 && readsAs <= beforeSaving - 20_000,
           "device clock: and the clock still reads the same (\(readsAs)ms)")

    // In byoyomi, a period only counts once it has gone by in full — and
    // nothing short of a move gives the part-used one back. Reading the
    // board, saving on a tick, and leaving and coming back all have to
    // leave that part-used period exactly where it was; each of them used
    // to hand out a fresh one.
    let byoyomiMs = standard.byoyomiSeconds * 1000
    var inByoyomi = try store.load(game.id)
    inByoyomi.clock?.white = ClockState(remainingMs: 0, periodsLeft: 5)
    inByoyomi.clock?.startedAt = now() - 2 * byoyomiMs - 10_000
    try store.save(inByoyomi)
    try transport.saveClock(gameId: game.id)
    let counted = try store.load(game.id).clock
    expect(counted?.white.periodsLeft == 3, "device clock: byoyomi periods gone by in full are charged")
    let usedOfPeriod = now() - (counted?.startedAt ?? 0)
    expect(usedOfPeriod >= 10_000 && usedOfPeriod < 12_000,
           "device clock: the period being used is not charged, and goes on being used (\(usedOfPeriod)ms)")

    try transport.parkClock(gameId: game.id)
    let pausedMidPeriod = try store.load(game.id).clock
    expect(pausedMidPeriod?.periodUsedMs ?? 0 >= 10_000 && pausedMidPeriod?.periodUsedMs ?? 0 < 12_000,
           "device clock: leaving the board keeps the part of the period already used")
    expect(pausedMidPeriod?.white.periodsLeft == 3, "device clock: and takes no period for it")
    try transport.resumeClock(gameId: game.id)
    let resumedMidPeriod = try store.load(game.id).clock
    let backWhereItWas = now() - (resumedMidPeriod?.startedAt ?? 0)
    expect(backWhereItWas >= 10_000 && backWhereItWas < 12_000,
           "device clock: and takes that period up where it was, not afresh (\(backWhereItWas)ms)")
    expect(resumedMidPeriod?.periodUsedMs == nil, "device clock: once taken up it is not kept twice")

    // A move is the one thing that does give the period back.
    _ = try runBlocking { try await transport.makeMove(gameId: game.id, x: 6, y: 6, color: .white) }
    let afterMoving = try store.load(game.id).clock
    expect(afterMoving?.white.periodsLeft == 3, "device clock: moving inside a period costs nothing")
    expect(now() - (afterMoving?.startedAt ?? 0) < 2_000, "device clock: and the next turn starts a fresh period")
    // Back to White to move, which is what the expiry below is written for.
    _ = try runBlocking { try await transport.makeMove(gameId: game.id, x: 5, y: 5, color: .black) }

    // The whole budget gone — main time and every byoyomi period — ends it.
    var expired = try store.load(game.id)
    let budget = totalBudgetMs(expired.clock!.white, byoyomiSeconds: standard.byoyomiSeconds)
    expired.clock?.startedAt = now() - budget - 1_000
    try store.save(expired)
    let finished = try runBlocking { try await transport.state(gameId: game.id) }
    expect(finished.status == GameStatus.finished.rawValue, "device clock: running out ends the game")
    expect(finished.shortResult == "B+T", "device clock: the other side wins on time, said as SGF says it")
    expect(try store.load(game.id).isFinished, "device clock: a timed-out game reads as finished")
    expect(try store.load(game.id).summary.shortResult == "B+T", "device clock: the list says so too")
    expect(
        (try? runBlocking { try await transport.makeMove(gameId: game.id, x: 4, y: 4, color: .white) }) == nil,
        "device clock: no move lands after the clock has gone"
    )

    // A game lost on time can still be carried on — the log says nothing
    // about a clock running out, so continuing has to read the result kept
    // beside it — and what carries on has no clock of its own.
    let carriedOn = try runBlocking { try await transport.continueGame(gameId: game.id, moveNumber: 0) }
    expect(try store.load(carriedOn).continuedFrom == game.id, "device clock: a game lost on time can be continued")
    expect(try store.load(carriedOn).clock == nil, "device clock: and the continuation has no clock")

    // An untimed game keeps none of it.
    preset.timeControl = nil
    let untimed = try store.create(from: preset, myName: "Ada")
    expect(try store.load(untimed.id).clock == nil, "device clock: an unlimited game has no clock at all")
    expect(try runBlocking { try await transport.state(gameId: untimed.id) }.mainTimeSeconds == nil,
           "device clock: and the board is told there is none")

    // And so does a preset still asking for a day a move, which the forms
    // no longer offer for a game kept here.
    preset.timeControl = "correspondence"
    let perDay = try store.create(from: preset, myName: "Ada")
    expect(try store.load(perDay.id).clock == nil, "device clock: 24h a move keeps no clock here either")
}

// Tags kept on the device: the server's rules, the record, the summary, the
// state, the publish body and the picker's vocabulary.
do {
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("offline-tags-\(UUID().uuidString)")
    let store = OfflineGameStore(directory: scratch)
    defer { try? FileManager.default.removeItem(at: scratch) }

    expect(OfflineGameStore.cleanTag("  two   words ") == "two words", "tag: whitespace collapses")
    expect(OfflineGameStore.cleanTag("kyu_5-open") == "kyu_5-open", "tag: allowed punctuation")
    expect(OfflineGameStore.cleanTag("zażółć") == "zażółć", "tag: letters of any script")
    expect(OfflineGameStore.cleanTag("") == nil && OfflineGameStore.cleanTag("   ") == nil, "tag: empty")
    expect(OfflineGameStore.cleanTag("-start") == nil && OfflineGameStore.cleanTag("_start") == nil, "tag: must start with a letter or number")
    expect(OfflineGameStore.cleanTag("no!") == nil && OfflineGameStore.cleanTag("a/b") == nil, "tag: other punctuation")
    expect(OfflineGameStore.cleanTag(String(repeating: "a", count: 16)) != nil, "tag: sixteen characters")
    expect(OfflineGameStore.cleanTag(String(repeating: "a", count: 17)) == nil, "tag: seventeen characters")

    let game = try store.create(size: 9, handicap: 0, komi: 6.5, title: nil, blackName: "Ada")
    expect(game.tagList.isEmpty && game.summary.tagList.isEmpty, "tags: a new game has none")

    // A row can say that a game is on this phone and nowhere else, which is
    // true of every game kept here until it is published.
    expect(game.summary.isUnpublished == true, "publish: a game the server has not been told about")
    var sent = game
    sent.publishedGameId = "server-side-id"
    expect(sent.summary.isUnpublished == false, "publish: and not once it has been")
    expect(try store.addTag(game.id, " Club  night ").tags == ["Club night"], "tags: add")
    expect(try store.addTag(game.id, "club NIGHT").tags == ["Club night"], "tags: same tag in another case")
    expect(try store.addTag(game.id, "blitz").tags == ["Club night", "blitz"], "tags: order kept")
    expect((try? store.addTag(game.id, "bad!")) == nil, "tags: an invalid tag was added")
    expect(try store.load(game.id).tagList == ["Club night", "blitz"], "tags: not kept")
    expect(try store.load(game.id).summary.tagList == ["Club night", "blitz"], "tags: not in the summary")
    let tagged = try runBlocking { try await LocalTransport(store: store).state(gameId: game.id) }
    expect(tagged.tagList == ["Club night", "blitz"], "tags: not in the game state")
    expect(tagged.arena == nil, "tags: a game in no arena says so")
    expect(try store.removeTag(game.id, "CLUB night").tags == ["blitz"], "tags: remove ignores case")
    let afterLast = try store.removeTag(game.id, "blitz")
    let storedAfterLast = try store.load(game.id)
    expect(afterLast.tags.isEmpty && storedAfterLast.tags == nil, "tags: last one removed")

    for n in 1...12 { _ = try store.addTag(game.id, "tag\(n)") }
    expect((try? store.addTag(game.id, "one more")) == nil, "tags: a thirteenth was added")
    expect(try store.addTag(game.id, "TAG3").tags.count == 12, "tags: an existing tag at the cap is fine")

    // One arena to a game. The second is refused rather than replacing the
    // first, and taking the first off is what makes room.
    let arenaGame = try store.create(size: 9, handicap: 0, komi: 6.5, title: nil, blackName: "Ada", whiteName: "Ada")
    let firstArena = try store.addTag(arenaGame.id, "KataGo 18k", kind: .arena)
    expect(firstArena.arena == "KataGo 18k", "arena: not recorded")
    expect(firstArena.isArena("katago 18k"), "arena: not matched whatever its case")
    expect((try? store.addTag(arenaGame.id, "KataGo 9k", kind: .arena)) == nil, "arena: a second was added")
    // An ordinary tag is not refused by a game that has an arena.
    expect(try store.addTag(arenaGame.id, "evening").arena == "KataGo 18k", "arena: lost to an ordinary tag")
    expect(try store.removeTag(arenaGame.id, "KATAGO 18k").arena == nil, "arena: not given up")
    expect(try store.addTag(arenaGame.id, "KataGo 9k", kind: .arena).arena == "KataGo 9k", "arena: no room after all")

    // A word is one sort of tag everywhere: moving it moves it on every
    // game that carries it, and promoting one is refused while another
    // arena stands in its way.
    expect(store.arenaWords().contains("katago 9k"), "arena: not in the vocabulary")
    expect((try? store.setTagKind("evening", .arena)) == nil, "arena: promoted into a clash")
    try store.setTagKind("KataGo 9k", .other)
    expect(try store.load(arenaGame.id).arena == nil, "arena: demoting left it on the game")
    try store.setTagKind("evening", .arena)
    expect(try store.load(arenaGame.id).arena == "evening", "arena: promoting missed the game")
    expect(
        store.tagSuggestions().first { $0.tag == "evening" }?.kind == .arena,
        "arena: the vocabulary disagrees with the games"
    )

    // They go up with the game.
    let body = try store.load(game.id).publishedBody(tags: try store.load(game.id).tagList)
    expect(body.tags.count == 12 && body.tags.first == "tag1", "tags: not in the publish body")

    // A preset's tags are on the game made from it, and the picker offers
    // what the games here already carry, most used first.
    var preset = QuickGamePreset.fallback
    preset.mode = "offline"
    // A preset carries one tag and it is an arena, so the game made from it
    // joins that arena rather than merely being labelled.
    preset.arena = "club"
    let fromPreset = try store.create(from: preset, myName: "Ada")
    expect(fromPreset.tagList == ["club"], "tags: not carried from the preset")
    expect(fromPreset.arena == "club", "arena: the preset's was not the game's")
    let vocabulary = store.tagSuggestions()
    expect(vocabulary.contains { $0.tag == "club" && $0.kind == .arena }, "arena: the preset's is not offered as one")
    expect(vocabulary.first?.count ?? 0 >= vocabulary.last?.count ?? 0, "tags: most used first")

    // The list's search finds a game by title or tag.
    var searchable = try store.create(size: 9, handicap: 0, komi: 6.5, title: "Sunday Ladder", blackName: "Ada", whiteName: "KataGo 5k")
    searchable.tags = ["blitz", "Club night"]
    expect(searchable.matches("ladder") && searchable.matches("SUNDAY"), "search: title")
    expect(!searchable.matches("ada") && !searchable.matches("katago"), "search: players are not searched here")
    expect(searchable.matches("club") && searchable.matches("NIGHT") && searchable.matches("bl"), "search: tag")
    expect(!searchable.matches("chess"), "search: nothing else")
}
// What a line of details and a name look like, and whose seat a game started
// signed out belongs to once it is kept on an account.
do {
    expect(timeDetail(nil) == "time ∞" && timeDetail(.standard) == "time 10m" && timeDetail(.correspondence) == "time 24h/move", "time detail: the wording")
    expect(playerLabel("katago", katagoRank: "5k") == "KataGo 5k", "name: katago with its rank")
    expect(playerLabel("katago", katagoRank: nil) == "katago" && playerLabel("Ada", katagoRank: "5k") == "Ada", "name: katago without a rank, a person")
    expect(playerLabel(nil, katagoRank: "5k") == nil, "name: nobody")

    let scratch = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("offline-claim-\(UUID().uuidString)")
    let store = OfflineGameStore(directory: scratch)
    defer { try? FileManager.default.removeItem(at: scratch) }

    let vsBlack = try store.create(
        size: 9, handicap: 0, komi: 6.5, title: nil, blackName: "KataGo 5k", whiteName: nil,
        computer: ComputerSeat(rank: "5k", colour: .black)
    )
    try store.claimSeats(vsBlack.id, for: "Ada")
    var claimed = try store.load(vsBlack.id)
    expect(claimed.blackName == "KataGo 5k" && claimed.whiteName == "Ada", "claim: the person's seat against black: \(claimed.blackName ?? "-")/\(claimed.whiteName ?? "-")")
    expect(claimed.updatedAt == vsBlack.updatedAt, "claim: naming a seat counted as a change")
    try store.claimSeats(vsBlack.id, for: "Someone else")
    claimed = try store.load(vsBlack.id)
    expect(claimed.whiteName == "Ada", "claim: a name already there was replaced")

    let vsWhite = try store.create(
        size: 9, handicap: 0, komi: 6.5, title: nil, blackName: nil, whiteName: "KataGo 3d",
        computer: ComputerSeat(rank: "3d", colour: .white)
    )
    try store.claimSeats(vsWhite.id, for: "Ada")
    claimed = try store.load(vsWhite.id)
    expect(claimed.blackName == "Ada" && claimed.whiteName == "KataGo 3d" && claimed.personName == "Ada", "claim: the person's seat against white")

    let byHand = try store.create(size: 9, handicap: 0, komi: 6.5, title: nil)
    try store.claimSeats(byHand.id, for: "Ada")
    claimed = try store.load(byHand.id)
    expect(claimed.blackName == "Ada" && claimed.whiteName == "Ada", "claim: both seats of a game played by hand")

    let nearby = try store.create(size: 9, handicap: 0, komi: 6.5, title: nil, blackName: "Host", hostColor: .black)
    try store.claimSeats(nearby.id, for: "Ada")
    claimed = try store.load(nearby.id)
    expect(claimed.blackName == "Host" && claimed.whiteName == nil, "claim: a nearby game was named")
    try store.claimSeats(byHand.id, for: "")
}

// And once more with two devices: the guest's half of the game goes over a
// link to the host, which referees it with the very same LocalTransport. The
// link here is a pair of in-memory ends rather than MultipeerConnectivity —
// what is being checked is the protocol and the host's authority, and those
// are the same whichever wire carries the bytes.
final class LoopbackLink: PeerLink {
    var onReceive: ((Data) -> Void)?
    weak var other: LoopbackLink?

    func send(_ data: Data) throws {
        // Delivered off this call, the way a real link does it: a host that
        // only works when its answer arrives synchronously isn't a host.
        let destination = other
        DispatchQueue.global().async { destination?.onReceive?(data) }
    }
}

if let flowData = FileManager.default.contents(atPath: flowPath) {
    let flowFixtures = try JSONDecoder().decode(FlowFixtures.self, from: flowData)
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("peer-games-\(UUID().uuidString)")
    let hostTransport = LocalTransport(store: OfflineGameStore(directory: scratch))
    defer { try? FileManager.default.removeItem(at: scratch) }

    // The host takes white throughout, so black's moves in every fixture
    // arrive over the link and white's are played on the host itself —
    // which is exactly the shape of a real game between two devices.
    let guestColor = StoneColor.black

    for testCase in flowFixtures.cases {
        let hostEnd = LoopbackLink()
        let guestEnd = LoopbackLink()
        hostEnd.other = guestEnd
        guestEnd.other = hostEnd

        guard
            let record = try? hostTransport.store.create(
                size: testCase.size,
                handicap: testCase.handicap,
                komi: nil as Double?,
                title: testCase.name,
                hostColor: .white
            )
        else {
            expect(false, "PeerTransport/\(testCase.name): could not create the game")
            continue
        }
        let gameId = record.id
        let label = "PeerTransport/\(testCase.name)"

        let host = PeerHostService(transport: hostTransport, gameId: gameId, guestColor: guestColor, link: hostEnd)
        let client = PeerClient()
        let guest = PeerTransport(client: client)
        _ = try runBlocking { await client.attach(guestEnd) }

        guard let opening = try? runBlocking({ try await guest.state(gameId: gameId) }) else {
            expect(false, "\(label) [opening]: the guest could not read the game")
            continue
        }
        expect(
            opening.currentColor.rawValue == testCase.opening.currentColor,
            "\(label) [opening]: currentColor \(opening.currentColor.rawValue), expected \(testCase.opening.currentColor)"
        )
        // The host answers from the guest's side, not its own.
        expect(
            opening.myColor == .black,
            "\(label) [opening]: myColor \(opening.myColor?.rawValue ?? "nil"), expected black"
        )

        for (index, action) in testCase.actions.enumerated() {
            let where_ = "\(label) [action \(index + 1): \(action.type) \(action.color)]"
            let colour: StoneColor = action.color == "black" ? .black : .white
            // Each side plays its own stones: the guest's over the link, the
            // host's on the host.
            let transport: GameTransport = colour == guestColor ? guest : hostTransport
            var thrown: String?
            do {
                switch action.type {
                case "move":
                    _ = try runBlocking {
                        try await transport.makeMove(gameId: gameId, x: action.x ?? -1, y: action.y ?? -1, color: colour)
                    }
                case "pass":
                    _ = try runBlocking { try await transport.pass(gameId: gameId, color: colour) }
                default:
                    _ = try runBlocking { try await transport.resign(gameId: gameId, color: colour) }
                }
            } catch {
                thrown = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }

            if let rejected = action.expect.rejected {
                expect(thrown == rejected, "\(where_): refused with \(thrown ?? "nothing"), expected \(rejected)")
            } else {
                expect(thrown == nil, "\(where_): unexpectedly refused with \(thrown ?? "")")
            }

            // Read back through the link every time: what the guest can see
            // is what the host has saved.
            guard let state = try? runBlocking({ try await guest.state(gameId: gameId) }) else {
                expect(false, "\(where_): the guest could not read the game back")
                continue
            }
            if let status = action.expect.status {
                expect(state.status == status, "\(where_): status \(state.status), expected \(status)")
            }
            if let colourExpected = action.expect.currentColor {
                expect(
                    state.currentColor.rawValue == colourExpected,
                    "\(where_): currentColor \(state.currentColor.rawValue), expected \(colourExpected)"
                )
            }
            if let shortResult = action.expect.shortResult {
                expect(
                    state.shortResult == shortResult,
                    "\(where_): shortResult \(state.shortResult ?? "nil"), expected \(shortResult)"
                )
            }
            if let captures = action.expect.captures {
                expect(
                    state.captures.black == captures.black && state.captures.white == captures.white,
                    "\(where_): captures b\(state.captures.black)/w\(state.captures.white), expected b\(captures.black)/w\(captures.white)"
                )
            }
        }

        // Keeps the host alive until the case is done — nothing else holds
        // it, and a deallocated host answers nobody.
        _ = host
    }
    print("PeerTransport checked against the same \(flowFixtures.cases.count) cases, host refereeing")

    // What the fixtures can't show, because a rules refusal would hide it:
    // the host refusing the guest the host's own stones at a moment when the
    // rules would have allowed the move. A guest running a tampered-with app
    // gets no further than a well-behaved one.
    func expectRefusal(_ what: String, _ work: @escaping () async throws -> Void) {
        var refusal: String?
        do {
            try runBlocking(work)
        } catch {
            refusal = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        expect(
            refusal == "Those aren't your stones to play.",
            "PeerTransport/[\(what)]: refused with \(refusal ?? "nothing"), expected the host to refuse it"
        )
    }

    let hostEnd = LoopbackLink()
    let guestEnd = LoopbackLink()
    hostEnd.other = guestEnd
    guestEnd.other = hostEnd

    if let record = try? hostTransport.store.create(
        size: 9,
        handicap: 0,
        komi: nil as Double?,
        title: "authority",
        hostColor: .white
    ) {
        let gameId = record.id
        let host = PeerHostService(transport: hostTransport, gameId: gameId, guestColor: .black, link: hostEnd)
        let client = PeerClient()
        let guest = PeerTransport(client: client)
        _ = try runBlocking { await client.attach(guestEnd) }

        // Black's move is the guest's to make, and it lands.
        var played: String?
        do {
            _ = try runBlocking { _ = try await guest.makeMove(gameId: gameId, x: 2, y: 2, color: .black) }
        } catch {
            played = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        expect(played == nil, "PeerTransport/[guest plays its own colour]: refused with \(played ?? "")")

        // It is now white's turn, so nothing but the host's authority stands
        // between the guest and white's stones.
        expectRefusal("guest plays white on white's turn") {
            _ = try await guest.makeMove(gameId: gameId, x: 4, y: 4, color: .white)
        }
        expectRefusal("guest passes as white") { _ = try await guest.pass(gameId: gameId, color: .white) }
        // Resigning is allowed off-turn, so this one is refused on colour
        // alone — a guest must not be able to resign the host's game.
        expectRefusal("guest resigns as white") { _ = try await guest.resign(gameId: gameId, color: .white) }
        expectRefusal("guest asks whether white may play") {
            let validation = try await guest.validateMove(gameId: gameId, x: 4, y: 4, color: .white)
            guard validation.valid else { throw PeerProtocolError.refused(validation.error ?? "") }
        }

        // And a guest asking about a game this host isn't sharing gets
        // nothing back.
        var strayer: String?
        do {
            _ = try runBlocking { _ = try await guest.state(gameId: "offline-somebody-elses-game") }
        } catch {
            strayer = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        expect(
            strayer == "That game isn't being shared.",
            "PeerTransport/[stray game id]: refused with \(strayer ?? "nothing"), expected the host to refuse it"
        )

        // The game still says black to move: none of that got through.
        if let state = try? runBlocking({ try await guest.state(gameId: gameId) }) {
            expect(
                state.currentColor == .white && state.status == "in_progress",
                "PeerTransport/[after refusals]: the game moved on anyway (\(state.currentColor.rawValue)/\(state.status))"
            )
        } else {
            expect(false, "PeerTransport/[after refusals]: the guest could not read the game back")
        }
        _ = host
    } else {
        expect(false, "PeerTransport/[authority]: could not create the game")
    }
}

// The computer's turn on the device. The networks themselves are checked
// against KataGo by scripts/check-katago-engine.sh; here a computer that plays
// a script stands in, so what is checked is the transport: when it plays,
// what it is allowed to play, and what happens if the game moved on meanwhile.
final class ScriptedComputer: ComputerPlaying {
    var asked = 0
    var seenLegal: [String: Bool] = [:]  // "x,y" -> what the referee said
    var next: KataChoice?
    var whileThinking: (() -> Void)?

    func choose(
        events: [GameEvent], configuration: GameConfiguration, level: KataLevel, isLegal: (Point) -> Bool
    ) async throws -> KataChoice {
        asked += 1
        for y in 0..<configuration.size {
            for x in 0..<configuration.size { seenLegal["\(x),\(y)"] = isLegal(Point(x: x, y: y)) }
        }
        whileThinking?()
        if let next { return next }
        // The first point the referee takes, like a very unimaginative player.
        for y in 0..<configuration.size {
            for x in 0..<configuration.size where isLegal(Point(x: x, y: y)) { return .move(Point(x: x, y: y)) }
        }
        return .pass
    }
}

do {
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("offline-computer-\(UUID().uuidString)")
    let script = ScriptedComputer()
    let transport = LocalTransport(store: OfflineGameStore(directory: scratch), computer: script)
    defer { try? FileManager.default.removeItem(at: scratch) }

    func events(_ id: String) throws -> [GameEvent] { try transport.store.load(id).gameEvents }
    func turn(_ id: String) throws { try runBlocking { try await transport.playComputerTurn(gameId: id) } }

    expect(KataEncoder.inverseRank("20k") == 29 && KataEncoder.inverseRank("5k") == 14, "rank: kyu labels")
    expect(KataEncoder.inverseRank("1k") == 10 && KataEncoder.inverseRank("1d") == 9, "rank: around 1k/1d")
    expect(KataEncoder.inverseRank("9d") == 1, "rank: 9d")
    expect(
        ["0k", "21k", "10d", "5", "k", "", "5x"].allSatisfy { KataEncoder.inverseRank($0) == nil },
        "rank: a label outside 20k...9d was accepted"
    )

    // The person is black, the computer white.
    let game = try transport.store.create(
        size: 9, handicap: 0, komi: nil as Double?, title: nil, blackName: "Ada", whiteName: "KataGo 5k",
        computer: ComputerSeat(rank: "5k", colour: .white)
    )
    let opening = try runBlocking { try await transport.state(gameId: game.id) }
    expect(
        opening.isAiOpponent && opening.myColor == .black && opening.katagoRank == "5k" && opening.whiteUsername == "KataGo 5k",
        "computer: how the game describes itself"
    )
    expect(transport.store.all().first?.summary.isAiOpponent == true, "computer: the list does not know it is a computer game")

    // Not its turn: nothing happens and the computer isn't even asked.
    try turn(game.id)
    expect(try events(game.id).isEmpty && script.asked == 0, "computer: it moved on black's turn")

    _ = try runBlocking { try await transport.makeMove(gameId: game.id, x: 0, y: 0, color: .black) }
    try turn(game.id)
    let afterOne = try events(game.id)
    expect(afterOne.count == 2, "computer: expected its reply, have \(afterOne.count) events")
    if afterOne.count == 2 {
        // (0, 0) is taken, so the first point the referee takes is (1, 0).
        expect(afterOne[1] == .move(color: .white, point: Point(x: 1, y: 0)), "computer: played \(afterOne[1])")
    }
    expect(script.seenLegal["0,0"] == false, "computer: the referee allowed an occupied point")
    expect(script.seenLegal["4,4"] == true, "computer: the referee refused an empty point")
    let afterReply = try runBlocking { try await transport.state(gameId: game.id) }
    expect(afterReply.currentColor == .black && afterReply.status == "in_progress", "computer: turn after its reply")

    // Asking again before the person has moved changes nothing.
    try turn(game.id)
    expect(try events(game.id).count == 2, "computer: it moved twice in a row")

    // The game moved on while it was thinking: the move is dropped.
    script.whileThinking = {
        var record = try! transport.store.load(game.id)
        record.events.append(StoredGameEvent(.resign(color: .black)))
        try! transport.store.save(record)
    }
    _ = try runBlocking { try await transport.makeMove(gameId: game.id, x: 4, y: 4, color: .black) }
    try turn(game.id)
    let afterStale = try events(game.id)
    expect(afterStale.count == 4 && afterStale.last == .resign(color: .black), "computer: a stale move was played: \(afterStale.suffix(2))")
    script.whileThinking = nil

    // Nothing more once the game is over, and it can be continued with the
    // computer still in its seat.
    try turn(game.id)
    expect(try events(game.id).count == 4, "computer: it played in a finished game")
    let continued = try runBlocking { try await transport.continueGame(gameId: game.id, moveNumber: 3) }
    let carried = try transport.store.load(continued)
    expect(carried.computer == ComputerSeat(rank: "5k", colour: .white), "computer: continuing lost the computer")
    // A variation says which game it came out of, so that trying a move
    // again is not published as another result.
    expect(carried.continuedFrom == game.id, "continue: the new game names the one it came from")
    expect(carried.publishedBody(tags: []).continuedFrom == game.id, "continue: and says so when it is published")
    expect(try transport.store.load(game.id).continuedFrom == nil, "continue: a game begun from an empty board names a parent")

    // A pass from the computer, then one from the person, ends play.
    script.next = .pass
    let passing = try transport.store.create(
        size: 9, handicap: 0, komi: nil as Double?, title: nil, computer: ComputerSeat(rank: "20k", colour: .white)
    )
    _ = try runBlocking { try await transport.makeMove(gameId: passing.id, x: 4, y: 4, color: .black) }
    try turn(passing.id)
    expect(try events(passing.id).last == .pass(color: .white), "computer: it did not pass when it chose to")
    _ = try runBlocking { try await transport.pass(gameId: passing.id, color: .black) }
    let scoring = try runBlocking { try await transport.state(gameId: passing.id) }
    expect(scoring.status == "scoring", "computer: two passes did not end play (\(scoring.status))")
    let asked = script.asked
    try turn(passing.id)
    expect(script.asked == asked, "computer: it was asked to play while scoring")
    script.next = nil

    // The computer takes black: it opens the game, and the person is white.
    let first = try transport.store.create(
        size: 9, handicap: 0, komi: nil as Double?, title: nil, computer: ComputerSeat(rank: "1d", colour: .black)
    )
    let blackState = try runBlocking { try await transport.state(gameId: first.id) }
    expect(blackState.myColor == .white && blackState.currentColor == .black, "computer: seats when it plays black")
    try turn(first.id)
    expect(try events(first.id).count == 1, "computer: it did not open as black")

    // A title on the device: kept the way the server keeps one.
    let titled = try transport.store.create(size: 9, handicap: 0, komi: nil as Double?, title: nil)
    try transport.store.setTitle(titled.id, to: "  Morning game \n")
    expect(try transport.store.load(titled.id).title == "Morning game", "title: not trimmed")
    expect((try runBlocking { try await transport.state(gameId: titled.id) }).title == "Morning game", "title: the board does not see it")
    try transport.store.setTitle(titled.id, to: String(repeating: "x", count: 150))
    expect(try transport.store.load(titled.id).title?.count == 100, "title: not cut at 100 characters")
    try transport.store.setTitle(titled.id, to: "   ")
    expect(try transport.store.load(titled.id).title == nil, "title: a blank one was kept")
    expect((try? transport.store.setTitle("offline-missing", to: "x")) == nil, "title: set on a game that is not there")

    // A game with nobody to play it, and one a person plays against another.
    let plain = try transport.store.create(size: 9, handicap: 0, komi: nil as Double?, title: nil)
    let askedBefore = script.asked
    try turn(plain.id)
    expect(try events(plain.id).isEmpty && script.asked == askedBefore, "computer: a game without one was played for")
    expect(
        (try runBlocking { try await transport.state(gameId: plain.id) }).isAiOpponent == false,
        "computer: a plain offline game claims a computer opponent"
    )

    // What publishing sends: the computer's seat when it played one, and
    // nothing of the kind when it did not.
    func publishedJSON(_ record: OfflineGameRecord) throws -> [String: Any] {
        let data = try JSONEncoder().encode(record.publishedBody(tags: ["night"]))
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }
    let vsComputer = try transport.store.load(game.id)  // the computer was white, 5k
    let sent = try publishedJSON(vsComputer)
    let opponent = sent["opponent"] as? [String: Any]
    expect(
        opponent?["engine"] as? String == "katago" && opponent?["rank"] as? String == "5k" && opponent?["colour"] as? String == "white",
        "publish: the opponent was \(String(describing: opponent))"
    )
    let sentEvents = sent["events"] as? [[String: Any]] ?? []
    expect(
        sentEvents.count == vsComputer.events.count && sentEvents.first?["type"] as? String == "move"
            && sentEvents.first?["x"] as? Int == 0 && sentEvents.first?["color"] as? String == "black",
        "publish: the moves did not go as they were played"
    )
    expect(sent["tags"] as? [String] == ["night"] && sent["komi"] as? Double == 6.5, "publish: tags or komi")
    expect(try publishedJSON(try transport.store.load(plain.id))["opponent"] == nil, "publish: a game without a computer named one")
    expect(
        (try publishedJSON(try transport.store.load(first.id))["opponent"] as? [String: Any])?["colour"] as? String == "black",
        "publish: the computer's colour when it took black"
    )
}

// MARK: - What is kept about a reviewed game

do {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("review-store-\(UUID().uuidString)", isDirectory: true)
    let store = GameReviewStore(directory: directory)
    defer { try? FileManager.default.removeItem(at: directory) }

    let played: [GameEvent] = [
        .move(color: .black, point: Point(x: 3, y: 3)),
        .move(color: .white, point: Point(x: 15, y: 15)),
        .pass(color: .black),
    ]
    expect(store.review(for: "nothing-yet", matching: played).leads.isEmpty, "review store: a game never looked at is empty")

    var review = GameReview(leads: [0, 2, -1, -1.5], moves: [:],
                            fingerprint: GameReview.fingerprint(played), eventsCovered: played.count)
    review.setMove(AssessedMove(pointsLost: 7.5, better: .move(Point(x: 4, y: 4)), humanChoice: [14: 0.3, 3: 0.6]), at: 1)
    store.save(review, for: "a-game")

    let read = store.review(for: "a-game", matching: played)
    expect(read == review, "review store: a game comes back as it went in")
    expect(read.lead(after: 2) == -1 && read.lead(after: 9) == nil, "review store: the lead by move number")
    expect(read.movesCovered == 3, "review store: how far the lead is known")
    expect(read.move(1)?.better == .move(Point(x: 4, y: 4)), "review store: the better move survives the round trip")
    expect(read.move(2) == nil, "review store: the opponent's moves are not in it")

    // A move taken back leaves the numbers from that point on wrong.
    var takenBack = played
    takenBack[1] = .move(color: .white, point: Point(x: 15, y: 3))
    expect(store.review(for: "a-game", matching: takenBack).leads.isEmpty,
           "review store: a game whose moves changed is not read from the cache")
    expect(store.review(for: "a-game", matching: Array(played.prefix(2))).leads.isEmpty,
           "review store: nor one shorter than what was measured")
    expect(store.review(for: "a-game", matching: played + [.move(color: .white, point: Point(x: 9, y: 9))]) == review,
           "review store: a game carried on from where it was is still good")

    // Published, a game is given a new id by the server, and the review
    // has to answer to that name too or the graph is measured again.
    store.keep("a-game", alsoAs: "published-id")
    expect(store.review(for: "published-id", matching: played) == review,
           "review store: a published game keeps what was measured here")
    expect(store.review(for: "not-published", matching: played).leads.isEmpty,
           "review store: and only the game published got it")

    // A handicap game opens with a placement that is nobody's move, so the
    // count of events and the count of moves differ. Comparing one against
    // the other threw away every handicap game's measurements.
    let withStones: [GameEvent] = [
        .handicap(points: [Point(x: 3, y: 3), Point(x: 15, y: 15)]),
        .move(color: .white, point: Point(x: 15, y: 3)),
        .move(color: .black, point: Point(x: 3, y: 15)),
    ]
    let handicapped = GameReview(leads: [0, -1, 0.5], moves: [:],
                                 fingerprint: GameReview.fingerprint(withStones), eventsCovered: withStones.count)
    store.save(handicapped, for: "handicap-game")
    expect(store.review(for: "handicap-game", matching: withStones) == handicapped,
           "review store: a handicap game is read back, placement and all")
    expect(store.review(for: "handicap-game", matching: withStones + [.pass(color: .white)]) == handicapped,
           "review store: and still is once it is played on")
    var movedStones = withStones
    movedStones[0] = .handicap(points: [Point(x: 3, y: 3), Point(x: 15, y: 3)])
    expect(store.review(for: "handicap-game", matching: movedStones).leads.isEmpty,
           "review store: different handicap stones are a different game")

    let passed = AssessedMove(pointsLost: 3, better: .pass, humanChoice: [:])
    expect(passed.better == .pass, "review store: passing as the better move")
    expect(passed.verdict(size: 19, reference: 14) == .mistake(pointsLost: 3, better: .pass),
           "review store: the verdict is worked out from what was kept")
    expect(read.move(1)?.verdict(size: 19, reference: 14) == .mistake(pointsLost: 7.5, better: .move(Point(x: 4, y: 4))),
           "review store: and for a move that lost points")
    expect(read.move(1)?.verdict(size: 19, reference: 29) == .mistake(pointsLost: 7.5, better: .move(Point(x: 4, y: 4))),
           "review store: a mistake stands at any level, since the points alone decide it")
    // A move that is not a mistake can only be told apart from an ordinary
    // one by asking about the person's level.
    let quiet = AssessedMove(pointsLost: 0.2, better: .move(Point(x: 4, y: 4)), humanChoice: [14: 0.03, 3: 0.30])
    expect(quiet.verdict(size: 19, reference: 14) == .good, "review store: a good move from what was kept")
    expect(quiet.verdict(size: 19, reference: 29) == nil,
           "review store: nil at a level never asked about, so it is measured again")

    store.delete("a-game")
    expect(store.review(for: "a-game", matching: played).leads.isEmpty, "review store: deleted with its game")

    // What the graph marks: the worst mistakes, one per suggestion, because
    // a fight that goes wrong the same way for five turns is one thing to
    // learn and not five.
    var marked = GameReview()
    let tesuji = KataChoice.move(Point(x: 11, y: 14))
    for (number, lost) in [(126, 30.0), (128, 25.0), (130, 20.0), (132, 18.0), (134, 15.0)] {
        marked.setMove(AssessedMove(pointsLost: Float(lost), better: tesuji, humanChoice: [:]), at: number)
    }
    expect(marked.biggestMistakes(size: 19, reference: 14) == [126],
           "marks: one running fight is marked once, at its worst move")
    for (number, x) in [(40, 3), (60, 4), (80, 5), (100, 6), (160, 7), (170, 8)] {
        marked.setMove(AssessedMove(pointsLost: 10, better: .move(Point(x: x, y: 3)), humanChoice: [:]), at: number)
    }
    let marks = marked.biggestMistakes(size: 19, reference: 14)
    expect(marks.count == 3, "marks: at most three of them (\(marks.sorted()))")
    expect(marks.contains(126), "marks: the biggest is always among them")
    expect(marked.biggestMistakes(size: 19, reference: 14) == marks,
           "marks: the same moves every time, so they do not shuffle between visits")
    expect(marked.biggestMistakes(size: 19, reference: 14, limit: 2) == [126, 40],
           "marks: ties among equal losses go to the earlier move")
    expect(marked.goodMoves(size: 19, reference: 14).isEmpty, "marks: none of those is a good move")
    var praised = GameReview()
    praised.setMove(AssessedMove(pointsLost: 0.2, better: tesuji, humanChoice: [14: 0.03, 3: 0.30]), at: 7)
    expect(praised.goodMoves(size: 19, reference: 14) == [7], "marks: a good move is marked")
    expect(praised.biggestMistakes(size: 19, reference: 14).isEmpty, "marks: and is not a mistake")

    // Good moves are capped like the mistakes, and the ones kept are the
    // ones a strong player is surest of that the person's own level would
    // have missed — not the ones that happened to give away least.
    for (number, mine, strong) in [(11, 0.02, 0.10), (21, 0.02, 0.80), (31, 0.19, 0.40), (41, 0.01, 0.50)] {
        praised.setMove(
            AssessedMove(pointsLost: 0.1, better: tesuji, humanChoice: [14: Float(mine), 3: Float(strong)]),
            at: number
        )
    }
    let praises = praised.goodMoves(size: 19, reference: 14)
    expect(praises.count == 3, "marks: at most three good moves (\(praises.sorted()))")
    // 21 separates by .78, 41 by .49 and move 7 above by .27 — move 31 by
    // .21, though a strong player likes it more than move 7, because this
    // player would have found it anyway.
    expect(praises == [21, 41, 7],
           "marks: the clearest good moves are kept (\(praises.sorted()))")
    expect(praised.goodMoves(size: 19, reference: 14, limit: 1) == [21],
           "marks: and the clearest of all is the strong player's surest")
}

// What else a series of games can be divided by, once the chart has drawn
// it: a tag only some of them carry, or the hour they were played at. The
// comparison is made on each result's distance from the fitted trend, which
// is the whole reason it can be trusted — a habit taken up and kept would
// otherwise be credited with the improvement of the weeks it was kept in.
do {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!

    func game(_ margin: Double, _ tags: [String] = [], hour: Int = 12, day: Int) -> ProgressGame {
        let played = (day * 24 + hour) * 3_600_000
        return ProgressGame(
            gameId: "game-\(day)-\(hour)", title: nil, startedAt: played, finishedAt: played,
            tags: tags, margin: margin, opponent: nil, katagoRank: nil
        )
    }

    func series(_ margins: [Double], tagging inside: Set<Int>, as tag: String) -> [ProgressGame] {
        margins.indices.map { game(margins[$0], inside.contains($0) ? [tag] : [], day: 20_000 + $0) }
    }

    func split(_ games: [ProgressGame], _ id: String, selected: [String] = []) -> GameSplit? {
        ProgressSplits.all(games: games, selected: selected, calendar: utc).first { $0.id == id }
    }

    // A run improving by two points a game, with a tag taken up halfway
    // through it. By the margins alone those games are ten points better;
    // against the trend they are exactly what those weeks would have given
    // without the tag, and nothing is claimed for it.
    let improving = series([-10, -8, -6, -4, -2, 0, 2, 4, 6, 8], tagging: [5, 6, 7, 8, 9], as: "new")
    if let new = split(improving, "tag:new") {
        expect(abs(new.difference) < 0.001,
               "splits: weeks of improvement are not credited to a tag taken up during them (\(new.difference))")
        expect(!new.isClear, "splits: so nothing is claimed for it")
        expect(new.count == 5 && new.otherCount == 5, "splits: both sides are counted")
    } else {
        expect(false, "splits: a tag half the games carry is compared at all")
    }

    // The same split where the tagged games really are better, interleaved
    // so the run itself goes nowhere: eight points, give or take the
    // scatter, and clear of twice its own error.
    let better = series([0, 8, 2, 10, -2, 6, 1, 9, -1, 7, 0, 8], tagging: [1, 3, 5, 7, 9, 11], as: "counted")
    if let counted = split(better, "tag:counted") {
        expect(abs(counted.difference - 8.09) < 0.01,
               "splits: a tag that really marks the better games shows it (\(counted.difference))")
        expect(counted.isClear, "splits: and clears twice its own error")
    } else {
        expect(false, "splits: the tag is compared")
    }

    let worse = series([0, -8, 2, -10, -2, -6, 1, -9, -1, -7, 0, -8], tagging: [1, 3, 5, 7, 9, 11], as: "rushed")
    if let rushed = split(worse, "tag:rushed") {
        expect(rushed.difference < 0 && rushed.isClear,
               "splits: a tag on the worse games is negative, not just large (\(rushed.difference))")
    }

    // A planted effect, to be sure the arithmetic gives back what was put
    // in: two points a game of improvement, twenty more for carrying the
    // tag, and a little wobble so there is a real error to clear. Where in
    // the run the tag sits must not change what it is worth — only how
    // surely it can be told apart from the run.
    //
    // This is what the comparison used to get wrong. With the tag on the
    // last five games it reported 5.5 against a threshold of 5.9, and so
    // found nothing at all in a twenty-point effect, because the margins
    // were detrended and the tag was not.
    let wobble: [Double] = [0, 1, -1, 0, 1, -1, 0, 1, -1, 0, 1, -1]
    func planted(_ inside: Set<Int>) -> [ProgressGame] {
        series(
            wobble.indices.map { 2 * Double($0 + 1) + (inside.contains($0) ? 20 : 0) + wobble[$0] },
            tagging: inside,
            as: "planted"
        )
    }
    if let late = split(planted([7, 8, 9, 10, 11]), "tag:planted"),
       let interleaved = split(planted([1, 3, 5, 7, 9, 11]), "tag:planted") {
        expect(abs(late.difference - 20.63) < 0.01,
               "splits: a tag taken up late is worth what it is worth (\(late.difference))")
        expect(abs(interleaved.difference - 20.03) < 0.01,
               "splits: and the same twenty points when interleaved (\(interleaved.difference))")
        expect(late.isClear && interleaved.isClear,
               "splits: twenty points planted is found either way, not shrunk past the threshold")
        expect(interleaved.standardError < late.standardError / 1.5,
               "splits: a tag spread through the run is told from it far more surely "
               + "(\(interleaved.standardError) against \(late.standardError))")
    } else {
        expect(false, "splits: the planted tag is compared wherever it sits")
    }

    // What is not compared. A tag every game carries divides nothing, a tag
    // three of them carry has nothing to measure its scatter from, and the
    // tags the series was selected by are on all of them by definition.
    expect(split(series([0, 8, 2, 10, -2, 6, 1, 9, -1, 7, 0, 8], tagging: [1, 3, 5], as: "counted"), "tag:counted") == nil,
           "splits: three games on one side is too few to compare")
    expect(split(series([0, 8, 2, 10, -2, 6], tagging: [0, 1, 2, 3, 4, 5], as: "counted"), "tag:counted") == nil,
           "splits: a tag every game carries divides nothing")
    expect(split(better, "tag:counted", selected: ["Counted"]) == nil,
           "splits: a tag the series was selected by is not compared against itself, whatever its casing")

    // One tag however it was written, like everywhere else a tag is matched.
    let mixedCase = [0, 8, 2, 10, -2, 6, 1, 9, -1, 7, 0, 8].enumerated().map { index, margin in
        game(margin, index % 2 == 1 ? [index == 1 ? "Counted" : "counted"] : [], day: 20_000 + index)
    }
    expect(ProgressSplits.all(games: mixedCase, selected: [], calendar: utc).filter { $0.id == "tag:counted" }.count == 1,
           "splits: \"Counted\" and \"counted\" are one comparison")

    // The clock, through the same arithmetic: the same better games, played
    // late instead of tagged.
    let nightly = [0, 8, 2, 10, -2, 6, 1, 9, -1, 7, 0, 8].enumerated().map { index, margin in
        game(margin, hour: index % 2 == 1 ? 23 : 12, day: 20_000 + index)
    }
    let hours = ProgressSplits.all(games: nightly, selected: [], calendar: utc)
    expect(hours.count == 2, "splits: only the bands with games on both sides (\(hours.map(\.id)))")
    if let night = hours.first(where: { $0.id == "hours:night" }) {
        expect(abs(night.difference - 8.09) < 0.01,
               "splits: the hour a game was played at divides it like a tag (\(night.difference))")
    } else {
        expect(false, "splits: the hours are compared")
    }
    expect(hours.first?.id == "hours:afternoon",
           "splits: equal differences are ordered by name, so the list does not shuffle")
    expect(DayBand.night.contains(hour: 23) && DayBand.night.contains(hour: 3) && !DayBand.night.contains(hour: 21),
           "splits: the night band wraps past midnight, which is the reason anybody asks")
}

if failures.isEmpty {
    print("""
    Swift engine agrees with the TypeScript one: \(fixtures.moveSequences.count) sequences, \
    \(fixtures.scoring.count) scoring cases, \(fixtures.handicap.count) handicap layouts, \
    \(fixtures.clocks.count) clock cases (\(checked) assertions).
    """)
    exit(0)
}

print("\(failures.count) of \(checked) assertions failed:")
for failure in failures {
    print("  - \(failure)")
}
exit(1)
