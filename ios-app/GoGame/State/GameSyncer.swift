import Foundation

extension Notification.Name {
    /// A game kept on this phone was replaced by a newer copy from the
    /// server; the object is its id here. A board open on it reloads.
    static let offlineGamePulled = Notification.Name("go-offline-game-pulled")
}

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
// What happened to them elsewhere is taken in first, by asking the server
// what changed since it was last asked: a copy there that is newer than the
// phone's replaces it (the newest wins), and a game deleted there is deleted
// here. A push that finds a newer copy waiting is answered the same way. A
// game started on another phone is not fetched until it is opened (see
// GameBoardView), which is when it is wanted.
//
// Whatever cannot be sent is tried again at the next trigger: the app
// opening, coming back, a change to a game, sign-in. A game the server turns
// down is not asked about again until the app is restarted.
actor GameSyncer {
    static let shared = GameSyncer()

    private var isRunning = false
    private var needsAnotherPass = false
    // Who is signed in, for the games started when nobody was.
    private var username: String?
    private var refused = Set<String>()

    func sync(username: String?) async {
        guard GamePublisher.isEnabled else { return }
        if let username { self.username = username }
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

    private static let feedKey = "go-sync-feed-since"

    // A game of this phone's that the server has a newer copy of, brought
    // in. False when the server could not be reached.
    private func takeInNewerCopy(of record: OfflineGameRecord) async -> Bool? {
        do {
            let log = try await APIClient.syncLog(id: record.serverId)
            let before = record.updatedAt
            let taken = try OfflineGameStore.shared.adopt(log, serverId: record.serverId, myName: record.personName)
            if taken.updatedAt != before {
                await MainActor.run { NotificationCenter.default.post(name: .offlineGamePulled, object: record.id) }
                return true
            }
            return false
        } catch {
            return APIClient.isUnreachable(error) ? nil : false
        }
    }

    // What changed on the server since it was last asked. False when it
    // could not be reached.
    private func pullChanges() async -> Bool {
        let since = Int(UserDefaults.standard.double(forKey: Self.feedKey))
        let feed: APIClient.SyncFeed
        do {
            feed = try await APIClient.syncFeed(since: since)
        } catch {
            return !APIClient.isUnreachable(error)
        }
        var byServerId: [String: OfflineGameRecord] = [:]
        for record in OfflineGameStore.shared.all() where record.syncedAt != nil {
            byServerId[record.serverId] = record
        }
        var changed = false
        for entry in feed.games {
            guard let record = byServerId[entry.id], (entry.updatedAt ?? 0) > record.updatedAt else { continue }
            if let taken = await takeInNewerCopy(of: record) {
                changed = changed || taken
            } else {
                return false
            }
        }
        for id in feed.deleted {
            guard let record = byServerId[id] else { continue }
            try? OfflineGameStore.shared.delete(record.id, queueingServerDelete: false)
            changed = true
        }
        UserDefaults.standard.set(Double(feed.now), forKey: Self.feedKey)
        if changed {
            await MainActor.run { NotificationCenter.default.post(name: .gamesPublished, object: nil) }
        }
        return true
    }

    private func pass() async {
        // What happened elsewhere comes first, so that a game another phone
        // has carried on is not pushed over.
        guard await pullChanges() else { return }

        // Deletions next: a game deleted here has to be gone there too.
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
        // The games that are, or are about to be, on the account are the
        // signed-in person's, so their name goes on the seat that has none.
        if let username {
            for record in OfflineGameStore.shared.all()
            where record.personName == nil && (record.syncedAt != nil || record.isDueForSync(since: since)) {
                try? OfflineGameStore.shared.claimSeats(record.id, for: username)
            }
        }
        var newlyKept = 0
        for record in OfflineGameStore.shared.all().reversed()
        where !refused.contains(record.id) && record.isDueForSync(since: since) {
            do {
                try await APIClient.syncGame(record)
                if record.syncedAt == nil { newlyKept += 1 }
                // As of the copy that was sent: a game that has changed
                // meanwhile is still due, and gets the next pass.
                try? OfflineGameStore.shared.markSynced(record.id, at: record.updatedAt)
            } catch let error as APIError where error.status == 409 {
                // A newer copy is on the server: it wins, and is taken in.
                guard await takeInNewerCopy(of: record) != nil else { return }
                refused.insert(record.id)
                await MainActor.run { NotificationCenter.default.post(name: .gamesPublished, object: nil) }
            } catch let error as APIError where error.status == 410 {
                // Deleted from another device: it is gone here too.
                try? OfflineGameStore.shared.delete(record.id, queueingServerDelete: false)
                await MainActor.run { NotificationCenter.default.post(name: .gamesPublished, object: nil) }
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
