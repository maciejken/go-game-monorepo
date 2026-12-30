import Foundation
import Network
import Observation

// Whether the server can be reached, as one answer for the whole app.
//
// Every screen used to find this out for itself, by making a request and
// failing: the list, the profile and the progress chart each spun, each
// waited out the timeout, and each set the offline flag at the end of it.
// So the same absence was discovered three times, and a screen opened
// afterwards discovered it again.
//
// Two separate facts decide it, and they are worth keeping apart:
//
//   hasNetwork    — whether this phone has a path to anywhere at all.
//                   Watched, so it is known before a request rather than
//                   after one fails, and so the moment it comes back is
//                   something the app can act on.
//   serverAnswered — whether the last request that got far enough to find
//                   out came back. A certificate the phone won't accept,
//                   a host that isn't listening, a timeout: one request
//                   discovers it and every screen then knows.
//
// The first is the phone's business and the second is the server's, which
// is why the manual retry only appears for the second: with no path there
// is nothing to ask with, and the monitor will say so the instant there
// is.
@MainActor
@Observable
final class Connectivity {
    static let shared = Connectivity()

    /// A path to somewhere. Assumed until the monitor's first update, so a
    /// launch isn't held back waiting to be told what is almost always true.
    private(set) var hasNetwork = true

    /// The last request that reached the point of finding out came back.
    private(set) var serverAnswered = true

    /// Bumped whenever it has become worth asking again — the path
    /// returned, a request succeeded, or someone pressed Try again.
    /// Screens load on it (`.task(id:)`), which is what makes one screen's
    /// success, or one button, reload the others.
    private(set) var attempt = 0

    /// What a screen shows: the device's own games, its own profile, its
    /// own progress. True for either reason, since from a screen's point of
    /// view they are the same thing.
    var isOffline: Bool { !hasNetwork || !serverAnswered }

    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in self?.apply(hasNetwork: satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "igo5.connectivity"))
    }

    /// Called before every request. Refusing here is the point: with no
    /// path there is nothing to wait for, so the screen falls back to what
    /// the device holds at once instead of after a timeout. The error is
    /// the one URLSession would have raised itself, so every `catch` that
    /// already reads `isUnreachable` reads this the same way.
    func checkBeforeRequest() throws {
        guard hasNetwork else { throw URLError(.notConnectedToInternet) }
    }

    /// The server answered — whatever it said. A refusal is an answer: it
    /// came from the server, so the server is there.
    func noteReachable() {
        guard !serverAnswered else { return }
        serverAnswered = true
        attempt += 1
    }

    /// The server could not be reached. Only the first one counts; the
    /// ones that follow are the same absence being met again.
    func noteUnreachable() {
        serverAnswered = false
    }

    /// Try again, by hand. Nothing is requested here — the flag is lifted
    /// and the screens are told, and whichever of them needs the server
    /// asks it. If it is still away, the first of those requests says so
    /// and they all go back to what they were showing.
    func retry() {
        serverAnswered = true
        attempt += 1
    }

    private func apply(hasNetwork satisfied: Bool) {
        guard satisfied != hasNetwork else { return }
        hasNetwork = satisfied
        // A path where there was none is reason enough to let the server be
        // asked again: whatever it did last time, it was asked over a
        // connection that no longer exists.
        if satisfied {
            serverAnswered = true
            attempt += 1
        }
    }
}
