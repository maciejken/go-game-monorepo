import Foundation

// What has been measured about the game on screen, and how far a measurement
// of it has got.
//
// A reference type of its own, rather than two pieces of the board's state,
// for one reason. Measuring a game writes here a few times a second — once
// per position the engine evaluates, because the curve drawing itself is how
// the progress is shown — and in SwiftUI whatever reads a value is rebuilt
// when it changes. Held on the board, those writes rebuilt the whole screen
// several times a second: the toolbar menu was torn down and put back under
// the finger, flickering, and a tap landed on an item that had just been
// replaced.
//
// Observation follows each property separately, which is what makes the
// split work. `review` and `progress` are written often and read by the
// graph alone. `hasCurve` and `isMeasuring` are the two facts the rest of
// the screen needs, and each turns over once at either end of a measurement,
// so reading them costs the screen two rebuilds instead of several hundred.
//
// The pair of them are kept in step here rather than at the call sites,
// which is why the setters are the only way in.
@Observable
final class ReviewState {
    /// The curve so far and what has been made of each move. Rewritten
    /// whole on every position measured.
    private(set) var review = GameReview()

    /// How far the measurement has got, 0 to 1, and nil when none is
    /// running.
    private(set) var progress: Double?

    /// Whether there is any curve at all to draw. One lead is enough: the
    /// curve is measured from the front.
    private(set) var hasCurve = false

    /// Whether a measurement is running.
    private(set) var isMeasuring = false

    func set(review: GameReview) {
        self.review = review
        setHasCurve(!review.leads.isEmpty)
    }

    /// What the review makes of one of the person's own moves, as far as
    /// it has got. nil when nothing has been worked out about it yet.
    ///
    /// Asking this is reading the review, so whoever asks while a
    /// measurement runs is asking to be rebuilt as often as it writes. The
    /// graph's own section is meant to be; the screen around it checks
    /// isMeasuring first.
    func verdict(_ moveNumber: Int, size: Int, reference: Int) -> MoveVerdict? {
        review.move(moveNumber)?.verdict(size: size, reference: reference)
    }

    func set(progress: Double?) {
        self.progress = progress
        setMeasuring(progress != nil)
    }

    /// Both of these check before they write. Observation reports the
    /// write, not the change, so assigning the same value every time would
    /// hand the frequent updates straight back to whoever reads these —
    /// which is the whole thing this class exists to stop.
    private func setHasCurve(_ value: Bool) {
        if hasCurve != value { hasCurve = value }
    }

    private func setMeasuring(_ value: Bool) {
        if isMeasuring != value { isMeasuring = value }
    }
}
