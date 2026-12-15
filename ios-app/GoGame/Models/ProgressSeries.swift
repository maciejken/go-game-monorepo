import Foundation

// Mirrors GET /api/progress: the games that count towards the progress
// chart, already narrowed server-side to the quick game preset.
//
// The preset comes back with them because the chart has to say what it is
// a chart of — a margin only means something alongside the board size,
// the komi and who (or what) was on the other side.
struct ProgressPreset: Codable {
    let mode: String
    let size: Int
    let handicap: Int
    let komi: Double
    let timeControl: String?
    let opponentUsername: String?
    // The rank of a series against KataGo; nil for any rank, and from a
    // server that predates it.
    let katagoRank: String?
}

struct ProgressGame: Codable, Identifiable {
    let gameId: String
    let title: String?
    // When the game was played. The series is in this order. Absent from a
    // server that predates it, where the end of the game is the only date
    // there is.
    let startedAt: Int?
    let finishedAt: Int
    var playedAt: Int { startedAt ?? finishedAt }
    // Points, from this user's own side: positive is a win by that much,
    // negative a loss, and zero the tie that only a whole-number komi can
    // produce. A game with no number to it at all — a resignation, a loss
    // on time — isn't in the series.
    // The game's tags, first one first, as the server's own order has
    // them. nil from a server that predates them — which is not the same
    // as a game with none.
    let tags: [String]?
    let margin: Double
    // nil for a game played alone, where there is no other player.
    let opponent: String?
    // The rank KataGo played at, for a game against it; from a server that
    // predates it, or for any other opponent, nil.
    let katagoRank: String?

    var id: String { gameId }
}

struct ProgressSeries: Codable {
    let preset: ProgressPreset
    let games: [ProgressGame]
}
