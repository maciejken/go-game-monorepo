import Foundation

// The ranks a KataGo opponent can play like, weakest first. The list that is
// actually checked is KATAGO_RANKS in server/src/katago.ts; this is the same
// list, for the pickers.
enum KataGo {
    static let ranks = (1...20).reversed().map { "\($0)k" } + (1...9).map { "\($0)d" }
    static let defaultRank = "5k"
}

// The one saved new-game configuration behind the shake-to-play gesture,
// stored server-side (see quick_game_presets) so it follows the account
// rather than the device. Mirrors the fields the new-game form collects;
// shaking turns these into a plain POST /api/games, so every rule that
// endpoint enforces still applies when the game is actually created.
struct QuickGamePreset: Codable, Equatable {
    var mode: String
    var size: Int
    var handicap: Int
    var komi: Double
    // nil is "unlimited" — the same null the server stores for a game
    // without a clock, rather than a third string to keep in sync.
    var timeControl: String?
    var gnugoLevel: Int?
    // The rank KataGo plays like, for the "katago" mode.
    var katagoRank: String?
    var color: String
    var opponentUsername: String?
    // Stamped onto every game this preset starts, so quick games are
    // findable as a group afterwards.
    var tags: [String]
    var shakeToPlay: Bool

    // Only used until the first fetch lands; the server has its own copy
    // of these defaults for a user who has never saved one — including
    // whether that default is a game against GNU Go, which only a server
    // that plays them will say. Local here because it is the one mode
    // every server can start: showing a mode that might not exist, even
    // for the moment before the fetch answers, is how "Vs. Computer"
    // ended up selectable on a server without it.
    static let fallback = QuickGamePreset(
        mode: "local",
        size: 9,
        handicap: 0,
        komi: 6.5,
        timeControl: "standard",
        gnugoLevel: 5,
        katagoRank: nil,
        color: "black",
        opponentUsername: nil,
        tags: [],
        shakeToPlay: false
    )

    // The modes that never reach the server: the game is made and kept on
    // this phone, so the preset is too. (The server would not know them: it
    // turns any mode it does not recognise into GNU Go.) A game against the
    // computer here keeps its rank in `katagoRank`.
    static let deviceModes = ["offline", "nearby", "computer"]
    var isOnDevice: Bool { Self.deviceModes.contains(mode) }

    // createGame takes "unlimited" where the preset stores nil.
    var timeControlName: String { timeControl ?? "unlimited" }
}
