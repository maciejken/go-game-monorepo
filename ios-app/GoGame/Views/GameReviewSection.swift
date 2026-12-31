import SwiftUI

// How the game went, once it has been measured, and the button that measures
// it when it has not.
//
// Its own view rather than a row built by the board, so that a measurement's
// own updates stop here. Everything that is rewritten a few times a second
// while a game is measured — the curve, the progress, what has been made of
// each move — is read in this file and nowhere else, so drawing the curve
// rebuilds the curve and not the screen around it. See ReviewState for what
// that was costing.
struct GameReviewSection: View {
    let state: ReviewState
    let game: GameState

    /// The move whose assessment is on screen, when it is one of the
    /// person's own. Worked out by the board, which has the history it
    /// needs and no reason to open the review for it.
    let assessmentKey: Int?
    let referenceRank: Int

    /// Whether the person has asked for the praise to be written out, which
    /// is the star in the footer.
    let showsPraise: Bool

    /// The move the board is showing.
    let selected: Int?
    let onSelect: (Int) -> Void
    let onMeasure: () -> Void
    let onRemeasure: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            if state.hasCurve {
                // The marks only once the measuring has stopped. Both kinds
                // are the best three of what has been assessed so far, so
                // while a pass is running a mark can land on one move, be
                // beaten by a move assessed a moment later, and move — which
                // reads as the review changing its mind rather than as it
                // still working. The curve is drawn throughout, and the bar
                // along its top edge says why the rest is not there yet.
                let marked = !state.isMeasuring
                GameGraphView(
                    leads: game.myColor == .white ? state.review.leads.map(-) : state.review.leads,
                    mistakes: marked
                        ? state.review.biggestMistakes(size: game.size, reference: referenceRank)
                        : [],
                    goodMoves: marked
                        ? state.review.goodMoves(size: game.size, reference: referenceRank)
                        : [],
                    selected: selected,
                    selectedNote: note,
                    praise: showsPraise && isPraised
                        ? String(localized: "Good move: stronger players choose it")
                        : nil,
                    measuring: state.progress,
                    onRecompute: state.isMeasuring ? nil : onRemeasure,
                    onSelect: onSelect
                )
            } else if let progress = state.progress {
                // Before the first point of the curve there is no graph to
                // carry the bar along its top edge, so for that moment it
                // stands where the button that started it was.
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    // The same colour the graph's own bar wears.
                    .tint(Igo5.outline)
            } else {
                Button("See how the game went", action: onMeasure)
                    .buttonStyle(.igo5Secondary)
            }
        }
        .padding(.horizontal)
    }

    private var verdict: MoveVerdict? {
        guard let assessmentKey, assessmentKey > 0 else { return nil }
        return state.verdict(assessmentKey, size: game.size, reference: referenceRank)
    }

    /// Whether the review calls the move being looked at a good one.
    private var isPraised: Bool {
        if case .good? = verdict { return true }
        return false
    }

    /// What the graph writes beside the move being looked at: what it cost.
    /// Short enough to sit on the move it belongs to, which is the whole
    /// reason it is written there and not in a row of its own — a row that
    /// is empty, then one line, then two, moves everything under it on
    /// every step through the game.
    ///
    /// Praise is not here. It is a sentence, and a sentence pinned to a
    /// move near either end of the chart ran off it; it is asked for with
    /// the star in the footer and drawn across the middle instead.
    private var note: GameGraphView.Note? {
        guard case let .mistake(points, better)? = verdict else { return nil }
        let lost = Int(points.rounded())
        if case .pass = better {
            return GameGraphView.Note(
                text: String(localized: "~%lld points lost: pass was better",
                             defaultValue: "~\(lost) points lost: pass was better")
            )
        }
        // The middle button shows the number; this says what it means.
        return GameGraphView.Note(
            text: String(localized: "~%lld points lost", defaultValue: "~\(lost) points lost")
        )
    }
}
