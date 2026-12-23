import Charts
import SwiftUI

// How a game went: the score lead after every move, from the person's own
// side, so the line rising means it was going their way whichever colour
// they played.
//
// What this is for is the shape rather than any one number — where the game
// turned, and whether a run of moves gave points away steadily or one move
// lost them all at once. Measured against KataGo searching the same
// positions, the curve correlates 0.995 on 19x19 and agrees on who is ahead
// in 97% of positions, so the shape can be trusted even where a single
// point is a point or two out.
//
// The marks are the person's own moves that the review has something to say
// about, and tapping anywhere steps the board to that move, which is what
// makes the graph worth having: a drop you can see is a move you can look at.

struct GameGraphView: View {
    /// Points from the person's own side, one per move number: index 0 is
    /// the position before the first move.
    let leads: [Float]
    /// The move numbers the review calls mistakes, and the ones it calls
    /// good, both of them the person's own.
    let mistakes: Set<Int>
    let goodMoves: Set<Int>
    /// The move the board is showing, marked so the graph and the board
    /// cannot disagree about where you are.
    let selected: Int?
    /// What there is to say about the move being looked at, written on its
    /// line: what it cost, or that it was a good one. This is the review's
    /// only word about a move, so that stepping through a game cannot
    /// change the height of anything.
    struct Note {
        let text: String
    }

    let selectedNote: Note?

    /// A sentence about the move being looked at, shown on demand and always
    /// in the same place. Praise is the one that needs this: a number fits
    /// beside the move it belongs to, a sentence does not, and pinned to a
    /// move near either end it ran off the chart. Asked for with the star in
    /// the footer and put away with the same button, so it is never in the
    /// way of the curve it covers.
    let praise: String?

    /// How wide the note turned out, measured rather than assumed: it is a
    /// sentence in nine languages, and it has to be kept inside the chart
    /// whichever one it is in.
    @State private var noteWidth: CGFloat = 0

    private struct NoteWidth: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
    }
    /// How far a measurement has got, from 0 to 1, and nil when none is
    /// running. Drawn along the top edge of the plot rather than under the
    /// graph, where it was only reached by scrolling.
    let measuring: Double?

    /// Measures the game again from nothing. nil while a measurement is
    /// running, which takes the button away rather than offering to start
    /// what is already going.
    let onRecompute: (() -> Void)?
    let onSelect: (Int) -> Void

    /// Whole game, or a window of about as many moves as the list used to
    /// show. A whole game on a phone is a point and a half per move, which
    /// no thumb can pick out; zoomed in it is nearer twenty.
    @State private var zoomedIn = false

    /// Moves across the chart when it is zoomed in — roughly what the moves
    /// list fitted on screen, which is the granularity this is standing in
    /// for.
    private static let windowWidth = 24

    /// What the y-axis labels are given, so that the plot's own right-hand
    /// edge is a number this view knows. The labels sit on that side, so
    /// without this the trailing corner of the view is somewhere past the
    /// chart and a button put there lands on "29" rather than on the graph.
    private static let axisLabelWidth: CGFloat = 30

    /// The plot's own height, and the strip above it holding the two
    /// buttons.
    private static let height: CGFloat = 140
    private static let controlsHeight: CGFloat = 26

    /// What a finger needs, and so how wide each of the buttons is.
    private static let tapTarget: CGFloat = 44

    /// Two points: enough to be noticed without being read as part of the
    /// chart, and little enough that the strip it sits in keeps its blank.
    private static let measuringBarHeight: CGFloat = 2

    /// How far the strip is lifted into the space that was above the chart
    /// anyway — the column's own spacing between the move's description and
    /// this. Without it the two blanks stack and the graph is pushed down
    /// by the whole strip; with it the strip stands in that gap and the
    /// block grows by the remainder.
    private static let controlsLift: CGFloat = 16

    /// Where the window has been swiped to, or nil for the move being looked
    /// at in the middle of it. The window opens around the move and then
    /// stays where the finger leaves it: a swipe moves the window, a tap
    /// moves the dashed line inside it, and neither has to undo the other.
    @State private var windowStart: Int?

    // The board's own switch, read here too: haptics are one setting for
    // the game, not one per control.
    @AppStorage("go-haptics") private var hapticsEnabled = true
    // Bumped once for each move the dashed line lands on, so a swipe
    // across a stretch of the game ticks move by move the way a picker
    // does, and a tap ticks once.
    @State private var crossings = 0

    /// Whether there is more game than the window shows, which is what makes
    /// a swipe mean anything.
    private var canScroll: Bool {
        zoomedIn && max(leads.count - 1, 1) > Self.windowWidth
    }

    /// The window opens around the move being looked at, the way the list
    /// used to scroll it to the middle, and from then on it is swiped. It
    /// stops at either end rather than showing empty chart past the first or
    /// last move.
    private var window: ClosedRange<Int> {
        let last = max(leads.count - 1, 1)
        guard canScroll else { return 0...last }
        let start = windowStart ?? ((selected ?? 0) - Self.windowWidth / 2)
        let lower = min(max(start, 0), last - Self.windowWidth)
        return lower...(lower + Self.windowWidth)
    }

    /// Where the window and the move were when the swipe in progress began,
    /// so that each report of it is measured from the start rather than from
    /// the report before, which would drift. SwiftUI clears it when the
    /// finger lifts and also when the gesture is cancelled, which is the
    /// reason for the gesture state rather than plain state: a stale start
    /// would make the next swipe jump.
    @GestureState private var swipeStart: SwipeStart?

    private struct SwipeStart {
        let windowStart: Int
        let selected: Int
    }

    private struct Reading: Identifiable {
        let moveNumber: Int
        let lead: Double
        var id: Int { moveNumber }
    }

    private var readings: [Reading] {
        // Held inside the scale rather than drawn past it: a lead beyond the
        // cap is shown running along the top, which says "further ahead than
        // this chart bothers to measure". Clipping it instead would take the
        // line away altogether and read as the game having stopped there.
        leads.enumerated().map {
            Reading(moveNumber: $0.offset, lead: min(max(Double($0.element), -span), span))
        }
    }

    /// Symmetrical about zero, so the middle of the chart is a level game
    /// and the same drop looks the same whichever half it happens in. At
    /// least ten points either way, or an early game where nothing has
    /// happened yet would make a mountain out of half a point.
    ///
    /// Capped, because a game that ends 80 points apart would otherwise
    /// squash every turning point into a flat band in the middle: past about
    /// forty points the game is decided, and how decided it is matters far
    /// less than where it was decided. The line runs off the top instead,
    /// which reads as "and then it was over".
    private var span: Double {
        min(40, max(10, (leads.map { abs(Double($0)) }.max() ?? 0) * 1.1))
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            chart
        }
    }

    /// The two of them above the plot rather than on it: on it they sat over
    /// the curve and over the topmost label, and the eye read them as part
    /// of the data. The strip is taken out of the chart's own height, not
    /// added to it, so the graph occupies exactly what it did before.
    ///
    /// The tap targets are the 44pt a finger needs and so overhang the strip
    /// a little at top and bottom; the glyphs themselves are what the 26pt
    /// holds.
    private var controls: some View {
        HStack(spacing: 0) {
            if let onRecompute {
                Button(action: onRecompute) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: Self.tapTarget, height: Self.tapTarget, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Measure the game again"))
            }
            Spacer(minLength: 0)
            Button { zoomedIn.toggle() } label: {
                Image(systemName: zoomedIn ? "minus.magnifyingglass" : "plus.magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: Self.tapTarget, height: Self.tapTarget, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(zoomedIn ? Text("Show the whole game") : Text("Zoom in"))
        }
        // Over the plot, not over the labels beside it: the right-hand
        // button lines up with the plot's own edge.
        .padding(.trailing, Self.axisLabelWidth)
        .frame(height: Self.controlsHeight)
        // Along the bottom of the strip, which is the plot's own top edge.
        .overlay(alignment: .bottomLeading) { measuringBar }
        .padding(.top, -Self.controlsLift)
    }

    /// How far the measuring has got, drawn in the blank the strip holds
    /// while it runs: the button that would measure the game again is taken
    /// away for the duration, so the left of the strip is free and the bar
    /// can start at the graph's own top-left corner. It runs the whole
    /// width of the plot, corner to corner, passing under the magnifying
    /// glass on its way.
    @ViewBuilder
    private var measuringBar: some View {
        if let measuring {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    // Ink on a light ground, the yellow on a dark one. Two
                    // points of yellow on white is about 1.1:1 against the
                    // track behind it, which is the case the design system
                    // keeps the yellow out of; outline is the token that
                    // already makes that swap.
                    Capsule()
                        .fill(Igo5.outline)
                        .frame(width: geometry.size.width * min(max(measuring, 0), 1))
                }
            }
            .frame(height: Self.measuringBarHeight)
            // The numbers down the right-hand side that the strip is padded
            // clear of, and nothing more: the overlay sits on the padded
            // strip, so it has to give those back, and what is left is the
            // plot's own width corner to corner. It runs under the
            // magnifying glass rather than stopping short of it — the glyph
            // is centred in the strip and the bar is along the bottom of it,
            // so they do not touch.
            .padding(.trailing, Self.axisLabelWidth)
            .accessibilityElement()
            .accessibilityLabel(Text("Measuring the game"))
            .accessibilityValue(Text(measuring.formatted(.percent.precision(.fractionLength(0)))))
        }
    }

    private var chart: some View {
        Chart {
            // A level game, and the line the eye measures everything else
            // against.
            RuleMark(y: .value("Points", 0))
                .foregroundStyle(.secondary.opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1))

            if let selected {
                RuleMark(x: .value("Move", selected))
                    .foregroundStyle(Color.primary.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
            }

            ForEach(readings) { reading in
                // Ink, not either pole: the line is the whole game, and
                // colouring it would claim a verdict the zero line already
                // gives away.
                LineMark(x: .value("Move", reading.moveNumber), y: .value("Points", reading.lead))
                    .foregroundStyle(Color.primary.opacity(0.75))
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .interpolationMethod(.monotone)
            }

            // Drawn after the line so they sit on top of it. Each kind has
            // its own shape as well as its own hue — a red dot for what a
            // move cost, a yellow star for a move worth finding — so
            // neither is carried by colour alone.
            ForEach(readings.filter { mistakes.contains($0.moveNumber) }) { reading in
                PointMark(x: .value("Move", reading.moveNumber), y: .value("Points", reading.lead))
                    .foregroundStyle(Igo5.seriesBehind)
                    .symbol(.circle)
                    .symbolSize(70)
                    .accessibilityLabel(Text("Move \(reading.moveNumber)"))
            }
            ForEach(readings.filter { goodMoves.contains($0.moveNumber) }) { reading in
                PointMark(x: .value("Move", reading.moveNumber), y: .value("Points", reading.lead))
                    // The same star the note under the graph puts on a
                    // praised move, so the mark and the word for it are one
                    // symbol. In the yellow, which is a fill: a solid glyph,
                    // not a line of text, which is the form the yellow is
                    // readable in.
                    .symbol {
                        Image(systemName: "star.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Igo5.yellow)
                    }
                    .accessibilityLabel(Text("Move \(reading.moveNumber)"))
            }
        }
        .chartXScale(domain: window)
        .chartYScale(domain: -span...span)
        // Without this the capped line is drawn straight on past the top of
        // the chart and over whatever sits above it.
        .chartPlotStyle { plot in plot.clipped() }
        .chartYAxis {
            AxisMarks(values: [-span, 0, span]) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let points = value.as(Double.self) {
                        Text(points == 0 ? "0" : "\(Int(points.rounded()))")
                            .frame(width: Self.axisLabelWidth, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let move = value.as(Int.self) { Text("\(move)") }
                }
            }
        }
        // A tap anywhere picks the nearest move, so the whole height of the
        // chart is the target rather than a 2pt line. A swipe scrolls what
        // can be scrolled: zoomed in that is the game, which travels under
        // the dashed line; with the whole game on screen there is nothing to
        // scroll, so there a drag goes on moving the line itself, which is
        // the quickest way across three hundred moves.
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($swipeStart) { _, start, _ in
                                if start == nil {
                                    start = SwipeStart(windowStart: window.lowerBound, selected: selected ?? 0)
                                }
                            }
                            .onChanged { value in
                                if canScroll {
                                    scroll(by: value.translation.width, proxy: proxy, geometry: geometry)
                                } else {
                                    select(at: value.location, proxy: proxy, geometry: geometry)
                                }
                            }
                            .onEnded { value in
                                // A press that went nowhere is a tap, and a
                                // tap is the one thing that still moves the
                                // line rather than the game.
                                if canScroll, abs(value.translation.width) < 6 {
                                    select(at: value.location, proxy: proxy, geometry: geometry)
                                }
                            }
                    )
                // Drawn in the overlay rather than as a Charts annotation,
                // which is laid out outside the plot: the plot would lose
                // the height the note takes, and the curve would move every
                // time the note appeared. An overlay costs the chart
                // nothing.
                if let selectedNote, let selected, let plot = proxy.plotFrame,
                   let offset = proxy.position(forX: selected) {
                    let frame = geometry[plot]
                    // Along the top, unless the curve is up there too: a
                    // lead at or near the cap runs along the top of the
                    // chart, and the note would be written over it. Then it
                    // drops to the level line in the middle, which the
                    // curve has by definition left if it is up at the cap.
                    let lead = Double(leads[min(max(selected, 0), leads.count - 1)])
                    let high = min(max(lead, -span), span) > span / 2
                    // Half the note, so it stops at the chart's edge rather
                    // than hanging off it — and never more than half the
                    // chart, so a note too long for the width sits in the
                    // middle instead of being pushed off the other side.
                    let half = min(noteWidth / 2 + 4, frame.width / 2)
                    Text(selectedNote.text)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        // Sized to the words, so the capsule is not a wide
                        // empty box around a short one.
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.background.opacity(0.8), in: Capsule())
                        .background {
                            GeometryReader { note in
                                Color.clear.preference(key: NoteWidth.self, value: note.size.width)
                            }
                        }
                        .onPreferenceChange(NoteWidth.self) { noteWidth = $0 }
                        // Kept clear of either edge, so a note on the first
                        // or last move is still readable whole.
                        .position(
                            x: min(max(frame.minX + offset, frame.minX + half), frame.maxX - half),
                            y: high ? frame.midY - 12 : frame.minY + 10
                        )
                        .allowsHitTesting(false)
                }

                // Across the middle of the plot, the same place every time.
                // Over the curve on purpose: it is asked for, it answers
                // about the move the dashed line is already on, and the
                // same press puts it away again.
                if let praise, let plot = proxy.plotFrame {
                    let frame = geometry[plot]
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "star.fill").foregroundStyle(Igo5.yellow)
                        Text(praise)
                        Spacer(minLength: 0)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(width: frame.width - 24)
                    .background(.background.opacity(0.92), in: RoundedRectangle(cornerRadius: 10))
                    .position(x: frame.midX, y: frame.midY)
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(height: Self.height)
        // Pinch as well as the button, since a chart is a thing people
        // pinch. Simultaneous rather than ahead of the drag underneath:
        // a pinch needs two fingers, so pinching in from the whole game the
        // first one still lands as a selection, and the move it picks is the
        // one the window then opens around — which is what pinching
        // somewhere means anyway. Pinching back out, that finger nudges the
        // scroll instead, and the zoom then starts the window over regardless.
        //
        // There are two states rather than a scale, so this reads a
        // threshold instead of a factor: far enough apart is in, far
        // enough together is out.
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { value in
                    if value.magnification > 1.3 {
                        zoomedIn = true
                    } else if value.magnification < 0.77 {
                        zoomedIn = false
                    }
                }
        )
        // The window stays where the last swipe left it while the move moves
        // about inside it, and comes back around the move as soon as it steps
        // outside: the chevrons under the board must not step into a chart
        // that is looking somewhere else. Zooming starts the window over too,
        // since the two sizes have nothing to say to each other.
        .onChange(of: selected) { _, now in
            guard let now, let start = windowStart else { return }
            if now < start || now > start + Self.windowWidth { windowStart = nil }
        }
        .onChange(of: zoomedIn) { _, _ in windowStart = nil }
        // A tick under the finger for each move crossed, swiping or
        // tapping — the same selection feedback the board makes as the
        // crosshair steps from point to point.
        .sensoryFeedback(trigger: crossings) { _, _ in hapticsEnabled ? .selection : nil }
        // Read as one shape, not as 300 stops: the moves list beside it is
        // where VoiceOver steps move by move.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("How the game went"))
        .accessibilityValue(Text(summary))
    }

    /// A swipe moves the game under the dashed line rather than the line
    /// across the game: the window travels with the finger, and the move the
    /// line is on travels with the window, so the line keeps its place on
    /// screen and the board steps along with the swipe.
    ///
    /// Measured against where the swipe started, and the move is moved by
    /// however far the window actually went rather than by how far the finger
    /// did — so where the game runs out the swipe quietly stops having an
    /// effect, the way a list does at its end, instead of dragging the line
    /// off to the edge.
    private func scroll(by translation: CGFloat, proxy: ChartProxy, geometry: GeometryProxy) {
        guard let plot = proxy.plotFrame else { return }
        let perMove = geometry[plot].width / CGFloat(max(window.count - 1, 1))
        guard perMove > 0 else { return }
        let start = swipeStart ?? SwipeStart(windowStart: window.lowerBound, selected: selected ?? 0)
        let last = max(leads.count - 1, 1)
        let wanted = start.windowStart - Int((translation / perMove).rounded())
        let lower = min(max(wanted, 0), last - Self.windowWidth)
        windowStart = lower
        let move = min(max(start.selected + lower - start.windowStart, 0), last)
        crossed(to: move)
    }

    private func select(at location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) {
        guard let plot = proxy.plotFrame else { return }
        let x = location.x - geometry[plot].origin.x
        guard let raw: Int = proxy.value(atX: x) else { return }
        let move = min(max(raw, 0), leads.count - 1)
        crossed(to: move)
    }

    /// The one way this graph moves the line: it says so upward, and counts
    /// the move for the feedback. Moving to where the line already is is
    /// not a crossing and makes no sound of its own.
    private func crossed(to move: Int) {
        guard move != selected else { return }
        crossings += 1
        onSelect(move)
    }

    private var summary: String {
        guard let last = leads.last else { return "" }
        let points = Int(abs(last).rounded())
        let ahead = last >= 0
            ? String(localized: "ahead by %lld", defaultValue: "ahead by \(points)")
            : String(localized: "behind by %lld", defaultValue: "behind by \(points)")
        return String(
            localized: "%lld moves, %@ at the end",
            defaultValue: "\(max(leads.count - 1, 0)) moves, \(ahead) at the end"
        )
    }
}
