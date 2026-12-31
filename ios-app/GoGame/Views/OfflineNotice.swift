import SwiftUI

// The line a screen shows when it is drawing what the device holds rather
// than what the server has, and — when the phone does have a network — the
// button that asks again.
//
// The button appears only for a server that isn't answering, because that
// is the only case where asking again can change anything. With no network
// at all there is nothing to ask with, and the path monitor notices the
// moment there is, so a button would be a way of being told to wait.
//
// Pressing it requests nothing itself: it lifts the shared flag and raises
// the attempt, and every screen that needs the server reloads on that —
// this one included. So one press re-checks the whole app, and if the
// server is still away the first request says so and they all settle back.
struct OfflineNotice: View {
    let message: String
    @Environment(Connectivity.self) private var network

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: message)
                .font(.footnote)
                .foregroundStyle(.secondary)
            if network.hasNetwork {
                Spacer(minLength: 12)
                // A glyph rather than the words, which were taking a third
                // of the row on the narrower phone and crowding the line
                // they belong to. No font of its own, so it comes out at
                // the row's own size — the same as the info buttons that
                // open the detail sheets, which set none either; the
                // sentence beside it is the footnote, not this.
                //
                // The hit area stays comfortable: the frame is bigger than
                // the glyph and reaches back from the row's edge, so what
                // shrank is what is drawn, not what can be pressed.
                Button {
                    network.retry()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 44, height: 28, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .accessibilityLabel("Try again")
            }
        }
    }
}
