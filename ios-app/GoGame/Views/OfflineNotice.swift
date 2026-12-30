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
                Button("Try again") { network.retry() }
                    .font(.footnote)
                    .fixedSize()
            }
        }
    }
}
