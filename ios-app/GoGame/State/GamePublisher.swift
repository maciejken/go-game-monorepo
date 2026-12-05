import Foundation

extension Notification.Name {
    /// A game kept on this phone has just been seen finished.
    static let offlineGameFinished = Notification.Name("go-offline-game-finished")
    /// Games have been sent to the server, so the list has changed.
    static let gamesPublished = Notification.Name("go-games-published")
}

// Sends finished games played on this phone to the account they were played
// under, without anybody asking: the games are the person's own, and being
// on their other devices is the point of having an account. A switch in the
// profile turns it off, and then the Publish menu item is the way, as it
// always was.
//
// Only what finished after this began to apply, so an old library does not
// go up in one burst; only once a game has been at rest for a minute; and
// only when it can plainly work. Whatever fails is tried again the next time
// the app is opened or comes back to the foreground.
actor GamePublisher {
    static let shared = GamePublisher()

    static let syncKey = "go-sync-games"
    private static let sinceKey = "go-sync-since"
    private static let graceMs = 60_000

    private var isRunning = false
    // Refused by the server: not asked again until the app is restarted.
    private var refused = Set<String>()

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: syncKey) as? Bool ?? true
    }

    /// Fixes the moment from which games count, if it has not been, at the
    /// first time the app is opened. Called at launch, whoever is signed in:
    /// a game played before anybody signed in, on a phone that already had
    /// this, still counts when somebody does.
    static func noteStart() {
        _ = since(now: Int(Date().timeIntervalSince1970 * 1000))
    }

    /// The moment from which games count. Set the first time it is asked.
    static func since(now: Int) -> Int {
        let stored = UserDefaults.standard.double(forKey: sinceKey)
        if stored > 0 { return Int(stored) }
        UserDefaults.standard.set(Double(now), forKey: sinceKey)
        return now
    }

    func publishDueGames(serverTakesComputer: Bool) async {
        guard !isRunning, Self.isEnabled else { return }
        isRunning = true
        defer { isRunning = false }
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let since = Self.since(now: now)
        var sent = 0
        for record in OfflineGameStore.shared.all().reversed()
        where !refused.contains(record.id)
            && record.isDueForAutoPublish(since: since, now: now, grace: Self.graceMs, serverTakesComputer: serverTakesComputer) {
            do {
                let publishedId = try await APIClient.publishGame(record, tags: record.tagList)
                // Read again before writing: the game may have been touched
                // while the request was out.
                var latest = (try? OfflineGameStore.shared.load(record.id)) ?? record
                latest.publishedGameId = publishedId
                try? OfflineGameStore.shared.save(latest)
                sent += 1
            } catch {
                // Out of reach: the rest would fail the same way.
                if APIClient.isUnreachable(error) { break }
                refused.insert(record.id)
            }
        }
        if sent > 0 {
            await MainActor.run { NotificationCenter.default.post(name: .gamesPublished, object: nil) }
        }
    }
}
