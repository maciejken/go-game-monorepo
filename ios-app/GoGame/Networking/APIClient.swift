import Foundation

// Talks to the same REST API the web client uses (client/src/services/api.ts).
// Auth is cookie-based, same as the browser — the session below uses the
// shared HTTPCookieStorage, which stores and resends the go_session cookie
// automatically (including across app relaunches, since it persists to
// disk), so there's no manual token handling here.
enum APIClient {
    private struct ErrorResponse: Decodable {
        let error: String
        // The English sentence the message was built from, with %@ where a
        // value goes (see fail() in server.ts) — the same key the shared
        // catalogue holds, so it can be translated here rather than the
        // server shipping nine copies of its own messages.
        let errorKey: String?
        let errorParams: [String]?
    }

    // .default (like .shared) uses HTTPCookieStorage.shared, so cookie
    // behavior is unchanged — this exists only to shorten the timeout.
    // .shared's default 60s per-request timeout meant a single hung/slow
    // request (e.g. right at a notification-triggered cold launch, when
    // the device's radio may still be waking up) could leave a screen
    // spinning for a very long time before ever failing.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    // urlQueryAllowed passes through the characters that separate one query
    // parameter from the next (and "+", which a server reads back as a
    // space), so a search term containing any of them would otherwise
    // corrupt the URL it's placed in.
    private static let queryValueAllowed: CharacterSet = {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=?#")
        return allowed
    }()

    private static func url(_ path: String) -> URL {
        URL(string: "\(Config.baseURL.absoluteString)/\(path)")!
    }

    // Retries once after a short pause on a thrown error — covers a
    // transient hiccup right after resuming from background (the device's
    // radio may still be waking up, made more likely to actually bite by
    // this session's shorter-than-default 15s timeout above) without
    // surfacing a user-visible failure for what usually resolves itself a
    // couple of seconds later. Shared by every call site that would
    // otherwise flash an error alert/log a user out for a momentary blip.
    static func withRetry<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch {
            // Retrying a cancellation would only cancel again, and stopping
            // the work is the entire point of having been cancelled.
            if isCancellation(error) {
                throw error
            }
            // Nothing to wait for: the pause is there to let a waking radio
            // catch up, and a phone with no path at all has nothing to
            // catch up to. The screen falls back now rather than in two
            // seconds' time.
            if await !Connectivity.shared.hasNetwork {
                throw error
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            return try await operation()
        }
    }

    // For the one load a screen cannot do without: a few short attempts
    // instead of one long one. A request that never gets an answer — the
    // radio still waking at a cold launch from a push is the usual cause —
    // used to be waited on for the session's full 15 seconds, then again
    // after a pause, so a screen could show nothing for half a minute. Each
    // attempt here is given `perAttempt` seconds and then abandoned, which
    // cancels the request and starts a new one on a fresh connection.
    // Only for GETs that are safe to repeat.
    static func withShortAttempts<T: Sendable>(
        attempts: Int = 3,
        perAttempt: TimeInterval = 7,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        var lastError: Error = URLError(.timedOut)
        for attempt in 1...attempts {
            do {
                return try await withThrowingTaskGroup(of: T.self) { group in
                    group.addTask { try await operation() }
                    group.addTask {
                        try await Task.sleep(nanoseconds: UInt64(perAttempt * 1_000_000_000))
                        throw URLError(.timedOut)
                    }
                    defer { group.cancelAll() }
                    return try await group.next()!
                }
            } catch {
                // Cancelled from outside — the screen went away — is not a
                // failed attempt, and trying again would only be cancelled too.
                if Task.isCancelled || isCancellation(error) { throw error }
                lastError = error
                // As above: with no path, further attempts are the same
                // refusal three times over.
                if await !Connectivity.shared.hasNetwork { throw error }
                if attempt < attempts { try? await Task.sleep(nanoseconds: 500_000_000) }
            }
        }
        throw lastError
    }

    // A request that was cancelled because whatever owned it went away —
    // a view popped mid-load, most often — is not a failure anyone needs
    // telling about. URLSession reports it as URLError.cancelled, whose
    // localizedDescription is the single word "cancelled": exactly the
    // baffling alert that shows up after navigating back out of a screen
    // that was still loading. A cancelled structured task throws
    // CancellationError instead, so both count.
    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    // The server couldn't be reached at all. That's the offline case, which
    // the app carries on through on what the device already holds, rather
    // than an error worth interrupting anyone with.
    //
    // The TLS failures count too, and that is the case this list was
    // missing: when the test server's certificate expired, every refresh
    // raised serverCertificateHasBadDate, which fell through to "anything
    // else the server says" — an alert each time, no offline banner, and
    // published device games hidden, since the list only shows those while
    // offline. A certificate the phone won't accept is a server it cannot
    // talk to, which is what this question asks.
    //
    // Nothing here weakens TLS: URLSession still refuses the connection and
    // the app still never sees the data. This only decides whether the
    // refusal is reported as a fault or carried through as absence.
    static func isUnreachable(_ error: Error) -> Bool {
        switch (error as? URLError)?.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
             .cannotFindHost, .dnsLookupFailed, .timedOut, .internationalRoamingOff,
             .dataNotAllowed,
             .secureConnectionFailed, .serverCertificateHasBadDate,
             .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid:
            return true
        default:
            return false
        }
    }

    // Every request this client makes goes through here, which is what
    // lets one request's answer serve the whole app: the screens no longer
    // each discover the server's absence for themselves, they read what
    // was discovered here. See Connectivity.
    private static func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await Connectivity.shared.checkBeforeRequest()
        do {
            let result = try await session.data(for: request)
            await Connectivity.shared.noteReachable()
            return result
        } catch {
            // A cancelled request says nothing about the server — whatever
            // owned it went away, which is this app's doing, not the
            // network's.
            if isUnreachable(error), !isCancellation(error) {
                await Connectivity.shared.noteUnreachable()
            }
            throw error
        }
    }

    private static func send(_ request: URLRequest) async throws {
        let (data, response) = try await data(for: request)
        try checkStatus(data: data, response: response)
    }

    private static func send<Response: Decodable>(_ request: URLRequest) async throws -> Response {
        let (data, response) = try await data(for: request)
        try checkStatus(data: data, response: response)
        return try JSONDecoder().decode(Response.self, from: data)
    }

    private static func checkStatus(data: Data, response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw APIError(message: "Invalid response", status: 0)
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = try? JSONDecoder().decode(ErrorResponse.self, from: data)
            throw APIError(message: localizedMessage(from: body), status: http.statusCode)
        }
    }

    // An untranslated key falls back to the English sentence the server
    // already built, so a missing translation reads as English rather than
    // as a format string.
    private static func localizedMessage(from body: ErrorResponse?) -> String {
        guard let body else { return "Request failed" }
        guard let key = body.errorKey else { return body.error }
        let template = String(localized: String.LocalizationValue(key))
        guard let params = body.errorParams, !params.isEmpty else { return template }
        return String(format: template, arguments: params.map { $0 as CVarArg })
    }

    private static func get<Response: Decodable>(_ path: String) async throws -> Response {
        try await send(URLRequest(url: url(path)))
    }

    // For the one endpoint that responds with plain text rather than JSON
    // (the SGF export) — reuses checkStatus for the same error handling,
    // decoding the success body as UTF-8 text instead of JSON.
    private static func getText(_ path: String) async throws -> String {
        let (data, response) = try await data(for: URLRequest(url: url(path)))
        try checkStatus(data: data, response: response)
        guard let text = String(data: data, encoding: .utf8) else {
            throw APIError(message: "Invalid response", status: 0)
        }
        return text
    }

    private static func post(_ path: String) async throws {
        var request = URLRequest(url: url(path))
        request.httpMethod = "POST"
        try await send(request)
    }

    private static func post<Response: Decodable>(_ path: String) async throws -> Response {
        var request = URLRequest(url: url(path))
        request.httpMethod = "POST"
        return try await send(request)
    }

    private static func post<Body: Encodable, Response: Decodable>(_ path: String, body: Body) async throws -> Response {
        var request = URLRequest(url: url(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return try await send(request)
    }

    private static func post<Body: Encodable>(_ path: String, body: Body) async throws {
        var request = URLRequest(url: url(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        try await send(request)
    }

    private static func patch<Body: Encodable>(_ path: String, body: Body) async throws {
        var request = URLRequest(url: url(path))
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        try await send(request)
    }

    private static func put<Body: Encodable, Response: Decodable>(_ path: String, body: Body) async throws -> Response {
        var request = URLRequest(url: url(path))
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return try await send(request)
    }

    private static func delete(_ path: String) async throws {
        var request = URLRequest(url: url(path))
        request.httpMethod = "DELETE"
        try await send(request)
    }

    // A DELETE whose response body matters — only the tag routes so far,
    // which answer with the updated list.
    private static func deleteReturning<Response: Decodable>(_ path: String, as: Response.Type) async throws -> Response {
        var request = URLRequest(url: url(path))
        request.httpMethod = "DELETE"
        return try await send(request)
    }

    // Registration hands back a recovery code along with the account —
    // the one time it is ever shown, since the server keeps only its hash.
    static func register(username: String, password: String) async throws -> (user: AuthUser, recoveryCode: String?) {
        struct Body: Encodable { let username: String; let password: String }
        struct Response: Decodable {
            let id: String
            let username: String
            let recoveryCode: String?
        }
        let response: Response = try await post("api/auth/register", body: Body(username: username, password: password))
        let user = AuthUser(id: response.id, username: response.username)
        return (user, response.recoveryCode)
    }

    // A new code, which replaces whatever the account had. Asks for the
    // password, because it hands out a key to the account.
    static func newRecoveryCode(password: String) async throws -> String {
        struct Body: Encodable { let password: String }
        struct Response: Decodable { let recoveryCode: String }
        let response: Response = try await post("api/auth/recovery-code", body: Body(password: password))
        return response.recoveryCode
    }

    // Setting a password without the old one, for someone who kept their
    // code. Answers with the next code, since this one is now spent.
    static func resetPassword(username: String, recoveryCode: String, newPassword: String) async throws -> String {
        struct Body: Encodable { let username: String; let recoveryCode: String; let newPassword: String }
        struct Response: Decodable { let recoveryCode: String }
        let response: Response = try await post(
            "api/auth/reset-password",
            body: Body(username: username, recoveryCode: recoveryCode, newPassword: newPassword)
        )
        return response.recoveryCode
    }

    static func login(username: String, password: String) async throws -> AuthUser {
        struct Body: Encodable { let username: String; let password: String }
        return try await post("api/auth/login", body: Body(username: username, password: password))
    }

    static func logout() async throws {
        try await post("api/auth/logout")
    }

    static func me() async throws -> (user: AuthUser?, features: ServerFeatures) {
        struct MeResponse: Decodable {
            let user: AuthUser?
            let features: ServerFeatures?
        }
        let response: MeResponse = try await get("api/auth/me")
        return (response.user, response.features ?? ServerFeatures())
    }

    // Ends the account. The password is sent again because the server asks
    // for it again: a session left open on someone else's device is not
    // enough to do this.
    static func deleteAccount(password: String) async throws {
        struct Body: Encodable { let password: String }
        var request = URLRequest(url: url("api/auth/me"))
        request.httpMethod = "DELETE"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(password: password))
        try await send(request)
    }

    static func changePassword(currentPassword: String, newPassword: String) async throws {
        struct Body: Encodable { let currentPassword: String; let newPassword: String }
        try await post("api/auth/password", body: Body(currentPassword: currentPassword, newPassword: newPassword))
    }

    static func setAcceptsInvitations(_ acceptsInvitations: Bool) async throws {
        struct Body: Encodable { let acceptsInvitations: Bool }
        try await patch("api/auth/me", body: Body(acceptsInvitations: acceptsInvitations))
    }

    // Any logged-in user's public info by id, not just the caller's own —
    // backs the profile page/Account tab.
    static func getUser(id: String) async throws -> UserProfile {
        try await get("api/users/\(id)")
    }

    // Who this user refuses invitations from. Usernames rather than ids:
    // that is what both ends of this feature have to hand — the invite
    // sheet knows an opponent's name, and the list shows names back.
    static func blockedUsers() async throws -> [String] {
        try await get("api/blocks")
    }

    static func block(username: String) async throws {
        struct Body: Encodable { let username: String }
        try await post("api/blocks", body: Body(username: username))
    }

    // Reporting a player, optionally blocking them in the same request so
    // the two can't half happen. The server keeps the report; blocking is
    // the part the reporter sees take effect.
    static func report(
        username: String,
        gameId: String?,
        reason: String,
        note: String,
        block: Bool
    ) async throws {
        struct Body: Encodable {
            let username: String
            let gameId: String?
            let reason: String
            let note: String?
            let block: Bool
        }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        try await post(
            "api/reports",
            body: Body(
                username: username,
                gameId: gameId,
                reason: reason,
                note: trimmed.isEmpty ? nil : trimmed,
                block: block
            )
        )
    }

    static func unblock(username: String) async throws {
        // Usernames are [a-z0-9_], so nothing in one needs escaping.
        try await delete("api/blocks/\(username)")
    }

    // Mirrors client/src/services/api.ts's listGames: the server includes
    // one extra row beyond `limit` when there's more to load, which this
    // trims off into a plain `hasMore` so the caller never has to think
    // about the trick.
    struct GameListPage {
        let games: [GameSummary]
        let hasMore: Bool
    }

    // `query` is the game-list search text. It goes through
    // addingPercentEncoding so spaces and anything else the user typed
    // travel as one query-string value rather than splitting the URL; the
    // server ignores anything under three characters.
    static func games(scope: String = "mine", limit: Int, offset: Int, query: String = "") async throws -> GameListPage {
        var path = "api/games?scope=\(scope)&limit=\(limit)&offset=\(offset)"
        if !query.isEmpty, let encoded = query.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) {
            path += "&q=\(encoded)"
        }
        let rows: [GameSummary] = try await get(path)
        if rows.count > limit {
            return GameListPage(games: Array(rows.prefix(limit)), hasMore: true)
        }
        return GameListPage(games: rows, hasMore: false)
    }

    static func getGame(id: String) async throws -> GameState {
        try await get("api/games/\(id)")
    }

    // Backs review mode — the full move-by-move record, fetched once a
    // finished game is loaded.
    static func getGameHistory(id: String) async throws -> GameHistoryResponse {
        try await get("api/games/\(id)/history")
    }

    // Both tag calls answer with the game's whole tag list, so the caller
    // replaces its copy rather than patching it.
    //
    // kind is which button was pressed, Arena or Add, and it only decides a
    // word the vocabulary doesn't hold yet: one it already holds keeps the
    // kind it has there, since a word is one sort of tag everywhere.
    static func addTag(gameId: String, tag: String, kind: TagKind) async throws -> GameTags {
        struct Body: Encodable { let tag: String; let kind: TagKind }
        return try await post("api/games/\(gameId)/tags", body: Body(tag: tag, kind: kind))
    }

    // Moves a word between the picker's two rows, for every game carrying
    // it at once. Refused when some game would then be in two arenas, and
    // the refusal names the one standing in the way.
    static func setTagKind(tag: String, kind: TagKind) async throws {
        struct Body: Encodable { let kind: TagKind }
        let path = "api/tags/\(tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tag)"
        try await patch(path, body: Body(kind: kind))
    }

    // Every tag this user has used before, most-used first.
    static func tagSuggestions() async throws -> [TagSuggestion] {
        struct Response: Decodable { let tags: [TagSuggestion] }
        let response: Response = try await get("api/tags")
        return response.tags
    }

    static func removeTag(gameId: String, tag: String) async throws -> GameTags {
        let encoded = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tag
        return try await deleteReturning("api/games/\(gameId)/tags/\(encoded)", as: GameTags.self)
    }

    static func getSgf(id: String) async throws -> String {
        try await getText("api/games/\(id)/sgf")
    }

    // Mirrors client/src/pages/Home.tsx's createGame call. `color` and
    // `opponentUsername` are only meaningful for "remote" mode; Swift's
    // synthesized Encodable calls encodeIfPresent
    // for Optional properties, so passing nil here omits the key from the
    // JSON entirely rather than sending `null` — matching Home.tsx's
    // conditional object-spread.
    // Sends a finished game played on this device up to the server, where
    // it is replayed and checked before being kept. The result isn't sent:
    // the server counts the game itself, from the moves.
    static func publishGame(_ record: OfflineGameRecord, tags: [String] = []) async throws -> String {
        struct Response: Decodable { let id: String }
        let response: Response = try await post("api/games/import", body: record.publishedBody(tags: tags))
        return response.id
    }

    static func createGame(
        size: Int,
        handicap: Int,
        komi: Double,
        title: String?,
        mode: String,
        timeControl: String,
        color: String?,
        opponentUsername: String?,
        // Applied by the create endpoint itself, so a preset's tags land
        // with the game rather than in a follow-up request per tag.
        tags: [String] = [],
        // Which of those tags is the arena. Named separately because it may
        // be a word the vocabulary has never seen — the new-game form is
        // one of the places an arena gets written for the first time, and
        // the server has no other way to know it is one.
        arena: String? = nil
    ) async throws -> String {
        struct Body: Encodable {
            let size: Int
            let handicap: Int
            let komi: Double
            let title: String?
            let mode: String
            let timeControl: String
            let color: String?
            let opponentUsername: String?
            let tags: [String]
            let arena: String?
        }
        struct CreatedGame: Decodable { let id: String }
        let created: CreatedGame = try await post(
            "api/games",
            body: Body(
                size: size, handicap: handicap, komi: komi, title: title,
                mode: mode, timeControl: timeControl,
                color: color, opponentUsername: opponentUsername,
                tags: tags, arena: arena
            )
        )
        return created.id
    }

    // Backs the new-game form's opponent autocomplete. Mirrors
    // client/src/services/api.ts's searchUsernames — the server returns []
    // for a query under its own minimum length rather than erroring.
    struct UsernameSearchResult: Decodable {
        let username: String
        let isAi: Bool
        // "gnugo" (retired, still listed for the games it played) or "katago"
        // for a computer opponent; nil for a person, and from a server that
        // predates KataGo.
        let engine: String?
    }

    static func searchUsernames(query: String) async throws -> [UsernameSearchResult] {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        return try await get("api/users/search?q=\(encoded)")
    }

    static func makeMove(gameId: String, x: Int, y: Int, color: StoneColor) async throws -> MoveResponse {
        struct Body: Encodable { let x: Int; let y: Int; let color: StoneColor }
        return try await post("api/games/\(gameId)/moves", body: Body(x: x, y: y, color: color))
    }

    // Dry-run of the same check makeMove applies (including superko, which
    // needs the full position history and so can't be replicated purely
    // client-side) — mirrors client/src/services/api.ts's
    // validateMoveRequest, used by the "confirm moves" feature.
    static func validateMove(gameId: String, x: Int, y: Int, color: StoneColor) async throws -> ValidateMoveResponse {
        struct Body: Encodable { let x: Int; let y: Int; let color: StoneColor }
        return try await post("api/games/\(gameId)/moves/validate", body: Body(x: x, y: y, color: color))
    }

    static func pass(gameId: String, color: StoneColor) async throws -> PassResponse {
        struct Body: Encodable { let color: StoneColor }
        return try await post("api/games/\(gameId)/pass", body: Body(color: color))
    }

    static func continueGame(gameId: String, moveNumber: Int) async throws -> String {
        struct Body: Encodable { let moveNumber: Int }
        struct CreatedGame: Decodable { let id: String }
        let created: CreatedGame = try await post("api/games/\(gameId)/continue", body: Body(moveNumber: moveNumber))
        return created.id
    }

    static func resign(gameId: String, color: StoneColor) async throws -> ResignResponse {
        struct Body: Encodable { let color: StoneColor }
        return try await post("api/games/\(gameId)/resign", body: Body(color: color))
    }

    // For when the computer's move seems stuck rather than just slow — most
    // plausibly the machine running KataGo was off when it was asked, since
    // nothing else re-triggers it once the human's own turn-ending action
    // has already happened. Fire-and-forget on the server; the eventual
    // move (if any) arrives the normal way, via the live socket.
    static func recomputeAiMove(gameId: String) async throws {
        try await post("api/games/\(gameId)/recompute-ai-move")
    }

    static func finalizeScoring(gameId: String, deadPoints: [Point], sekiPoints: [Point] = []) async throws -> FinalizeScoringResponse {
        struct Body: Encodable { let deadPoints: [Point]; let sekiPoints: [Point] }
        return try await post("api/games/\(gameId)/finalize-scoring", body: Body(deadPoints: deadPoints, sekiPoints: sekiPoints))
    }

    // Between two players the marks live on the server, so both see and change
    // the same ones — mirrors client/src/services/api.ts's setScoringMarks.
    // A change ("these points are now marked", or "no longer"), not the whole
    // set, so two players marking different groups at once both get theirs.
    static func setScoringMarks(gameId: String, mode: String, points: [Point], marked: Bool) async throws {
        struct Body: Encodable { let mode: String; let points: [Point]; let marked: Bool }
        try await post("api/games/\(gameId)/scoring-marks", body: Body(mode: mode, points: points, marked: marked))
    }

    // Says the score is right, or takes that back; the game ends when both
    // players have.
    static func confirmScoring(gameId: String, confirmed: Bool) async throws -> ConfirmScoringResponse {
        struct Body: Encodable { let confirmed: Bool }
        return try await post("api/games/\(gameId)/scoring-confirm", body: Body(confirmed: confirmed))
    }

    // Mirrors client/src/services/api.ts's reopenScoring — immediate for a
    // local/AI game, request-then-confirm negotiation between two players.
    static func reopenScoring(gameId: String) async throws -> ReopenScoringResponse {
        try await post("api/games/\(gameId)/reopen-scoring")
    }

    // An empty title clears it server-side (sanitizeTitle turns a blank
    // string into null), which is how the sheet's field removes one.
    static func setTitle(gameId: String, title: String) async throws {
        struct Body: Encodable { let title: String }
        try await patch("api/games/\(gameId)", body: Body(title: title))
    }

    // "Starred" server-side, shown as a favourite in the app. Anyone can
    // star any game, including one they're playing in themselves.
    static func setStarred(gameId: String, starred: Bool) async throws {
        if starred {
            try await post("api/games/\(gameId)/star")
        } else {
            try await delete("api/games/\(gameId)/star")
        }
    }

    // The scored games of one arena, oldest first, optionally narrowed to
    // those that also carry some other tag. The narrowing happens
    // server-side, where the games are; without an arena the server has no
    // series to answer with and sends none.
    static func progress(arena: String, filter: String?) async throws -> ProgressSeries {
        func escaped(_ value: String) -> String {
            value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        }
        let narrowing = filter.map { "&filter=\(escaped($0))" } ?? ""
        return try await get("api/progress?arena=\(escaped(arena))\(narrowing)")
    }

    // The shake-to-play configuration, shared across this user's devices.
    static func getQuickGamePreset() async throws -> QuickGamePreset {
        try await (get("api/quick-game-preset") as QuickGamePreset).readingRetiredModes()
    }

    // Answers with the stored preset, which is the request normalized (an
    // out-of-range value falls back rather than failing), so the caller
    // should adopt what comes back instead of what it sent.
    static func setQuickGamePreset(_ preset: QuickGamePreset) async throws -> QuickGamePreset {
        try await (put("api/quick-game-preset", body: preset) as QuickGamePreset).readingRetiredModes()
    }

    static func createGame(from preset: QuickGamePreset) async throws -> String {
        try await createGame(
            size: preset.size,
            handicap: preset.handicap,
            komi: preset.komi,
            title: nil,
            mode: preset.mode,
            timeControl: preset.timeControlName,
            color: preset.mode == "local" ? nil : preset.color,
            opponentUsername: preset.mode == "remote" ? preset.opponentUsername : nil,
            tags: preset.arena.map { [$0] } ?? [],
            arena: preset.arena
        )
    }

    static func deleteGame(gameId: String) async throws {
        try await delete("api/games/\(gameId)")
    }

    // Accepting just clears the pending flag server-side (the game already
    // plays normally either way); rejecting deletes the game outright and
    // notifies the inviter.
    static func respondToInvite(gameId: String, accept: Bool) async throws {
        struct Body: Encodable { let accept: Bool }
        try await post("api/games/\(gameId)/respond-invite", body: Body(accept: accept))
    }

    // Registers this device's APNs token so the server's
    // notifyOpponentOfMove (server/src/server.ts) knows where to push. Only
    // meaningful once the server itself has real APNs credentials
    // configured (server/src/apns.ts's isApnsConfigured) — until then this
    // still succeeds and stores the token, it just won't trigger a real push.
    static func registerDeviceToken(_ token: String) async throws {
        struct Body: Encodable { let token: String }
        try await post("api/device-tokens", body: Body(token: token))
    }
}
