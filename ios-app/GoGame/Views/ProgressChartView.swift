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
    @State private var series: ProgressSeries?
    @State private var errorMessage: String?
    @State private var showTrendDetails = false
    @State private var showSplits = false
    // What has been picked here, if anything. Nil is the untouched state,
    // and it means the preset's own tags — the lasting choice is made
    // where the games are made, and picking here overrides it for the
    // visit. Computed rather than seeded on load, so it is right whenever
    // the preset arrives and there is no moment where it is neither.
    @State private var picked: [String]?
    /// Every tag this person has used, most-used first — the choices the
    /// row offers. From the account rather than from the series, which is
    /// now only ever the games one selection of tags matched: choosing
    /// from it could never reach any other tag.
    /// Nil until it has been fetched, so that "no tags yet" is only ever
    /// said once it is known to be true.
    @State private var vocabulary: [String]?

    /// The tags the chart is of: what was picked here, or failing that the
    /// preset's own. The preset's are capped like any other selection.
    private var filterTags: [String] {
        picked ?? Array(presetTags.prefix(Self.maxFilterTags))
    }

    /// The preset that counts right now, which is the one the preset page
    /// edits — not the account's. A quick game the phone plays itself is
    /// kept on the phone, so reading the account's would show tags the
    /// person last saved for a different game, or none at all.
    private var presetTags: [String] {
        quickGame.inForce(signedIn: session.currentUser != nil)?.tags ?? []
    }

    /// At most three. The chart is read as one series, and a fourth
    /// narrowing is really a different question being asked of it — three
    /// is also what a row under it shows.
    private static let maxFilterTags = 3

    // Enumerating into a type keeps the games identifiable for both the
    // chart and the list while carrying their position in the run.
    private struct Point: Identifiable {
        let position: Int
        let game: ProgressGame

        var id: String { game.gameId }
    }

    /// What the row offers: the vocabulary, with any chosen tag that isn't
    /// in it added — a preset tag no game carries yet is still a filter,
    /// and a filter you cannot see is one you cannot undo.
    private var tagChoices: [String] {
        var choices = vocabulary ?? []
        for tag in filterTags where !choices.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            choices.append(tag)
        }
        return choices
    }

    private func isChosen(_ tag: String) -> Bool {
        filterTags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
    }

    private func toggle(_ tag: String) {
        var tags = filterTags
        if let at = tags.firstIndex(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            tags.remove(at: at)
        } else if tags.count < Self.maxFilterTags {
            tags.append(tag)
        }
        picked = tags
    }

    /// Above the chart, where a filter belongs: what the chart is of, and
    /// the way to change it.
    private var filterRow: some View {
        Menu {
            ForEach(tagChoices, id: \.self) { tag in
                Button { toggle(tag) } label: {
                    if isChosen(tag) {
                        Label(tag, systemImage: "checkmark")
                    } else {
                        Text(tag)
                    }
                }
                // Three at a time; a fourth has to replace one, which is
                // clearer as a disabled row than as a silent no-op.
                .disabled(!isChosen(tag) && filterTags.count >= Self.maxFilterTags)
            }
        } label: {
            LabeledContent("Tags") {
                HStack(spacing: 6) {
                    // Nothing selected is a real state now, not "everything":
                    // the series is the tags, so with none there is none.
                    Text(filterTags.isEmpty ? String(localized: "Pick a tag") : filterTags.joined(separator: " · "))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
            }
        }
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
                // Nothing to pick from and nothing picked: there is no
                // chart to be had, and the thing to say is how to get one.
                if vocabulary != nil, tagChoices.isEmpty {
                    ContentUnavailableView(
                        "No tags yet",
                        systemImage: "tag",
                        description: Text(
                            "Progress is a chart of the games you tag. Add a tag to your quick game preset and every game you start with it carries that tag, or tag games you have already played."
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
        .task { await loadVocabulary() }
        // Keyed on the selection: the narrowing is the server's, so every
        // change to it is a new series rather than a filter applied here.
        .task(id: filterTags) { await load() }
    }

    private func loaded(_ series: ProgressSeries) -> some View {
        let games = series.games
        let points = games.enumerated().map { Point(position: $0.offset + 1, game: $0.element) }
        // What else the same games can be divided by: a tag that only some
        // of them carry, or the hour they were played at. Read off the
        // series already in hand — the tags came down with it and the
        // clock needs nobody's permission — so asking costs no request.
        let splits = ProgressSplits.all(games: games, selected: series.tags)
        return List {
            Section {
                filterRow

                if points.isEmpty {
                    // In place of the chart rather than instead of the
                    // screen: the row above is what decides the series,
                    // and it has to stay reachable to be changed.
                    Text(filterTags.isEmpty
                        ? String(localized: "Pick a tag to see how those games have gone.")
                        : String(localized: "No games carry all of these tags."))
                        .foregroundStyle(.secondary)
                } else {
                    chart(points)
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
                        TrendDetailsView(trend: trend)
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
            } footer: {
                // How the games went, next to the chart of them rather
                // than under the list, which would be a scroll away from
                // the thing it describes.
                if !games.isEmpty {
                    Text(summary(games))
                }
            }
            // The filter, the chart and the verdict are one thing in three
            // rows, not three things in a list, so the hairlines a List
            // draws between its rows read as divisions that aren't there.
            .listRowSeparator(.hidden)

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
                        row(point.game)
                    }
                }
            }
        }
    }

    private func chart(_ points: [Point]) -> some View {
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
        // The position in the run is what the bars' order already says,
        // and "game 7" of a filtered series means nothing on its own; the
        // list below names each one by date instead.
        .chartXAxis(.hidden)
    }

    private func row(_ game: ProgressGame) -> some View {
        let tags = Array((game.tags ?? []).prefix(Self.maxFilterTags))
        return VStack(alignment: .leading, spacing: 4) {
            // The two things that identify the game, on one line and at its
            // two ends: when it was played and what it came to.
            HStack {
                Text(dateText(game.playedAt))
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
                    ForEach(tags, id: \.self) { TagChip(tag: $0) }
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

    private func dateText(_ epochMs: Int) -> String {
        Date(timeIntervalSince1970: Double(epochMs) / 1000)
            .formatted(date: .abbreviated, time: .shortened)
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
            series = try await APIClient.withRetry { try await APIClient.progress(tags: filterTags) }
        } catch {
            guard !APIClient.isCancellation(error) else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// The tags to choose between. A failure here is not worth an error
    /// screen: the chart still draws, and the row still offers whatever
    /// the preset put in it.
    private func loadVocabulary() async {
        guard let tags = try? await APIClient.tagSuggestions() else {
            // Known to be nothing rather than unknown: the row still
            // offers the preset's tags, and the chart still draws.
            vocabulary = vocabulary ?? []
            return
        }
        vocabulary = tags.map(\.tag)
    }
}

// What the verdict rests on. "No clear trend yet" is a conclusion, and a
// conclusion you can't inspect is one you have to take on faith — these
// are the four numbers it is computed from, so a slope on its way to
// counting can be watched approaching instead of waited on.
private struct TrendDetailsView: View {
    let trend: Trend
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Games", value: "\(trend.count)")
                    LabeledContent("Slope", value: signed(trend.slope))
                    LabeledContent("Needed", value: "±\(number(trend.threshold))")
                    LabeledContent("Scatter", value: number(trend.scatter))
                } footer: {
                    Text("Slope and the threshold are points a game. Scatter is how far a game sits from the line, on average, in points.")
                }

                Section {
                    Text("The line is fitted to your results by least squares. It only counts as a trend once the slope reaches twice its own margin of error, so that a run of luck doesn't read as improvement.")
                    Text("Playing more games lowers the threshold quickly. Steadier results lower it too: one heavy defeat among close games raises the scatter, and the threshold rises with it.")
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
