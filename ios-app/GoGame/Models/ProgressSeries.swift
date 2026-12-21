import Foundation

// Mirrors GET /api/progress: the games that count towards the progress
// chart, narrowed server-side to one arena and, if asked for, to those of
// its games that also carry some other tag.
//
// Tags rather than the quick game preset's settings, because a game the
// phone plays itself is configured on the phone and reaches the server
// already finished — its tags come with it, and they are the only thing
// both sides agree on. A tag is a promise rather than a fact, which is
// the point: progress is worth something because the person is honest
// with themselves, not because a server checked the settings.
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
    // The game's other tags, first one first, as the server's own order
    // has them — the arena itself left out, since every game here carries
    // it and it divides nothing. nil from a server that predates them,
    // which is not the same as a game with none.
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
    // The arena the series is of and the tag it was narrowed by, as the
    // server read them: lowercase. A null arena is the server saying it
    // had nothing to draw — the word asked for is not an arena.
    let arena: String?
    let filter: String?
    let games: [ProgressGame]
}
