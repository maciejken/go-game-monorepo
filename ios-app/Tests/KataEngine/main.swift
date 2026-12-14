import Foundation

// Checks the on-device KataGo engine (ios-app/GoGame/Engine). Built and run
// by scripts/check-katago-engine.sh, like the rules checks: no Xcode target.
//
//   kata-engine-checks FIXTURE.json [MODELS_DIR]
//
// Five groups:
//   1. the encoder and the flat board, against the app's own referee;
//   2. the player's decisions, with stand-in networks;
//   3. the real networks against KataGo's own outputs (needs the models);
//   4. whole games between the engine and itself, refereed by GameFlow
//      (needs the models);
//   5. a person against the real computer through LocalTransport and the
//      actor that owns the networks, which is the path the board takes
//      (needs the models).
// Groups 3 to 5 are skipped, loudly, when the models are not there.

// MARK: - A tiny harness

var failures = 0
var checks = 0

func check(_ ok: Bool, _ name: @autoclosure () -> String) {
    checks += 1
    if !ok {
        failures += 1
        print("FAIL: \(name())")
    }
}

func approx(_ a: Double, _ b: Double, _ tolerance: Double = 1e-6) -> Bool { abs(a - b) <= tolerance }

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

// MARK: - The fixture

struct ReferenceFile: Decodable {
    let version: Int
    let positions: [ReferencePosition]
}

struct ReferenceMove: Decodable {
    let c: String
    let x: Int?
    let y: Int?
}

struct ReferenceStone: Decodable {
    let x: Int
    let y: Int
}

struct ReferenceNet: Decodable {
    let policy: [String: Double]
    let pass: Double
    let whiteWin: Double
    // KataGo's ownership of every point, from White's side (+1 is White's),
    // for the main network. Absent from a fixture made before it was added.
    let whiteOwnership: [Double]?
    // The main network's score lead, from White's side.
    let whiteLead: Double?
}

struct ReferencePosition: Decodable {
    let name: String
    let size: Int
    let komi: Double
    let rank: Int
    let next: String
    let moves: [ReferenceMove]
    // The stones Black starts with, in a handicap game; White moves first.
    let handicap: [ReferenceStone]?
    let main: ReferenceNet
    let human: ReferenceNet
    let legal: [Int]

    var configuration: GameConfiguration { GameConfiguration(size: size, handicap: handicap?.count ?? 0, komi: komi) }

    var events: [GameEvent] {
        let stones: [GameEvent] = handicap.map { [.handicap(points: $0.map { Point(x: $0.x, y: $0.y) })] } ?? []
        return stones + moves.map { m in
            let colour: StoneColor = m.c == "black" ? .black : .white
            if let x = m.x, let y = m.y { return .move(color: colour, point: Point(x: x, y: y)) }
            return .pass(color: colour)
        }
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 2,
      let data = FileManager.default.contents(atPath: arguments[1]),
      let reference = try? JSONDecoder().decode(ReferenceFile.self, from: data)
else {
    print("usage: kata-engine-checks FIXTURE.json [MODELS_DIR]")
    exit(2)
}
check(reference.version == 1, "fixture version \(reference.version) is not the one this checks")
check(reference.positions.count >= 50, "the fixture has only \(reference.positions.count) positions")

// MARK: - 1. The encoder and the board

func plane(_ input: KataInput, _ index: Int, size: Int) -> [Float] {
    Array(input.spatial[(index * size * size)..<((index + 1) * size * size)])
}

do {
    // An empty board: only the on-board plane, the komi seen from each side.
    let config = GameConfiguration(size: 19, handicap: 0, komi: 6.5)
    let empty = KataEncoder.encode(events: [], configuration: config, rank: 14)
    check(empty.next == .black && empty.movesPlayed == 0, "an empty board is black's move")
    check(plane(empty.input, 0, size: 19).allSatisfy { $0 == 1 }, "plane 0 is all ones")
    check((1..<22).allSatisfy { plane(empty.input, $0, size: 19).allSatisfy { $0 == 0 } }, "an empty board has no other plane set")
    check(approx(Double(empty.input.global[5]), -6.5 / 20), "black sees the komi as -6.5/20")
    check(empty.input.global[9] == 1 && empty.input.global[10] == 1, "territory scoring and seki tax are flagged")

    let oneMove = KataEncoder.encode(events: [.move(color: .black, point: Point(x: 3, y: 3))], configuration: config, rank: 14)
    check(oneMove.next == .white, "white is next after one move")
    check(approx(Double(oneMove.input.global[5]), 7.5 / 20), "white sees the komi as (6.5 + 1)/20")
    check(plane(oneMove.input, 2, size: 19)[3 * 19 + 3] == 1, "the opponent's stone is plane 2")
    check(plane(oneMove.input, 9, size: 19)[3 * 19 + 3] == 1, "the last move is plane 9")

    // KataGo's territory komi: one point for white per black move, one off per
    // white move, passes not counted.
    func komiSeen(_ events: [GameEvent]) -> Double {
        let e = KataEncoder.encode(events: events, configuration: config, rank: 14)
        return Double(e.input.global[5]) * 20 * (e.next == .black ? -1 : 1)  // white's komi as the mover saw it
    }
    let b1 = GameEvent.move(color: .black, point: Point(x: 3, y: 3)), w1 = GameEvent.move(color: .white, point: Point(x: 15, y: 3))
    let b2 = GameEvent.move(color: .black, point: Point(x: 3, y: 15)), w2 = GameEvent.move(color: .white, point: Point(x: 15, y: 15))
    check(approx(komiSeen([]), 6.5), "no moves: komi 6.5")
    check(approx(komiSeen([b1]), 7.5), "after one black move white's komi is 7.5")
    check(approx(komiSeen([b1, w1]), 6.5), "after a white reply it is back to 6.5")
    check(approx(komiSeen([b1, .pass(color: .white)]), 7.5), "a white pass does not take a point off")
    check(approx(komiSeen([b1, .pass(color: .white), b2, .pass(color: .white)]), 8.5), "two black moves and two passes: 8.5")
    check(approx(komiSeen([b1, w1, b2, w2, .pass(color: .black)]), 6.5), "a black pass leaves it where it was")
    let handicapped = GameConfiguration(size: 19, handicap: 2, komi: 0.5)
    let handicapEncoding = KataEncoder.encode(
        events: [.handicap(points: [Point(x: 15, y: 3), Point(x: 3, y: 15)])], configuration: handicapped, rank: 14
    )
    check(handicapEncoding.next == .white && approx(Double(handicapEncoding.input.global[5]) * 20, 2.5), "handicap stones count as black moves")

    // A pass: the flag, and the fact that another one would end the phase.
    let passed = KataEncoder.encode(
        events: [.move(color: .black, point: Point(x: 3, y: 3)), .pass(color: .white)], configuration: config, rank: 14
    )
    check(passed.input.global[0] == 1 && passed.input.global[14] == 1, "a pass sets global 0 and 14")
    check(plane(passed.input, 9, size: 19).allSatisfy { $0 == 0 }, "a pass has no stone to mark")
    check(plane(passed.input, 10, size: 19)[3 * 19 + 3] == 1, "the stone before the pass moves to plane 10")

    // The rank: a thermometer in both seats' blocks of the human network's row.
    let meta = KataEncoder.metadata(rank: 14, area: 361)
    check(meta.count == 192, "the metadata row has 192 numbers")
    check((6..<20).allSatisfy { meta[$0] == 1 } && meta[20] == 0, "rank 14 fills 14 places in the first block")
    check((40..<54).allSatisfy { meta[$0] == 1 } && meta[54] == 0, "and in the second")
    check(meta[0] == 1 && meta[1] == 1 && meta[79] == 1 && meta[153] == 1, "human, human, byo-yomi, KGS")
    check(approx(Double(meta[86]), 0, 1e-9), "a 19x19 board has area ratio 1")
    check(KataEncoder.metadata(rank: 29, area: 81)[86] < 0, "a smaller board has a negative area term")
    check(KataEncoder.metadata(rank: 1, area: 361).filter { $0 == 1 }.count == 2 + 2 + 1 + 1, "9d sets one place per block")

    // The flat board: captures, suicide, liberties.
    var b = KataBoard(size: 5)
    b.play(kWhite, 1)
    check(b.chain(at: 1).liberties.count == 3, "an edge stone has three liberties")
    b.play(kBlack, 0); b.play(kBlack, 2)
    check(b.cells[1] == kWhite, "two liberties down, still there")
    b.play(kBlack, 6)
    check(b.cells[1] == kEmpty, "the last liberty takes the stone")
    var corner = KataBoard(size: 5)
    corner.play(kWhite, 1); corner.play(kWhite, 5)
    check(!corner.isLegal(kBlack, 0), "filling your own last liberty without capturing is refused")
}

// The ko in the fixture, as the encoder and the referee see it.
if let koPosition = reference.positions.first(where: { $0.name == "9x9 ko" }) {
    let encoding = KataEncoder.encode(events: koPosition.events, configuration: koPosition.configuration, rank: koPosition.rank)
    check(encoding.board.ko == 1 * 9 + 1, "the ko point is B8 (1, 1), got \(encoding.board.ko)")
    check(plane(encoding.input, 6, size: 9)[1 * 9 + 1] == 1, "plane 6 marks it")
    check(!encoding.board.isLegal(kWhite, 1 * 9 + 1), "white may not retake at once")
    let flow = GameFlow.replay(koPosition.events, configuration: koPosition.configuration)
    check(!validateMove(flow.board, Point(x: 1, y: 1), .white, moveNumber: flow.nextMoveNumber, history: flow.history).isValid,
          "the referee refuses it too")
} else {
    check(false, "the fixture has no ko position")
}

// Every fixture position: the flat board agrees with the referee's board and
// turn, and the ladder planes are exercised somewhere.
var laddersSeen = 0
for position in reference.positions {
    let encoding = KataEncoder.encode(events: position.events, configuration: position.configuration, rank: position.rank)
    let flow = GameFlow.replay(position.events, configuration: position.configuration)
    var same = true
    for y in 0..<position.size {
        for x in 0..<position.size {
            let flat = encoding.board.cells[y * position.size + x]
            let app: KataColour = flow.board[y][x] == .black ? kBlack : (flow.board[y][x] == .white ? kWhite : kEmpty)
            if flat != app { same = false }
        }
    }
    check(same, "\(position.name): the encoder's board differs from the referee's")
    if let stones = position.handicap {
        let app = handicapPoints(size: position.size, handicap: stones.count).map { "\($0.x),\($0.y)" }
        check(app == stones.map { "\($0.x),\($0.y)" }, "\(position.name): the handicap stones are not where the app puts them")
    }
    check(encoding.next == flow.currentColor, "\(position.name): the turn differs from the referee's")
    check((encoding.next == .black ? "black" : "white") == position.next, "\(position.name): the turn differs from KataGo's")
    let legalByNetwork = Set(position.legal)
    let legalByBoard = Set((0..<(position.size * position.size)).filter { encoding.board.isLegal(encoding.next == .black ? kBlack : kWhite, $0) })
    check(legalByNetwork == legalByBoard, "\(position.name): the legal moves differ from KataGo's")
    if plane(encoding.input, 14, size: position.size).contains(1) { laddersSeen += 1 }
}
check(laddersSeen > 0, "no position in the fixture has a ladder, so the ladder search is not exercised")
print("group 1: \(reference.positions.count) positions, \(laddersSeen) with ladders")

// MARK: - 2. The player, with stand-in networks

// A network that says whatever it is told.
struct FakeNetwork: KataEvaluating {
    var weights: [Float]  // per point, normalised below
    var pass: Float = 0
    func evaluate(_ input: KataInput, board: KataBoard, next: KataColour) throws -> KataOutput {
        var policy = weights
        for p in policy.indices where !board.isLegal(next, p) { policy[p] = 0 }
        let total = policy.reduce(0, +) + pass
        return KataOutput(policy: policy.map { $0 / total }, pass: pass / total, winForMover: 0.5, ownership: [Float](repeating: 0, count: policy.count))
    }
}

do {
    let size = 9
    check(approx(KataPlayer.temperature(movesPlayed: 0, size: 19), 0.5), "temperature starts at 0.5")
    check(approx(KataPlayer.temperature(movesPlayed: 19, size: 19), 0.3), "and is 0.3 after one halving")
    check(approx(KataPlayer.temperature(movesPlayed: 9, size: 9), 0.3), "a 9x9 board halves every 9 moves")
    check(KataPlayer.temperature(movesPlayed: 1000, size: 19) < 0.1001, "and settles at 0.1")

    let config = GameConfiguration(size: size, handicap: 0, komi: 6.5)
    var uniform = [Float](repeating: 1, count: size * size)
    var rng = SplitMix64(state: 1)

    // Passing: when it is the main network's favourite, and not otherwise.
    let wantsPass = FakeNetwork(weights: uniform, pass: 500)
    let player = KataPlayer(human: FakeNetwork(weights: uniform), main: wantsPass, rank: 14)
    check(try! player.choose(events: [], configuration: config, isLegal: { _ in true }, using: &rng) == .pass, "it passes when pass is the favourite")
    let noPass = KataPlayer(human: FakeNetwork(weights: uniform), main: FakeNetwork(weights: uniform, pass: 0.5), rank: 14)
    check(try! noPass.choose(events: [], configuration: config, isLegal: { _ in true }, using: &rng) != .pass, "and plays when it is not")

    // The referee's veto: never an illegal move; the next best instead.
    uniform[40] = 1000  // the centre, which the referee refuses below
    let vetoed = KataPlayer(human: FakeNetwork(weights: uniform), main: FakeNetwork(weights: uniform, pass: 0.001), rank: 14)
    var never = true
    for _ in 0..<200 {
        if case let .move(p) = try! vetoed.choose(events: [], configuration: config, isLegal: { !($0.x == 4 && $0.y == 4) }, using: &rng) {
            if p.x == 4 && p.y == 4 { never = false }
        }
    }
    check(never, "it never plays a point the referee refuses")
    check(try! vetoed.choose(events: [], configuration: config, isLegal: { _ in false }, using: &rng) == .pass, "with nothing allowed it passes")

    // Sharpening: late in a game the favourite wins almost always.
    var skewed = [Float](repeating: 0, count: size * size)
    skewed[10] = 0.6; skewed[20] = 0.4
    let sharp = KataPlayer(human: FakeNetwork(weights: skewed), main: FakeNetwork(weights: skewed, pass: 0.0001), rank: 14)
    // The stand-in ignores the board, so a long history of passes is the
    // simplest way to make it "late in a game": the schedule counts moves.
    let lateEvents: [GameEvent] = (0..<30).map { i in .pass(color: i % 2 == 0 ? .black : .white) }
    var favourite = 0
    for _ in 0..<500 {
        if try! sharp.choose(events: lateEvents, configuration: config, isLegal: { _ in true }, using: &rng) == .move(Point(x: 1, y: 1)) { favourite += 1 }
    }
    check(favourite > 450, "late in a game the 60% move is played nearly always (\(favourite)/500)")

    // Reproducible with a seed.
    var one = SplitMix64(state: 99), two = SplitMix64(state: 99)
    let spread = KataPlayer(human: FakeNetwork(weights: uniform), main: FakeNetwork(weights: uniform, pass: 0.001), rank: 14)
    let a = (0..<20).map { _ in try! spread.choose(events: [], configuration: config, isLegal: { _ in true }, using: &one) }
    let b2 = (0..<20).map { _ in try! spread.choose(events: [], configuration: config, isLegal: { _ in true }, using: &two) }
    check(a == b2, "the same seed gives the same moves")
}

// The levels below 20k: what each label means, and drawing from the favourites only.
do {
    check(KataLevel(label: "20k") == KataLevel(rank: 29), "20k is the network's weakest rank")
    check(KataLevel(label: "9d")?.rank == 1 && KataLevel(label: "1k")?.rank == 10, "ranks map to KataGo's numbering")
    check(KataGo.ranks.allSatisfy { KataLevel(label: $0) != nil }, "every level the pickers offer is one the engine can play")
    check(KataLevel(label: "b7") == nil && KataLevel(label: "21k") == nil && KataLevel(label: "") == nil, "a label that is not a level is nil")

    // The six levels there used to be. A game in progress names its
    // opponent's rank, and LocalTransport reads a label it cannot resolve
    // as "no computer in this game" — so a retired one has to go on
    // meaning something, or the computer stops moving mid-game.
    check(["b4", "b5", "b6"].allSatisfy { KataLevel(label: $0) != nil }, "a level that was retired is still played")
    check(KataLevel(label: "b6") == KataLevel(label: "b3"), "the strongest beginner was kept as it was")
    check(KataLevel(label: "b5") == KataLevel(label: "b1") && KataLevel(label: "b4") == KataLevel(label: "b1"),
          "the levels below it come up to the weakest still offered")
    check(!KataGo.ranks.contains("b4"), "a retired level is not offered any more")

    let beginners = KataGo.beginnerRanks.map { KataLevel(label: $0)! }
    check(beginners.allSatisfy { $0.rank == KataEncoder.weakestRank }, "the beginner levels are the 20k player, loosened")
    // What makes them beginner levels at all: looser than the 20k they are
    // made from, and never so loose that the draw stops following the
    // network. x1000 was the setting that did that.
    check(beginners.allSatisfy { $0.temperatureScale > 1 && $0.temperatureScale <= 64 },
          "the beginner levels are loosened, but still draw on what the network ranks")
    // Weakest first: each is looser than the one after it.
    let looseness = beginners.map { ($0.candidates ?? 0, $0.temperatureScale) }
    check(zip(looseness, looseness.dropFirst()).allSatisfy { a, b in a.0 > b.0 || (a.0 == b.0 && a.1 > b.1) },
          "the beginner levels do not get looser from b3 to b1")
    check(KataGo.name("5k") == "5k" && KataGo.name("b3") == "Beginner 3" && KataGo.label("b1") == "KataGo Beginner 1" && KataGo.label("12k") == "KataGo 12k",
          "level names")
    check(KataGo.name("b5") == "Beginner 5", "a game against a retired level still reads as one")

    // Drawing among the favourites: with three candidates only the three best
    // legal moves are ever played, and all three are.
    let size = 9
    var weights = [Float](repeating: 0.01, count: size * size)
    weights[10] = 0.5; weights[20] = 0.3; weights[30] = 0.1; weights[40] = 0.05
    var rng = SplitMix64(state: 11)
    let loose = KataPlayer(human: FakeNetwork(weights: weights), main: FakeNetwork(weights: weights, pass: 0.0001), rank: 29,
                           temperatureScale: 1000, candidates: 3)
    let config = GameConfiguration(size: size, handicap: 0, komi: 6.5)
    var seen = Set<String>()
    for _ in 0..<300 {
        if case let .move(p) = try! loose.choose(events: [], configuration: config, isLegal: { _ in true }, using: &rng) { seen.insert("\(p.x),\(p.y)") }
    }
    check(seen == ["1,1", "2,2", "3,3"], "three candidates: played \(seen)")
    // A move the referee refuses is not one of the candidates: the next favourite takes its place.
    seen = []
    for _ in 0..<300 {
        if case let .move(p) = try! loose.choose(events: [], configuration: config, isLegal: { !($0.x == 1 && $0.y == 1) }, using: &rng) { seen.insert("\(p.x),\(p.y)") }
    }
    check(seen == ["2,2", "3,3", "4,4"], "a refused favourite is replaced: played \(seen)")
}

// The review of a move, with stand-in networks: a main network that thinks
// every stone is worth its column (a stone further right is worth more), so
// the best move is known, and a human network whose taste depends on the rank
// it is told.
struct ColumnNetwork: KataEvaluating {
    var weights: [Float]
    func evaluate(_ input: KataInput, board: KataBoard, next: KataColour) throws -> KataOutput {
        let n = board.size
        var lead: Float = 0
        for p in 0..<(n * n) where board.cells[p] != kEmpty {
            lead += Float(p % n) * (board.cells[p] == next ? 1 : -1)
        }
        var policy = weights
        for p in policy.indices where !board.isLegal(next, p) { policy[p] = 0 }
        let total = policy.reduce(0, +)
        return KataOutput(policy: policy.map { $0 / total }, pass: 0, winForMover: 0.5,
                          ownership: [Float](repeating: 0, count: n * n), leadForMover: lead)
    }
}
struct RankTasteNetwork: KataEvaluating {
    // The rank is how many of the metadata's rank places are set.
    func evaluate(_ input: KataInput, board: KataBoard, next: KataColour) throws -> KataOutput {
        let rank = Float(input.meta[6..<40].filter { $0 == 1 }.count)
        var policy = [Float](repeating: 0, count: board.cells.count)
        policy[0] = 1 / rank
        policy[1] = 1 - 1 / rank
        return KataOutput(policy: policy, pass: 0, winForMover: 0.5, ownership: [Float](repeating: 0, count: policy.count))
    }
}
do {
    let size = 9
    let config = GameConfiguration(size: size, handicap: 0, komi: 6.5)
    // The favourites, in order: (2,0), (5,1), (3,2), then everything else alike.
    var weights = [Float](repeating: 0.001, count: size * size)
    weights[0 * size + 2] = 0.5; weights[1 * size + 5] = 0.3; weights[2 * size + 3] = 0.1
    let main = ColumnNetwork(weights: weights)
    let opening: [GameEvent] = [.move(color: .black, point: Point(x: 4, y: 4)), .move(color: .white, point: Point(x: 4, y: 6))]
    func assess(_ point: Point, human: KataEvaluating? = nil) -> MoveAssessment? {
        try! KataReview.assess(events: opening + [.move(color: .black, point: point)], at: 2, configuration: config,
                               main: main, human: human, candidates: 3, ranks: [29, 14, 3])
    }
    let weak = assess(Point(x: 0, y: 8))!
    check(weak.options.count == 4 && weak.best.choice == .move(Point(x: 5, y: 1)), "review: the best of the favourites is the furthest right: \(weak.options)")
    check(approx(Double(weak.pointsLost), 5), "review: a stone on column 0 loses 5 against one on column 5 (\(weak.pointsLost))")
    check(approx(Double(weak.leadBefore), 0), "review: the lead before the move")
    check(zip(weak.options, weak.options.dropFirst()).allSatisfy { $0.lead >= $1.lead }, "review: the options are best first")
    let strong = assess(Point(x: 8, y: 8))!
    check(strong.pointsLost == 0 && strong.best.choice == strong.played, "review: a move better than every favourite loses nothing")
    let favourite = assess(Point(x: 5, y: 1))!
    check(favourite.options.count == 3 && favourite.pointsLost == 0, "review: a favourite is not counted twice")
    check(approx(Double(favourite.mainChoice), 0.3 / (0.9 + 0.001 * 76), 1e-4), "review: the main network's probability for the move (\(favourite.mainChoice))")
    let tasted = assess(Point(x: 0, y: 0), human: RankTasteNetwork())!
    check(Set(tasted.humanChoice.keys) == [29, 14, 3], "review: asked about the ranks given")
    check(approx(Double(tasted.humanChoice[29]!), 1 / 29.0, 1e-5) && approx(Double(tasted.humanChoice[3]!), 1 / 3.0, 1e-5),
          "review: each rank's own answer (\(tasted.humanChoice))")
    check(try! KataReview.assess(events: opening + [.pass(color: .black)], at: 2, configuration: config, main: main, human: nil) == nil,
          "review: a pass is not assessed")
    check(try! KataReview.assess(events: opening, at: 5, configuration: config, main: main, human: nil) == nil, "review: past the end")

    // The verdict, from an assessment made by hand: the played move is worth
    // nothing and the best option `lost`, so that is what the move gave away.
    let played = Point(x: 0, y: 0)
    func assessment(lost: Float, choices: [Int: Float]) -> MoveAssessment {
        MoveAssessment(
            leadBefore: 0,
            options: [MoveAssessment.Option(choice: .move(Point(x: 1, y: 1)), lead: lost),
                      MoveAssessment.Option(choice: .move(played), lead: 0)],
            played: .move(played), mainChoice: 0, humanChoice: choices
        )
    }
    let found: [Int: Float] = [14: 0.03, 3: 0.30]
    func verdict(_ lost: Float, _ choices: [Int: Float] = found, size: Int = 19, reference: Int = 14) -> MoveVerdict {
        KataReview.verdict(assessment(lost: lost, choices: choices), size: size, reference: reference)
    }
    check(KataReview.ranks(for: 14) == [14, 3], "verdict: 5k is asked about itself and 7d")
    check(KataReview.ranks(for: 29) == [29, 3], "verdict: 20k is asked about itself and 7d")
    check(KataReview.ranks(for: 3) == [3, 1], "verdict: 7d is measured against 9d, the only stronger level")
    check(verdict(3) == .mistake(pointsLost: 3, better: .move(Point(x: 1, y: 1))),
          "verdict: three points on 19x19 is a mistake, and the better move comes with it")
    check(verdict(2.9) != .mistake(pointsLost: 2.9, better: .move(Point(x: 1, y: 1))),
          "verdict: just under the threshold is not a mistake")
    check(verdict(2, size: 9) == .mistake(pointsLost: 2, better: .move(Point(x: 1, y: 1))),
          "verdict: two points is a mistake on 9x9, where there is less to give away")
    check(verdict(2.9, size: 9) == .mistake(pointsLost: 2.9, better: .move(Point(x: 1, y: 1))),
          "verdict: a mistake wins over a good move however the move was found")
    check(verdict(0.2) == .good, "verdict: giving up almost nothing, and 7d plays it ten times as often")
    check(verdict(0.6) == .ordinary, "verdict: half a point given away is already not praised")
    check(verdict(0.2, [14: 0.25, 3: 0.60]) == .ordinary, "verdict: not praised when the player's own level finds it anyway")
    check(verdict(0.2, [14: 0.01, 3: 0.04]) == .ordinary, "verdict: not praised when 7d hardly plays it either")
    check(verdict(0.2, [14: 0.10, 3: 0.15]) == .ordinary, "verdict: not praised unless the stronger player is twice as likely")
    check(verdict(0.2, [14: 0, 3: 0]) == .ordinary, "verdict: a move nobody plays at any level is not praised")
    check(verdict(0.2, [3: 0.30]) == .ordinary, "verdict: nothing to praise without the player's own level")
    check(verdict(0.2, [29: 0.03, 3: 0.30], reference: 29) == .good, "verdict: the same for a 20k player")

    // The curve: one lead per position, always from Black's side. The stand-in
    // network scores a stone by its column from the mover's side, so Black on
    // column 5 against White on column 4 is worth 1 to Black whoever is next.
    func lead(_ events: [GameEvent]) -> Float {
        try! KataReview.lead(after: events, configuration: config, main: main)
    }
    check(approx(Double(lead([])), 0), "curve: an empty board is level")
    check(approx(Double(lead([.move(color: .black, point: Point(x: 5, y: 0))])), 5),
          "curve: Black on column 5 is 5 to Black (\(lead([.move(color: .black, point: Point(x: 5, y: 0))])))")
    check(approx(Double(lead([.move(color: .white, point: Point(x: 5, y: 0))])), -5),
          "curve: the same stone played by White is 5 the other way")
    let pair: [GameEvent] = [.move(color: .black, point: Point(x: 5, y: 0)), .move(color: .white, point: Point(x: 4, y: 2))]
    check(approx(Double(lead(pair)), 1), "curve: read from Black's side whoever moves next (\(lead(pair)))")
    // The same number the assessment reports, so the curve and the verdicts
    // cannot tell different stories about one position.
    let atMove = assess(Point(x: 0, y: 8))!
    check(approx(Double(lead(opening)), Double(atMove.leadBefore)),
          "curve: agrees with the assessment's lead before the move, Black to play (\(lead(opening)) vs \(atMove.leadBefore))")
}
print("group 2: player decisions")

// MARK: - 3 and 4. The real networks

// MARK: - Dead stones, with a stand-in network

// A network whose ownership is simply who has a stone there, from the mover's
// side: enough to tell whether the symmetries are put back where they came from.
struct StonesNetwork: KataEvaluating {
    func evaluate(_ input: KataInput, board: KataBoard, next: KataColour) throws -> KataOutput {
        KataOutput(
            policy: [Float](repeating: 0, count: board.cells.count), pass: 0, winForMover: 0.5,
            ownership: board.cells.map { $0 == kEmpty ? 0 : ($0 == next ? 1 : -1) }
        )
    }
}

do {
    let n = 5
    for k in 0..<8 {
        let image = Set((0..<(n * n)).map { DeadStones.transform(k, $0, size: n) })
        check(image.count == n * n, "dead stones: symmetry \(k) is not one-to-one")
    }
    check((0..<(n * n)).allSatisfy { DeadStones.transform(0, $0, size: n) == $0 }, "dead stones: the first symmetry moves a point")

    // A board that no symmetry maps onto itself.
    var cells = [KataColour](repeating: kEmpty, count: n * n)
    cells[0] = kBlack; cells[1] = kBlack; cells[7] = kWhite; cells[8] = kWhite; cells[14] = kBlack; cells[22] = kWhite
    let expected: [Float] = cells.map { $0 == kEmpty ? 0 : ($0 == kWhite ? 1 : -1) }
    for symmetries in [1, 3, 8] {
        let ownership = try DeadStones.ownershipWhite(
            cells: cells, size: n, komi: 6.5, using: StonesNetwork(), settings: .init(symmetries: symmetries)
        )
        check(ownership == expected, "dead stones: with \(symmetries) symmetries the ownership came back moved: \(ownership)")
    }

    // Chains, and where the lines between dead, unsure and alive fall.
    var ownership = [Float](repeating: 0, count: n * n)
    ownership[0] = 0.9; ownership[1] = 0.9     // black stones the network thinks White owns: dead
    ownership[7] = 0.8; ownership[8] = 0.8     // white stones it thinks White owns: alive
    ownership[14] = -0.1                       // a black stone with nobody sure: unsure
    ownership[22] = 0.95                       // a white stone that is white's: alive
    let chains = DeadStones.chains(cells: cells, size: n, ownershipWhite: ownership)
    check(chains.count == 4, "dead stones: \(chains.count) chains")
    let suggestion = DeadStones.suggestion(from: chains)
    check(Set(suggestion.dead) == [0, 1], "dead stones: dead \(suggestion.dead)")
    check(Set(suggestion.uncertain) == [14], "dead stones: unsure \(suggestion.uncertain)")
    check(DeadStones.suggestion(from: []).dead.isEmpty, "dead stones: stones on an empty board")
}

let modelsDirectory = arguments.count >= 3 ? arguments[2] : ""
// The folder holds either the converter's .mlpackage or what Xcode makes of
// it for the app, .mlmodelc; the second is how a build's own copy is checked.
func modelURL(_ name: String) -> URL {
    let base = URL(fileURLWithPath: modelsDirectory)
    let package = base.appendingPathComponent("\(name).mlpackage")
    return FileManager.default.fileExists(atPath: package.path) ? package : base.appendingPathComponent("\(name).mlmodelc")
}
let humanURL = modelURL("human19")
let mainURL = modelURL("main19")

if modelsDirectory.isEmpty || !FileManager.default.fileExists(atPath: humanURL.path) || !FileManager.default.fileExists(atPath: mainURL.path) {
    print("groups 3 and 4 SKIPPED: no models in '\(modelsDirectory)' (run scripts/fetch-katago-models.sh)")
} else {
    let human = try KataCoreMLNetwork(url: humanURL, isHuman: true)
    let main = try KataCoreMLNetwork(url: mainURL, isHuman: false)

    var humanTop1 = 0, mainTop1 = 0
    var humanKL = 0.0, mainKL = 0.0
    var winError = 0.0, humanPassError = 0.0
    var worst: [(Double, String)] = []
    var passAgree = 0, passPlays = 0, mainPassError = 0.0
    var ownershipPositions = 0, ownershipPoints = 0, ownershipConfident = 0, ownershipSignFlips = 0
    var ownershipError = 0.0, ownershipWorst = 0.0
    var leadPositions = 0, leadError = 0.0, leadWorst = 0.0
    func compare(_ output: KataOutput, _ net: ReferenceNet) -> (topSame: Bool, kl: Double) {
        // Passing is one of the options, and where a game is ending nearly all of the probability.
        var kl = net.pass > 1e-9 ? net.pass * log(net.pass / max(Double(output.pass), 1e-9)) : 0.0
        var bestRef = -1.0, bestMine = -1.0, refTop = -1, mineTop = -1
        for (key, p) in net.policy {
            let i = Int(key)!
            let mine = Double(output.policy[i])
            if p > 1e-9 { kl += p * log(p / max(mine, 1e-9)) }
            if p > bestRef { bestRef = p; refTop = i }
        }
        for (i, p) in output.policy.enumerated() where Double(p) > bestMine { bestMine = Double(p); mineTop = i }
        return (refTop == mineTop, kl)
    }
    for position in reference.positions {
        let encoding = KataEncoder.encode(events: position.events, configuration: position.configuration, rank: position.rank)
        let next: KataColour = encoding.next == .black ? kBlack : kWhite
        let h = try human.evaluate(encoding.input, board: encoding.board, next: next)
        let m = try main.evaluate(encoding.input, board: encoding.board, next: next)
        // What the app really asks of the main network: pass or play. KataGo's
        // answer is read from its own numbers in the same way.
        let refPasses = position.main.pass > (position.main.policy.values.max() ?? 0)
        let minePasses = m.pass > (m.policy.max() ?? 0)
        passAgree += refPasses == minePasses ? 1 : 0
        passPlays += refPasses ? 1 : 0
        mainPassError = max(mainPassError, abs(Double(m.pass) - position.main.pass))
        if refPasses != minePasses { print("  pass decision differs: \(position.name) (KataGo passes: \(refPasses), pass \(m.pass) vs \(position.main.pass))") }
        let hc = compare(h, position.human)
        let mc = compare(m, position.main)
        humanTop1 += hc.topSame ? 1 : 0; humanKL += hc.kl
        worst.append((hc.kl, "\(position.name): human KL \(String(format: "%.4f", hc.kl)), pass \(String(format: "%.4f", Double(h.pass))) vs KataGo \(String(format: "%.4f", position.human.pass))"))
        mainTop1 += mc.topSame ? 1 : 0; mainKL += mc.kl
        humanPassError = max(humanPassError, abs(Double(h.pass) - position.human.pass))
        let whiteWin = encoding.next == .white ? Double(m.winForMover) : 1 - Double(m.winForMover)
        winError += abs(whiteWin - position.main.whiteWin)
        if let reference = position.main.whiteLead {
            let white = Double(encoding.next == .white ? m.leadForMover : -m.leadForMover)
            leadPositions += 1
            leadError += abs(white - reference)
            leadWorst = max(leadWorst, abs(white - reference))
        }
        if let reference = position.main.whiteOwnership, reference.count == m.ownership.count {
            ownershipPositions += 1
            for (i, theirs) in reference.enumerated() {
                // The network's ownership is the mover's: +1 is the side to play.
                let mine = Double(m.ownership[i])
                let white = encoding.next == .white ? mine : -mine
                let difference = abs(white - theirs)
                ownershipError += difference
                ownershipWorst = max(ownershipWorst, difference)
                ownershipPoints += 1
                if abs(theirs) > 0.5 {
                    ownershipConfident += 1
                    if (white > 0) != (theirs > 0) { ownershipSignFlips += 1 }
                }
            }
        }
    }
    let n = Double(reference.positions.count)
    print(String(format: "group 3: human top-1 %d/%d, mean KL %.5f, max pass diff %.4f | main top-1 %d/%d, mean KL %.5f, mean win-rate diff %.4f",
                 humanTop1, reference.positions.count, humanKL / n, humanPassError, mainTop1, reference.positions.count, mainKL / n, winError / n))
    if ownershipPoints > 0 {
        print(String(format: "group 3: main ownership over %d positions: mean difference %.4f, largest %.3f, side disagrees at %d of %d points KataGo is sure of",
                     ownershipPositions, ownershipError / Double(ownershipPoints), ownershipWorst, ownershipSignFlips, ownershipConfident))
    }
    if leadPositions > 0 {
        print(String(format: "group 3: main score lead over %d positions: mean difference %.3f points, largest %.3f",
                     leadPositions, leadError / Double(leadPositions), leadWorst))
    }
    check(leadPositions == 0 || leadError / Double(leadPositions) < 0.05, "the main network's score lead is off by \(leadError / Double(max(leadPositions, 1))) points on average")
    check(leadWorst < 0.25, "the main network's score lead is off by \(leadWorst) points in one position")
    check(ownershipPoints == 0 || ownershipError / Double(ownershipPoints) < 0.005,
          "the main network's ownership is off by \(ownershipError / Double(max(ownershipPoints, 1))) on average")
    check(ownershipWorst < 0.05, "the main network's ownership is off by \(ownershipWorst) at one point")
    check(ownershipSignFlips == 0, "the main network's ownership names the other side at \(ownershipSignFlips) points KataGo is sure of")
    print("  main network passes as KataGo's does in \(passAgree)/\(reference.positions.count) positions (\(passPlays) of them passes); largest pass probability difference \(String(format: "%.4f", mainPassError))")
    check(passAgree == reference.positions.count, "the main network's decision to pass differs from KataGo's in \(reference.positions.count - passAgree) positions")
    check(mainPassError < 0.06, "the main network's pass probability is off by \(mainPassError)")
    for w in worst.sorted(by: { $0.0 > $1.0 }).prefix(4) { print("  worst: \(w.1)") }
    check(humanTop1 == reference.positions.count, "the human network's favourite move differs from KataGo's in \(reference.positions.count - humanTop1) positions")
    check(humanKL / n < 0.001, "the human network's policy is too far from KataGo's (KL \(humanKL / n))")
    check(humanPassError < 0.01, "the human network's pass probability is off by \(humanPassError)")
    // The main network is compared looser: KataGo mixes in a policy optimism
    // that the app does not, and the app only uses its pass probability.
    check(Double(mainTop1) >= 0.95 * n, "the main network's favourite move differs from KataGo's too often (\(mainTop1)/\(Int(n)))")
    check(mainKL / n < 0.01, "the main network's policy is too far from KataGo's (KL \(mainKL / n))")
    check(winError / n < 0.02, "the main network's win rate is off by \(winError / n) on average")

    // Whole games, refereed by GameFlow, ending as games end.
    for (size, rank, seed) in [(9, 24, UInt64(1)), (9, 14, UInt64(2)), (13, 9, UInt64(3))] {
        let config = GameConfiguration(size: size, handicap: 0, komi: 6.5)
        let player = KataPlayer(human: human, main: main, rank: rank)
        var generator = SplitMix64(state: seed)
        var events: [GameEvent] = []
        var illegal = 0
        var state = GameFlow.replay(events, configuration: config)
        let started = Date()
        while state.status == .inProgress && events.count < size * size * 3 {
            let colour = state.currentColor
            let choice = try player.choose(
                events: events, configuration: config,
                isLegal: { point in
                    validateMove(state.board, point, colour, moveNumber: turnMoveNumber(state.nextMoveNumber, handicap: 0), history: state.history).isValid
                },
                using: &generator
            )
            switch choice {
            case let .move(point):
                if let event = try? GameFlow.move(point, as: colour, in: state, configuration: config) { events.append(event) } else { illegal += 1; events.append(.pass(color: colour)) }
            case .pass:
                events.append(.pass(color: colour))
            }
            state = GameFlow.replay(events, configuration: config)
        }
        check(illegal == 0, "\(size)x\(size) rank \(rank): the engine proposed \(illegal) moves the referee refused")
        check(state.status == .scoring, "\(size)x\(size) rank \(rank): the game did not end by two passes in \(events.count) moves")
        print(String(format: "group 4: %dx%d rank %d ended after %d moves in %.1f s", size, size, rank, events.count, Date().timeIntervalSince(started)))
    }
    // Group 5: the path the board screen takes. A person (random legal moves)
    // against the real computer through LocalTransport and the actor that
    // owns the networks, with the networks let go of half way.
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
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kata-engine-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: scratch) }
    let computer = ComputerOpponent(locate: { (humanURL, mainURL) })
    let transport = LocalTransport(store: OfflineGameStore(directory: scratch), computer: computer)
    let record = try transport.store.create(
        size: 9, handicap: 0, komi: nil as Double?, title: nil, computer: ComputerSeat(rank: "5k", colour: .white)
    )
    var person = SplitMix64(state: 77)
    let began = Date()
    var computerTime = 0.0
    var played = 0
    for turn in 0..<30 {
        if turn == 10 { try runBlocking { await computer.unload() } }
        let state = try runBlocking { try await transport.state(gameId: record.id) }
        if state.status != "in_progress" { break }
        // The first point the referee takes, from a random start.
        let start = Int(person.next() % 81)
        var moved = false
        for offset in 0..<81 {
            let p = (start + offset) % 81
            let x = p % 9, y = p / 9
            if try runBlocking({ try await transport.validateMove(gameId: record.id, x: x, y: y, color: .black) }).valid {
                _ = try runBlocking { try await transport.makeMove(gameId: record.id, x: x, y: y, color: .black) }
                moved = true
                break
            }
        }
        check(moved, "group 5: the person had no legal move at turn \(turn)")
        let before = Date()
        try runBlocking { try await transport.playComputerTurn(gameId: record.id) }
        computerTime += Date().timeIntervalSince(before)
        played += 1
    }
    let events = try transport.store.load(record.id).gameEvents
    let colours = events.map { event -> StoneColor? in
        switch event {
        case let .move(colour, _), let .pass(colour): return colour
        default: return nil
        }
    }
    check(events.count == played * 2, "group 5: \(events.count) events after \(played) turns")
    check(colours.enumerated().allSatisfy { $0.element == ($0.offset % 2 == 0 ? .black : .white) }, "group 5: the colours do not alternate")
    print(String(format: "group 5: %d turns through LocalTransport and the actor in %.1f s (computer %.1f s, first move included)", played, Date().timeIntervalSince(began), computerTime))

    // The same with a handicap, the computer on either side: after the stones
    // White moves first, which is the computer's move when it is White.
    for (computerColour, level) in [(StoneColor.white, "20k"), (.black, "b3")] {
        let person: StoneColor = computerColour == .white ? .black : .white
        let handicapGame = try transport.store.create(
            size: 9, handicap: 4, komi: 0.5, title: nil, computer: ComputerSeat(rank: level, colour: computerColour)
        )
        var generator = SplitMix64(state: 5)
        for turn in 0..<8 {
            let state = try runBlocking { try await transport.state(gameId: handicapGame.id) }
            if state.status != "in_progress" { break }
            if state.currentColor == person {
                var moved = false
                let start = Int(generator.next() % 81)
                for offset in 0..<81 where !moved {
                    let p = (start + offset) % 81
                    if try runBlocking({ try await transport.validateMove(gameId: handicapGame.id, x: p % 9, y: p / 9, color: person) }).valid {
                        _ = try runBlocking { try await transport.makeMove(gameId: handicapGame.id, x: p % 9, y: p / 9, color: person) }
                        moved = true
                    }
                }
                check(moved, "group 5: handicap, the person had no legal move at turn \(turn)")
            } else {
                try runBlocking { try await transport.playComputerTurn(gameId: handicapGame.id) }
            }
        }
        let kept = try transport.store.load(handicapGame.id).gameEvents
        let played = kept.dropFirst().map { event -> StoneColor? in
            if case let .move(colour, _) = event { return colour }
            if case let .pass(colour) = event { return colour }
            return nil
        }
        check({ if case .handicap(let points) = kept.first { return points.count == 4 } else { return false } }(), "group 5: a handicap game starts with its four stones")
        check(played.count == 8 && played.enumerated().allSatisfy { $0.element == ($0.offset % 2 == 0 ? .white : .black) },
              "group 5: handicap, computer \(computerColour): white does not move first and alternate (\(played))")
    }
    print("group 5: handicap games, the computer on each side")

    // 6. The suggestion of dead stones on two real games (shared/fixtures/dead-stones.json):
    // the stones it marks, and the result the app then counts.
    struct DeadStonesFixture: Decodable {
        struct Game: Decodable {
            let name: String
            let size: Int
            let handicap: Int
            let komi: Double
            let moves: [ReferenceMove]
            let dead: [String]
            let result: String
        }
        let games: [Game]
    }
    if let data = FileManager.default.contents(atPath: "shared/fixtures/dead-stones.json"),
       let fixture = try? JSONDecoder().decode(DeadStonesFixture.self, from: data) {
        let letters = Array("ABCDEFGHJKLMNOPQRST")
        func number(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) }
        for game in fixture.games {
            let n = game.size
            let configuration = GameConfiguration(size: n, handicap: game.handicap, komi: game.komi)
            var events = GameFlow.openingEvents(configuration: configuration)
            for m in game.moves {
                let colour: StoneColor = m.c == "black" ? .black : .white
                if let x = m.x, let y = m.y { events.append(.move(color: colour, point: Point(x: x, y: y))) } else { events.append(.pass(color: colour)) }
            }
            let flow = GameFlow.replay(events, configuration: configuration)
            let cells: [KataColour] = flow.board.flatMap { $0.map { $0 == .black ? kBlack : ($0 == .white ? kWhite : kEmpty) } }
            let ownership = try DeadStones.ownershipWhite(cells: cells, size: n, komi: Float(game.komi), using: main)
            let suggestion = DeadStones.suggestion(from: DeadStones.chains(cells: cells, size: n, ownershipWhite: ownership))
            let found = suggestion.dead.map { "\(letters[$0 % n])\(n - $0 / n)" }.sorted()
            check(found == game.dead.sorted(), "group 6: \(game.name): the network marks \(found), expected \(game.dead.sorted())")
            let (effective, captures) = applyDeadStones(flow.board, flow.captures, suggestion.dead.map { Point(x: $0 % n, y: $0 / n) })
            let score = scoreBoard(effective, captures, komi: game.komi)
            let counted = "\(score.winner == .black ? "Black" : "White") wins by \(number(score.margin)) (B: \(number(score.black)), W: \(number(score.white)))"
            check(counted == game.result, "group 6: \(game.name): counts \(counted), expected \(game.result)")
        }
        print("group 6: dead stones on \(fixture.games.count) real games")
    } else {
        print("group 6 SKIPPED: no shared/fixtures/dead-stones.json (run from the repository root)")
    }
}

print("\(checks) checks, \(failures) failed")
exit(failures == 0 ? 0 : 1)
