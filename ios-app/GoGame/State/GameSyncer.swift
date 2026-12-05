import Foundation

// Keeps the games played on this phone on the account as they go, so that
// another of the person's devices can carry on with them. Where the server
// can (features.sync) this replaces GamePublisher, which only sends a game
// once it is over.
//
// Every game that has changed since the server last had it is sent whole
// and replayed there, so a game that was behind catches up in one request.
// The same switch as the publisher's turns it off, and the same date decides
// which games count, so an old library does not go up in one burst.
//
// Whatever cannot be sent is tried again at the next trigger: the app
// opening, coming back, a change to a game, sign-in. A game the server turns
// down is not asked about again until the app is restarted.
actor GameSyncer {
    static let shared = GameSyncer()

    private var isRunning = false
    private var needsAnotherPass = false
    private var refused = Set<String>()

    func sync() async {
        guard GamePublisher.isEnabled else { return }
        // A change that lands while a pass is under way gets its own pass,
        // so nothing waits for the next trigger.
        guard !isRunning else {
            needsAnotherPass = true
            return
        }
        isRunning = true
        defer { isRunning = false }
        repeat {
            needsAnotherPass = false
            await pass()
        } while needsAnotherPass
    }

    private func pass() async {
        // Deletions first: a game deleted here has to be gone there too.
        for id in OfflineGameStore.pendingServerDeletes() {
            do {
                try await APIClient.deleteGame(gameId: id)
                OfflineGameStore.clearServerDelete(id)
            } catch let error as APIError where error.status == 404 || error.status == 403 {
                // Gone already, or not this account's: nothing left to do.
                OfflineGameStore.clearServerDelete(id)
            } catch {
                if APIClient.isUnreachable(error) { return }
            }
        }

        let now = Int(Date().timeIntervalSince1970 * 1000)
        let since = GamePublisher.since(now: now)
        var newlyKept = 0
        for record in OfflineGameStore.shared.all().reversed()
        where !refused.contains(record.id) && record.isDueForSync(since: since) {
            do {
                try await APIClient.syncGame(record)
                if record.syncedAt == nil { newlyKept += 1 }
                // As of the copy that was sent: a game that has changed
                // meanwhile is still due, and gets the next pass.
                try? OfflineGameStore.shared.markSynced(record.id, at: record.updatedAt)
            } catch {
                // Out of reach: the rest would fail the same way.
                if APIClient.isUnreachable(error) { return }
                refused.insert(record.id)
            }
        }
        if newlyKept > 0 {
            await MainActor.run { NotificationCenter.default.post(name: .gamesPublished, object: nil) }
        }
    }
}
