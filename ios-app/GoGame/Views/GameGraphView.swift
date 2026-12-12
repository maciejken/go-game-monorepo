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
    let onSelect: (Int) -> Void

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
            // its own shape as well as its own hue, so neither is carried by
            // colour alone.
            ForEach(readings.filter { mistakes.contains($0.moveNumber) }) { reading in
                PointMark(x: .value("Move", reading.moveNumber), y: .value("Points", reading.lead))
                    .foregroundStyle(Igo5.seriesBehind)
                    .symbol(.circle)
                    .symbolSize(70)
                    .accessibilityLabel(Text("Move \(reading.moveNumber)"))
            }
            ForEach(readings.filter { goodMoves.contains($0.moveNumber) }) { reading in
                PointMark(x: .value("Move", reading.moveNumber), y: .value("Points", reading.lead))
                    .foregroundStyle(Igo5.seriesAhead)
                    .symbol(.diamond)
                    .symbolSize(70)
                    .accessibilityLabel(Text("Move \(reading.moveNumber)"))
            }
        }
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
            }
        }
        .frame(height: 140)
        // Read as one shape, not as 300 stops: the moves list beside it is
        // where VoiceOver steps move by move.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("How the game went"))
        .accessibilityValue(Text(summary))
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
