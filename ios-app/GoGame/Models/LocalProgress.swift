import Foundation

// The progress series, built from the games on this phone rather than asked
// of the server. What the chart needs is per-game rows — when it was
// played, by how much it was won, which tags it carried — and every one of
// those is already in an offline game's own record. None of the statistics
// live here: the trend, the splits and the quality chart are computed in
// ProgressChartView from whichever series it was handed.
//
// This is fewer games than the server would list, never more: games the
// server keeps are missing, and nothing here reaches for them. The chart
// says so when it is drawn from this.
//
// The selection mirrors GET /api/progress exactly, because a series that
// quietly counted different games offline would be worse than no series —
// the chart's whole claim is that it compares like with like:
//
//   - counted games only, so there is a margin to plot. A resignation or a
//     loss on time has no number to it and the server leaves it out too
//     (`end_reason = 'scoring'`, which here is `scoredResult` being set).
//   - no variations (`continued_from IS NULL`): a position retried is not
//     another game played.
//   - the arena's own games, narrowed by one more tag when asked.
//   - oldest first, by when the game was started.
enum LocalProgress {
    static func series(arena: String, filter: String?) -> ProgressSeries {
        let wanted = arena.lowercased()
        let narrowing = filter?.lowercased()
        let games = OfflineGameStore.shared.all()
            .filter { $0.continuedFrom == nil }
            .filter { $0.arena?.lowercased() == wanted }
            .filter { record in
                guard let narrowing else { return true }
                return (record.tags ?? []).contains { $0.lowercased() == narrowing }
            }
            .sorted { $0.createdAt < $1.createdAt }
            .compactMap { entry($0, arena: wanted) }
        return ProgressSeries(arena: wanted, filter: narrowing, games: games)
    }

    /// One game, or nil when it has no margin to contribute.
    ///
    /// The id is the device's own, not the one the game was given when it
    /// was published: that is the id this phone's review of it is filed
    /// under, and the review is where the second chart's numbers come from.
    private static func entry(_ record: OfflineGameRecord, arena: String) -> ProgressGame? {
        guard let scored = record.scoredResult, let (blackWon, points) = result(scored) else { return nil }
        // From this player's own side, so a positive margin is always a win
        // for them — and a game played from both sides is read from
        // black's, which is how the server reads one too.
        let mine = record.myColor == .white ? !blackWon : blackWon
        return ProgressGame(
            gameId: record.id,
            title: record.title,
            startedAt: record.createdAt,
            finishedAt: record.updatedAt,
            // The arena itself left out: every game here carries it, so it
            // divides nothing, and leaving it in would offer it as a
            // comparison in the choice-tag analysis.
            tags: (record.tags ?? []).filter { $0.lowercased() != arena },
            margin: mine ? points : -points,
            opponent: opponent(record),
            katagoRank: record.computer?.rank
        )
    }

    /// "B+6.5" as (blackWon, 6.5) — the form GameFlow.shortResult writes.
    /// A resignation ("B+R") or a loss on time ("W+T") has no number and is
    /// not a row in the series.
    private static func result(_ scored: String) -> (blackWon: Bool, points: Double)? {
        guard let separator = scored.firstIndex(of: "+") else { return nil }
        let winner = scored[scored.startIndex..<separator]
        guard winner == "B" || winner == "W" else { return nil }
        guard let points = Double(scored[scored.index(after: separator)...]) else { return nil }
        return (winner == "B", points)
    }

    /// Nobody, for a game played from both sides of the board: naming the
    /// player as their own opponent would put the same name on every row.
    private static func opponent(_ record: OfflineGameRecord) -> String? {
        switch record.myColor {
        case .both: return nil
        case .black: return record.whiteName
        case .white: return record.blackName
        }
    }
}
