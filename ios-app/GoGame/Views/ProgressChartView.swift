import Charts
import SwiftUI

// The validated series steps, now shared with the game's own graph so the
// two charts cannot drift apart (Igo5.seriesAhead / seriesBehind).
private let wonColor = Igo5.seriesAhead
private let lostColor = Igo5.seriesBehind

// How the games that ended in a count have gone: one bar each, the margin
// in points from this player's own side, above or below a line at zero.
//
// Bars rather than a line, because the games aren't samples of something
// continuous — each is its own result, and what should be legible is the
// run of wins and how big they were.
//
// Only scored games are in the series. A resignation or a loss on time has
// no number attached, and drawing one at the same height as a win by 2.5
// would be inventing data. The server narrows the series to the quick game
// preset for the same reason: board size, handicap, komi and the strength
// of the opponent each move the margin on their own, so a series mixing
// them would measure the settings rather than the player.
struct ProgressChartView: View {
    @Environment(QuickGameStore.self) private var quickGame
    @Environment(SessionStore.self) private var session
    @Environment(Connectivity.self) private var network
    @State private var series: ProgressSeries?
    @State private var errorMessage: String?
    @State private var showTrendDetails = false
    @State private var showSplits = false
    @State private var showQualityDetails = false
    /// The game being looked at, by its place in the series — the one
    /// thing both charts hold in common, now that they share an axis.
    /// Touching either of them moves it on both.
    @State private var selected: Int?
    // The board's own switch, read here too: haptics are one setting for
    // the app, not one per control.
    @AppStorage("go-haptics") private var hapticsEnabled = true
    /// How many moves of each game gave a lot away, by game id. Only the
    /// games this phone measured are in here, which is not every game of a
    /// series: a game played on the server has no leads until somebody
    /// opens its review.
    @State private var mistakes: [String: Float] = [:]
    /// Whether what is on screen was built from this phone's own games
    /// because the server could not be reached. Said above the chart: it
    /// is the same arena read from fewer games, and a trend drawn through
    /// a different set of games is a different claim.
    @State private var isLocal = false
    // Which arena has been picked here, if any. Nil is the untouched
    // state, and it means the preset's own — the lasting choice is made
    // where the games are made, and picking here overrides it for the
    // visit. Computed rather than seeded on load, so it is right whenever
    // the preset arrives and there is no moment where it is neither.
    @State private var pickedArena: String??
    /// The tag the series is narrowed by, if any. Nothing seeds this: the
    /// arena is what the chart is of, and narrowing it is always a question
    /// asked here rather than one a preset could have answered.
    @State private var filter: String?
    /// Every tag this person has used, most-used first, each with the sort
    /// of tag it is — the choices the two rows offer. From the account
    /// rather than from the series, which is now only ever the games one
    /// arena holds: choosing from it could never reach any other tag.
    /// Nil until it has been fetched, so that "no tags yet" is only ever
    /// said once it is known to be true.
    @State private var vocabulary: [TagSuggestion]?

    /// The arena the chart is of: what was picked here, or failing that the
    /// preset's own.
    private var arena: String? {
        pickedArena ?? presetArena
    }

    /// The preset that counts right now, which is the one the preset page
    /// edits — not the account's. A quick game the phone plays itself is
    /// kept on the phone, so reading the account's would show the arena the
    /// person last saved for a different game, or none at all.
    private var presetArena: String? {
        quickGame.inForce(signedIn: session.currentUser != nil)?.arena
    }
    /// How many of a game's other tags a row in the list shows.
    private static let maxRowTags = 3
    /// What both charts reserve for a y-axis label. Wide enough for a
    /// margin in the hundreds; anything longer shrinks to fit rather than
    /// widening the gutter and breaking the alignment it is here for.
    private static let axisLabelWidth: CGFloat = 40

    // Enumerating into a type keeps the games identifiable for both the
    // chart and the list while carrying their position in the run.
    private struct Point: Identifiable {
        let position: Int
        let game: ProgressGame

        var id: String { game.gameId }
    }

    /// A game that has a score of its own.
    ///
    /// Two numbers, because they answer different questions. One says
    /// where the game is drawn, the other what the trend is fitted over,
    /// and collapsing them was what made the two charts disagree about
    /// which game was which.
    private struct QualityPoint: Identifiable {
        /// Where the game sits in the whole series, which is the band it
        /// is drawn in. The charts share an axis, so a gap is a game
        /// nobody has measured rather than a game that was never played.
        let position: Int
        let game: ProgressGame
        /// Moves that gave a lot away, per sixty of the person's own.
        let count: Double
        /// Where it sits among the measured games, which is what the trend
        /// is fitted over — a line through every third game is still a
        /// line through those games in the order they were played.
        let index: Int

        var id: String { game.gameId }
    }

    /// The arenas to choose between: the vocabulary's, with the one in hand
    /// added if it isn't among them — a preset's arena that no game carries
    /// yet is still the chart's, and a choice you cannot see is one you
    /// cannot undo.
    private var arenaChoices: [String] {
        var choices = (vocabulary ?? []).filter { $0.kind == .arena }.map(\.tag)
        if let arena, !choices.contains(where: { $0.caseInsensitiveCompare(arena) == .orderedSame }) {
            choices.append(arena)
        }
        return choices
    }

    /// What the series can be narrowed by: the ordinary tags the games in
    /// hand actually carry. Read off the series rather than the vocabulary,
    /// because a tag none of these games has would narrow it to nothing.
    private func filterChoices(_ games: [ProgressGame]) -> [String] {
        var seen = Set<String>()
        var choices: [String] = []
        for game in games {
            for tag in game.tags ?? [] where seen.insert(tag.lowercased()).inserted {
                choices.append(tag)
            }
        }
        return choices
    }

    /// Above the chart, where a filter belongs: which arena is being looked
    /// at, and the way to change it.
    private var arenaRow: some View {
        Menu {
            ForEach(arenaChoices, id: \.self) { choice in
                Button { pickedArena = .some(choice); filter = nil } label: {
                    if arena?.caseInsensitiveCompare(choice) == .orderedSame {
                        Label(choice, systemImage: "checkmark")
                    } else {
                        Text(choice)
                    }
                }
            }
        } label: {
            LabeledContent("Arena") {
                HStack(spacing: 6) {
                    // No arena is a real state, not "everything": the series
                    // is the arena, so without one there is none.
                    Text(arena ?? String(localized: "Pick an arena"))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
            }
        }
    }

    /// Under the arena, and only once there are games to narrow: which of
    /// the other tags the series is cut down to. Its own row rather than a
    /// second arena-like choice, because it answers a different question —
    /// the arena says what is being looked at, this says how much of it.
    private func filterRow(_ games: [ProgressGame]) -> some View {
        let choices = filterChoices(games)
        return Menu {
            Button { filter = nil } label: {
                if filter == nil {
                    Label(String(localized: "All games"), systemImage: "checkmark")
                } else {
                    Text("All games")
                }
            }
            ForEach(choices, id: \.self) { choice in
                Button { filter = choice } label: {
                    if filter?.caseInsensitiveCompare(choice) == .orderedSame {
                        Label(choice, systemImage: "checkmark")
                    } else {
                        Text(choice)
                    }
                }
            }
        } label: {
            LabeledContent("Narrow by") {
                HStack(spacing: 6) {
                    Text(filter ?? String(localized: "All games"))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
            }
        }
        .disabled(choices.isEmpty && filter == nil)
    }

    // Fitted in Trend itself, where the comparisons under the chart are
    // measured against it. The positions here run 1...n in the order the
    // games were played, which is the order the fit assumes.
    private func trend(_ points: [Point]) -> Trend? {
        Trend.fit(points.map(\.game.margin))
    }

    private func trendText(_ trend: Trend) -> String {
        guard trend.isClear else {
            return String(localized: "No clear trend yet")
        }
        let rate = abs(trend.slope).formatted(.number.precision(.fractionLength(1)))
        return trend.slope > 0
            ? String(localized: "Improving by %@ points a game", defaultValue: "Improving by \(rate) points a game")
            : String(localized: "Slipping by %@ points a game", defaultValue: "Slipping by \(rate) points a game")
    }

    var body: some View {
        Group {
            if let errorMessage {
                ContentUnavailableView(
                    "Couldn't load your progress",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
            } else if let series {
                // No arena to pick from and none picked: there is no chart
                // to be had, and the thing to say is how to get one.
                if vocabulary != nil, arenaChoices.isEmpty {
                    ContentUnavailableView(
                        "No arenas yet",
                        systemImage: "tag",
                        description: Text(
                            "Progress is a chart of one arena: a family of games against the same opponent, at the same strength. Name an arena on your quick game preset and every game you start with it joins it, or put one on games you have already played."
                        )
                    )
                } else {
                    loaded(series)
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Progress")
        // A pushed page of the Account tab takes the whole screen, the way
        // the board does when it is pushed from the list: the bar is for
        // moving between the two tabs, not for leaving a page you opened.
        .toolbar(.hidden, for: .tabBar)
        // A tick as a game is picked, and another as it is let go: both
        // charts write the same picked game, so the feedback sits here
        // rather than on either of them, where it would fire twice. Only a
        // tap ever changes it, so there is no quiet change to tick for.
        .sensoryFeedback(trigger: selected) { _, _ in hapticsEnabled ? .selection : nil }
        .task(id: network.attempt) { await loadVocabulary() }
        // Keyed on both choices: the narrowing is the server's, so every
        // change to either is a new series rather than a filter applied
        // here.
        .task(id: SeriesKey(arena: arena, filter: filter, attempt: network.attempt)) { await load() }
    }

    private func loaded(_ series: ProgressSeries) -> some View {
        let games = series.games
        let points = games.enumerated().map { Point(position: $0.offset + 1, game: $0.element) }
        // What else the same games can be divided by: a tag that only some
        // of them carry, or the hour they were played at. Read off the
        // series already in hand — the tags came down with it and the
        // clock needs nobody's permission — so asking costs no request.
        //
        // The arena is never among them: the server leaves it out of each
        // game's tags, since every game here carries it and it divides
        // nothing. What narrowed the series is left out for the same
        // reason — every game left carries that too.
        let splits = ProgressSplits.all(games: games, selected: [series.filter].compactMap { $0 })
        // The same games, in the same order, narrowed to those this phone
        // has a score for — each keeping the place it holds in the whole
        // series, so the second chart lines up with the first band for
        // band and a gap says which game is missing.
        var rated: [QualityPoint] = []
        for point in points {
            guard let count = mistakes[point.game.gameId] else { continue }
            rated.append(QualityPoint(
                position: point.position, game: point.game,
                count: Double(count), index: rated.count + 1
            ))
        }
        // The bands both charts are drawn across. Given to each of them
        // explicitly: the second holds fewer games than the first, and a
        // scale left to infer its own domain would fit them to the width
        // and put the same game in two different places.
        let domain = points.map { String($0.position) }
        return List {
            Section {
                // First, as on the games list: it says why what follows is
                // short before the reader starts wondering about it, rather
                // than explaining it after the fact.
                if isLocal {
                    OfflineNotice(message: String(localized: "Offline — showing games saved on this device"))
                }

                arenaRow

                if points.isEmpty {
                    // In place of the chart rather than instead of the
                    // screen: the arena above and the narrowing below are
                    // what decide the series, and both have to stay
                    // reachable to be changed.
                    Text(arena == nil
                        ? String(localized: "Pick an arena to see how those games have gone.")
                        : filter == nil
                            ? String(localized: "No games in this arena have been counted yet.")
                            : String(localized: "No games in this arena carry that tag."))
                        .foregroundStyle(.secondary)
                } else {
                    chart(points, domain: domain)
                        .frame(height: 220)
                }

                // The verdict, and a way to see what it rests on — a row
                // rather than footer text, because a footer isn't
                // something you can tap.
                if let trend = trend(points) {
                    Button {
                        showTrendDetails = true
                    } label: {
                        HStack {
                            Text(trendText(trend))
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "info.circle")
                                .foregroundStyle(.tint)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Trend"))
                    .sheet(isPresented: $showTrendDetails) {
                        TrendDetailsView(trend: trend, units: Self.marginUnits)
                    }
                }

                // The same shape as the verdict above it: what stands out,
                // and a way to see everything it was picked from. Absent
                // when there is nothing to divide the series by, which is
                // most of the time at first — a comparison needs games on
                // both sides of it.
                if !splits.isEmpty {
                    Button {
                        showSplits = true
                    } label: {
                        HStack {
                            // The biggest difference that counts, or the
                            // honest nothing. The list is ordered by size,
                            // so the first clear one is the biggest.
                            Text(splits.first(where: \.isClear).map(splitText)
                                ?? String(localized: "No tag or hour stands out yet"))
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "info.circle")
                                .foregroundStyle(.tint)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Differences"))
                    .sheet(isPresented: $showSplits) {
                        SplitsDetailsView(splits: splits)
                    }
                }

                // Last in the section, under the comparison it belongs
                // with. At the top it read as a second thing the series was
                // selected by, narrowing the arena the way the old three
                // tags narrowed each other; down here it reads as what it
                // is — a way of cutting down the games the line above has
                // just said something about.
                //
                // Only where there is something to narrow: with no arena
                // picked there are no games, and a row offering to cut
                // nothing down says only that the screen has two menus.
                if arena != nil {
                    filterRow(games)
                }
            } footer: {
                // How the games went, next to the chart of them rather
                // than under the list, which would be a scroll away from
                // the thing it describes.
                if !games.isEmpty {
                    Text(selectedText(points, rated) ?? summary(games))
                        .animation(nil, value: selected)
                }
            }
            // The arena, the chart, the verdict and the narrowing under it
            // are one thing in four rows, not four things in a list, so the
            // hairlines a List draws between its rows read as divisions
            // that aren't there.
            .listRowSeparator(.hidden)

            // A section of its own, and not a second line on the chart
            // above. Points given away a move and points won by are
            // different quantities on different scales, and a chart with
            // two y-axes can be made to say anything by choosing where to
            // put the two zeros. Kept apart, the two can disagree — a
            // clean game lost by a dead group, a scrappy one won — and the
            // disagreement is the part worth seeing.
            if !rated.isEmpty {
                Section("How well you played") {
                    qualityChart(rated, domain: domain)
                        .frame(height: 180)

                    if let trend = Trend.fit(rated.map(\.count)) {
                        Button {
                            showQualityDetails = true
                        } label: {
                            HStack {
                                Text(qualityTrendText(trend))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "info.circle")
                                    .foregroundStyle(.tint)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(Text("Trend"))
                        .sheet(isPresented: $showQualityDetails) {
                            TrendDetailsView(trend: trend, units: Self.qualityUnits)
                        }
                    }

                    Text(qualitySummary(rated, of: games.count))
                }
                .listRowSeparator(.hidden)
            }

            // Also the table view: every margin is a number here, so the
            // series is readable without separating the two hues.
            //
            // Newest first, deliberately against the chart's own direction.
            // The chart is read left to right as the run of games; the list
            // is where you look up the game you just played, and that one
            // should not be at the bottom of a long scroll. Only the display
            // order is reversed — `points` keeps its chronological positions,
            // which the trend is fitted against, and reversing those would
            // flip the slope's sign.
            Section {
                ForEach(points.reversed()) { point in
                    // The game itself, one tap away: the row already names
                    // it and says what it cost, and the next thing anybody
                    // wants from a row like that is to look at the game.
                    NavigationLink {
                        GameBoardView(gameId: point.game.gameId)
                    } label: {
                        row(point.game, arena: arenaLabel(series))
                    }
                }
            }
        }
    }

    private func chart(_ points: [Point], domain: [String]) -> some View {
        Chart {
            // What the bars are read against: won above, lost below.
            RuleMark(y: .value("Points", 0))
                .foregroundStyle(.secondary)
                .lineStyle(StrokeStyle(lineWidth: 1))

            ForEach(points) { point in
                BarMark(
                    // The position as a label, not a number: a width
                    // given as a ratio needs a step to be a ratio of,
                    // and only a categorical scale has one. On a numeric
                    // x the bars come out zero-width and the chart draws
                    // nothing at all — axes, grid and no data.
                    x: .value("Game", String(point.position)),
                    y: .value("Points", point.game.margin),
                    // Thin with a gap between neighbours once there are
                    // enough of them to crowd; below that the step is so
                    // wide that a share of it is a slab rather than a bar.
                    width: points.count >= 12 ? .ratio(0.7) : .fixed(24)
                )
                .foregroundStyle(by: .value("Result", point.game.margin > 0 ? wonLabel : lostLabel))
                .cornerRadius(2)
                .accessibilityLabel(dateText(point.game.finishedAt))
                .accessibilityValue(marginText(point.game.margin))
            }

            marker

            // Drawn whenever there are enough games to fit it, in ink
            // rather than either series colour so it reads as a summary
            // of the bars and not as another one of them. Whether it
            // means anything is the caption's job, below the chart.
            if let trend = trend(points) {
                ForEach(points) { point in
                    LineMark(
                        x: .value("Game", String(point.position)),
                        y: .value("Points", trend.value(at: point.position)),
                        series: .value("Trend", "fit")
                    )
                    // Color.primary, not the .primary shape style, which
                    // inside a chart is the first series colour — the
                    // line would come out the same blue as a win.
                    .foregroundStyle(Color.primary.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 3]))
                }
            }
        }
        // Fixed order, so which hue means what doesn't change with the
        // run of results — and a legend, so it isn't carried by colour
        // alone.
        .chartForegroundStyleScale(domain: [wonLabel, lostLabel], range: [wonColor, lostColor])
        // Stated rather than inferred, so this chart and the one below
        // put the same game in the same place.
        .chartXScale(domain: domain)
        // The y labels of both charts reserve one width, so the same game
        // sits at the same x on each of them. Left to themselves they do
        // not: "-50" is wider than "6", the wider gutter pushes its plot
        // area in, and the bands slide along relative to the other
        // chart's — which is precisely the comparison the two are stacked
        // to invite. Shrunk rather than truncated if a margin ever runs
        // to four figures.
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel {
                    Text(value.as(Double.self)?
                        .formatted(.number.precision(.fractionLength(0...1))) ?? "")
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(width: Self.axisLabelWidth, alignment: .leading)
                }
            }
        }
        // The position in the run is what the bars' order already says,
        // and "game 7" of a filtered series means nothing on its own; the
        // list below names each one by date instead.
        .chartXAxis(.hidden)
        .chartOverlay { picking($0) }
    }

    /// Moves that gave a lot away, one point a game, as a line.
    ///
    /// A line where the chart above draws bars, because this is not the
    /// same kind of number. A margin is one result, whole and discrete;
    /// this is counted over sixty moves, so consecutive games really are
    /// samples of something that moves continuously, and a line is what
    /// says so.
    ///
    /// One series, so no legend: the section's own title names it. The
    /// line is the palette's third step rather than either of the two the
    /// chart above uses, which mean won and lost — and **down is better
    /// here**, which no colour is asked to carry. The caption says it
    /// instead.
    private func qualityChart(_ points: [QualityPoint], domain: [String]) -> some View {
        Chart {
            marker

            ForEach(points) { point in
                LineMark(
                    // A band, as the chart above uses, and not a number:
                    // the two scales have to be the same kind for the same
                    // game to land in the same place, and bars can only be
                    // drawn on bands.
                    x: .value("Game", String(point.position)),
                    y: .value("Costly moves", point.count),
                    series: .value("Series", "games")
                )
                .foregroundStyle(Igo5.seriesThird)
                .lineStyle(StrokeStyle(lineWidth: 2))
                // A dot a game while they can still be told apart, and
                // none once they would touch: eight points across wants
                // about twelve of width, so past two dozen games the line
                // carries the series on its own. The same instinct as the
                // bar widths above, which thin once there are twelve.
                .symbol(.circle)
                .symbolSize(domain.count <= 24 ? 64 : 0)
                .accessibilityLabel(dateText(point.game.playedAt))
                .accessibilityValue(countText(point.count))
            }

            // The same dashed ink line as the chart above, so a fitted
            // trend looks like a fitted trend on both of them.
            if let trend = Trend.fit(points.map(\.count)) {
                ForEach(points) { point in
                    LineMark(
                        x: .value("Game", String(point.position)),
                        // Read at its place among the measured games,
                        // which is what the line was fitted to, and drawn
                        // at its place in the series, which is where the
                        // game is. A gap bends the line very slightly;
                        // putting the game in the wrong band would be the
                        // worse of the two.
                        y: .value("Costly moves", trend.value(at: point.index)),
                        series: .value("Series", "fit")
                    )
                    .foregroundStyle(Color.primary.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 3]))
                }
            }
        }
        // The same bands as the chart above, including the ones this
        // chart has nothing to draw in.
        .chartXScale(domain: domain)
        // The y labels of both charts reserve one width, so the same game
        // sits at the same x on each of them. Left to themselves they do
        // not: "-50" is wider than "6", the wider gutter pushes its plot
        // area in, and the bands slide along relative to the other
        // chart's — which is precisely the comparison the two are stacked
        // to invite. Shrunk rather than truncated if a margin ever runs
        // to four figures.
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel {
                    Text(value.as(Double.self)?
                        .formatted(.number.precision(.fractionLength(0...1))) ?? "")
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(width: Self.axisLabelWidth, alignment: .leading)
                }
            }
        }
        // As above: the run of games is what the order already says, and
        // the list below names them by date.
        .chartXAxis(.hidden)
        .chartOverlay { picking($0) }
    }

    /// The verdict for the second chart, where the line means the opposite
    /// of the one above it: these are mistakes, so a falling line is the
    /// improvement.
    ///
    /// Written out rather than folded into `trendText` behind a flag. The
    /// unit differs as well as the direction, and a sentence assembled from
    /// two switches is one nobody can check by reading it — while getting
    /// the direction wrong would congratulate somebody for playing worse.
    ///
    /// Stated over the whole series rather than per game, because per game
    /// it is unreadable: a tenth of a mistake means nothing, where the same
    /// slope across forty games is several of them.
    private func qualityTrendText(_ trend: Trend) -> String {
        guard trend.isClear else {
            return String(localized: "No clear trend yet")
        }
        let change = (abs(trend.slope) * Double(trend.count - 1))
            .formatted(.number.precision(.fractionLength(1)))
        return trend.slope < 0
            ? String(
                localized: "%@ fewer costly moves a game than at the start",
                defaultValue: "\(change) fewer costly moves a game than at the start"
            )
            : String(
                localized: "%@ more costly moves a game than at the start",
                defaultValue: "\(change) more costly moves a game than at the start"
            )
    }

    /// How much of the series the second chart covers, and what it sits at.
    ///
    /// The count is not decoration: a score exists only for a game this
    /// phone measured, so the two charts need not hold the same games, and
    /// a line drawn from nine of thirty should say so rather than look like
    /// the whole series.
    private func qualitySummary(_ points: [QualityPoint], of total: Int) -> String {
        let sorted = points.map(\.count).sorted()
        let middle = sorted.count / 2
        let median = sorted.count.isMultiple(of: 2)
            ? (sorted[middle - 1] + sorted[middle]) / 2
            : sorted[middle]
        // Phrased the same way and for the same reason as the readout: no
        // number stands in front of a noun it would have to agree with.
        return String(
            localized: "%lld of %lld games measured. Moves giving away 10 points or more, in a typical game: %@. Fewer is better.",
            defaultValue: "\(points.count) of \(total) games measured. Moves giving away 10 points or more, in a typical game: \(countText(median)). Fewer is better."
        )
    }

    private func countText(_ count: Double) -> String {
        count.formatted(.number.precision(.fractionLength(0...1)))
    }

    /// What each chart's numbers are measured in, for the details sheet the
    /// two of them share. Here rather than inside the sheet, which draws
    /// whichever of the two it was handed.
    private static let marginUnits = String(
        localized: "Slope and the threshold are points a game. Scatter is how far a game sits from the line, on average, in points. The last is that same threshold over all the games at once — the smallest change between the first game and the last that could count."
    )
    private static let qualityUnits = String(
        localized: "A costly move gave away 10 points or more, counted over your first sixty moves of a game. A fight that goes wrong the same way for several turns counts each of those turns, on purpose: how long it takes you to see it is part of how the game went, and over your own games that part has been improving too. Slope and the threshold are costly moves, for each further game. Scatter is how far a game sits from the line, on average. The last is that same threshold over all the games at once — the smallest change between the first game and the last that could count."
    )

    /// The line down both charts at the game being looked at.
    ///
    /// A ChartContent rather than a function, so the same mark can be put
    /// in both charts and there is no second copy to keep in step.
    @ChartContentBuilder
    private var marker: some ChartContent {
        if let selected {
            RuleMark(x: .value("Game", String(selected)))
                .foregroundStyle(Color.secondary.opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1))
        }
    }

    /// Touching a chart picks the game under the finger, on both of them.
    ///
    /// A tap and not a drag. A zero-distance drag laid over a chart inside
    /// a List wins the gesture from the scroll, and a screen you cannot
    /// scroll past the charts would be a poor trade for being able to
    /// scrub along them.
    ///
    /// The band is asked of the chart rather than worked out from the
    /// width: a categorical scale decides its own bands, and arithmetic
    /// here would be a second opinion about where they are.
    ///
    /// Tapping the same game again lets it go, so the line is not left
    /// standing over a chart nobody is reading any more.
    private func picking(_ proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onTapGesture { location in
                    guard let plot = proxy.plotFrame else { return }
                    let x = location.x - geometry[plot].origin.x
                    guard let band: String = proxy.value(atX: x),
                          let position = Int(band) else { return }
                    selected = selected == position ? nil : position
                }
        }
    }

    /// The picked game in a line: when it was, what it came to, and how
    /// many of its moves gave a lot away.
    ///
    /// Nil when nothing is picked, where the series' own summary stands
    /// instead — one row doing both jobs, so picking a game does not push
    /// the charts up the screen.
    private func selectedText(_ points: [Point], _ rated: [QualityPoint]) -> String? {
        guard let selected,
              let point = points.first(where: { $0.position == selected })
        else { return nil }
        let when = dateText(point.game.playedAt)
        let margin = marginText(point.game.margin)
        guard let measured = rated.first(where: { $0.position == selected }) else {
            return String(
                localized: "%@ · %@ · not measured here",
                defaultValue: "\(when) · \(margin) · not measured here"
            )
        }
        // The number after the words, not before them. "1 costly moves"
        // is wrong in English and "2 costly moves" is wrong in Polish,
        // Russian and Ukrainian, which want a third form again at five;
        // a label and a colon needs no agreement in any of the nine
        // languages here, and this catalogue has no plural variation in
        // it yet to borrow from.
        return String(
            localized: "%@ · %@ · costly moves: %@",
            defaultValue: "\(when) · \(margin) · costly moves: \(countText(measured.count))"
        )
    }

    /// The arena is not in a game's own tags here — the server leaves it
    /// out, which is what keeps it out of the choice-tag analysis — so it is
    /// put back for display, at the front. It is the same word on every row
    /// by construction; it leads them anyway, so a row reads the same here
    /// as it does on the home list.
    /// The arena as it is written, not as the series keys it. The server
    /// reads the arena lowercased and answers with that key, while each
    /// game's own tags come back as they were written — so an arena chip
    /// taken straight from the series was the one chip on a card in the
    /// wrong case, beside tags in theirs. Read back off the vocabulary,
    /// which is where the written form lives; the key stands in if the word
    /// isn't in it, which beats showing no arena at all.
    private func arenaLabel(_ series: ProgressSeries) -> String? {
        guard let keyed = series.arena else { return nil }
        return arenaChoices.first { $0.caseInsensitiveCompare(keyed) == .orderedSame } ?? keyed
    }

    private func row(_ game: ProgressGame, arena: String?) -> some View {
        let others = Array((game.tags ?? []).prefix(Self.maxRowTags))
        let tags = (arena.map { [$0] } ?? []) + others
        return VStack(alignment: .leading, spacing: 4) {
            // The two things that identify the game, on one line and at its
            // two ends: when it was played and what it came to.
            HStack {
                Text(dateText(game.playedAt))
                // Whether this game is one of those in the chart above.
                // Costs nothing to ask: the scores were read when the
                // series was, and this is the same lookup the chart makes.
                //
                // A shape rather than a colour alone, so it still says
                // something in monochrome; the green only ties it to the
                // line it belongs to.
                if mistakes[game.gameId] != nil {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Igo5.seriesThird)
                        .accessibilityLabel(Text("Measured"))
                }
                Spacer()
                Text(marginText(game.margin))
                    .monospacedDigit()
                    .foregroundStyle(game.margin > 0 ? wonColor : lostColor)
            }
            // The same chips as the home list, so a tag reads the same
            // wherever it is seen. Three at most — the number the chart can
            // be narrowed by — across the whole width, since the date and
            // the margin have their own line above.
            if !tags.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(tags, id: \.self) { tag in
                        TagChip(tag: tag, isArena: tag == arena)
                    }
                }
            }
            // Only a title. Who was on the other side is already the series'
            // own setting, said once in the footer, and for a KataGo game
            // the tag says it again — a row that repeats it says nothing.
            if let title = game.title, !title.isEmpty {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var wonLabel: String { String(localized: "Won") }
    private var lostLabel: String { String(localized: "Lost") }

    /// When the game was played, in as little width as says it.
    ///
    /// No "at" between the day and the hour, and no year unless it is not
    /// this one. The line also carries a tick and a margin, and at three
    /// figures of margin the date was wrapping onto a second line; the
    /// year was most of what it was spending. Dropping "at" on its own
    /// saved a single character, which was not the problem.
    ///
    /// A game from an earlier year keeps its year, so nothing is ambiguous
    /// — the same way the rest of the system writes a date.
    private func dateText(_ epochMs: Int) -> String {
        let played = Date(timeIntervalSince1970: Double(epochMs) / 1000)
        let calendar = Calendar.current
        let day = calendar.component(.year, from: played) == calendar.component(.year, from: .now)
            ? played.formatted(Date.FormatStyle().day().month(.abbreviated))
            : played.formatted(Date.FormatStyle().day().month(.abbreviated).year())
        return "\(day), \(played.formatted(date: .omitted, time: .shortened))"
    }

    // Always signed: the sign is the result, and "2.5" alone doesn't say
    // who those points belonged to.
    private func marginText(_ margin: Double) -> String {
        margin.formatted(
            .number.sign(strategy: .always()).precision(.fractionLength(margin == margin.rounded() ? 0 : 1))
        )
    }

    private func summary(_ games: [ProgressGame]) -> String {
        let won = games.filter { $0.margin > 0 }.count
        let average = games.reduce(0.0) { $0 + $1.margin } / Double(games.count)
        return String(
            localized: "%lld of %lld won, average %@",
            defaultValue: "\(won) of \(games.count) won, average \(marginText(average))"
        )
    }

    private func load() async {
        do {
            guard let arena else {
                series = ProgressSeries(arena: nil, filter: nil, games: [])
                mistakes = [:]
                return
            }
            // Known to be away, so this screen draws from the device
            // without asking — the request it used to make on every opening
            // is what put a spinner there and then timed out behind it.
            guard !network.isOffline else {
                showLocal(arena: arena)
                return
            }
            let fetched = try await APIClient.withRetry {
                try await APIClient.progress(arena: arena, filter: filter)
            }
            // The scores this phone kept for whichever of these games it
            // measured. One small file a game, read here rather than in
            // `body`, which runs again on every redraw — and read in the
            // shadow of the request above, which is far the slower of the
            // two. Assigning nil leaves a game out, which is what is
            // wanted: absent and zero are not the same thing here.
            var found: [String: Float] = [:]
            for game in fetched.games {
                found[game.gameId] = GameReviewStore.shared.bigMistakes(for: game.gameId)
            }
            series = fetched
            mistakes = found
            isLocal = false
        } catch {
            guard !APIClient.isCancellation(error) else { return }
            // Unreachable is an absence here too, and this is the one
            // screen that can answer it by itself: the games this phone
            // played are on it, with every field the series is made of. So
            // the chart is drawn from those rather than replaced by an
            // error. Anything else the server says is still a fault.
            guard APIClient.isUnreachable(error), let arena else {
                errorMessage = error.localizedDescription
                return
            }
            showLocal(arena: arena)
        }
    }

    /// The chart this phone can draw by itself: the games it played, with
    /// every field the series is made of. Reached two ways — the server was
    /// already known to be away, or this request is what found out — and
    /// the same either way.
    private func showLocal(arena: String) {
        let local = LocalProgress.series(arena: arena, filter: filter)
        var found: [String: Float] = [:]
        for game in local.games {
            found[game.gameId] = GameReviewStore.shared.bigMistakes(for: game.gameId)
        }
        series = local
        mistakes = found
        isLocal = true
    }

    /// The tags to choose between. A failure here is not worth an error
    /// screen: the chart still draws, and the row still offers whatever
    /// the preset put in it.
    private func loadVocabulary() async {
        // The screen's other request, and the one that was still going out
        // on every opening: the chart was gated and this was not. Nothing
        // is lost by not asking — the row offers the preset's arena either
        // way, which is the one that matters here.
        guard !network.isOffline else {
            vocabulary = vocabulary ?? []
            return
        }
        guard let tags = try? await APIClient.tagSuggestions() else {
            // Known to be nothing rather than unknown: the row still
            // offers the preset's arena, and the chart still draws.
            vocabulary = vocabulary ?? []
            return
        }
        vocabulary = tags
    }

    /// Both halves of what the server is asked for, so a change to either
    /// starts a new request and a change to neither does not.
    private struct SeriesKey: Hashable {
        let arena: String?
        let filter: String?
        /// And whether the server has become worth asking again since the
        /// last one: a chart drawn from the device is redrawn from the
        /// server as soon as there is one to draw it from.
        let attempt: Int
    }
}

// What the verdict rests on. "No clear trend yet" is a conclusion, and a
// conclusion you can't inspect is one you have to take on faith — these
// are the four numbers it is computed from, so a slope on its way to
// counting can be watched approaching instead of waited on.
private struct TrendDetailsView: View {
    let trend: Trend
    /// What the numbers are measured in. Two charts open this sheet now,
    /// and a sentence true of points won by is false of points given away
    /// a move, so the chart says which rather than the sheet guessing.
    let units: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Games", value: "\(trend.count)")
                    LabeledContent("Slope", value: signed(trend.slope))
                    LabeledContent("Needed", value: "±\(number(trend.threshold))")
                    LabeledContent("Scatter", value: number(trend.scatter))
                    LabeledContent("Across the series", value: "±\(number(trend.leastVisibleChange))")
                } footer: {
                    Text(units)
                }

                Section {
                    Text("The line is fitted to your results by least squares. It only counts as a trend once the slope reaches twice its own margin of error, so that a run of luck doesn't read as improvement.")
                    Text(reachText)
                    Text("Steadier results lower the threshold too: one heavy defeat among close games raises the scatter, and the threshold rises with it.")
                }
            }
            .navigationTitle("Trend")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }

    /// How far off the verdict is, counted in games.
    ///
    /// The sentence this sheet is opened for. "No clear trend yet" invites
    /// the reading that a few more games will settle it, and the threshold
    /// falls only with the square root of the games, so sometimes a few
    /// more games is off by a factor of ten. Saying the number is the only
    /// way the verdict stops being a promise.
    private var reachText: String {
        if trend.isClear {
            return String(localized: "This series already holds games enough for the slope to count.")
        }
        guard let games = trend.gamesNeeded() else {
            return String(localized: "At a slope this flat no number of games reaches the threshold: what would have to change is the results, not how many of them there are.")
        }
        return String(
            localized: "Held to this slope and this scatter, the trend would count at about %lld games, %lld more than are here. The threshold falls with the square root of the games, so halving it takes four times as many.",
            defaultValue: "Held to this slope and this scatter, the trend would count at about \(games) games, \(games - trend.count) more than are here. The threshold falls with the square root of the games, so halving it takes four times as many."
        )
    }

    private func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2)))
    }

    private func signed(_ value: Double) -> String {
        value.formatted(.number.sign(strategy: .always()).precision(.fractionLength(2)))
    }
}

// What to call a comparison on screen. A tag is called what it was written
// as; a stretch of the day is a plural noun, so that one sentence can be
// said about either without the grammar coming apart.
private func splitName(_ subject: SplitSubject) -> String {
    switch subject {
    case .tag(let tag):
        return tag
    case .hours(let band):
        switch band {
        case .morning: return String(localized: "mornings")
        case .afternoon: return String(localized: "afternoons")
        case .evening: return String(localized: "evenings")
        case .night: return String(localized: "late nights")
        }
    }
}

private func splitText(_ split: GameSplit) -> String {
    let name = splitName(split.subject)
    let points = abs(split.difference).formatted(.number.precision(.fractionLength(1)))
    switch split.subject {
    case .tag:
        return split.difference > 0
            ? String(localized: "Games tagged %@ go %@ points better", defaultValue: "Games tagged \(name) go \(points) points better")
            : String(localized: "Games tagged %@ go %@ points worse", defaultValue: "Games tagged \(name) go \(points) points worse")
    case .hours:
        return split.difference > 0
            ? String(localized: "Your %@ go %@ points better", defaultValue: "Your \(name) go \(points) points better")
            : String(localized: "Your %@ go %@ points worse", defaultValue: "Your \(name) go \(points) points worse")
    }
}

// Everything the series could be divided by, not only what stood out.
// Picking a winner out of a dozen comparisons and announcing only that one
// would be a discovery nobody made: with enough tags, one of them clears
// the line by luck. Listed with their numbers, they read as what they are.
private struct SplitsDetailsView: View {
    let splits: [GameSplit]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(splits) { split in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(splitName(split.subject))
                                    .fontWeight(split.isClear ? .semibold : .regular)
                                Spacer()
                                Text(signed(split.difference))
                                    .monospacedDigit()
                                    // In the series' own hues once it
                                    // counts, and in plain grey until then:
                                    // a number that doesn't yet mean
                                    // anything shouldn't be coloured as if
                                    // it did.
                                    .foregroundStyle(colour(split))
                            }
                            Text(detail(split))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("Points are how much better or worse those games went than your own trend at the time, so weeks of improvement don't read as a tag that works. A difference counts only once it reaches twice its own margin of error.")
                }

                Section {
                    Text("The more tags you compare, the likelier one of them stands out by luck. Four or five tags you keep using say more than twenty you each used twice.")
                    Text("None of this is a cause. A tag is chosen, not dealt: if you only play an opening when you feel sharp, what it measures is the mood.")
                }
            }
            .navigationTitle("Differences")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func colour(_ split: GameSplit) -> Color {
        guard split.isClear else { return .secondary }
        return split.difference > 0 ? wonColor : lostColor
    }

    private func detail(_ split: GameSplit) -> String {
        String(
            localized: "%lld of %lld games · needs ±%@",
            defaultValue: "\(split.count) of \(split.count + split.otherCount) games · needs ±\(number(split.threshold))"
        )
    }

    private func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    private func signed(_ value: Double) -> String {
        value.formatted(.number.sign(strategy: .always()).precision(.fractionLength(1)))
    }
}
