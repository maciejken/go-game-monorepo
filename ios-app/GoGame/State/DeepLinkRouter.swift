import Foundation

// Parses incoming Universal Links (https://igo5.online/games/<id>,
// https://igo5.online/profile/<id>, or a plain https://igo5.online for the
// list) into a pending target the relevant view can act on. A separate
// @Observable object rather than routing logic inline in .onOpenURL, since
// the link can arrive before that view even exists yet (cold launch, while
// SessionStore is still checking the session, or the user isn't logged
// in) — this just holds the target until whichever view is ready to
// consume it.
@Observable
final class DeepLinkRouter {
    // A home-screen quick action (long press on the app icon). It arrives
    // through the same waiting room as a link, and for the same reason: on
    // a cold launch it is delivered before any view exists to act on it.
    enum QuickAction: String {
        case newGame = "com.maciejkedra.igo5.newGame"
        case progress = "com.maciejkedra.igo5.progress"
        case quickGame = "com.maciejkedra.igo5.quickGame"
    }

    // Where in a game a link points, when it points at one position
    // rather than the game as a whole. Carries the game's id as well as
    // the move, so a board only acts on a move that was meant for it and
    // an unconsumed one cannot follow the next game that opens.
    struct MoveTarget: Equatable {
        let gameId: String
        let moveNumber: Int
    }

    var targetGameId: String?
    var targetMove: MoveTarget?
    var targetProfileId: String?
    var pendingAction: QuickAction?

    // https://igo5.online alone (the games list) needs no further routing —
    // that's already the app's default screen. Only /games/<id> and
    // /profile/<id> resolve to something to navigate to.
    func handle(_ url: URL) {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 2 else { return }
        switch parts[0] {
        case "games":
            // The move goes first: setting targetGameId is what starts the
            // navigation, and by then the move has to be there to be read.
            targetMove = linkedMove(url).map { MoveTarget(gameId: parts[1], moveNumber: $0) }
            targetGameId = parts[1]
        case "profile": targetProfileId = parts[1]
        default: break
        }
    }

    /// `?move=` on a game link: the position within its history, the same
    /// parameter the web client has always written when you step through a
    /// finished game, so one link opens the same move in either client.
    /// A query the app doesn't understand is no reason to drop the link —
    /// anything but a move within range just opens the game.
    private func linkedMove(_ url: URL) -> Int? {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let value = items.first(where: { $0.name == "move" })?.value,
              let moveNumber = Int(value), moveNumber >= 0 else { return nil }
        return moveNumber
    }
}
