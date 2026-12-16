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
        /// A star for a move worth praising, in the yellow, which is a
        /// fill: it is a shape here, not a word, and reads at this size.
        let praised: Bool
    }

    let selectedNote: Note?

    /// How wide the note turned out, measured rather than assumed: it is a
    /// sentence in nine languages, and it has to be kept inside the chart
    /// whichever one it is in.
    @State private var noteWidth: CGFloat = 0

    private struct NoteWidth: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
    }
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

    /// The window follows the move being looked at, the way the list used
    /// to scroll it to the middle. So there is nothing else to steer: the
    /// chevrons and the curve both move the selection, and the view comes
    /// along. It stops following at either end rather than showing empty
    /// chart past the first or last move.
    private var window: ClosedRange<Int> {
        let last = max(leads.count - 1, 1)
        guard zoomedIn, last > Self.windowWidth else { return 0...last }
        let middle = (selected ?? 0) - Self.windowWidth / 2
        let lower = min(max(middle, 0), last - Self.windowWidth)
        return lower...(lower + Self.windowWidth)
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
        // A tap or a drag anywhere picks the nearest move, so the whole
        // height of the chart is the target rather than a 2pt line.
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in select(at: value.location, proxy: proxy, geometry: geometry) }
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
                    HStack(spacing: 4) {
                        if selectedNote.praised {
                            Image(systemName: "star.fill").foregroundStyle(Igo5.yellow)
                        }
                        Text(selectedNote.text)
                    }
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
            }
        }
        .frame(height: 140)
        // Pinch as well as the button, since a chart is a thing people
        // pinch. Simultaneous rather than ahead of the tap underneath:
        // a pinch needs two fingers, so the first one still lands as a
        // selection, and the move it picks is the one the window then
        // opens around — which is what pinching somewhere means anyway.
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
        // In the corner of the chart rather than in a row of its own: a row
        // would cost the height this is meant to save. Not one of the
        // design system's circular icon buttons either — at 46pt one would
        // cover a third of the chart. A glyph with a tap target around it,
        // like an axis label you can press.
        .overlay(alignment: .topTrailing) {
            Button { zoomedIn.toggle() } label: {
                Image(systemName: zoomedIn ? "minus.magnifyingglass" : "plus.magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(zoomedIn ? Text("Show the whole game") : Text("Zoom in"))
        }
        // Read as one shape, not as 300 stops: the moves list beside it is
        // where VoiceOver steps move by move.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("How the game went"))
        .accessibilityValue(Text(summary))
        // The opposite corner from the zoom, and the same kind of glyph: a
        // chart's own controls sit on it, where a row of buttons would cost
        // the height the graph is here to save. After the accessibility
        // modifiers above, so that it stays a thing VoiceOver can reach
        // rather than being folded into the one shape the chart reads as.
        .overlay(alignment: .topLeading) {
            if let onRecompute {
                Button(action: onRecompute) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        // The glyph in the corner of its own frame rather
                        // than the middle of it, so it sits near the
                        // chart's corner while the tap target stays the
                        // 44pt one a finger needs.
                        .padding(3)
                        .frame(width: 44, height: 44, alignment: .topLeading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Measure the game again"))
            }
        }
    }

    private func select(at location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) {
        guard let plot = proxy.plotFrame else { return }
        let x = location.x - geometry[plot].origin.x
        guard let raw: Int = proxy.value(atX: x) else { return }
        let move = min(max(raw, 0), leads.count - 1)
        if move != selected { onSelect(move) }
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
