import Foundation

// A straight line through the margins by least squares — the only thing on
// the progress screen that answers "am I getting better" rather than "how
// did that game go".
//
// Here rather than in the view that draws it because the comparisons below
// are measured against it, and because arithmetic that a conclusion rests
// on should be checkable without a screen.
struct Trend {
    let slope: Double
    let intercept: Double
    // The slope's own standard error, and the scatter it comes from.
    let standardError: Double
    let scatter: Double
    let count: Int

    func value(at position: Int) -> Double { intercept + slope * Double(position) }

    // Go margins are noisy enough that a run of luck tilts the line, so a
    // slope only counts when it is at least twice the error on it — the
    // usual "about 95%" line.
    var threshold: Double { 2 * standardError }
    var isClear: Bool { standardError > 0 ? abs(slope) >= threshold : slope != 0 }
    var t: Double { standardError > 0 ? slope / standardError : 0 }

    /// The same bar expressed over the whole series rather than per game:
    /// the smallest change from first game to last that could count.
    ///
    /// Points a game is the honest form and an unreadable one — a tenth of
    /// a point a game means nothing to anybody. Over the span of the
    /// series it becomes a number a person can hold against what they
    /// believe they have improved by, and often a startling one.
    var leastVisibleChange: Double { threshold * Double(count - 1) }

    /// How many games the series would have to hold for the slope now
    /// fitted to reach twice its own error, supposing the games went on as
    /// they have.
    ///
    /// Nil when the slope is too flat to arrive however many are added.
    /// That is not the arithmetic giving up but the answer: what would have
    /// to change is the results, not how many of them there are.
    func gamesNeeded(cap: Int = 2000) -> Int? {
        guard scatter > 0, slope != 0 else { return nil }
        // Counting means |slope| >= 2 * scatter / sqrt(sxx), and sxx for n
        // games played in order is n(n^2 - 1)/12 — so what is wanted is
        // the smallest n whose sxx carries the slope already fitted. The
        // cube root lands within a game or two of it; the loop walks the
        // rest, and stops rather than hunting a slope that never arrives.
        let wanted = (2 * scatter / abs(slope)) * (2 * scatter / abs(slope))
        // Asked first, because past the cap there is no answer worth
        // giving anyway, and because it keeps the estimate below inside
        // what an Int can hold: a slope near enough to zero sends the
        // cube root to infinity, and converting that would not return.
        guard sxx(cap) >= wanted else { return nil }
        var n = max(count, Int(pow(12 * wanted, 1.0 / 3.0)))
        while n <= cap {
            if sxx(n) >= wanted { return n }
            n += 1
        }
        return nil
    }

    /// The spread of n game positions about their own middle, which is
    /// what a slope's error is divided by: n(n^2 - 1)/12 for 1...n.
    private func sxx(_ n: Int) -> Double {
        Double(n) * (Double(n) * Double(n) - 1) / 12
    }

    /// Fitted to the margins in the order they were played, the first game
    /// at position 1.
    ///
    /// Nil under a handful of games, where a fitted line says more about
    /// the last result than about the player.
    static func fit(_ margins: [Double]) -> Trend? {
        guard margins.count >= 5 else { return nil }
        let n = Double(margins.count)
        let xs = margins.indices.map { Double($0 + 1) }
        let meanX = xs.reduce(0, +) / n
        let meanY = margins.reduce(0, +) / n
        let sxx = xs.reduce(0.0) { $0 + ($1 - meanX) * ($1 - meanX) }
        guard sxx > 0 else { return nil }
        let sxy = zip(xs, margins).reduce(0.0) { $0 + ($1.0 - meanX) * ($1.1 - meanY) }
        let slope = sxy / sxx
        let intercept = meanY - slope * meanX
        // The residual scatter gives the slope its own standard error, and
        // a t of 2 is the usual "about 95%" line. Rough at this sample
        // size, which is why the wording it drives hedges rather than
        // declares.
        let residuals = zip(xs, margins).reduce(0.0) { sum, pair in
            let fitted = intercept + slope * pair.0
            return sum + (pair.1 - fitted) * (pair.1 - fitted)
        }
        let scatter = (residuals / (n - 2)).squareRoot()
        return Trend(
            slope: slope,
            intercept: intercept,
            standardError: scatter / sxx.squareRoot(),
            scatter: scatter,
            count: margins.count
        )
    }

    /// What is left of each result once the run it sits in is accounted
    /// for: its distance from the fitted line. With too few games to fit
    /// one, the average stands in for it.
    ///
    /// This is what the comparisons below are made on rather than the
    /// margins themselves. Someone who takes up a habit and keeps it would
    /// otherwise see their improvement over those weeks attributed to the
    /// habit, when the same weeks would have improved without it.
    static func residuals(_ margins: [Double]) -> [Double] {
        guard !margins.isEmpty else { return [] }
        if let trend = fit(margins) {
            return margins.indices.map { margins[$0] - trend.value(at: $0 + 1) }
        }
        let mean = margins.reduce(0, +) / Double(margins.count)
        return margins.map { $0 - mean }
    }
}

/// A stretch of the day, for asking whether the hour a game was played at
/// made any difference to it.
///
/// Four wide bands and not twenty-four hours: a few dozen games spread over
/// twenty-four buckets is noise, and nobody plays differently at 14:00 than
/// at 15:00. The boundaries are the ordinary ones — the night band wraps
/// past midnight, which is the whole reason anybody asks the question.
enum DayBand: String, CaseIterable, Hashable {
    case morning, afternoon, evening, night

    func contains(hour: Int) -> Bool {
        switch self {
        case .morning: return (5...11).contains(hour)
        case .afternoon: return (12...16).contains(hour)
        case .evening: return (17...21).contains(hour)
        case .night: return hour >= 22 || hour <= 4
        }
    }
}

/// What a comparison is of: a tag some of the games in a series carry, or
/// the part of the day they were played in.
///
/// A tag asked about here is a secondary one — not among the tags the
/// series was selected by, which every game in it carries and which
/// therefore divide nothing.
enum SplitSubject: Hashable {
    case tag(String)
    case hours(DayBand)
}

/// One comparison: the games that carry something, against the games that
/// don't, in points.
struct GameSplit: Identifiable {
    let subject: SplitSubject
    /// How many games are on each side of it.
    let count: Int
    let otherCount: Int
    /// How much better the games that carry it went than the games that
    /// don't, in points, with the run they sit in held still rather than
    /// measured from zero. Negative means worse.
    let difference: Double
    /// The error on that difference, from how widely the games scatter
    /// about their own averages.
    let standardError: Double

    /// The same "twice its own error" line the trend is held to, so that a
    /// difference found here means what a trend means.
    var threshold: Double { 2 * standardError }
    var isClear: Bool { standardError > 0 && abs(difference) >= threshold }

    var id: String {
        switch subject {
        case .tag(let tag): return "tag:" + tag.lowercased()
        case .hours(let band): return "hours:" + band.rawValue
        }
    }
}

/// Everything in a series worth comparing it by.
///
/// Nothing here is evidence of a cause. A tag is chosen, not dealt: someone
/// who plays an opening only when they feel sharp will find that the
/// opening works, when what they measured was the mood. The screen says so;
/// this type only does the arithmetic.
enum ProgressSplits {
    /// Both sides need games before the difference between them means
    /// anything. Four is the fewest that leaves any scatter to measure at
    /// all — below it a comparison is two anecdotes.
    static let minimumEachSide = 4

    /// Ordered by how big the difference is, largest first, so that what
    /// stands out is at the top whether or not it counts yet. Ties fall
    /// back to the subject's own name, so the list doesn't shuffle between
    /// one reading and the next.
    static func all(games: [ProgressGame], selected: [String], calendar: Calendar = .current) -> [GameSplit] {
        let residuals = Trend.residuals(games.map(\.margin))
        let subjects = candidateTags(games, selected: selected).map(SplitSubject.tag)
            + DayBand.allCases.map(SplitSubject.hours)
        return subjects
            .compactMap { subject in
                compare(
                    subject,
                    inside: games.indices.filter { carries(games[$0], subject, calendar) },
                    residuals: residuals
                )
            }
            .sorted {
                abs($0.difference) == abs($1.difference)
                    ? $0.id < $1.id
                    : abs($0.difference) > abs($1.difference)
            }
    }

    /// Every tag the series' games carry except the ones it was selected
    /// by, in the order they are first met, keeping the casing they were
    /// written with.
    private static func candidateTags(_ games: [ProgressGame], selected: [String]) -> [String] {
        let selecting = Set(selected.map { $0.lowercased() })
        var seen = Set<String>()
        var tags: [String] = []
        for game in games {
            for tag in game.tags ?? [] {
                let key = tag.lowercased()
                guard !selecting.contains(key), seen.insert(key).inserted else { continue }
                tags.append(tag)
            }
        }
        return tags
    }

    private static func carries(_ game: ProgressGame, _ subject: SplitSubject, _ calendar: Calendar) -> Bool {
        switch subject {
        case .tag(let tag):
            return (game.tags ?? []).contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
        case .hours(let band):
            let played = Date(timeIntervalSince1970: Double(game.playedAt) / 1000)
            return band.contains(hour: calendar.component(.hour, from: played))
        }
    }

    /// What carrying it is worth on its own, with the run held still, and
    /// the error on that. Nil when either side is too small to say
    /// anything, which is also how a tag every game carries, or none does,
    /// drops out: one of its sides is empty.
    ///
    /// Averaging each side's residuals and subtracting is not this, and it
    /// goes wrong in the very case the detrending above exists for. Taking
    /// the trend out of the margins leaves it in the question: a habit
    /// taken up partway and kept is mostly a statement about how late a
    /// game was played, so the line already passes through the games that
    /// carry it and there is next to nothing left over for the tag to be
    /// credited with. The tag has to be put through the same sieve —
    /// reduced to the part of it the run does not predict — before the two
    /// can be compared. Skipping that shrinks a real effect by the share
    /// of the tag the run explains, which for four tagged games at the end
    /// of ten is three quarters of it.
    ///
    /// Three things have been fitted once this returns — the line's slope,
    /// its height, and the tag — so three degrees of freedom are gone. At a
    /// few dozen games the threshold is a rule of thumb anyway, which is
    /// why the wording it drives hedges.
    private static func compare(_ subject: SplitSubject, inside: [Int], residuals: [Double]) -> GameSplit? {
        let carrying = Set(inside)
        let others = residuals.indices.filter { !carrying.contains($0) }
        guard inside.count >= minimumEachSide, others.count >= minimumEachSide else { return nil }
        // The tag as a column of ones and zeros, detrended exactly as the
        // margins were, so that like is compared with like.
        let membership = Trend.residuals(residuals.indices.map { carrying.contains($0) ? 1.0 : 0.0 })
        let spread = membership.reduce(0.0) { $0 + $1 * $1 }
        // Nothing left of the tag once the run has had it. Four games a
        // side keeps a 0/1 column off any straight line, so this is the
        // impossible case rather than a real series.
        guard spread > 0 else { return nil }
        let difference = zip(membership, residuals).reduce(0.0) { $0 + $1.0 * $1.1 } / spread
        let leftOver = zip(residuals, membership).reduce(0.0) { sum, pair in
            let remainder = pair.0 - difference * pair.1
            return sum + remainder * remainder
        }
        let variance = leftOver / Double(residuals.count - 3)
        return GameSplit(
            subject: subject,
            count: inside.count,
            otherCount: others.count,
            difference: difference,
            standardError: (variance / spread).squareRoot()
        )
    }
}
