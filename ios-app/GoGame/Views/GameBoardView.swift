import GameController
import SwiftUI

// Which click-a-group action a tap during scoring performs — mirrors
// client/src/pages/Game.tsx's markMode.
enum MarkMode {
    case dead
    case seki
}

struct GameBoardView: View {
    let gameId: String
    @Environment(SessionStore.self) private var session
    @State private var game: GameState?
    @State private var errorMessage: String?
    // Said once, after publishing — the game itself doesn't change, so
    // without this nothing on screen would acknowledge it.
    @State private var noticeMessage: String?
    @State private var isBusy = false
    // The computer's turn in a game it plays on this device. Working while
    // it chooses; slow once that has taken long enough to say why (the
    // first run after an install or an update prepares the networks for the
    // GPU, which takes a while); failed with the reason if it couldn't.
    // The kick is bumped to ask again: after Try again, and on coming back
    // from the background, where the GPU can't be used.
    @State private var isComputerWorking = false
    @State private var computerIsSlow = false
    @State private var computerFailure: String?
    @State private var computerKick = 0
    @State private var markMode: MarkMode = .dead
    // Point keys ("x,y") marked dead/seki during the scoring phase — local
    // until Finalize is tapped, mirroring client/src/pages/Game.tsx's
    // pendingDead/pendingSeki.
    @State private var pendingDeadKeys: Set<String> = []
    @State private var pendingSekiKeys: Set<String> = []
    // Scoring a game kept on this phone starts from a suggestion of dead stones
    // by the main KataGo network: the stones it is unsure of, whether it has
    // been made for this scoring phase, and whether it is being worked out.
    @State private var uncertainKeys: Set<String> = []
    @State private var marksSuggested = false
    @State private var isSuggestingMarks = false
    // What the last suggestion came to, so that a board with nothing to mark
    // and one where it could not be made don't look like the same silence.
    @State private var marksOutcome: MarksOutcome?
    private enum MarksOutcome { case suggested, nothingFound, failed }
    // The outcome is said for a few seconds, in a bar over the screen rather
    // than in the layout, which it would push around.
    @State private var marksOutcomeVisible = false
    @State private var showActionsSheet = false
    @State private var showSettingsSheet = false
    @State private var showResultSheet = false
    @State private var showTagsSheet = false
    // Measured from the tags sheet's own content, so its detent grows with
    // the number of chip rows instead of guessing one height for all of them.
    @State private var tagsSheetHeight: CGFloat = 200
    @State private var showReportSheet = false
    // Set once the invitation has been rejected: the same sheet then offers
    // to report them, with the game already gone.
    @State private var inviteRejected = false
    // From the moment Go back is pressed until the board is gone: the card
    // is hidden at once rather than riding along with the pop.
    @State private var isLeavingInvite = false
    // Set when the first load of a game is taking long enough that a spinner
    // on its own is not enough (see loadingView).
    @State private var showSlowLoadHint = false
    @State private var showDeleteConfirmation = false
    // Resign in the actions sheet only asks for the confirmation, which is
    // presented once that sheet has gone: one sheet at a time.
    @State private var isResignRequested = false
    @State private var showResignConfirmation = false
    // The same hand-over for Continue playing: the new game is made, and
    // opened, once the result sheet has gone.
    @State private var isContinueRequested = false
    // Who plays on, when a game against a person is carried on: them again,
    // or KataGo here on the phone. Held while the question is open, along
    // with the move the new game starts from.
    @State private var sparring: SparringChoice?
    @State private var sparringRank = KataGo.defaultRank
    // Set once the SGF has been fetched and written to a temp file — its
    // presence both drives the share sheet (.sheet(isPresented:), same
    // pattern as errorMessage below) and holds everything the sheet shares.
    @State private var gameShare: GameShare?
    // Set before the delete request is even issued (see deleteGame()): the
    // server broadcasts a game-update event as part of handling that
    // request itself, so the push can reach this view's own live socket
    // before the DELETE response comes back, and this view stays mounted
    // (mid-dismiss, not yet torn down) long enough to act on it. Also
    // checked again in load()'s own error handling, since a load() already
    // in flight when this flips true isn't stopped by the guard on the
    // live-socket callback alone. Mirrors the same fix applied to
    // GameListView's create-game race.
    @State private var isDeleted = false
    @Environment(\.dismiss) private var dismiss
    // Used to jump to a player's profile from the result sheet — reuses the
    // exact same mechanism a real /profile/<id> universal link goes
    // through, since MainTabView already knows how to switch to the
    // Account tab and push a profile for it regardless of what's currently
    // on screen.
    @Environment(DeepLinkRouter.self) private var deepLinkRouter
    // Suppresses shake-to-play while this board is on screen — see
    // QuickGameStore.isBoardOpen.
    @Environment(QuickGameStore.self) private var quickGame
    // Mirrors client/src/pages/Game.tsx's confirmMoves setting (persisted
    // the same way, via a device-local preference) and pendingMove: with it
    // on, a first tap on a valid point just marks it; tapping that same
    // point again is what actually submits the move.
    @AppStorage("go-confirm-moves") private var confirmMovesEnabled = false
    // How long a marked move has to sit before it can be played, in
    // seconds: 0, 15, 30 or 60. The point is patience — a move you have to
    // wait out is a move you get a second look at — so it is deliberately a
    // delay and not a confirmation dialog, which would only add a tap.
    //
    // Only ever in force with confirm-moves on (there is nothing to wait on
    // otherwise) and only on an untimed game: on a clock, time spent
    // waiting is time taken off the player, which turns patience into a
    // penalty. Whether it belongs on timed games, and how, is a later
    // question.
    @AppStorage("go-think-seconds") private var thinkSeconds = 0
    /// When the marked move becomes playable; nil once it is, or when
    /// nothing is waiting. Being nil is what "ready" means, so there is one
    /// thing to read rather than a date and a flag that can disagree.
    @State private var thinkUntil: Date?
    /// The turn the current wait belongs to. One wait per turn: moving the
    /// mark to another point, or taking it off and marking again, goes on
    /// waiting out the same clock rather than starting a new one — a player
    /// comparing candidates is doing the thinking this is for, and should
    /// not be charged for each one.
    @State private var thinkTurn: TurnKey?
    /// Drains from 1 to 0 across the wait, drawn as a ring round the turn
    /// button. Animated once when the wait is armed rather than ticked by a
    /// timer: one linear animation is smoother than any timer worth the
    /// redraws, and it needs nothing running to keep it honest.
    @State private var thinkRingProgress: CGFloat = 0
    // What a shake does here instead of starting a quick game, which is
    // what a shake does everywhere else. Device-local like the setting
    // above: it's about how this phone is held, not about the account.
    // Replaces the older on/off "go-shake-title-tags" — see
    // migrateShakeAction.
    @AppStorage("go-shake-action") private var shakeAction: ShakeAction = .openTitleTags
    // Which side of the turn button the cancel button sits on while a move
    // awaits confirmation: where "previous" is in a finished game, rather
    // than where "next" is.
    @AppStorage("go-cancel-button-left") private var cancelButtonOnLeft = false
    @State private var pendingMove: Point?
    // The board is hidden from VoiceOver, so typing a coordinate is the
    // way in for anyone it doesn't work for. On by default, since someone
    // who needs it can't discover a setting they can't reach the board to
    // miss; anyone who would rather have the space back turns it off.
    // Where this game actually lives — the server, or this device for an
    // offline game. Chosen from the id unless a caller passes one.
    var transportOverride: GameTransport?
    private var transport: GameTransport { transportOverride ?? makeTransport(forGameId: gameId) }

    // Set only while this game is the one being shared with, or played on,
    // a nearby device — which side of the link this is decides how the
    // board hears about changes and who it has to tell.
    private var nearbyHost: NearbyHost? {
        let host = NearbySessions.shared.host
        return host?.gameId == gameId ? host : nil
    }

    private var nearbyGuestClient: PeerClient? {
        (NearbySessions.shared.transport(forGameId: gameId) as? PeerTransport)?.client
    }

    // This board is the guest's side of a nearby game: the game lives on
    // the other device, and this one is a window onto it. The guest plays
    // its own stones, but scoring belongs to the host — marking dead
    // groups from both sides at once would be two people editing one
    // decision, and the protocol has no way to reconcile that.
    private var isNearbyGuest: Bool {
        NearbySessions.shared.transport(forGameId: gameId) != nil
    }

    // Whether a stored game has been played out, by the same test
    // publishableRecord uses to decide a game can be published.
    private func isFinished(_ record: OfflineGameRecord) -> Bool {
        if record.storedResult != nil {
            return true
        }
        return GameFlow.replay(record.gameEvents, configuration: record.configuration).status == .finished
    }

    private func notifyNearbyGuest() {
        nearbyHost?.notifyChanged()
    }

    /// When the side to move would run out, for a clock this phone keeps
    /// and is running: the whole of their remaining budget, byoyomi
    /// included, measured from the moment their turn began. nil when there
    /// is no such clock to watch.
    ///
    /// Steady while the turn lasts, which is what makes it an id worth
    /// keying a wait on: charging moves `turnStartedAt` forward and takes
    /// exactly as much off the clock, so the moment it would run out does
    /// not move.
    private var ownClockDeadline: Int? {
        guard let game, game.status == "in_progress", transport is LocalTransport,
              let startedAt = game.turnStartedAt, let byoyomiSeconds = game.byoyomiSeconds else { return nil }
        let black = game.currentColor == .black
        let state = ClockState(
            remainingMs: (black ? game.blackTimeRemainingMs : game.whiteTimeRemainingMs) ?? 0,
            periodsLeft: (black ? game.blackPeriodsLeft : game.whitePeriodsLeft) ?? 0
        )
        return startedAt + totalBudgetMs(state, byoyomiSeconds: byoyomiSeconds)
    }

    /// Whether this board is the one running a clock of its own: a game
    /// this phone keeps, still being played, with the turn's clock going.
    /// The periodic save below is keyed on it, so it stops as soon as the
    /// clock is parked and starts again when it is not.
    private var ownClockIsRunning: Bool {
        guard let game, game.status == "in_progress", transport is LocalTransport else { return false }
        return game.turnStartedAt != nil
    }

    /// Starts or parks the clock of a game this phone keeps — the only kind
    /// whose clock this app holds, since a server game's runs on the server
    /// and a nearby guest's on the host's phone (the cast settles both: a
    /// guest's board talks to a PeerTransport).
    ///
    /// Quiet about failures: a clock that could not be written is not worth
    /// a message over the board, and the next read charges from wherever it
    /// was left.
    private func setOwnClock(running: Bool) {
        guard let local = transport as? LocalTransport else { return }
        guard running else {
            try? local.parkClock(gameId: gameId)
            return
        }
        try? local.resumeClock(gameId: gameId)
        // The stored clock has just been restarted; the copy this view
        // draws from still says the turn began before the board was left.
        // The footer counts from that, so without reading the clock again
        // it shows the whole time away taken off a clock that was parked
        // for every second of it. On the first appearance there is nothing
        // to correct — the load below this one does it.
        if game != nil {
            Task { await load(surfacingErrors: false) }
        }
    }

    // The game behind this screen when it is one this device holds, has
    // finished, and hasn't been published yet. A game being played from the
    // guest's side isn't this device's to publish — it lives on the host.
    private var publishableRecord: OfflineGameRecord? {
        guard session.currentUser != nil else { return nil }
        guard isOfflineGameId(gameId), NearbySessions.shared.transport(forGameId: gameId) == nil else { return nil }
        guard let record = try? OfflineGameStore.shared.load(gameId), record.publishedGameId == nil else { return nil }
        // A game that ended on time stays here. What is published is the
        // log, and no event in it says a clock ran out — nothing was
        // played — so the server would read it back as a game still going.
        // Carrying it up needs the published body to be able to say so.
        guard record.timedOut == nil else { return nil }
        // Only to a server that keeps the computer as the opponent: an older
        // one would put both seats on the publisher and lose who it was.
        guard record.computer == nil || session.features.importOpponent == true else { return nil }
        let flow = GameFlow.replay(record.gameEvents, configuration: record.configuration)
        let isFinished = record.storedResult != nil || flow.status == .finished
        return isFinished ? record : nil
    }

    private func publish(_ record: OfflineGameRecord) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            // Published, the game is the signed-in person's: a game started
            // with nobody signed in has no name on their seat yet.
            if let name = session.currentUser?.username {
                try? OfflineGameStore.shared.claimSeats(record.id, for: name)
            }
            let publishedId = try await APIClient.publishGame(record, tags: record.tagList)
            // Read back rather than reusing the copy loaded above: claiming
            // the seats saved a newer one, and writing the older copy here
            // would hand the seats straight back.
            var published = (try? OfflineGameStore.shared.load(record.id)) ?? record
            published.publishedGameId = publishedId
            try? OfflineGameStore.shared.save(published)
            // The game measured itself as it was played; the copy on the
            // server is the same game, so it opens with its graph already
            // drawn instead of working the whole thing out again.
            GameReviewStore.shared.keep(record.id, alsoAs: publishedId)
            noticeMessage = String(localized: "This game is now on the server, in your games list.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }
    @AppStorage("go-coordinate-entry") private var coordinateEntryEnabled = true
    // Watching a board isn't touching it, so the screen would otherwise dim
    // mid-game — but that is a battery trade, so it stays a choice.
    @AppStorage("go-keep-screen-awake") private var keepScreenAwake = true
    // A stone placed on a real board is felt as well as seen; a tap on
    // glass isn't, unless the phone says so.
    @AppStorage("go-haptics") private var hapticsEnabled = true
    // Whether KataGo marks the dead stones the moment scoring starts.
    // Turned off, scoring is yours to do, and the Suggest dead stones item
    // is still there when you want a second opinion — which is the point of
    // the setting rather than removing the suggestion: counting a game out
    // is a thing worth learning, and being handed the answer skips it.
    @AppStorage("go-suggest-dead-stones") private var suggestsDeadStones = true
    // Holding the turn button puts a crosshair on the board and steers it
    // with the thumb. A point on a 19x19 board is about a third of a
    // thumb's width, and the board is at the top of the screen; this aims
    // from the bottom, and as precisely as the thumb can be read rather
    // than as precisely as it can be placed.
    @AppStorage("go-aim-with-button") private var aimWithButton = false
    /// Where the crosshair is; nil when nobody is aiming.
    @State private var aim: Point?
    /// How far the thumb has shifted from where the hold began, which is
    /// what the crosshair's direction is read from, and the part of a line
    /// it has crossed but not yet completed.
    @State private var aimOffset: CGSize = .zero
    @State private var aimCarry: CGSize = .zero
    /// The loop that keeps the crosshair moving for as long as the thumb
    /// is held off centre.
    @State private var aimDrift: Task<Void, Never>?
    // A hardware pad, if one is paired, kept for as long as a board is on
    // screen.
    @State private var pad = GamePad()
    /// Which way each axis is currently being pushed (-1, 0, 1), so that
    /// the start of a push can be told from its continuation.
    @State private var aimPushX = 0
    @State private var aimPushY = 0
    /// How long each axis has been pushed the way it is being pushed,
    /// which is what the pause before it starts repeating is measured
    /// against.
    @State private var aimHeldX: Double = 0
    @State private var aimHeldY: Double = 0
    /// What the referee said about the point, once the thumb has lifted:
    /// nil while still choosing, which is what the yellow lines mean.
    @State private var aimAccepted: Bool?
    /// A view has to be focused to be sent key presses, and on iOS this
    /// only amounts to anything while a keyboard is attached.
    @FocusState private var boardFocused: Bool
    @State private var coordinateText = ""
    @State private var coordinateEditing = false
    @FocusState private var coordinateFocused: Bool
    // Why the typed point can't be played (occupied, ko, suicide), as the
    // server sees it — asked for as it is typed, so an illegal point says
    // so before it is submitted rather than erroring after.
    @State private var coordinateError: String?
    // Review mode — always on for a finished game (no toggle, unlike the
    // web client's Review/Live menu item): the full move-by-move record,
    // fetched once when the game is first found to be finished, and the
    // move number currently being displayed. history is fetched exactly
    // once per game (guarded in load()) since a finished game's history
    // never changes.
    @State private var history: GameHistoryResponse?
    @State private var reviewMoveNumber: Int?
    // The move a link asked this game to open at, kept for as long as the
    // person has not stepped anywhere themselves. Reading the router once
    // was not enough: the first load and the live socket's own refetch can
    // both be in flight before either has assigned `game`, so both take the
    // first-load path, and the second one found the target already spent
    // and went to the last move — the move appeared and then jumped away.
    @State private var linkedMove: Int?
    // What the computer has made of this game (KataReview): the lead after
    // every position, and the moves of the person's own it has looked at
    // closely. Read from GameReviewStore when the history arrives and written
    // back as it fills, so a game looked at once stays looked at. Whether the
    // better move is drawn on the board is the person's choice, move by move.
    /// What has been measured about this game, and how far a measurement
    /// of it has got. A reference type held apart from the rest of this
    /// screen's state on purpose — see ReviewState — so that drawing the
    /// curve rebuilds the curve rather than the whole board.
    @State private var reviewState = ReviewState()
    @State private var showsBetterMove = false
    /// Whether the praise for a good move is up. The star in the footer puts
    /// it up and takes it down, exactly as the points-lost disc does with
    /// the better move it suggests.
    @State private var showsPraise = false
    // Bumped on every return from the background to restart the live
    // socket — see the .task(id:) below.
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @State private var socketGeneration = 0
    @State private var wasBackgrounded = false
    // The colour marker before a name in the result sheet: kept under the
    // text's line height, and scaled with it.
    @ScaledMetric(relativeTo: .subheadline) private var nameStoneDiameter: CGFloat = 12

    var body: some View {
        Group {
            if let game {
                boardContent(game)
            } else {
                loadingView
            }
        }
        // The Home tab's bottom tab bar would otherwise stack on top of
        // this screen's own glass footer (turn marker, captures, clock) —
        // hide it here specifically, same as the pre-tab-bar layout.
        .toolbar(.hidden, for: .tabBar)
        .navigationTitle(navigationTitle)
        // Inline, which is about fifty points of height given back to the
        // board and what is under it. A large title would spend them on a
        // row that is blank for every game that has not been given a name,
        // and this is the one screen where the column already runs past the
        // bottom of the phone: with the graph at the end of it, those fifty
        // points are the difference between the move numbers along the
        // x-axis being read and being scrolled to.
        .navigationBarTitleDisplayMode(.inline)
        .task {
            startHostingIfShared()
            // Before the first read, not alongside it. Reading the game is
            // what puts a clock on the screen, so a clock started after
            // that read is a clock the screen does not know is running: it
            // draws the parked time and sits there, until something else
            // reads the game again. .onAppear starts it too, but which of
            // the two goes first is not ours to decide, and when the read
            // won the board froze.
            setOwnClock(running: true)
            await load()
            // While the person thinks about their first move the networks
            // get ready, so a first-time preparation is mostly spent before
            // the computer is asked for anything.
            if isComputerGame, game?.status == "in_progress" {
                try? await ComputerOpponent.shared.prepare()
            }
        }
        // The computer's turn, whenever it comes round: after the person's
        // move or pass, when a game is opened on its turn, and when scoring
        // is reopened. Not a .task(id:), whose task would be cancelled by
        // the very reload the computer's move causes.
        .onChange(of: computerTurnKey, initial: true) { _, _ in
            Task { await playComputerTurn() }
        }
        // The hint belongs to the move it was asked about, so stepping to
        // another puts it away. This was the first line of the per-move
        // assessment that used to live here; the assessment itself is gone,
        // since a review now arrives whole, but the hint still has to go.
        .onChange(of: assessmentKey) { _, _ in
            showsBetterMove = false
            showsPraise = false
        }
        // Any measurement already begun carries on by itself: a game
        // measured as it was played, where the curve is there and the moves
        // under it are not, and equally one cut short — by leaving the app,
        // or by a new build arriving over it. Keyed on "begun" rather than
        // on "finished", which was the old test and left a half-measured
        // game stuck: the curve was too short to count as drawn, so nothing
        // restarted it, and the moves list came back underneath it.
        //
        // A game nobody has measured still asks first. That one is the whole
        // curve as well as the moves, and the asking is the button.
        .task(id: measurementHasBegun) {
            guard measurementHasBegun, !reviewState.isMeasuring, let game else { return }
            await measureGame(game)
        }
        // A move landing in a game kept on this phone saves it, which is
        // when there is a new position to measure.
        .onReceive(NotificationCenter.default.publisher(for: .offlineGameSaved)) { note in
            guard note.object as? String == gameId else { return }
            Task { await measureAsPlayed() }
        }
        // What was measured last time this game was looked at, if anything,
        // and only once the moves are known: the store checks them against
        // what it kept, so a game with a move taken back starts again.
        .onChange(of: historyIsLoaded, initial: true) { _, loaded in
            guard loaded, !reviewState.hasCurve, let game, let history else { return }
            reviewState.set(review: GameReviewStore.shared.review(
                for: game.id, matching: wholeGame(game, history: history).events
            ))
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            if isComputerGame || reviewState.hasCurve { Task { await ComputerOpponent.shared.unload() } }
        }
        // Keyed on socketGeneration so coming back from the background
        // tears the old socket down and starts a fresh one: a connection
        // that died while the app was suspended often doesn't report the
        // failure, it just sits half-open, never receiving and never
        // erroring, which would leave the board silently stale until the
        // user pulled to refresh. listen() refetches on every (re)connect,
        // so the restart also picks up whatever was missed while away.
        .task(id: socketGeneration) {
            // A game held on this device has no server to hear from: either
            // nobody else can change it, or the other device says so itself
            // over the link.
            if let guest = nearbyGuestClient {
                await guest.setOnChanged { Task { await load(surfacingErrors: false) } }
                return
            }
            if let host = nearbyHost {
                host.onGuestActed = { Task { await load(surfacingErrors: false) } }
                return
            }
            if isOfflineGameId(gameId) { return }
            await LiveSocket.listen(path: "/ws/games/\(gameId)") {
                guard !isDeleted else { return }
                await load(surfacingErrors: false)
            }
        }
        // Only a real background trip counts. scenePhase also goes
        // .inactive for things like a Control Centre pull-down or the app
        // switcher, and reconnecting for those would just mean extra
        // refetches for a connection that was never actually interrupted.
        // The server had a newer copy of this game and it has been brought in.
        // The suggestion is made once each time scoring starts, as soon as the
        // board is on screen, and is asked for again by the menu item.
        .task(id: suggestsByItself) {
            if suggestsByItself { await suggestMarks() }
        }
        .overlay(alignment: .top) {
            marksSnackbar
                .allowsHitTesting(false)
                .animation(.smooth, value: isSuggestingMarks)
                .animation(.smooth, value: marksOutcomeVisible)
        }
        .onChange(of: game?.status) { _, status in
            if status != "scoring" {
                marksSuggested = false
                uncertainKeys = []
                marksOutcome = nil
                marksOutcomeVisible = false
                // Marks belong to one scoring phase: the ones left from the
                // last would stop the next from being suggested.
                pendingSekiKeys = []
            }
        }
        // A clock this phone keeps has nobody else to notice it run out: a
        // server game's timeout is declared by the server and pushed down
        // the socket, and this one has to be seen by the board showing it.
        // It sleeps until the moment the budget would be gone rather than
        // watching the seconds go by, and then reads the game again, which
        // is what charges the clock and ends the game.
        // Paying as it goes. The clock is correct across every ordinary
        // way of leaving — the board parks it — but an app that dies
        // without warning never gets to park anything, and the turn would
        // then be charged for all the hours since. Charging on a tick
        // bounds that to the interval, and costs one small write of this
        // game's own file; it changes no reading, so nothing on screen
        // moves because of it.
        .task(id: ownClockIsRunning) {
            guard ownClockIsRunning, let local = transport as? LocalTransport else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                try? local.saveClock(gameId: gameId)
            }
        }
        // Armed where the mark appears, whichever way it got there — a tap,
        // a typed coordinate, or the crosshair's release all end here.
        .onChange(of: pendingMove) { _, marked in
            guard let game else { return }
            if marked == nil {
                // Nothing marked: the ring goes, but the wait does not —
                // taking a mark off and putting it back is the same turn,
                // and it goes on waiting out the same clock.
                return
            }
            armThinkTime(game)
        }
        // Drains the ring across whatever is left of the wait. Set without
        // animation first, or the refill from zero would be animated too
        // and the ring would wind backwards before draining.
        .onChange(of: thinkUntil) { _, until in
            guard let until else {
                thinkRingProgress = 0
                return
            }
            let remaining = until.timeIntervalSinceNow
            guard remaining > 0 else {
                thinkRingProgress = 0
                return
            }
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { thinkRingProgress = 1 }
            withAnimation(.linear(duration: remaining)) { thinkRingProgress = 0 }
        }
        // Sleeping until the wait is over is what ends it: nil is "ready",
        // so there is nothing to poll and nothing to keep in step.
        .task(id: thinkUntil) {
            guard let thinkUntil else { return }
            let remaining = thinkUntil.timeIntervalSinceNow
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
            }
            guard !Task.isCancelled else { return }
            self.thinkUntil = nil
        }
        .task(id: ownClockDeadline) {
            guard let ownClockDeadline else { return }
            // A quarter second past it: a move is still legal at exactly the
            // budget, so waking on the dot would find nothing and sleep
            // again.
            let wait = Double(ownClockDeadline - Int(Date().timeIntervalSince1970 * 1000)) / 1000 + 0.25
            if wait > 0 {
                try? await Task.sleep(for: .seconds(wait))
            }
            guard !Task.isCancelled else { return }
            await load(surfacingErrors: false)
            // On a nearby game this phone is the one holding the clock, and
            // the guest has nothing of its own to notice it with — the same
            // reason it is told about a move.
            notifyNearbyGuest()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                wasBackgrounded = true
                setOwnClock(running: false)
            // A clock this phone keeps runs while its board is being
            // watched, and an app that is no longer in front is not being
            // watched: the phone locked, another app came forward,
            // Control Centre came down, something of the system's asked a
            // question. Putting the game down for a moment is a way to
            // stop the clock, not a way to lose on time.
            case .inactive:
                setOwnClock(running: false)
            case .active:
                // Idempotent, and deliberately not behind wasBackgrounded:
                // the clock parks on the way out of focus, however shallow
                // the trip was, so it has to start again on every way back.
                setOwnClock(running: true)
                if wasBackgrounded {
                    wasBackgrounded = false
                    if isComputerGame { computerKick += 1 }
                    nearbyHost?.resume()
                    NearbySessions.shared.guest?.resume()
                    socketGeneration += 1
                }
            @unknown default:
                break
            }
        }
        .onAppear {
            quickGame.isBoardOpen = true
            // Cleared on the way out, so this only ever applies while a
            // board is on screen.
            UIApplication.shared.isIdleTimerDisabled = keepScreenAwake
            setOwnClock(running: true)
        }
        .onDisappear {
            quickGame.isBoardOpen = false
            UIApplication.shared.isIdleTimerDisabled = false
            setOwnClock(running: false)
            // The networks take 60 to 200 MB; they are not needed while no
            // computer game is open, and come back quickly.
            if isComputerGame { Task { await ComputerOpponent.shared.unload() } }
            // Hosting lives with the board: there is nothing to play on
            // while it isn't open, so the game stops being offered rather
            // than being advertised out of sight.
            nearbyHost?.stop()
            // A guest's game is only reachable from this screen, so leaving
            // it hangs up. The host starts offering the game again, which is
            // how to come back.
            if nearbyGuestClient != nil {
                NearbySessions.shared.guest?.stop()
            }
        }
        // Takes effect on the board already open, not just the next one.
        .onChange(of: keepScreenAwake) { _, keepAwake in
            UIApplication.shared.isIdleTimerDisabled = keepAwake
        }
        // isBoardOpen gates this as well as the quick game: a board that's
        // still pushed on another tab shouldn't answer a shake meant for
        // whatever is actually on screen.
        .onShake {
            guard quickGame.isBoardOpen else { return }
            switch shakeAction {
            case .none: break
            case .cancelMove: cancelPendingMove()
            case .openTitleTags: showTagsSheet = true
            }
        }
        .onAppear(perform: migrateShakeAction)
        .refreshable { await load() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    // Scoring a game on this phone: the network's suggestion of
                    // dead stones, asked for again from a clean board.
                    if canSuggestMarks {
                        Button {
                            if let game, isSharedScoring(game) {
                                Task { await suggestMarks(sharing: true) }
                            } else {
                                pendingDeadKeys = []
                                pendingSekiKeys = []
                                uncertainKeys = []
                                marksOutcome = nil
                                marksOutcomeVisible = false
                                marksSuggested = false
                            }
                        } label: {
                            Label("Suggest dead stones", systemImage: "sparkles")
                        }
                    }
                    // Only meaningful while actually waiting on KataGo —
                    // the escape hatch for a request that died mid-thought.
                    if let game, isAiTurn(game), !isOfflineGameId(gameId) {
                        Button {
                            Task { await recomputeAiMove() }
                        } label: {
                            Label("Recompute KataGo's move", systemImage: "arrow.clockwise")
                        }
                    }
                    // Open to anyone: a spectator can't edit the title or
                    // tags (the sheet shows them read-only, as does the
                    // server) but can still favourite the game from here.
                    Button {
                        showTagsSheet = true
                    } label: {
                        Label("Title & tags", systemImage: "tag")
                    }
                    // Only a finished game held on this device, and only
                    // once: publishing sends it up, it doesn't move it.
                    if let record = publishableRecord {
                        Button {
                            Task { await publish(record) }
                        } label: {
                            Label("Publish to server", systemImage: "arrow.up.circle")
                        }
                    }
                    Button {
                        Task { await exportSgf() }
                    } label: {
                        Label("Share game", systemImage: "square.and.arrow.up")
                    }
                    // Not the guest's to delete: the game lives on the
                    // host, and this side is a window onto it.
                    if !isNearbyGuest {
                        Button(role: .destructive) {
                            showDeleteConfirmation = true
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    Button {
                        showSettingsSheet = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                } label: {
                    // A spinner while the game is being measured, and the
                    // menu shut for the duration.
                    //
                    // Not a choice about what the menu should offer: it
                    // cannot work at all just then. The curve is published
                    // to this view's own state once per position evaluated,
                    // a few times a second, and each of those rebuilds the
                    // whole body — the toolbar with it. An open menu reads
                    // that as being taken away and put back: it flickers,
                    // and a tap lands on an item that is no longer there.
                    // Offering a control that cannot answer is worse than
                    // saying the screen is busy.
                    //
                    // The proper fix is to take the review's state out of
                    // this view, so that drawing the curve stops rebuilding
                    // everything around it. Until then the shake gesture
                    // still opens Title & tags, and a measurement can be
                    // waited out.
                    Image(systemName: "ellipsis")
                        .rotationEffect(.degrees(90))
                }
            }
        }
        .sheet(isPresented: $showDeleteConfirmation) {
            deleteConfirmationSheetContent
                .fittedSheetHeight()
        }
        // The invitation is a card on the board, not a sheet over it. It is
        // tied to the game's own pendingInviteResponse — accepting clears
        // it server-side and the reload that follows removes the card — and
        // the only ways out are its buttons.
        //
        // It was a real sheet once, and a sheet can go missing: asked for
        // while the board was still sliding in it was dropped without a
        // word, and one left open when a push opened another game popped
        // the board from under it. Either way the stack's presenter was
        // left believing it was showing something, so the board sat there
        // with an unanswered invitation, its own action sheet refusing to
        // open. A view in this hierarchy has no presenter to get out of
        // step with, and the dimmed backdrop keeps the board from being
        // played underneath it, which a missing sheet did not.
        .overlay {
            if let game, game.pendingInviteResponse, !isLeavingInvite {
                ZStack(alignment: .bottom) {
                    Color.black.opacity(0.35)
                        .ignoresSafeArea()
                    inviteResponseSheetContent(game)
                        .frame(maxWidth: .infinity)
                        .background { inviteCardBackground }
                }
                .accessibilityAddTraits(.isModal)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: game?.pendingInviteResponse == true && !isLeavingInvite)
        .sheet(isPresented: Binding(get: { gameShare != nil }, set: { if !$0 { gameShare = nil } })) {
            if let gameShare {
                ShareSheet(share: gameShare)
            }
        }
        .sheet(isPresented: $showActionsSheet, onDismiss: {
            if isResignRequested {
                isResignRequested = false
                showResignConfirmation = true
            }
        }) {
            if let game {
                actionsSheetContent(game)
                    .fittedSheetHeight()
            }
        }
        .sheet(isPresented: $showResignConfirmation) {
            resignConfirmationSheetContent
                .fittedSheetHeight()
        }
        .sheet(isPresented: $showSettingsSheet) {
            settingsSheetContent
                .fittedSheetHeight()
        }
        .sheet(isPresented: $showTagsSheet) {
            if let game {
                TitleTagsSheetView(
                    gameId: gameId,
                    title: game.title,
                    tags: game.tagList,
                    arena: game.arena,
                    starred: game.starred ?? false,
                    // A nearby guest's game is on the host, which is the
                    // only place its title can be changed.
                    canEdit: game.myColor != nil && !isNearbyGuest,
                    isOnDevice: isOfflineGameId(gameId),
                    onTitleChange: { title in self.game?.title = title },
                    onTagsChange: { updated in
                        self.game?.tags = updated.tags
                        self.game?.arena = updated.arena
                    },
                    onStarredChange: { starred in self.game?.starred = starred },
                    contentHeight: $tagsSheetHeight
                )
                .presentationDetents([.height(tagsSheetHeight)])
            }
        }
        .sheet(isPresented: $showResultSheet, onDismiss: {
            if isContinueRequested {
                isContinueRequested = false
                if let reviewMoveNumber { continueOrAsk(from: reviewMoveNumber) }
            }
        }) {
            if let game {
                resultSheetContent(game)
                    .fittedSheetHeight()
            }
        }
        .sheet(item: $sparring) { choice in
            sparringSheet(from: choice.moveNumber)
                .fittedSheetHeight()
        }
        .alert(
            "Error",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .alert(
            "Published",
            isPresented: Binding(get: { noticeMessage != nil }, set: { if !$0 { noticeMessage = nil } })
        ) {
            Button("OK") { noticeMessage = nil }
        } message: {
            Text(noticeMessage ?? "")
        }
    }

    // The invitation's card is not a sheet, so it is given what a sheet gets by
    // default: Liquid Glass on iOS 26, a material below. Every sheet in the app
    // takes the system's own background for the same reason — they used to sit
    // on an opaque colour, picked when the buttons on them were filled with a
    // semantic colour the translucent material washed out to grey, and plain
    // glass buttons had nothing to stand out against in dark mode. The buttons
    // are explicit colours now (see DesignSystem.swift), so neither holds.
    @ViewBuilder
    private var inviteCardBackground: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28)
        if #available(iOS 26.0, *) {
            Color.clear
                .glassEffect(.regular, in: shape)
                .ignoresSafeArea(edges: .bottom)
        } else {
            shape
                .fill(.regularMaterial)
                .ignoresSafeArea(edges: .bottom)
        }
    }

    private var navigationTitle: String {
        game?.title?.isEmpty == false ? game!.title! : ""
    }

    // Nothing to show yet. A spinner alone gives no way out of a load that is
    // stuck, so after a few seconds it says so and offers another go.
    private var loadingView: some View {
        VStack(spacing: 16) {
            ProgressView()
            if showSlowLoadHint {
                Text("Still loading…")
                    .foregroundStyle(.secondary)
                Button("Try again") {
                    Task { await load() }
                }
                .buttonStyle(.igo5Secondary)
                .fixedSize()
            }
        }
        .padding()
        .task {
            try? await Task.sleep(for: .seconds(8))
            if game == nil { showSlowLoadHint = true }
        }
    }

    private func boardContent(_ game: GameState) -> some View {
        ScrollView {
            VStack(spacing: 12) {
                // While the other seat is empty there is nobody to play
                // against, and the board would otherwise look like an
                // ordinary game waiting on a move that can't come.
                if let nearbyStatus {
                    Text(nearbyStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                // Above the board, for the same reason as the line above
                // it: a game that cannot proceed should say so before you
                // study the position wondering whose move it is.
                aiStalledNotice(game)
                computerFailureNotice
                BoardGridView(
                    board: displayedBoard(game),
                    size: game.size,
                    lastMove: highlightedPoint(game),
                    isInteractive: isInteractive(game),
                    allowTapOnOccupied: game.status == "scoring",
                    // Dimmed in both mark modes, not just while marking
                    // dead: a stone counted as a prisoner is already off
                    // the board for scoring, and leaving it solid in seki
                    // mode hides the territory markers underneath it.
                    deadPoints: deadKeysInForce(game),
                    blackTerritoryPoints: territoryKeys(livePreview(game)?.blackTerritoryPoints ?? []),
                    whiteTerritoryPoints: territoryKeys(livePreview(game)?.whiteTerritoryPoints ?? []),
                    sekiHighlightPoints: sekiSpotlight(game),
                    uncertainPoints: uncertainKeys,
                    // In review, the better move the person asked to see, as
                    // the stone it would have been.
                    pendingMove: game.status == "in_progress" ? pendingMove : betterMoveShown,
                    pendingMoveColor: game.status == "in_progress" ? game.currentColor : (reviewEntry?.color ?? game.currentColor),
                    highlightColumn: aim?.x ?? (coordinateEntryEnabled && isInteractive(game)
                        ? partialColumn(coordinateText, size: game.size)
                        : nil),
                    // Only once the row is there too, and only until the
                    // move is played — playCoordinate clears the field,
                    // which takes both lines with it.
                    highlightRow: aim?.y ?? (coordinateEntryEnabled && isInteractive(game)
                        ? parseCoordinate(coordinateText, size: game.size)?.y
                        : nil),
                    highlightColor: aimColour,
                    onTap: { x, y in
                        // On the tap itself, not on the move landing: the
                        // feedback is for the touch, and a move played over
                        // the network would answer far too late to feel
                        // like the same event.
                        if hapticsEnabled {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        }
                        if game.status == "scoring" {
                            toggleMarkedGroup(x: x, y: y, in: game)
                        } else {
                            Task { await handlePointTap(x: x, y: y, in: game) }
                        }
                    }
                )
                // Tapping the board puts the keyboard away, the way
                // tapping outside a field does elsewhere. On the board
                // alone, not the whole column: the field is in that column
                // too, and a tap on the field would have dismissed the
                // keyboard it had just asked for. simultaneous so the
                // board's own stone buttons still take the same tap.
                .simultaneousGesture(TapGesture().onEnded { coordinateFocused = false })
                // A grid of up to 361 buttons, none of which VoiceOver can
                // describe usefully one swipe at a time — it reads the
                // board as hundreds of anonymous stops between the status
                // line and everything below it. coordinateEntry below is
                // the way in for VoiceOver instead.
                .accessibilityHidden(true)

                if isReviewing(game) {
                    if let entry = reviewEntry {
                        Text("\(entry.moveNumber). \(describeEntry(entry, size: game.size))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal)
                    }
                } else if let lastEvent = game.lastEvent {
                    // Independent of the board itself: a pass leaves no
                    // visible change at all, so without this there's no way
                    // to tell "opponent passed" from "still waiting."
                    Text(describeEntry(lastEvent, size: game.size))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                computerWarmUpNotice

                if coordinateEntryEnabled, isInteractive(game) {
                    coordinateEntry(game)
                }

                if isReviewing(game), let history {
                    // The graph says what the list says, in less room: both
                    // are the game in order, and the curve adds how it was
                    // going. So the list stands down as soon as the curve
                    // starts being drawn, and stepping is the footer's
                    // chevrons and a tap on the curve. Until then it is the
                    // only way through the game, so it stays.
                    //
                    // From the start of the measurement rather than the end
                    // of it: the line drawing itself is the thing to watch,
                    // and the two of them one above the other say the same
                    // thing twice while it goes.
                    //
                    // Extra breathing room beyond the VStack's own 12pt
                    // spacing, so the move list doesn't crowd right up
                    // against the description line above it.
                    if !measurementHasBegun, !reviewState.isMeasuring {
                        ScrollViewReader { proxy in
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    ForEach(history.moves, id: \.moveNumber) { entry in
                                        moveChainMarker(entry, size: game.size)
                                            .id(entry.moveNumber)
                                    }
                                }
                                .padding(.horizontal)
                                .padding(.vertical, 8)
                            }
                            .padding(.top, 8)
                            .onChange(of: reviewMoveNumber) { _, newValue in
                                guard let newValue else { return }
                                withAnimation { proxy.scrollTo(newValue, anchor: .center) }
                            }
                            .task {
                                if let reviewMoveNumber {
                                    proxy.scrollTo(reviewMoveNumber, anchor: .center)
                                }
                            }
                        }
                    }
                    // The graph first, the verdict under it. Whatever you
                    // step through is what has to hold still, and that is
                    // the graph now the list has gone: the verdict is a
                    // row that is empty on an ordinary move, a line on a
                    // good one and two lines on a mistake, so above the
                    // graph it moved the graph on every step.
                    gameGraphRow(game)
                }
                gameLinksRow(game)

                // Order is board → mark mode → estimate: the picker and
                // estimate text used to sit above the board (the estimate
                // appended to an explainer sentence), which made the board
                // jump vertically whenever the estimate text's length
                // changed. Moving both below the board means only content
                // beneath it reflows.
                if game.status == "scoring" {
                    // The guest watches scoring rather than taking part in
                    // it, so it gets no mode to mark in.
                    if !isNearbyGuest {
                        Picker("Marking mode", selection: $markMode) {
                            Text("Dead").tag(MarkMode.dead)
                            Text("Seki").tag(MarkMode.seki)
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal)
                    }

                    if let estimate = estimateText(game) {
                        Text(estimate)
                            .font(.subheadline)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                    // Said once either player has agreed, so nobody is left
                    // wondering whether the other has seen the score.
                    if iHaveConfirmedScore(game) {
                        Text("Waiting for the other player to confirm the score.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    } else if opponentHasConfirmedScore(game) {
                        Text("The other player agrees with the score. Confirm it if you do too.")
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                }
            }
            // No blank of our own at either end. Measured on an iPhone 14:
            // the column runs about 36pt past the bottom of the viewport,
            // which is why the move numbers along the graph's x-axis sat
            // under the footer and had to be scrolled to. The system's own
            // 47pt of status bar and 54pt of navigation bar are not ours to
            // take, so the 16pt under the bar and the 16pt above the footer
            // are, and the board now starts directly under the two glass
            // buttons — which is the same full-bleed the sides already have.
        }
        // ...and so does dragging the board, the other way a keyboard goes
        // away by itself on iOS.
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneButton()
        .safeAreaInset(edge: .bottom) {
            // Nothing at all while a coordinate is being typed: the
            // keyboard would cover this row anyway, and giving its height
            // back to the board is the point — captures and clocks are
            // still a dismissal away.
            if coordinateEditing {
                EmptyView()
            } else {
            // The glass layer lives in .background, not wrapped directly
            // around footerRow, specifically so .ignoresSafeArea can let it
            // bleed down past the row's own layout and cover the home
            // indicator strip too — footerRow itself stays laid out exactly
            // as before, safely clear of that strip, and only the backing
            // glass extends into it. No conflict with the home indicator:
            // the system draws that on top of app content regardless of
            // what's underneath, on every app, glass or not.
            footerRow(game)
                // One rigid body. Without this each piece of the row
                // interpolates its own frame through the move below, which
                // reads as the texts lagging behind the panel and fading
                // rather than as the panel carrying them — the one thing
                // the move is supposed to look like.
                .geometryGroup()
                // 14pt rather than 10pt so the short-result button's 4pt
                // overflow past its pinned 44pt row (see footerRow) still
                // leaves a visible gap above/below it, instead of nearly
                // touching the glass edge.
                .padding(.vertical, 14)
                // While the game is on, the only thing between the move
                // description and the footer is blank — the board ends
                // halfway up the screen and nothing follows it. So the row
                // stands higher than the bottom edge alone would put it:
                // over half an hour of play the turn marker and the clocks
                // are what the thumb keeps returning to, and down by the
                // home indicator it has to fold back to reach them. The
                // graph that arrives when the game ends wants that height
                // back, so the lift is given up then rather than pushing
                // the x-axis under the footer again.
                .padding(.bottom, footerLift(game))
                .background {
                    if #available(iOS 26.0, *) {
                        Rectangle()
                            .fill(.clear)
                            // Nudged away from the turn marker's own colour
                            // in both appearances: the marker is a plain
                            // black or white circle with nothing drawn on
                            // top of it (a rim would break its press
                            // animation — see turnMarker), so all of its
                            // contrast has to come from the surface behind
                            // it. Darker than white in light mode, lighter
                            // than black in dark mode.
                            .glassEffect(
                                .regular.tint(
                                    colorScheme == .light
                                        ? Color.black.opacity(0.08)
                                        : Color.white.opacity(0.08)
                                ),
                                in: Rectangle()
                            )
                            .ignoresSafeArea(edges: .bottom)
                    } else {
                        Rectangle()
                            .fill(.bar)
                            .ignoresSafeArea(edges: .bottom)
                    }
                }
                // The game can end under the finger — a resignation, a
                // second pass — so the panel slides rather than jumps, the
                // way a sheet slides off the bottom of the screen. A spring
                // without bounce: it is a panel settling, not a thing
                // thrown.
                //
                // Below the background on purpose, which is the whole of
                // why the row used to come away from its own glass on the
                // way down. .animation(_:value:) covers what it wraps —
                // everything applied before it — and nothing applied after.
                // Above the background it animated the row and its padding
                // while the glass behind them, applied later, resized with
                // no animation at all: the panel's edge arrived first and
                // the contents sprang after it. Here it wraps both.
                .animation(.smooth(duration: 0.4), value: footerLift(game))
            }
        }
        // Arrow keys aim, for whoever has a keyboard attached. Both the
        // press and the system's own repeat of it, so holding a key moves
        // the crosshair the way holding it moves a caret; nothing of ours
        // repeats here, since the keyboard already does.
        .focusable()
        .focused($boardFocused)
        .onAppear { reclaimBoardFocus() }
        // A paired pad steers the same crosshair: its direction is a
        // thumb's, its lower button is Return and its right one Escape.
        // Only while a board is on screen — elsewhere the pad has nothing
        // to drive, and whoever is holding one can put the app down
        // without it reaching in.
        .onAppear {
            pad.onDirection = padSteer
            pad.onCommit = padCommit
            pad.onCancel = padCancel
            pad.listen()
        }
        .onDisappear { pad.stop() }
        // Three ways focus goes and comes back: whatever took it (playing a
        // move is enough), a sheet closing, and the coordinate field giving
        // up. Each asks the same question — should the board have it now?
        .onChange(of: boardFocused) { _, focused in
            if !focused { reclaimBoardFocus() }
        }
        .onChange(of: covered) { _, _ in reclaimBoardFocus() }
        .onChange(of: coordinateFocused) { _, _ in reclaimBoardFocus() }
        // A keyboard plugged in or paired mid-game takes the board's focus
        // then and there; unplugged, the board gives it up, so that the
        // shake gesture can have the first responder back.
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in
            reclaimBoardFocus()
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidDisconnect)) { _ in
            boardFocused = false
        }
        .onKeyPress(
            keys: [.upArrow, .downArrow, .leftArrow, .rightArrow],
            phases: [.down, .repeat]
        ) { press in
            aimByKey(press.key, in: game)
        }
        // On the press only: a held Return would ask the referee the same
        // question several times over, and a held Escape has nothing left
        // to put away.
        .onKeyPress(keys: [.return, .space, .escape]) { press in
            aimByKey(press.key, in: game)
        }
    }

    // Whatever is up in front of the board and has the keyboard with it.
    private var covered: Bool {
        showActionsSheet || showSettingsSheet || showTagsSheet || showResultSheet
            || showResignConfirmation || showDeleteConfirmation || showReportSheet
            || gameShare != nil || errorMessage != nil || noticeMessage != nil
    }

    /// Focus is the keyboard's only way in: `onKeyPress` reaches the focused
    /// view and nothing else. SwiftUI gives focus away more readily than it
    /// hands it back — playing a move was enough to lose it, and the arrow
    /// keys were then dead until the app was restarted — so the board takes
    /// it back as soon as nothing else wants it. The hop to the next turn of
    /// the runloop is so that whatever took it has already said so, and the
    /// board does not pull the keyboard out from under the coordinate field
    /// or a sheet.
    ///
    /// Only while a hardware keyboard is actually attached, because focus
    /// and the shake gesture are the same thing underneath: UIKit's first
    /// responder, which exactly one view holds. A focused board is first
    /// responder, motion events go to the first responder, and
    /// `ShakeViewController` sits in a sibling subtree rather than above
    /// the board — so the shake had nowhere to land and Title & tags and
    /// Cancel move stopped answering. The two can't share it, so whichever
    /// the person actually has takes it: a keyboard if one is plugged in,
    /// the shake otherwise.
    private func reclaimBoardFocus() {
        guard GCKeyboard.coalesced != nil else { return }
        Task { @MainActor in
            guard !boardFocused, !coordinateFocused, !covered else { return }
            boardFocused = true
        }
    }

    /// The waits offered, shortest first. 60 was dropped — a minute to
    /// reconsider one stone is longer than anyone sits there — and 5 and 10
    /// added at the other end, where a wait is a moment to notice the stone
    /// has landed somewhere you did not mean rather than a pause for
    /// thought.
    private static let thinkOptions = [5, 10, 15, 30]

    /// The wait in force: the stored number folded onto the options above,
    /// so a phone that still remembers the retired 60 waits 30 rather than
    /// showing an empty menu and waiting a minute.
    private var thinkWait: Int {
        Self.thinkOptions.last { $0 <= thinkSeconds } ?? 0
    }

    private var thinkSecondsChoice: Binding<Int> {
        Binding(
            get: { confirmMovesEnabled ? thinkWait : 0 },
            set: { chosen in
                thinkSeconds = chosen
                // A wait is a wait on confirming, so asking for one asks for
                // that too rather than quietly doing nothing.
                if chosen > 0 { confirmMovesEnabled = true }
            }
        )
    }

    private var shakeActionChoice: Binding<ShakeAction> {
        Binding(
            get: { shakeAction == .cancelMove && !confirmMovesEnabled ? .none : shakeAction },
            set: { shakeAction = $0 }
        )
    }

    private var settingsSheetContent: some View {
        VStack(spacing: 16) {
            Text("Settings")
                .font(.headline)
            Toggle("Confirm moves before playing them", isOn: $confirmMovesEnabled)
                .onChange(of: confirmMovesEnabled) { _, _ in pendingMove = nil }
            if confirmMovesEnabled {
                Toggle("Cancel button on the left", isOn: $cancelButtonOnLeft)
            }
            // Label and menu on one line, like Shake action below. Choosing
            // a wait turns confirming on, because a wait with nothing to
            // confirm is nothing at all; turning confirming off shows Off
            // here, and the choice is kept for when it comes back.
            HStack {
                Text("Time to think")
                Spacer()
                Picker("Time to think", selection: thinkSecondsChoice) {
                    Text("Off").tag(0)
                    ForEach(Self.thinkOptions, id: \.self) { seconds in
                        Text(verbatim: String(format: String(localized: "%@ s"), String(seconds))).tag(seconds)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
            // Label and menu on one line, like the toggles around it. Cancel
            // move is only offered while there are moves to confirm; if the
            // setting is turned off with it chosen, the menu shows Do nothing
            // (the choice itself is kept for when it is turned back on).
            HStack {
                Text("Shake action")
                Spacer()
                Picker("Shake action", selection: shakeActionChoice) {
                    Text("Do nothing").tag(ShakeAction.none)
                    if confirmMovesEnabled {
                        Text("Cancel move").tag(ShakeAction.cancelMove)
                    }
                    Text("Open Title & tags").tag(ShakeAction.openTitleTags)
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
            // For anyone the board doesn't work for — VoiceOver skips it
            // entirely — or who would rather type the coordinate than tap.
            Toggle("Enter moves as coordinates", isOn: $coordinateEntryEnabled)
            Toggle("Hold the turn button to aim", isOn: $aimWithButton)
            Toggle("Keep the screen awake", isOn: $keepScreenAwake)
            Toggle("Haptic feedback", isOn: $hapticsEnabled)
            if ComputerOpponent.isAvailable {
                Toggle("Mark dead stones for me", isOn: $suggestsDeadStones)
            }
        }
        // Full height whatever the sheet is offered: measured while still
        // small, the long toggle labels would be squeezed to one line and the
        // sheet would settle on that.
        .fixedSize(horizontal: false, vertical: true)
        .padding()
    }

    // Mirrors GameRowView's own compact "13x13 · handicap 2 · komi 0.5 ·
    // 10 min" metadata line rather than a tall LabeledContent list — same
    // settings, far less vertical space.
    private func inviteMetaParts(_ game: GameState) -> [String] {
        var parts = ["\(game.size)x\(game.size)"]
        if game.handicap > 0 {
            parts.append(String(localized: "handicap %lld", defaultValue: "handicap \(game.handicap)"))
        }
        parts.append(
            game.komi == 0
                ? String(localized: "no komi")
                : String(localized: "komi %@", defaultValue: "komi \(formatScore(game.komi))")
        )
        parts.append(timeControlLabel(game))
        let myColor = reviewColorLabel(game.myColor == .black ? .black : .white)
        parts.append(String(localized: "you play %@", defaultValue: "you play \(myColor)"))
        return parts
    }

    // Same labels GameRowView gives a game-list row; a null timeControl is
    // how the server stores "unlimited".
    private func timeControlLabel(_ game: GameState) -> String {
        switch game.timeControl {
        case .standard: return String(localized: "10 min")
        case .correspondence: return String(localized: "24h per move")
        case nil: return String(localized: "Unlimited")
        }
    }

    private func inviteResponseSheetContent(_ game: GameState) -> some View {
        let opponentUsername = game.myColor == .black ? game.whiteUsername : game.blackUsername
        let opponentName = opponentUsername ?? "Someone"
        // Two whole sentences, so each can be translated with its words in
        // the right order; interpolating the title into one would make a
        // key no catalogue entry matches.
        let invitation: String = {
            if let title = game.title, !title.isEmpty {
                return String(
                    localized: "%@ invited you to a game — %@.",
                    defaultValue: "\(opponentName) invited you to a game — \(title)."
                )
            }
            return String(localized: "%@ invited you to a game.", defaultValue: "\(opponentName) invited you to a game.")
        }()
        if inviteRejected {
            return AnyView(inviteRejectedSheetContent(opponentUsername))
        }
        return AnyView(VStack(spacing: 12) {
            Text("Game Invitation")
                .font(.headline)
            Text(invitation)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(inviteMetaParts(game).joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                Task { await respondToInvite(accept: true) }
            } label: {
                Text("Accept")
            }
            .buttonStyle(.igo5Primary)
            .disabled(isBusy)
            // Only moves to the next step. The game isn't deleted until that
            // step is finished — see inviteRejectedSheetContent.
            Button {
                inviteRejected = true
            } label: {
                Text("Reject")
            }
            .buttonStyle(.igo5Secondary)
            .disabled(isBusy)
        }
        .igo5Sheet())
    }

    // The second step, after Reject, and where the rejection actually
    // happens: only Go back sends it. Until then the game still exists,
    // which is what lets a report carry its id — the invitation is where an
    // offensive name or title is seen, and a report made after the game was
    // deleted could not say which game. Reporting does not end the step.
    // Not dismissible by swipe, like the first step, so leaving is always a
    // button.
    private func inviteRejectedSheetContent(_ opponentUsername: String?) -> some View {
        VStack(spacing: 12) {
            Text("Invitation rejected")
                .font(.headline)
            Button {
                Task { await respondToInvite(accept: false) }
            } label: {
                Text("Go back")
            }
            .buttonStyle(.igo5Primary)
            .disabled(isBusy)
            if let opponentUsername {
                Button {
                    showReportSheet = true
                } label: {
                    Text("Report")
                }
                .buttonStyle(.igo5Secondary)
                .disabled(isBusy)
                .sheet(isPresented: $showReportSheet) {
                    ReportSheet(username: opponentUsername, gameId: gameId)
                }
            }
        }
        .igo5Sheet()
    }

    private var deleteConfirmationSheetContent: some View {
        VStack(spacing: 16) {
            VStack(spacing: 8) {
                Text("Delete this game and all its moves?")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text("This cannot be undone.")
                    .font(.subheadline)
                    .igo5Explainer()
            }
            Button(role: .destructive) {
                showDeleteConfirmation = false
                Task { await deleteGame() }
            } label: {
                Text("Delete")
            }
            .buttonStyle(.igo5Ghost)
            .disabled(isBusy)
            Button {
                showDeleteConfirmation = false
            } label: {
                Text("Cancel")
            }
            .buttonStyle(.igo5Primary)
        }
        .igo5Sheet()
    }

    private var resignConfirmationSheetContent: some View {
        VStack(spacing: 16) {
            VStack(spacing: 8) {
                Text("Resign this game?")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text("This cannot be undone.")
                    .font(.subheadline)
                    .igo5Explainer()
            }
            Button(role: .destructive) {
                showResignConfirmation = false
                Task { await resign() }
            } label: {
                Text("Resign")
            }
            .buttonStyle(.igo5Ghost)
            .disabled(isBusy)
            Button {
                showResignConfirmation = false
            } label: {
                Text("Cancel")
            }
            .buttonStyle(.igo5Primary)
        }
        .igo5Sheet()
    }

    // Pass/Resign, opened by tapping the turn marker. Gated on "is a
    // participant" (myColor != nil), not "is it my turn" — Resign has
    // always been available off-turn too, only Pass is turn-gated, so
    // gating the sheet's opening by turn-ownership would wrongly block an
    // off-turn resignation. Mirrors today's actionRow's enablement exactly,
    // just relocated.
    @ViewBuilder
    private func actionsSheetContent(_ game: GameState) -> some View {
        VStack(spacing: 16) {
            // Two lines: what kind of game this is, quietly, and whose move
            // it is, which is what anyone opening this sheet came for. They
            // are separate facts, and read as two lines rather than one
            // stacked label.
            VStack(spacing: 12) {
                Text(gameKindLabel(game))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(turnLabel(game))
                    .font(.headline)
            }
            Button {
                showActionsSheet = false
                Task { await pass() }
            } label: {
                Text("Pass")
            }
            .buttonStyle(.igo5Primary)
            .disabled(!canAct(game) || isBusy)
            Button(role: .destructive) {
                isResignRequested = true
                showActionsSheet = false
            } label: {
                Text("Resign")
            }
            .buttonStyle(.igo5Ghost)
            .disabled(game.myColor == nil || isBusy)
        }
        .igo5Sheet()
    }

    // Which kind of game this is. The board looks the same whoever is on
    // the other side of it — or whether there is anyone — and that is worth
    // one quiet line.
    private func gameKindLabel(_ game: GameState) -> String {
        if NearbySessions.shared.transport(forGameId: gameId) != nil || nearbyHost != nil {
            return String(localized: "Nearby game")
        }
        if isOfflineGameId(gameId) {
            return game.isAiOpponent ? String(localized: "Game vs computer") : String(localized: "Offline game")
        }
        if game.isAiOpponent {
            return String(localized: "Game vs computer")
        }
        if game.myColor == .both {
            return String(localized: "Local game")
        }
        return String(localized: "Remote game")
    }

    // Whose move it is, put the way the person reading it would put it:
    // their own turn is "your move", and the other side is named when there
    // is a name for it — "KataGo's move" says more than "White to move".
    private func turnLabel(_ game: GameState) -> String {
        let colour = game.currentColor
        // One person holding both colours, or nobody's game to play: the
        // colour is the only thing that tells the sides apart.
        guard let myColor = game.myColor, myColor != .both else {
            return colour == .black ? String(localized: "Black to move") : String(localized: "White to move")
        }
        if (myColor == .black && colour == .black) || (myColor == .white && colour == .white) {
            return String(localized: "Your move")
        }
        let name = colour == .black ? game.blackUsername : game.whiteUsername
        if let name, !name.isEmpty {
            return String(format: String(localized: "%@'s move"), name)
        }
        return String(localized: "Opponent's move")
    }

    // Mirrors the web client's footer: captures (+ clock, if timed) for
    // each side flanking a center turn-marker stone — colored per whose
    // turn it is, or standing in for the short result once the game isn't
    // still being played.
    //
    // Split into two rows rather than one variable-height column per side:
    // the turn marker is centered only against the captures row (fixed
    // height), with clocks/byoyomi segments — whose height varies once
    // byoyomi kicks in — entirely below and decoupled from that alignment.
    // Otherwise the marker would re-center itself vertically against
    // whatever the tallest side happens to be at the moment, overlapping
    // the clock/segments. Same reasoning for centering horizontally in its
    // own layer rather than between two Spacers: unequal side widths (e.g.
    // one side growing byoyomi segments) would shift how much space each
    // Spacer gets, drifting the "centered" item off true center.
    /// How far the footer row stands above where its own padding would
    /// leave it, while the game is still being played. 60pt puts the turn
    /// marker about 158pt above the bottom edge, well inside the arc a
    /// thumb covers without folding; the blank it leaves below the clocks
    /// is blank that was above the footer a moment ago, and a game in
    /// progress still has about 105pt of it between the move description
    /// and the footer's top edge.
    private static let inProgressFooterLift: CGFloat = 60

    /// And how far it stands below, once the game is no longer being
    /// played. The other direction, because the screen's problem is the
    /// other way round then: the graph has arrived and the x-axis under it
    /// was 16pt short of clearing the footer. Those 16pt come out of the
    /// blank below the footer's last line, so the row ends up 16pt nearer
    /// the bottom edge than its own padding would put it — the result
    /// button's 4pt overflow then reaches 6pt into the home-indicator
    /// strip, which the glass covers anyway and which still leaves it clear
    /// of the indicator. The thumb pays nothing for it: by then the game is
    /// read, not played.
    private static let settledFooterTrim: CGFloat = 16

    /// Two heights and no more: one for a game being played, one for a game
    /// that isn't. Scoring is the second of those — it is read as much as
    /// it is acted on, and a third height would be a third thing for the
    /// panel to slide between for no gain.
    private func footerLift(_ game: GameState) -> CGFloat {
        game.status == "in_progress" ? Self.inProgressFooterLift : -Self.settledFooterTrim
    }

    private func footerRow(_ game: GameState) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let nowMs = context.date.timeIntervalSince1970 * 1000
            let isTicking = game.status == "in_progress"
            VStack(spacing: 4) {
                ZStack {
                    HStack {
                        footerCaptures(.black, game: game)
                        Spacer()
                        footerCaptures(.white, game: game)
                    }
                    turnMarker(game)
                }
                // Pinned to the turn marker's own 44pt height regardless of
                // which control is centered here — the short-result button
                // is deliberately a bit taller (52pt) than that, and without
                // this the row (and so the whole footer) would grow to fit
                // it. Letting the ZStack clip to this fixed height instead
                // means the button's extra few points just overlay the
                // existing vertical padding around the row, which already
                // has room to spare.
                .frame(height: 44)
                // Always rendered, even for an untimed game — hidden with
                // .opacity rather than omitted, so this row's height (and so
                // the footer's overall height) doesn't change based on
                // whether the game happens to have a clock. The untimed
                // branch renders inert placeholder text rather than a real
                // footerClock: computeLiveClock divides elapsed time by
                // byoyomiSeconds, which is 0 for an untimed game, and if
                // isTicking is also true that's a divide-by-zero producing
                // an infinite Double — Int(that) is a fatal crash, not just
                // a bad number. The placeholder matches ClockView's plain
                // (non-byoyomi) font/layout closely enough that this row's
                // height is the same either way.
                HStack(alignment: .top) {
                    if game.mainTimeSeconds != nil {
                        footerClock(.black, game: game, isTicking: isTicking, nowMs: nowMs)
                        Spacer()
                        footerClock(.white, game: game, isTicking: isTicking, nowMs: nowMs)
                    } else {
                        Text("00:00").font(.subheadline.monospacedDigit())
                        Spacer()
                        Text("00:00").font(.subheadline.monospacedDigit())
                    }
                }
                .opacity(game.mainTimeSeconds != nil ? 1 : 0)
                .allowsHitTesting(game.mainTimeSeconds != nil)
                // Who won, under the button that says by how much. Below
                // the clocks rather than straight under the button: that
                // row is always there, visible or not, so the line sits in
                // the same place in a timed game and an untimed one. It
                // stays up for the whole review — it is about the game, not
                // about the move you have stepped to, and a line that came
                // and went as you stepped would resize the board under your
                // thumb.
                if let winner = winnerLine(game) {
                    Text(winner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if game.status == "scoring", game.myColor != .both {
                    // The line's height held before there is a line. The
                    // panel's bottom edge is pinned, so content arriving at
                    // the foot of this stack grows it upwards: without this
                    // the whole footer stepped up by a caption's height the
                    // moment the result landed, and unanimated, since the
                    // two heights it slides between hadn't changed.
                    //
                    // Scoring only. During play the footer is lifted clear
                    // of the bottom edge anyway, and reserving it there
                    // would spend a line of the lift on blank. The same
                    // guard winnerLine uses for whose game it is, so a game
                    // played from both seats — which never gets the line —
                    // doesn't reserve a space that then has to collapse.
                    Text(verbatim: " ")
                        .font(.caption)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // A small stone-colored circle for the footer (capture indicators, the
    // turn marker) — always bordered with the adaptive .primary color
    // (black in light mode, white in dark mode) rather than a fixed dark
    // stroke, since a plain black circle is otherwise nearly invisible
    // against the footer's dark-mode background. Board stones don't need
    // this (BoardGridView's stoneShape): the wood background behind them
    // doesn't change with the system theme.
    @ViewBuilder
    private func footerStone(_ color: StoneColor, size: CGFloat) -> some View {
        Circle()
            .fill(color == .black ? Color.black : Color.white)
            .overlay(Circle().stroke(Color.primary.opacity(0.35), lineWidth: 1))
            .frame(width: size, height: size)
    }

    @ViewBuilder
    private func footerCaptures(_ color: StoneColor, game: GameState) -> some View {
        let reviewCaptures = displayedCaptures(game)
        let captures = color == .black ? reviewCaptures.black : reviewCaptures.white
        HStack(spacing: 4) {
            footerStone(color, size: 14)
            Text("\(captures)")
                .font(.subheadline.monospacedDigit())
        }
    }

    @ViewBuilder
    private func footerClock(_ color: StoneColor, game: GameState, isTicking: Bool, nowMs: Double) -> some View {
        // A clock that ran out reads zero. computeLiveClock cannot tell:
        // stopped, with no main time left, is exactly how a clock parked at
        // the start of a byoyomi period looks, and it answers with the
        // period in full — which is how a game lost on time came to sit
        // there showing half a minute still to play. The result is what
        // tells the two apart. The periods left are kept as they are, so
        // the mark under the zero still says byoyomi was where it ended;
        // a game of a day a move has only the one period and draws no
        // marks at all, so nothing shows there but the zero.
        let lostOnTime = game.shortResult == (color == .black ? "W+T" : "B+T")
        let clock = lostOnTime ? LiveClockDisplay(
            mainMs: 0,
            inByoyomi: true,
            periodMs: 0,
            periodsLeft: color == .black ? (game.blackPeriodsLeft ?? 0) : (game.whitePeriodsLeft ?? 0)
        ) : computeLiveClock(
            isTicking: isTicking && game.currentColor == color,
            storedRemainingMs: Double(color == .black ? (game.blackTimeRemainingMs ?? 0) : (game.whiteTimeRemainingMs ?? 0)),
            storedPeriodsLeft: color == .black ? (game.blackPeriodsLeft ?? 0) : (game.whitePeriodsLeft ?? 0),
            byoyomiSeconds: Double(game.byoyomiSeconds ?? 0),
            turnStartedAt: game.turnStartedAt.map(Double.init),
            nowMs: nowMs
        )
        ClockView(
            clock: clock,
            byoyomiPeriods: game.byoyomiPeriods,
            isActive: isTicking && game.currentColor == color,
            segmentAlignment: color == .black ? .leading : .trailing
        )
    }

    @ViewBuilder
    private func turnMarker(_ game: GameState) -> some View {
        switch game.status {
        case "in_progress":
            // Same 44pt circle as finalizeButton below, so the footer's
            // center slot stays a consistent size across game phases. The
            // whole button is the stone: the colour comes from the glass
            // style's own tint, with nothing drawn on top of it. Anything
            // overlaid — the hairline rim this used to have, or a stone
            // shape inside — is a separate layer that can't deform with
            // the material, so it stays rigid while the glass stretches
            // under a press and makes the button read as static no matter
            // how lively the glass underneath actually is. Prominent
            // rather than plain .glass because a plain tint is far too
            // weak to carry the colour: on a dark background a
            // white-tinted glass circle renders dark, which would make
            // "whose turn is it" unreadable. No .disabled(...) here,
            // matching the board's own stones: a spectator's tap is just
            // a no-op, not a dimmed control.
            // With a move awaiting confirmation the button is that
            // confirmation: a tick, like Finalize scoring's, and a small
            // cancel button beside it.
            let confirming = isAwaitingConfirmation(game)
            let action: () -> Void = {
                // A hold that aimed also ends in a release on the button,
                // and the button cannot tell that apart from a tap. The
                // crosshair can: it is up from the moment the hold takes
                // until half a second after the thumb lifts, which covers
                // the release exactly.
                guard aim == nil else { return }
                if confirming {
                    Task { await confirmPendingMove() }
                } else if game.myColor != nil {
                    showActionsSheet = true
                }
            }
            let tint: Color = game.currentColor == .black ? .black : .white
            let cancelSlot = Color.clear
                .frame(width: Igo5.compactCircleDiameter, height: Igo5.compactCircleDiameter)
            let cancelButton = Button { cancelPendingMove() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: Igo5.compactCircleDiameter, height: Igo5.compactCircleDiameter)
            }
            .buttonStyle(.igo5GhostCircle)
            .accessibilityLabel("Cancel move")
            let tick = Image(systemName: "checkmark")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(game.currentColor == .black ? Color.white : Color.black)
                // Dimmed, not removed, and the button itself stays enabled:
                // it is also the surface the crosshair is held on, and
                // disabling it would take aiming away along with the tick.
                .opacity(thinkUntil == nil ? 1 : Igo5.disabledOpacity)
            // Up while the thumb is still choosing, gone once the referee
            // has answered and the lines have turned green or red.
            let steering = aim != nil && aimAccepted == nil
            // The button is the aiming surface while the crosshair is up, so
            // it grows to the box the thumb is measured in. Scaled rather
            // than reframed: a bigger frame would make the footer taller and
            // move the board a thumb is in the middle of aiming at. It grows
            // over the board instead, and the compass inside it grows too,
            // which keeps the chevrons on the rim.
            let aiming = aim != nil
            let spread = aiming ? CGFloat(Self.aimReach) / Igo5.heroCircleDiameter : 1
            let compass = aimCompass(ink: game.currentColor == .black ? Color.white : Color.black)
            // Held rather than tapped: the hold puts the crosshair up and
            // the thumb then steers it. Alongside the button's own gesture
            // rather than ahead of it — a high-priority gesture swallows
            // the touch, and a press too short to be a hold then ends in a
            // long press that failed, which never reports anything, so the
            // tap that opens the actions sheet went nowhere. Simultaneous,
            // the button keeps its tap and its press animation, and the
            // release that ends an aim is turned away by `action` above.
            let aimGesture = LongPressGesture(minimumDuration: 0.25)
                .sequenced(before: DragGesture(minimumDistance: 0))
                .onChanged { value in
                    // Still aiming while a move waits to be confirmed: the
                    // button's tap is the tick, and its hold moves the
                    // point the tick would play. Correcting an aim without
                    // throwing it away is most of what makes aiming
                    // workable at all.
                    guard aimWithButton, isInteractive(game) else { return }
                    if case let .second(_, drag) = value {
                        let shift = drag?.translation ?? .zero
                        if aim == nil {
                            startAiming(
                                game,
                                at: Self.aimPointed(at: shift, size: game.size),
                                drifting: false
                            )
                        }
                        aimOffset = shift
                        pointAim(at: shift, size: game.size)
                    }
                }
                .onEnded { _ in
                    aimDrift?.cancel()
                    aimDrift = nil
                    guard aim != nil else { return }
                    Task { await releaseAim(game) }
                }
            // Spacing as between the result button and "next" in a finished
            // game. An equal empty slot on the left keeps the turn button in
            // the exact centre while the cancel button is there.
            HStack(spacing: 8) {
                if confirming {
                    if cancelButtonOnLeft { cancelButton } else { cancelSlot }
                }
                if #available(iOS 26.0, *) {
                    // Same glass style, tint and border shape as the
                    // short-result button below — the difference that mattered
                    // was never the style (the plain-.glass nav buttons down
                    // there respond too), it was the label. A glass button
                    // only animates under a press when it has real rendered
                    // content: Text for the result button, an Image for the
                    // nav buttons. Color.clear gives it none, with or without
                    // a contentShape, and the button sits inert.
                    //
                    // So the label is Text, exactly like the result button's —
                    // but a single "." drawn in clear. It's real content, so
                    // the glass responds to a press, while being both tiny and
                    // invisible: a same-tint circle was still given away by the
                    // glass's own highlights falling differently on it, and
                    // anything that large separates visibly when the shape
                    // stretches. A clear period has no edge to catch the light
                    // and nothing to see lagging behind.
                    Button(action: action) {
                        Group {
                            if confirming {
                                tick
                            } else {
                                Text(".").foregroundStyle(.clear)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                    }
                    .buttonStyle(.glassProminent)
                    .tint(tint)
                    .buttonBorderShape(.circle)
                    .overlay { if confirming { thinkRing } }
                    .overlay { if steering { compass } }
                    .scaleEffect(spread)
                    .animation(.easeOut(duration: 0.12), value: aiming)
                    .simultaneousGesture(aimGesture)
                    .accessibilityLabel(confirming ? Text("Confirm move") : Text("."))
                } else {
                    Button(action: action) {
                        Circle()
                            .fill(tint)
                            .overlay(Circle().stroke(Color.primary.opacity(0.35), lineWidth: 1))
                            .overlay { if confirming { tick } }
                            // The glass button above renders 58 pt from a
                            // 44 pt label (it pads the label); drawn by hand
                            // this one has to be given the size itself.
                            .frame(width: Igo5.heroCircleDiameter, height: Igo5.heroCircleDiameter)
                    }
                    .buttonStyle(.plain)
                    .overlay { if confirming { thinkRing } }
                    .overlay { if steering { compass } }
                    .scaleEffect(spread)
                    .animation(.easeOut(duration: 0.12), value: aiming)
                    .simultaneousGesture(aimGesture)
                    .accessibilityLabel(confirming ? Text("Confirm move") : Text("."))
                }
                if confirming {
                    if cancelButtonOnLeft { cancelSlot } else { cancelButton }
                }
            }
        case "scoring":
            finalizeButton(game)
        default:
            // The review's footer: the chevrons step through the game, and
            // the middle says where you are. The result normally, or what
            // this move cost when it cost something — and pressing it opens
            // what it shows, the result sheet or the better move, which is
            // the bargain the result button has always made.
            //
            // Showing the hint and playing it out are never the same place.
            // One tap apart under the same thumb is how "Try it" came to be
            // pressed by accident. So the middle shows the hint and hides it
            // again, without changing while it is up, and playing it out
            // appears to the right, where the next move would have been.
            let lost = hintablePointsLost
            let praised = praisedMove != nil
            if game.shortResult != nil || lost != nil || praised {
                HStack(spacing: 8) {
                    ReviewNavButton(
                        systemName: "chevron.left",
                        disabled: history == nil || reviewMoveNumber == 0,
                        step: { goToMove((reviewMoveNumber ?? 0) - 1) },
                        jump: { goToMove(0) }
                    )
                    if let lost {
                        // Yellow filled, ink on top: the design system's
                        // primary, because on a move that gave points away
                        // this is the thing worth pressing.
                        //
                        // Until the hint is up, when Try it appears beside
                        // it wearing the same yellow. One primary to a
                        // screen, and between "show me again what I already
                        // see" and "play it out", the second is the one
                        // worth inviting — so this one goes quiet, and is
                        // only the way back.
                        let hinting = tryableHintMove != nil
                        footerDisc(tint: hinting ? nil : Igo5.yellow) { showsBetterMove.toggle() } label: {
                            // A minus rather than the note's "~": in a
                            // circle this reads as a score, and a score that
                            // went down says so with a sign. Sign and digits
                            // centred together as one number — hanging the
                            // sign outside kept the digits on the same spot
                            // from move to move, but only one move's number
                            // is ever on screen, so there was nothing for
                            // that to line up with.
                            Text(verbatim: "−\(lost)")
                                .font(.title3.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.4)
                                // Ink is only legible on the yellow. Off it,
                                // the label takes outline, which is ink in
                                // light and the yellow in dark — the same
                                // swap every ghost button makes.
                                .foregroundStyle(hinting ? Igo5.outline : Igo5.ink)
                        }
                        .accessibilityLabel(Text(String(
                            localized: "~%lld points lost", defaultValue: "~\(lost) points lost"
                        )))
                    } else if praised {
                        // The same button as the one a mistake gets, doing
                        // the same job: primary while there is something to
                        // show, ghost while it is showing, and the second
                        // press puts it away. A good move has no better move
                        // to draw on the board, so what it has to say is a
                        // sentence, and the sentence goes across the graph
                        // rather than beside the move — see graphNote.
                        footerDisc(tint: showsPraise ? nil : Igo5.yellow) { showsPraise.toggle() } label: {
                            Image(systemName: "star.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(showsPraise ? Igo5.outline : Igo5.ink)
                        }
                        .accessibilityLabel(Text("Good move"))
                    } else if let shortResult = game.shortResult {
                        // The winner's colour fills the whole button, with
                        // nothing drawn over it — see the turn marker above:
                        // an overlaid rim is a separate layer that can't
                        // stretch with the material, so it stays a rigid
                        // circle while the glass deforms under a press. The
                        // mark is the only thing inside, and takes the
                        // contrasting colour since the fill is opaque. Its
                        // size is fixed whatever the score reads ("5.5" or
                        // "123.5"): .minimumScaleFactor shrinks the font
                        // rather than letting the button grow.
                        let winnerIsBlack = shortResult.hasPrefix("B")
                        footerDisc(tint: winnerIsBlack ? .black : .white) { showResultSheet = true } label: {
                            resultMark(shortResult)
                                .font(.title3.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.4)
                                .foregroundStyle(winnerIsBlack ? Color.white : Color.black)
                        }
                        // Spoken only, and nowhere on the screen: a clock or
                        // a flag is silent to VoiceOver, and the whole
                        // sentence costs a reader nothing to hear while
                        // saying what the mark on its own cannot.
                        .accessibilityLabel(Text(plainResult(game)))
                    }
                    if let moveNumber = tryableHintMove {
                        // The size of the chevron it stands in for, not of
                        // the middle: starting a new game is not the biggest
                        // thing on the screen.
                        Button { continueOrAsk(from: moveNumber - 1) } label: {
                            Image(systemName: "arrow.turn.down.right")
                                .font(.system(size: 17, weight: .semibold))
                                .frame(width: Igo5.compactCircleDiameter, height: Igo5.compactCircleDiameter)
                        }
                        .buttonStyle(.igo5PrimaryCircle)
                        .disabled(isBusy)
                        .accessibilityLabel(Text("Try it"))
                    } else {
                        ReviewNavButton(
                            systemName: "chevron.right",
                            disabled: history == nil || reviewMoveNumber == (history?.moves.count ?? 1) - 1,
                            step: { goToMove((reviewMoveNumber ?? 0) + 1) },
                            jump: { goToMove((history?.moves.count ?? 1) - 1) }
                        )
                    }
                }
            }
        }
    }

    /// The round thing in the middle of the review's footer. It shows
    /// something about the move you are on, and pressing it opens that
    /// thing. One shape and one size whichever it shows, so stepping
    /// through a game never shuffles the row.
    ///
    /// A nil tint is the ghost of the design system: glass, no colour of
    /// its own. The circle vocabulary has only the two meanings — filled
    /// and glass — so this is what the middle wears when it should be
    /// findable without being the thing you are invited to press.
    @ViewBuilder
    private func footerDisc<Label: View>(
        tint: Color?,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) -> some View {
        let content = label().frame(width: 52, height: 52)
        if #available(iOS 26.0, *) {
            if let tint {
                Button(action: action) { content }
                    .buttonStyle(.glassProminent)
                    .tint(tint)
                    .buttonBorderShape(.circle)
            } else {
                Button(action: action) { content }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
            }
        } else {
            // 52pt of label in glass renders 66; the same padding the glass
            // adds, so this is as big.
            Button(action: action) {
                content
                    .padding(7)
                    .background {
                        // The same two fills the design system's circles
                        // use below iOS 26.
                        if let tint {
                            Circle().fill(tint)
                        } else {
                            Circle().fill(.ultraThinMaterial)
                        }
                    }
                    .overlay(Circle().stroke(Color.primary.opacity(0.35), lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    // Icon-only (no label) so it fits the same footer slot the turn marker
    // and short result occupy — a Liquid Glass circle on iOS 26+, falling
    // back to a translucent-material circle on older versions still within
    // this app's iOS 17 deployment target.
    @ViewBuilder
    private func finalizeButton(_ game: GameState) -> some View {
        // Once you have agreed, the tick is the quiet kind and says so: your
        // part is done, and pressing it again takes it back.
        let agreed = iHaveConfirmedScore(game)
        let icon = Image(systemName: agreed ? "checkmark.circle.fill" : "checkmark")
            .font(.system(size: 20, weight: .semibold))
            .frame(width: Igo5.heroCircleDiameter, height: Igo5.heroCircleDiameter)
        let label: Text = isSharedScoring(game)
            ? (agreed ? Text("Take back confirmation") : Text("Confirm score"))
            : Text("Finalize scoring")
        // Shown but inert for the guest: it says scoring is happening
        // and that finishing it is the host's call.
        let inert = game.myColor == nil || isBusy || isNearbyGuest
        if agreed {
            Button { Task { await finalizeScoring() } } label: { icon }
                .buttonStyle(.igo5GhostCircle)
                .accessibilityLabel(label)
                .disabled(inert)
        } else {
            Button { Task { await finalizeScoring() } } label: { icon }
                .buttonStyle(.igo5PrimaryCircle)
                .accessibilityLabel(label)
                .disabled(inert)
        }
    }

    // What the result button shows. The margin on its own, in the size the
    // points-lost disc wears: "B+12.5" put the winner's name in front of
    // the number, and the winner's name is the colour the button is
    // already filled with. A game that never reached a score has no number
    // to show, so it shows how it ended instead — an hourglass with its
    // sand run through, or a flag for a resignation. Drawn as outlines,
    // since the fill behind them is black in one game and white in the
    // next; the hourglass's sand is the one solid part, and it is what
    // says the time is up rather than merely that there was a clock.
    @ViewBuilder
    private func resultMark(_ shortResult: String) -> some View {
        switch String(shortResult.dropFirst(2)) {
        case "T": Image(systemName: "hourglass.bottomhalf.filled")
        case "R": Image(systemName: "flag")
        case let margin: Text(verbatim: margin)
        }
    }

    // Under the button: who won, in as few words. The button says by how
    // much and the sheet behind it says the rest, so this is only the name.
    //
    // A game played on one device, both sides by whoever is sitting there,
    // has no name to say: "you" won it either way, and "Black won" names a
    // colour the button is already filled with. So there is no line at all
    // for those — the colour of the button is the whole answer.
    private func winnerLine(_ game: GameState) -> String? {
        guard let shortResult = game.shortResult, game.myColor != .both else { return nil }
        let winnerIsBlack = shortResult.hasPrefix("B")
        if game.myColor == (winnerIsBlack ? .black : .white) {
            return String(localized: "You won")
        }
        let name = playerLabel(
            winnerIsBlack ? game.blackUsername : game.whiteUsername,
            katagoRank: game.katagoRank
        ) ?? (winnerIsBlack ? String(localized: "Black") : String(localized: "White"))
        return String(localized: "%@ won", defaultValue: "\(name) won")
    }

    // Mirrors client/src/pages/Game.tsx's describeResult: the sentence is
    // built from the SGF-style shortResult ("W+6.5", "B+R", "W+T"), with a
    // catalogue entry per color so translators write whole sentences.
    private func plainResult(_ game: GameState) -> String {
        switch game.shortResult {
        case nil:
            return String(localized: "Game over")
        case "B+R":
            return String(localized: "B+R", defaultValue: "Black wins by resignation")
        case "W+R":
            return String(localized: "W+R", defaultValue: "White wins by resignation")
        case "B+T":
            return String(localized: "B+T", defaultValue: "Black wins on time")
        case "W+T":
            return String(localized: "W+T", defaultValue: "White wins on time")
        case let shortResult?:
            let margin = String(shortResult.dropFirst(2))
            return shortResult.hasPrefix("B")
                ? String(localized: "B+%@", defaultValue: "Black wins by \(margin)")
                : String(localized: "W+%@", defaultValue: "White wins by \(margin)")
        }
    }

    @ViewBuilder
    private func resultSheetContent(_ game: GameState) -> some View {
        VStack(spacing: 16) {
            VStack(spacing: 12) {
                Text(gameKindLabel(game))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(plainResult(game))
                    .font(.headline)
                    .multilineTextAlignment(.center)
            }
            // Clear of the sheet's grabber, which sits close enough to the
            // first line to read as crowding it.
            .padding(.top, 16)
            // Each player is a column of centred rows — colour and name,
            // whatever sets them apart (handicap), and their
            // own points, when there are any — with "vs" on the name line
            // between the two. The columns take only the width their text
            // needs, so the names sit close with just "vs" between them.
            let detailLines = max(
                playerDetails(game, color: .black).count,
                playerDetails(game, color: .white).count
            )
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                playerColumn(
                    color: .black,
                    username: playerLabel(game.blackUsername, katagoRank: game.katagoRank),
                    userId: game.blackUserId,
                    details: playerDetails(game, color: .black),
                    detailLines: detailLines,
                    points: game.resultBreakdown?.black
                )
                Text("vs")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                playerColumn(
                    color: .white,
                    username: playerLabel(game.whiteUsername, katagoRank: game.katagoRank),
                    userId: game.whiteUserId,
                    details: playerDetails(game, color: .white),
                    detailLines: detailLines,
                    points: game.resultBreakdown?.white
                )
            }
            VStack(spacing: 4) {
                Text(setupLine(game))
                if let startedLine = startedLine(game) {
                    Text(startedLine)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            // Only a scoring-based finish can be reopened (a
            // resignation/timeout has no scoring to redo) — the same
            // condition resultBreakdown itself is gated on server-side.
            if game.resultBreakdown != nil, game.myColor != nil, !isNearbyGuest {
                Button(reopenScoringLabel(game)) {
                    Task { await reopenScoring() }
                }
                .buttonStyle(.igo5Secondary)
                .disabled(isBusy)
                if let pendingReopenBy = game.pendingReopenBy {
                    Text(pendingReopenBy == myStoneColor(game)
                        ? "Waiting for the other player to confirm."
                        : "The other player requested to reopen scoring.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if canContinue(game) {
                VStack(spacing: 8) {
                    Button {
                        isContinueRequested = true
                        showResultSheet = false
                    } label: {
                        Text("Continue playing")
                    }
                    .buttonStyle(.igo5Primary)
                    .disabled(isBusy)
                    Text(asksOpponent(game)
                        ? "Invites your opponent to a new game from the selected move, with the same settings and no clock. This game stays as it is."
                        : "Starts a new game from the selected move, with the same players and settings, and no clock. This game stays as it is.")
                        .font(.caption)
                        .igo5Explainer()
                    // Its own line rather than a clause on the two above:
                    // it is true of both, and it is the one thing about
                    // carrying a game on that nothing else on the screen
                    // says. A position retried is not another game played,
                    // which is why the series leaves it out — but that is
                    // only obvious once you know the series exists.
                    Text("A game carried on this way isn't counted in Progress.")
                        .font(.caption)
                        .igo5Explainer()
                }
            }
        }
        .igo5Sheet()
    }

    // Offered to a player once the moves to pick from are here — but not
    // for a game shared with a nearby device, where the other player is
    // tied to this one.
    private func canContinue(_ game: GameState) -> Bool {
        let isNearby = isNearbyGuest || (isOfflineGameId(gameId) && game.myColor != .both && !game.isAiOpponent)
        return game.myColor != nil && !isNearby && reviewMoveNumber != nil
    }

    // Whether the new game is another person's to accept first.
    private func asksOpponent(_ game: GameState) -> Bool {
        game.myColor != .both && !game.isAiOpponent
    }

    // One player: the colour as a bullet, and beside it a column of text —
    // the name, their setup details, then their points in a slightly larger
    // size, all starting at the column's left edge. The marker is not part
    // of the text, so nothing in the column can slip out to the left of the
    // name.
    // The details are padded to `detailLines` with empty lines so that both
    // players' points land on the same row when only one of them has a
    // detail. `points` is nil for a resignation or timeout, which has no
    // count.
    @ViewBuilder
    private func playerColumn(
        color: StoneColor, username: String?, userId: String?, details: [String],
        detailLines: Int, points: Double?
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle()
                .fill(color == .black ? Color.black : Color.white)
                .overlay(Circle().stroke(Color.primary.opacity(0.35), lineWidth: 1))
                .frame(width: nameStoneDiameter, height: nameStoneDiameter)
                // Centred on the name's line rather than sitting on its
                // baseline: a circle has no baseline of its own.
                .alignmentGuide(.firstTextBaseline) { $0.height / 2 + 4.5 }
            VStack(alignment: .leading, spacing: 2) {
                profileLink(username: username, userId: userId)
                    .font(.subheadline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                ForEach(0..<detailLines, id: \.self) { index in
                    Text(index < details.count ? details[index] : " ")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let points {
                    Text(formatScore(points))
                        .font(.body.monospacedDigit())
                        .padding(.top, 4)
                }
            }
        }
    }

    // Per-player setup details: the handicap stones go under black, who
    // receives them.
    private func playerDetails(_ game: GameState, color: StoneColor) -> [String] {
        var details: [String] = []
        if color == .black, game.handicap > 0 {
            details.append(String(localized: "handicap %lld", defaultValue: "handicap \(game.handicap)"))
        }
        return details
    }

    // The settings both players share, mirroring the same two fields in
    // GameRowView's metadata line.
    private func setupLine(_ game: GameState) -> String {
        let komi = game.komi == 0
            ? String(localized: "no komi")
            : String(localized: "komi %@", defaultValue: "komi \(formatScore(game.komi))")
        return "\(komi) · \(timeDetail(game.timeControl))"
    }

    // nil only against a server that predates createdAt being included in
    // GET /api/games/:id — the line is simply left out then.
    private func startedLine(_ game: GameState) -> String? {
        guard let createdAt = game.createdAt else { return nil }
        let started = Date(timeIntervalSince1970: Double(createdAt) / 1000)
        let date = started.formatted(date: .abbreviated, time: .shortened)
        return String(localized: "Started on %@", defaultValue: "Started on \(date)")
    }

    // A player's name in the result sheet, tappable to their profile. Safe
    // to do here (unlike a game-list row, which is already a giant tap
    // target of its own) since this sheet has no other tap target to
    // conflict with.
    @ViewBuilder
    private func profileLink(username: String?, userId: String?) -> some View {
        if let username, let userId {
            Button {
                showResultSheet = false
                deepLinkRouter.targetProfileId = userId
            } label: {
                // Black in light mode, white in dark — matches the web
                // client's own plain-text links — rather than the default
                // system blue a Button's label would otherwise pick up.
                // foregroundStyle alone isn't enough to override that
                // default tint here; .buttonStyle(.plain) below is what
                // actually stops it from recoloring the label blue.
                Text(username).underline().foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
        } else {
            Text(username ?? "—")
        }
    }

    // MyColor has a 'both' case StoneColor doesn't, so pendingReopenBy
    // (always a definite color) can't be compared to myColor directly.
    private func myStoneColor(_ game: GameState) -> StoneColor? {
        switch game.myColor {
        case .black: return .black
        case .white: return .white
        case .both, .none: return nil
        }
    }

    // Mirrors client/src/pages/Game.tsx's describeReopenAction.
    private func reopenScoringLabel(_ game: GameState) -> String {
        // Immediate wherever there is nobody to ask: both colours on one
        // device, a game against the computer, and any game stored on this
        // device — including the host's side of a nearby game, which
        // reopens through LocalTransport and comes back "confirmed"
        // without ever setting pendingReopenBy. Only two different people
        // on the server negotiate it. The guest is not offered the button
        // at all; scoring is the host's.
        if game.myColor == .both || game.isAiOpponent || isOfflineGameId(gameId) {
            return String(localized: "Reopen Scoring")
        }
        guard let pendingReopenBy = game.pendingReopenBy else {
            return String(localized: "Request Reopen Scoring")
        }
        return pendingReopenBy == myStoneColor(game)
            ? String(localized: "Cancel Reopen Request")
            : String(localized: "Confirm Reopen Scoring")
    }

    // Just the "Estimated: ..." line, with no explainer sentence — the
    // segmented Dead/Seki picker itself already makes the current mode
    // obvious, and dropping it keeps this line's length (the only thing
    // that changes as marks are toggled) from affecting anything above it.
    private func estimateText(_ game: GameState) -> String? {
        guard let preview = livePreview(game) else { return nil }
        let winner = reviewColorLabel(preview.winner)
        return String(
            localized: "Estimated: %@ wins by %@",
            defaultValue: "Estimated: \(winner) wins by \(formatScore(preview.margin))"
        )
    }

    private func formatScore(_ value: Double) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(value)) : String(format: "%.1f", value)
    }

    private func isInteractive(_ game: GameState) -> Bool {
        // A move with nowhere to go isn't worth taking: the guest's side of
        // a game is played on the host, and there is no host to send it to
        // until the connection is back.
        guard !isWaitingToReconnect else { return false }
        if game.status == "scoring" {
            return game.myColor != nil && !isNearbyGuest
        }
        return canAct(game)
    }

    // True while this board is a game held on another device that can't be
    // reached at the moment.
    private var isWaitingToReconnect: Bool {
        guard let guest = NearbySessions.shared.guest, guest.joinedGameId == gameId else { return false }
        return !guest.isConnected
    }

    // The line above the board for a game being shared with, or played on,
    // another device — nil for every other game, which is most of them.
    private var nearbyStatus: String? {
        if isWaitingToReconnect {
            return String(localized: "Reconnecting…")
        }
        if nearbyHost?.phase == .waiting {
            return String(localized: "Waiting for a nearby player to join…")
        }
        return nil
    }

    // A game this device holds and shares: opening its board is what offers
    // it, so quitting the app and coming back doesn't leave a game that
    // looks shared but isn't. Only one game is offered at a time — opening
    // another shared game's board takes over.
    // Called after every load, so finishing a game withdraws it and
    // reopening scoring offers it again without anyone leaving the board.
    private func reconcileHosting() {
        guard isOfflineGameId(gameId), !isNearbyGuest else { return }
        if game?.status == "finished" {
            // Withdrawn, not stopped: a guest watching the scoring should
            // see the result land rather than lose the board at the
            // moment it does.
            nearbyHost?.withdrawOffer()
        } else {
            startHostingIfShared()
            nearbyHost?.offerAgain()
        }
    }

    private func startHostingIfShared() {
        guard nearbyHost == nil,
              isOfflineGameId(gameId),
              NearbySessions.shared.transport(forGameId: gameId) == nil,
              let record = try? OfflineGameStore.shared.load(gameId),
              record.hostColor != nil,
              // Joinable up to and including scoring, which is when the
              // other player still has something to watch. A game with a
              // result has nothing to join, and advertising it would put a
              // finished game in somebody else's nearby list.
              !isFinished(record)
        else {
            return
        }
        NearbyHost().start(record: record, hostName: hostDisplayName)
        nearbyHost?.onGuestActed = { Task { await load(surfacingErrors: false) } }
    }

    // What the other device shows this player as: their name when there is
    // one, the device's own otherwise.
    private var hostDisplayName: String {
        if let username = session.currentUser?.username, !username.isEmpty {
            return username
        }
        return UIDevice.current.name
    }

    // Mirrors server/src/server.ts's canActAsColor: the logged-in viewer can
    // act as `color` if they're that color, or 'both' (a local game).
    private func canAct(_ game: GameState) -> Bool {
        guard game.status == "in_progress" else { return false }
        switch game.myColor {
        case .both: return true
        case .black: return game.currentColor == .black
        case .white: return game.currentColor == .white
        case .none: return false
        }
    }

    // Gates the "Recompute KataGo's move" menu item — only meaningful while
    // actually waiting on KataGo, i.e. an AI opponent whose turn it
    // currently is (myColor excludes .both, since a local game has no AI).
    // Waiting and stalled look identical on a board — a turn that never
    // comes — so the one case the player can do something about says so,
    // with the nudge that is otherwise buried in the toolbar menu.
    @ViewBuilder
    private func aiStalledNotice(_ game: GameState) -> some View {
        if game.aiStalled == true, isAiTurn(game) {
            VStack(spacing: 8) {
                Text("KataGo didn't answer in time.")
                    .font(.subheadline)
                Button("Try again") {
                    Task { await recomputeAiMove() }
                }
                .buttonStyle(.igo5Secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color.yellow.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal)
        }
    }

    // A game this device plays against the computer, as opposed to the
    // server's computer opponents, which move on their own.
    private var isComputerGame: Bool {
        isOfflineGameId(gameId) && game?.isAiOpponent == true
    }

    // Changes whenever the turn does, which is when the computer may be due.
    private var computerTurnKey: String {
        guard isComputerGame, let game else { return "" }
        return "\(game.status)-\(game.currentColor.rawValue)-\(computerKick)"
    }

    private func playComputerTurn() async {
        guard let game, isComputerGame, isAiTurn(game), !isComputerWorking else { return }
        isComputerWorking = true
        computerFailure = nil
        // Only said once the wait is long enough to need explaining.
        let slow = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { computerIsSlow = true }
        }
        defer {
            slow.cancel()
            computerIsSlow = false
            isComputerWorking = false
        }
        do {
            try await transport.playComputerTurn(gameId: gameId)
            await load(surfacingErrors: false)
        } catch {
            computerFailure = error.localizedDescription
        }
    }

    /// The computer could not move at all, which stops the game until it
    /// is dealt with — so it sits above the board, where the position
    /// can't be studied without seeing it, and carries the way out.
    @ViewBuilder
    private var computerFailureNotice: some View {
        if let computerFailure, game?.status == "in_progress" {
            VStack(spacing: 8) {
                Text("The computer couldn't play its move.")
                    .font(.subheadline)
                Text(computerFailure)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Try again") { computerKick += 1 }
                    .buttonStyle(.igo5Secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color.yellow.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal)
        }
    }

    /// The network being read off disk for the first time after an install.
    /// Below the board, unlike the failure above: nothing is wrong here, the
    /// game is simply slow to answer once, and above the board this pushed
    /// the whole position down as it appeared and let it drop back as it
    /// went — the jump the scoring picker was moved below the board to
    /// avoid. Under the move description it lands in the blank that a game
    /// in progress has there anyway, and nothing on the screen moves.
    @ViewBuilder
    private var computerWarmUpNotice: some View {
        if computerIsSlow, computerFailure == nil {
            HStack(spacing: 10) {
                ProgressView()
                Text("Getting the computer ready. This only takes a moment the first time.")
                    .font(.subheadline)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(Color.yellow.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal)
        }
    }

    private func isAiTurn(_ game: GameState) -> Bool {
        guard game.isAiOpponent, game.status == "in_progress", let myColor = game.myColor, myColor != .both else {
            return false
        }
        let myStoneColor: StoneColor = myColor == .black ? .black : .white
        return game.currentColor != myStoneColor
    }

    // What the seki spotlight picks out, and so also whether the board dims
    // at all: only while actually in Seki mode (not just whenever a seki
    // mark exists), so switching to Dead mode isn't fighting the dim effect
    // for attention — mirrors client/src/pages/Game.tsx's sekiActive.
    //
    // Both the marks made here and the seki the scorer found by itself. The
    // second is what this is for: the score already allows for an automatic
    // seki, so showing nothing for it read as "not recognised", which is the
    // one thing it isn't. Marking it by hand changes no number; seeing it is
    // the whole of what Seki mode has to say about that group.
    private func sekiSpotlight(_ game: GameState) -> Set<String> {
        guard game.status == "scoring", markMode == .seki else { return [] }
        return sekiKeysInForce(game).union(territoryKeys(livePreview(game)?.sekiPoints ?? []))
    }

    // Between two players the server keeps the dead and seki marks, so both
    // see and change the same ones; against the computer, or on one device,
    // they stay on this device as they always did. scoringMarks is only ever
    // sent for the first kind of game, and only while it is being scored.
    private func isSharedScoring(_ game: GameState) -> Bool {
        game.status == "scoring" && game.scoringMarks != nil && game.myColor != nil && game.myColor != .both
    }

    private func deadKeysInForce(_ game: GameState) -> Set<String> {
        guard game.status == "scoring", let marks = game.scoringMarks else { return pendingDeadKeys }
        return Set(marks.dead.map { "\($0.x),\($0.y)" })
    }

    private func sekiKeysInForce(_ game: GameState) -> Set<String> {
        guard game.status == "scoring", let marks = game.scoringMarks else { return pendingSekiKeys }
        return Set(marks.seki.map { "\($0.x),\($0.y)" })
    }

    private func iHaveConfirmedScore(_ game: GameState) -> Bool {
        guard isSharedScoring(game), let me = game.myColor, let color = StoneColor(rawValue: me.rawValue) else { return false }
        return game.scoringConfirmedBy?.contains(color) ?? false
    }

    private func opponentHasConfirmedScore(_ game: GameState) -> Bool {
        guard isSharedScoring(game), let me = game.myColor, let color = StoneColor(rawValue: me.rawValue) else { return false }
        return game.scoringConfirmedBy?.contains { $0 != color } ?? false
    }

    // Always on for a finished game — no toggle, unlike the web client's
    // Review/Live menu item (which is also available mid-game there).
    private func isReviewing(_ game: GameState) -> Bool {
        game.status == "finished"
    }

    // The person's own moves of a finished game can be looked at by the
    // computer, when this build carries it: not a spectator's, nor the
    // opponent's.
    private func canAssessMoves(_ game: GameState) -> Bool {
        isReviewing(game) && game.myColor != nil && ComputerOpponent.isAvailable
    }

    private func isMine(_ entry: HistoryEntry, in game: GameState) -> Bool {
        guard entry.eventType == "MOVE", let colour = entry.color, let me = game.myColor else { return false }
        return me == .both || me.rawValue == colour.rawValue
    }

    // The selected move, when it is one the computer is to look at.
    private var assessmentKey: Int? {
        guard let game, canAssessMoves(game), let entry = reviewEntry, isMine(entry, in: game) else { return nil }
        return entry.moveNumber
    }

    // The level the person's moves are measured against: the computer's in
    // the preset in force, until the app knows the person's own.
    private var referenceRank: Int {
        let label = quickGame.inForce(signedIn: session.currentUser != nil)?.katagoRank ?? KataGo.defaultRank
        return (KataLevel(label: label) ?? KataLevel(label: KataGo.defaultRank)!).rank
    }

    private var historyIsLoaded: Bool { history != nil }

    /// Whether the lead is known for every position of the game, which is
    /// what the graph is drawn from.
    /// Whether this game's measurement has been started at all. The curve is
    /// drawn from the front, so one lead is enough to say so.
    private var measurementHasBegun: Bool {
        guard let game, canAssessMoves(game), let history, !history.moves.isEmpty else { return false }
        return reviewState.hasCurve
    }

    /// The verdict for one of the person's moves, from what has been measured
    /// so far. nil when nothing has been worked out about it yet.
    ///
    /// Nothing at all while a measurement is running — not because the
    /// answer would be wrong, but because reading the review is what ties
    /// this screen to it. The measurement writes a few times a second, and
    /// a screen that reads a verdict here is rebuilt on every one of them,
    /// which is what made the toolbar menu flicker and drop taps. The star
    /// and the hint come back the moment the measuring stops; the graph
    /// has its own section, and it is the one thing meant to be redrawn
    /// while the curve grows.
    private func verdict(_ moveNumber: Int, in game: GameState) -> MoveVerdict? {
        guard !reviewState.isMeasuring else { return nil }
        return reviewState.verdict(moveNumber, size: game.size, reference: referenceRank)
    }

    private func assess(
        events: [GameEvent], at index: Int, configuration: GameConfiguration
    ) async throws -> AssessedMove? {
        guard let assessment = try await ComputerOpponent.shared.assess(
            events: events, at: index, configuration: configuration,
            ranks: KataReview.ranks(for: referenceRank)
        ) else { return nil }
        return AssessedMove(
            pointsLost: assessment.pointsLost, better: assessment.best.choice,
            humanChoice: assessment.humanChoice
        )
    }

    private func save(_ review: GameReview, for game: GameState) {
        GameReviewStore.shared.save(review, for: game.id)
    }

    /// Every event of the game, and how many of them each entry of the
    /// history stands at the end of.
    ///
    /// The two are not the same count and must not be confused: the history
    /// opens with a START row, and a handicap game opens with a placement
    /// event that is nobody's move. `positions[n]` is how much of `events`
    /// has been played once history entry n is done, so the position after
    /// move n is `events.prefix(positions[n])` and the one before it is one
    /// event shorter.
    private func wholeGame(
        _ game: GameState, history: GameHistoryResponse
    ) -> (events: [GameEvent], positions: [Int]) {
        let configuration = GameConfiguration(size: game.size, handicap: game.handicap, komi: game.komi)
        var events = GameFlow.openingEvents(configuration: configuration)
        var positions: [Int] = []
        for entry in history.moves {
            switch (entry.eventType, entry.color, entry.point) {
            case let ("MOVE", colour?, point?):
                events.append(.move(color: colour, point: point))
            case let ("PASS", colour?, _):
                events.append(.pass(color: colour))
            default:
                break // START, and anything that leaves the board alone.
            }
            positions.append(events.count)
        }
        return (events, positions)
    }

    /// The lead after each position of a game played on this phone, worked
    /// out as it is played rather than all at once afterwards.
    ///
    /// A lead is one question of the main network — tens of milliseconds —
    /// so keeping up with a game costs nothing noticeable, and by the time
    /// the game is over its graph is already drawn.
    ///
    /// The leads and nothing else. Assessing the moves here as well was
    /// tried and taken out: it is ten questions a move rather than one, and
    /// two of those ten are of the human network, which an offline game has
    /// no other reason to load — so a game between two people on one phone
    /// met "the computer is loading for the first time" in the middle of
    /// itself, and the phone grew warm as it went. Measuring is a thing to
    /// do to a finished game, where it is bounded, visible and asked for.
    /// Only games held here:
    /// a game on the server would need its history fetched for every move,
    /// and those are measured when they are reviewed instead.
    ///
    /// Run when a game kept here is saved, which is what a move landing
    /// does. The computer's own move is saved the same way, so this waits
    /// behind it on the actor rather than delaying a reply.
    private func measureAsPlayed() async {
        guard ComputerOpponent.isAvailable, isOfflineGameId(gameId),
              let game, game.myColor != nil, !isNearbyGuest,
              let played = try? await transport.history(gameId: gameId)
        else { return }
        let (events, positions) = wholeGame(game, history: played)
        var review = GameReviewStore.shared.review(for: gameId, matching: events)
        guard review.leads.count < positions.count else { return }
        let configuration = GameConfiguration(size: game.size, handicap: game.handicap, komi: game.komi)
        for position in positions[review.leads.count...] {
            guard !Task.isCancelled else { return }
            guard let fromBlack = try? await ComputerOpponent.shared.lead(
                after: Array(events.prefix(position)), configuration: configuration
            ) else { return }
            review.leads.append(fromBlack)
            review.fingerprint = GameReview.fingerprint(Array(events.prefix(position)))
            review.eventsCovered = position
        }
        // What the game's own moves cost, from the leads just brought up to
        // date: the same two leads a move apart the graph is drawn from, so
        // a game played here arrives already carrying them.
        review.losses = myLosses(
            game, history: played, positions: positions, review: review
        ).map(\.lost)
        GameReviewStore.shared.save(review, for: gameId)
        // Only when it is further on than what the screen has: a pass of the
        // review's own may be ahead of this one.
        if reviewState.review.leads.count < review.leads.count { reviewState.set(review: review) }
    }

    /// Each of the person's own moves: its number, where the position
    /// before it sits in the events, and what it gave away.
    ///
    /// The loss is the fall in their own lead across the move — for White a
    /// rise in Black's lead. Two leads subtracted, so it comes free with the
    /// graph, where asking the network what the best move would have been
    /// costs about ten questions a move.
    ///
    /// Short of the whole game whenever the leads are: a move whose two
    /// leads are not both measured yet simply isn't in the list.
    private func myLosses(
        _ game: GameState, history: GameHistoryResponse, positions: [Int], review: GameReview
    ) -> [(number: Int, before: Int, lost: Float)] {
        let sign: Float = game.myColor == .white ? -1 : 1
        return history.moves.enumerated().filter { isMine($0.element, in: game) }
            .compactMap { position, entry -> (number: Int, before: Int, lost: Float)? in
                guard let after = review.lead(after: position), let start = review.lead(after: position - 1)
                else { return nil }
                return (entry.moveNumber, positions[position] - 1, sign * (start - after))
            }
    }

    /// Measures the game again from nothing. The kept numbers go first, so
    /// this replaces a review rather than resuming one — which is the whole
    /// point of asking for it: a measurement that was cut short, or one from
    /// before the engine or the rules that read it changed, is exactly what
    /// `measureGame` would otherwise carry on from.
    private func remeasureGame(_ game: GameState) async {
        guard !reviewState.isMeasuring else { return }
        GameReviewStore.shared.delete(game.id)
        reviewState.set(review: GameReview())
        await measureGame(game)
    }

    private func measureGame(_ game: GameState) async {
        guard let history, !reviewState.isMeasuring, !history.moves.isEmpty else { return }
        let configuration = GameConfiguration(size: game.size, handicap: game.handicap, komi: game.komi)
        let (events, positions) = wholeGame(game, history: history)
        reviewState.set(progress: 0)
        defer { reviewState.set(progress: nil) }

        // How the bar below is split between the two halves of the work.
        // The curve is one evaluation a position; assessing a move is about
        // ten. Said in those terms rather than as a fixed 60/40, because the
        // second half now covers every move of the person's own rather than
        // a shortlist of fifteen — a fixed split would run the bar to three
        // fifths early and then crawl.
        let mineCount = history.moves.filter { isMine($0, in: game) }.count
        let leadShare = Double(positions.count) / Double(positions.count + 10 * mineCount)

        var review = reviewState.review
        var leads = review.leads
        // Starts where the leads already reach, so a game measured as it was
        // played shows the bar moving through what is left rather than from
        // nothing.
        reviewState.set(progress: Double(leads.count) / Double(positions.count) * leadShare)
        for position in positions.dropFirst(leads.count) {
            guard !Task.isCancelled else { return }
            // Kept from Black's side, which is the one side that does not
            // depend on who is looking; the graph turns it round for the
            // person whose game it is.
            guard let fromBlack = try? await ComputerOpponent.shared.lead(
                after: Array(events.prefix(position)), configuration: configuration
            ) else { return }
            leads.append(fromBlack)
            // Shown as it goes: the line drawing itself is the progress.
            review.leads = leads
            review.fingerprint = GameReview.fingerprint(Array(events.prefix(position)))
            review.eventsCovered = position
            reviewState.set(review: review)
            reviewState.set(progress: Double(leads.count) / Double(positions.count) * leadShare)
        }

        // What each of the person's own moves gave away. The game's own
        // number comes straight off it, and every one of them is then looked
        // at properly.
        let mine = myLosses(game, history: history, positions: positions, review: review)
        review.losses = mine.map(\.lost)
        reviewState.set(review: review)
        // All of them, not the fifteen that lost most. The graph marks good
        // moves as well as mistakes, and a good move gave away half a point
        // at most (KataReview.verdict) — so the worst fifteen is precisely
        // the set a star cannot be in, and stars only ever turned up later,
        // one at a time, as moves were opened by hand. Worse than late:
        // the graph keeps the best three of each kind, so a mark found
        // while reading could also push one already drawn off the chart.
        // Measuring the lot leaves nothing to be discovered afterwards,
        // which is the only way the marks can be final when the curve is.
        //
        // Still worst first, so a measurement that is interrupted has the
        // mistakes in it rather than a random half of the game.
        let shortlist = mine.sorted { $0.lost > $1.lost }
        for move in shortlist {
            guard !Task.isCancelled else { return }
            if review.move(move.number) != nil { continue }
            if let assessed = try? await assess(events: events, at: move.before, configuration: configuration) {
                review.setMove(assessed, at: move.number)
                reviewState.set(review: review)
            }
            reviewState.set(progress: (reviewState.progress ?? 0) + (1 - leadShare) / Double(max(shortlist.count, 1)))
        }
        save(review, for: game)
    }


    // MARK: - Aiming with the turn button

    /// Yellow while the thumb is still choosing, then the referee's answer
    /// for the moment before the lines go.
    private var aimColour: Color {
        guard let aimAccepted else { return Igo5.yellow }
        return aimAccepted ? .green : .red
    }

    /// How the crosshair travels: one line as soon as the thumb pushes,
    /// and then a steady stream of them if the push is held — a pad, not
    /// a stick. Which way the thumb has shifted from where the hold began
    /// is all that is read; how far it shifted says nothing.
    ///
    /// Everything before this read the shift as a speed, which is what a
    /// stick does, and a thumb cannot meter a shift it is holding blind
    /// at the far end of the screen from the thing it is moving. A pad
    /// has one speed, so there is nothing to meter: the shift is a
    /// direction, a direction is a key, and a key is pressed or it is
    /// not.
    ///
    /// Two rates rather than one. A push that is going a few lines runs
    /// at four a second, slow enough that the ticks can be counted and a
    /// push stopped on the right line without watching the board; a push
    /// still held after a second is going somewhere, so it doubles to
    /// eight and crosses a 19x19 board in a little over two.
    ///
    /// Measured from when the push began, the pause below included: the
    /// second is the whole of the short move, not a second of repeating
    /// after it.
    // What follows, down to the drift loop, is the model for a held
    // direction: a dead zone, a pause, then lines at a rate. It is a pad's
    // now — the thumb names a point outright instead, through aimReach
    // below — so read "push" here as a pad's stick or d-pad.
    private static let aimDeadZone: Double = 8
    private static let aimFirstLinesPerSecond: Double = 4
    private static let aimLinesPerSecond: Double = 8
    private static let aimQuickenAfter: Double = 1

    /// A push moves one line at once and then waits this long before it
    /// starts repeating, the way a held key does. The pause is what makes
    /// a single line reachable: without it the only way to move exactly
    /// one is to let go inside the frames before the next arrives, and a
    /// point gets picked by nudging back and forth until one happens to
    /// land.
    ///
    /// The same for every push. It used to shrink as the thumb reached
    /// further, so that a shove left at once — which made the pause one
    /// more thing the shift had to be metered out to control, on the same
    /// axis as the speed and with no way to see either.
    ///
    /// Short enough that it isn't felt as a wait, which is what half a
    /// second was starting to be now that the lines after it come slower.
    private static let aimRepeatPause: Double = 0.3

    /// How far the thumb travels to cross the board, in both directions.
    /// The thumb is a small absolute pointer inside that box — resting on
    /// the button's centre is the board's centre, the box's corner is the
    /// board's corner — so every point is reachable from wherever the
    /// crosshair went up, and the same shift always names the same point.
    /// A line costs 12pt of thumb on 9×9 and 5.3pt on 19×19.
    ///
    /// The turn button grows to exactly this while the crosshair is up, so
    /// the box is not a thing to be judged by feel: it is the button under
    /// the thumb, and a thumb that stays on it can reach every point.
    private static let aimReach: Double = 96

    /// The point a thumb at this displacement is naming.
    private static func aimPointed(at shift: CGSize, size: Int) -> Point {
        Point(
            x: aimLine(along: Double(shift.width), size: size),
            y: aimLine(along: Double(shift.height), size: size)
        )
    }

    /// Lines along one axis, from the box's near edge. Outside the box the
    /// board runs out, which is what holds the crosshair on the edge while
    /// the thumb reaches further.
    private static func aimLine(along shift: Double, size: Int) -> Int {
        let share = shift / aimReach + 0.5
        let line = Int((share * Double(size - 1)).rounded())
        return min(max(line, 0), size - 1)
    }

    /// What a pad's held direction writes as a displacement.
    /// Anywhere past the dead zone will do: a direction is all the model
    /// reads, and a pad has nothing to say about how far.
    private static let aimPadShift: Double = aimDeadZone * 2

    /// Lines a second for a push that has been held this long, counting
    /// from when it began.
    private static func aimRate(held: Double) -> Double {
        held < aimQuickenAfter ? aimFirstLinesPerSecond : aimLinesPerSecond
    }

    /// Which way the thumb is pushing along one axis: -1, 0 or 1, with 0
    /// anywhere inside the dead zone. A thumb brought back towards the
    /// middle reads as 0 on the frame it arrives, which is what stops the
    /// crosshair dead — with one speed there is nothing left over to run
    /// down.
    private static func aimWay(shift: Double) -> Int {
        guard abs(shift) > aimDeadZone else { return 0 }
        return shift < 0 ? -1 : 1
    }

    /// Where the chevrons sit, measured from the turn button's centre.
    /// The button is 58pt across, so a 9pt chevron at 24 sits on its rim,
    /// just inside the edge — and it stays on the rim while the button is
    /// aiming, because the compass is scaled along with the button.
    private static let aimCompassRadius: CGFloat = 24

    /// A compass inside the turn button while the thumb is steering: all
    /// four ways faintly as soon as the hold takes, and the ways being
    /// pushed brightly. The crosshair is at the top of the screen and the
    /// thumb is at the bottom, so this is also what says the hold has
    /// taken, before the thumb has moved at all.
    ///
    /// Inside the button rather than ringed around it because the footer
    /// is only a few points taller than the button: chevrons outside it
    /// would poke up through the glass and over the board.
    private func aimCompass(ink: Color) -> some View {
        let across = Self.aimWay(shift: Double(aimOffset.width))
        let down = Self.aimWay(shift: Double(aimOffset.height))
        return ZStack {
            aimChevron("chevron.up", ink: ink, lit: down < 0, x: 0, y: -1)
            aimChevron("chevron.down", ink: ink, lit: down > 0, x: 0, y: 1)
            aimChevron("chevron.left", ink: ink, lit: across < 0, x: -1, y: 0)
            aimChevron("chevron.right", ink: ink, lit: across > 0, x: 1, y: 0)
        }
        .allowsHitTesting(false)
    }

    /// One chevron on the rim: lit or not, with nothing in between. That
    /// is all a direction is now, and a chevron that brightened by
    /// degrees would be promising a finer control than the crosshair has.
    private func aimChevron(_ name: String, ink: Color, lit: Bool, x: CGFloat, y: CGFloat) -> some View {
        Image(systemName: name)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(ink.opacity(lit ? 1 : 0.3))
            .offset(x: x * Self.aimCompassRadius, y: y * Self.aimCompassRadius)
    }

    /// Where aiming starts: the point already marked, if there is one, so
    /// that a second hold corrects the first rather than starting over.
    /// Otherwise the last move, which is usually what the next one
    /// answers, and the middle of a board nobody has played on.
    private func aimStart(_ game: GameState) -> Point {
        pendingMove ?? game.lastMove ?? Point(x: game.size / 2, y: game.size / 2)
    }

    /// `drifting` is the thumb's, which holds a direction and expects
    /// lines to keep coming. A key press is one line and over, so it
    /// raises the crosshair without the loop.
    private func startAiming(_ game: GameState, at start: Point? = nil, drifting: Bool = true) {
        aim = start ?? aimStart(game)
        aimOffset = .zero
        aimCarry = .zero
        aimPushX = 0
        aimPushY = 0
        aimHeldX = 0
        aimHeldY = 0
        aimAccepted = nil
        if hapticsEnabled { UISelectionFeedbackGenerator().selectionChanged() }
        aimDrift?.cancel()
        aimDrift = nil
        guard drifting else { return }
        startDrifting(size: game.size)
    }

    private func startDrifting(size: Int) {
        aimDrift?.cancel()
        aimDrift = Task { await driftAim(size: size) }
    }

    /// Moves the crosshair about once a frame for as long as a direction
    /// is held off centre.
    private func driftAim(size: Int) async {
        var last = Date()
        while !Task.isCancelled, aim != nil {
            try? await Task.sleep(for: .milliseconds(16))
            let now = Date()
            let seconds = now.timeIntervalSince(last)
            last = now
            advanceAim(by: seconds, size: size)
        }
    }

    private func advanceAim(by seconds: Double, size: Int) {
        guard aim != nil else { return }
        let sideways = Self.aimWay(shift: Double(aimOffset.width))
        let downwards = Self.aimWay(shift: Double(aimOffset.height))
        var across = 0
        var down = 0
        // A push that has just started spends its first line at once: a
        // small shift means "one line this way", and waiting half a second
        // to see it is what reads as sluggish. A thumb coming back towards
        // the middle is a change of direction too — to none — so it lands
        // here, and the crosshair stops this frame with whatever fraction
        // of a line it was owed dropped.
        if sideways != aimPushX {
            aimPushX = sideways
            aimHeldX = 0
            aimCarry.width = 0
            across = sideways
        } else if sideways != 0 {
            aimHeldX += seconds
            // Nothing more until the push has been held past the pause,
            // and each axis waits out its own.
            if aimHeldX >= Self.aimRepeatPause {
                aimCarry.width += CGFloat(Self.aimRate(held: aimHeldX) * seconds)
                // What is left over is kept as a fraction of a line from
                // one frame to the next, so nothing is rounded away.
                let whole = aimCarry.width.rounded(.down)
                aimCarry.width -= whole
                across = Int(whole) * sideways
            }
        }
        if downwards != aimPushY {
            aimPushY = downwards
            aimHeldY = 0
            aimCarry.height = 0
            down = downwards
        } else if downwards != 0 {
            aimHeldY += seconds
            if aimHeldY >= Self.aimRepeatPause {
                aimCarry.height += CGFloat(Self.aimRate(held: aimHeldY) * seconds)
                let whole = aimCarry.height.rounded(.down)
                aimCarry.height -= whole
                down = Int(whole) * downwards
            }
        }
        guard across != 0 || down != 0 else { return }
        stepAim(across: across, down: down, size: size)
    }

    /// Moves the crosshair, kept on the board, with a tick for each line
    /// crossed: the thumb is over the button and the board is at the
    /// other end of the screen, so this is meant to be felt rather than
    /// watched.
    private func stepAim(across: Int, down: Int, size: Int) {
        guard let current = aim else { return }
        placeAim(
            Point(
                x: min(max(current.x + across, 0), size - 1),
                y: min(max(current.y + down, 0), size - 1)
            )
        )
    }

    /// Where the thumb is pointing, outright. Anything that was driving the
    /// crosshair by direction — a pad — gives way: the thumb names a point
    /// and nothing should be adding lines to it.
    private func pointAim(at shift: CGSize, size: Int) {
        aimDrift?.cancel()
        aimDrift = nil
        placeAim(Self.aimPointed(at: shift, size: size))
    }

    /// Moves the crosshair, and ticks if that is somewhere new.
    private func placeAim(_ next: Point) {
        guard next != aim else { return }
        aim = next
        if hapticsEnabled { UISelectionFeedbackGenerator().selectionChanged() }
    }

    /// The same step from a hardware keyboard — an iPad with one attached,
    /// or a phone with one paired. An arrow key is a short push of the
    /// thumb, Return or space is the lift and then the tick, and Escape
    /// puts the crosshair away without playing anything. The keyboard
    /// brings its own repeat: hold a key and the system sends the presses
    /// after its own pause, so the pause and the rate above are the
    /// thumb's alone.
    private func aimByKey(_ key: KeyEquivalent, in game: GameState) -> KeyPress.Result {
        guard aimWithButton, isInteractive(game) else { return .ignored }
        switch key.character {
        case KeyEquivalent.upArrow.character, KeyEquivalent.downArrow.character,
             KeyEquivalent.leftArrow.character, KeyEquivalent.rightArrow.character:
            if aim == nil { startAiming(game, drifting: false) }
            stepAim(
                across: key.character == KeyEquivalent.leftArrow.character ? -1
                    : (key.character == KeyEquivalent.rightArrow.character ? 1 : 0),
                down: key.character == KeyEquivalent.upArrow.character ? -1
                    : (key.character == KeyEquivalent.downArrow.character ? 1 : 0),
                size: game.size
            )
            return .handled
        case KeyEquivalent.return.character, KeyEquivalent.space.character:
            return commitAim(in: game) ? .handled : .ignored
        case KeyEquivalent.escape.character:
            return dropAim(in: game) ? .handled : .ignored
        default:
            return .ignored
        }
    }

    /// Return, space, or a pad's lower button: as many presses as "Confirm
    /// moves before playing them" asks for — one to play with it off, one
    /// to mark and a second to play with it on, which is the same question
    /// a tap on a point answers. The thumb's two acts are a lift and a tap
    /// on the turn button; neither a keyboard nor a pad has a second
    /// button here, so the one does both jobs in turn. Says whether it did
    /// anything.
    private func commitAim(in game: GameState) -> Bool {
        guard aimWithButton, isInteractive(game) else { return false }
        if aim != nil, aimAccepted == nil {
            Task { await releaseAim(game, playing: !confirmMovesEnabled) }
            return true
        }
        guard isAwaitingConfirmation(game) else { return false }
        Task { await confirmPendingMove() }
        return true
    }

    /// Escape, or a pad's right button: takes back whichever of the two
    /// presses has been made — the crosshair first, and then the point it
    /// left marked, which is what the cancel button beside the turn button
    /// is for.
    private func dropAim(in game: GameState) -> Bool {
        guard aimWithButton, isInteractive(game) else { return false }
        guard aim == nil else {
            aimDrift?.cancel()
            aimDrift = nil
            aim = nil
            aimOffset = .zero
            aimAccepted = nil
            return true
        }
        guard isAwaitingConfirmation(game) else { return false }
        cancelPendingMove()
        return true
    }

    // What the pad's handlers call. They are installed once, when the board
    // appears, and are still the same closures many moves later — so they
    // take the game from state rather than closing over the one that was in
    // hand at the time, which would have gone stale on the first move and
    // then offered the referee the wrong colour.
    private func padSteer(across: Int, down: Int) {
        guard let game else { return }
        aimByPad(across: across, down: down, in: game)
    }

    private func padCommit() {
        guard let game else { return }
        _ = commitAim(in: game)
    }

    private func padCancel() {
        guard let game else { return }
        _ = dropAim(in: game)
    }

    /// A pad holds a direction, which is what the thumb's model is made of,
    /// so the pad writes the displacement a thumb would and the crosshair's
    /// own loop does the rest: the same pause before it runs, the same two
    /// rates, the same stop the moment the direction goes. Letting go does
    /// not play anything — the buttons are for that — so the crosshair
    /// stays where the pad left it.
    private func aimByPad(across: Int, down: Int, in game: GameState) {
        guard aimWithButton, isInteractive(game) else { return }
        guard across != 0 || down != 0 else {
            aimOffset = .zero
            return
        }
        if aim == nil {
            startAiming(game)
        } else if aimDrift == nil {
            // The crosshair is up but nothing is driving it: a keyboard put
            // it there.
            startDrifting(size: game.size)
        }
        aimOffset = CGSize(
            width: CGFloat(across) * Self.aimPadShift,
            height: CGFloat(down) * Self.aimPadShift
        )
    }

    /// The thumb has lifted. The referee answers, the lines say what it
    /// said, and a point it accepted waits as a pending move — whatever
    /// "Confirm moves before playing them" says, because lifting a thumb is
    /// not a decision. The turn button is already the tick that confirms.
    ///
    /// `playing` is the keyboard's, where a press *is* a decision: with
    /// confirm-moves off it plays the accepted point at once, since the
    /// stone appearing is a better answer than green lines are.
    private func releaseAim(_ game: GameState, playing: Bool = false) async {
        guard let point = aim else { return }
        aimDrift?.cancel()
        aimDrift = nil
        var accepted = false
        if let result = try? await transport.validateMove(
            gameId: gameId, x: point.x, y: point.y, color: game.currentColor
        ) {
            accepted = result.valid
        }
        aimAccepted = accepted
        if accepted { pendingMove = point }
        if hapticsEnabled {
            UINotificationFeedbackGenerator().notificationOccurred(accepted ? .success : .error)
        }
        if playing, accepted {
            aim = nil
            aimOffset = .zero
            aimAccepted = nil
            await confirmPendingMove()
            return
        }
        try? await Task.sleep(for: .milliseconds(500))
        aim = nil
        aimOffset = .zero
        aimAccepted = nil
    }

    /// The move a hint is being shown for, when there is a new game to be
    /// made from just before it. Playing the suggestion out starts one move
    /// earlier than the move selected, which is the position the board is
    /// already showing while a hint is up.
    /// What this move cost, when there is a better move on the board to
    /// show for it: what the middle of the footer offers to open.
    private var hintablePointsLost: Int? {
        guard let moveNumber = assessmentKey, moveNumber > 0, let game,
              case let .mistake(points, better)? = verdict(moveNumber, in: game),
              case .move = better else { return nil }
        return Int(points.rounded())
    }

    /// The move being looked at, when the review calls it a good one.
    private var praisedMove: Int? {
        guard let moveNumber = assessmentKey, moveNumber > 0, let game,
              case .good? = verdict(moveNumber, in: game) else { return nil }
        return moveNumber
    }

    private var tryableHintMove: Int? {
        guard betterMoveShown != nil, let moveNumber = assessmentKey, moveNumber > 0 else { return nil }
        return moveNumber
    }

    private var betterMoveShown: Point? {
        guard showsBetterMove, let moveNumber = assessmentKey, let game,
              case let .mistake(_, better)? = verdict(moveNumber, in: game),
              case let .move(point) = better else { return nil }
        return point
    }

    // Under the move's description: what the computer makes of the move,
    // when it is one of the person's own. The row keeps its height whatever
    // it says, so the move list below it does not jump from move to move.
    // The game this one was continued from, and the ones continued from it.
    // Shown whether or not the game is over: a variation is most worth
    // leaving while you are in the middle of one, wondering what it came
    // out of.
    @ViewBuilder
    private func gameLinksRow(_ game: GameState) -> some View {
        let continuations = game.continuations ?? []
        if game.continuedFrom != nil || !continuations.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if let parent = game.continuedFrom {
                    Button {
                        // Straight to the move it says, not merely to the
                        // game: the number is the whole of what the link
                        // tells you, and arriving at the end of the parent
                        // leaves you to find the position by hand.
                        if let moveNumber = game.continuedFromMove {
                            deepLinkRouter.targetMove = .init(gameId: parent, moveNumber: moveNumber)
                        }
                        deepLinkRouter.targetGameId = parent
                    } label: {
                        Label(parentLinkName(game), systemImage: "arrow.turn.up.left")
                    }
                }
                ForEach(continuations) { continuation in
                    Button {
                        // The same move, read the other way round. Going
                        // down, the number is a move of this game — but a
                        // continuation keeps the moves before the branch,
                        // so that move is the same position in the game it
                        // leads to, and landing there is landing where the
                        // two games part. Step forward from it and you are
                        // watching the variation.
                        if let moveNumber = continuation.continuedFromMove {
                            deepLinkRouter.targetMove = .init(gameId: continuation.id, moveNumber: moveNumber)
                        }
                        deepLinkRouter.targetGameId = continuation.id
                    } label: {
                        Label(linkName(continuation), systemImage: "arrow.turn.down.right")
                    }
                }
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.top, 4)
        }
    }

    /// Where a variation branches, when the branch was written down. One
    /// sentence serves both directions: the arrow beside it says which way
    /// the link points, and the number is always a move of the other game —
    /// of the parent on the way up, of this game on the way down.
    ///
    /// A move number says what a title cannot. Two variations of the same
    /// game are told apart by where they leave it, and that is the only
    /// thing about a variation worth saying in one line; a title is
    /// whatever was typed, and most of them never get one.
    private func branchName(_ moveNumber: Int) -> String {
        String(localized: "Continued from move %@", defaultValue: "Continued from move \(String(moveNumber))")
    }

    /// The game this one came out of. Older variations never recorded the
    /// move, so they still say only that there is one.
    private func parentLinkName(_ game: GameState) -> String {
        guard let moveNumber = game.continuedFromMove else {
            return String(localized: "Continued from another game")
        }
        return branchName(moveNumber)
    }

    /// What to call a game continued from this one: the move it leaves at,
    /// or — for one made before that was kept — its own title when it has
    /// been given one, and the day it was started otherwise.
    private func linkName(_ link: GameLink) -> String {
        if let moveNumber = link.continuedFromMove {
            return branchName(moveNumber)
        }
        if let title = link.title, !title.trimmingCharacters(in: .whitespaces).isEmpty {
            return String(localized: "Continued: %@", defaultValue: "Continued: \(title)")
        }
        guard let createdAt = link.createdAt else { return String(localized: "Continued elsewhere") }
        let day = Date(timeIntervalSince1970: Double(createdAt) / 1000)
            .formatted(date: .abbreviated, time: .omitted)
        return String(localized: "Continued on %@", defaultValue: "Continued on \(day)")
    }

    // How the game went, once it has been measured, and the button that
    // measures it when it has not. Only for a game of the person's own that
    // this build can look at — a spectator gets the moves list and no more.
    //
    // A view of its own, because everything it reads is rewritten a few
    // times a second while a game is being measured. Only the object is
    // handed over here, never anything inside it, so this screen is not
    // rebuilt when the curve grows — see ReviewState.
    @ViewBuilder
    private func gameGraphRow(_ game: GameState) -> some View {
        if canAssessMoves(game) {
            GameReviewSection(
                state: reviewState,
                game: game,
                assessmentKey: assessmentKey,
                referenceRank: referenceRank,
                showsPraise: showsPraise,
                selected: reviewMoveNumber,
                onSelect: { goToMove($0) },
                onMeasure: { Task { await measureGame(game) } },
                onRemeasure: { Task { await remeasureGame(game) } }
            )
        }
    }

    private var reviewEntry: HistoryEntry? {
        guard let history, let reviewMoveNumber, history.moves.indices.contains(reviewMoveNumber) else {
            return nil
        }
        return history.moves[reviewMoveNumber]
    }

    private func displayedBoard(_ game: GameState) -> Board {
        guard isReviewing(game) else { return game.board }
        // A hint stands in place of the move played, so the board steps back
        // to before that move: both stones at once would be two moves for one
        // turn, and whichever of them the eye settled on would mislead.
        // Entry 0 of the history is the position before the first move, so
        // there is always one to step back to.
        if betterMoveShown != nil, let history, let n = reviewMoveNumber, n > 0 {
            return history.moves[n - 1].board
        }
        return reviewEntry?.board ?? game.board
    }

    private func highlightedPoint(_ game: GameState) -> Point? {
        guard isReviewing(game) else { return game.lastMove }
        // Nothing to mark while the hint is up: the move it marked is off the
        // board.
        return betterMoveShown == nil ? reviewEntry?.point : nil
    }

    private func displayedCaptures(_ game: GameState) -> Captures {
        if isReviewing(game), let history, let reviewMoveNumber {
            return sumCaptures(history.moves, upTo: reviewMoveNumber)
        }
        return game.captures
    }

    /// Which move a freshly loaded game opens at: the one a link asked
    /// for, when it asked for one of this game's, and the last move
    /// otherwise — which is where review has always begun.
    ///
    /// Clamped like any other move, since a link outlives the game it
    /// names: one pointing past the end opens the end rather than nothing.
    /// Taken off the router once and held here after that, so however
    /// many loads land, they all land on the same move; the router's copy
    /// is cleared at the first read so the move cannot follow some later
    /// game it was never meant for.
    private func openingMoveNumber(_ moves: Int) -> Int {
        if let target = deepLinkRouter.targetMove, target.gameId == gameId {
            deepLinkRouter.targetMove = nil
            linkedMove = target.moveNumber
        }
        guard let linkedMove else { return moves - 1 }
        return min(max(linkedMove, 0), moves - 1)
    }

    private func goToMove(_ n: Int) {
        guard let history else { return }
        // Wherever the link pointed, the person has now pointed somewhere
        // else, and a reload after this should stay where they left it.
        linkedMove = nil
        reviewMoveNumber = min(max(n, 0), history.moves.count - 1)
    }

    private static let reviewColumnLabels = Array("ABCDEFGHJKLMNOPQRST")
    private static let coordinateSeparators = CharacterSet(charactersIn: "-–—,. ")

    private func reviewColorLabel(_ color: StoneColor?) -> String {
        switch color {
        case .black: return String(localized: "Black")
        case .white: return String(localized: "White")
        case nil: return ""
        }
    }

    // Typing a point instead of tapping it: the coordinate as it is
    // written anyway ("D4"), validated as it is typed, played with the
    // keyboard's Go key or the button. Naming a point is one field however
    // big the board is, where swiping the board itself would be hundreds
    // of stops.
    @ViewBuilder
    private func coordinateEntry(_ game: GameState) -> some View {
        let point = parseCoordinate(coordinateText, size: game.size)
        // Nothing typed yet is neither right nor wrong — and neither is a
        // column with its row still to come ("D", "4-"), which is a
        // coordinate half-written rather than a wrong one. Both leave the
        // hint standing on its own, with no verdict either way.
        let typedAnything = !coordinateText.trimmingCharacters(in: .whitespaces).isEmpty
        let isIncomplete = point == nil && coordinateRest(coordinateText, size: game.size) == ""
        let showsVerdict = typedAnything && !isIncomplete
        let isValid = point != nil && coordinateError == nil
        VStack(alignment: .leading, spacing: 8) {
            // Above the field, not below it: with the keyboard up, the
            // field is the last thing on screen, so anything under it is
            // behind the keyboard and never seen while typing.
            Text(coordinateError ?? coordinateEntryStatus(game, point: point, isIncomplete: isIncomplete))
                .font(.subheadline)
                .foregroundStyle(!showsVerdict ? Color.secondary : (isValid ? Color.primary : Color.red))
            // Whatever keyboard the device's language gives: both
            // notations are short, and either keyboard reaches both.
            TextField("Point", text: $coordinateText)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($coordinateFocused)
                .onSubmit { playCoordinate(game, point: point) }
                // The verdict sits in the field, at the end of what is
                // being typed, rather than only in the line above it. The
                // colour carries it, and the symbol carries it again for
                // anyone who can't separate the two colours.
                .overlay(alignment: .trailing) {
                    if showsVerdict {
                        Image(systemName: isValid ? "checkmark.circle" : "exclamationmark.circle")
                            .foregroundStyle(isValid ? Color.green : Color.red)
                            .padding(.trailing, 8)
                            // The line above already says the same thing.
                            .accessibilityHidden(true)
                    }
                }
                // A red rim around the field too, so a wrong point is
                // obvious without reading either.
                .overlay {
                    if showsVerdict, !isValid {
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(Color.red, lineWidth: 1.5)
                    }
                }
                // Out of sight while it is being typed into, and still
                // the first responder. What is being typed is said by the
                // line above and drawn on the board as a crosshair, and
                // both of those are worth more than the box itself —
                // which would otherwise sit between the board and the
                // keyboard taking up the room the board wants.
                .opacity(coordinateFocused ? 0 : 1)
                .frame(height: coordinateFocused ? 0 : nil)
                .accessibilityHidden(coordinateFocused)
        }
        .padding(.horizontal)
        .onChange(of: coordinateFocused) { _, focused in coordinateEditing = focused }
        // The entry only exists while it is your move, so appearing is
        // itself the signal that the opponent has played.
        // The entry only exists while it is your move, so appearing is
        // itself the signal that the opponent has played: focusing here is
        // what lets a game be played from a keyboard without touching the
        // phone. Anyone who would rather not have a keyboard come up can
        // turn coordinate entry off and play on the board.
        .onAppear { focusCoordinateEntry() }
        .onChange(of: game.currentColor) { _, _ in focusCoordinateEntry() }
        // Switching coordinate entry on from the settings sheet builds the
        // field behind the sheet: focusing it there would throw a keyboard
        // over the sheet being read. It waits for the sheet to close.
        .onChange(of: isSheetOpen) { _, open in
            if !open {
                focusCoordinateEntry()
            }
        }
        // Previewing the typed point as the board's pending stone is the
        // same marker a tap-to-confirm move uses, so "where is D4" is
        // answered on the board itself rather than only in words.
        .onChange(of: coordinateText) { _, _ in
            let typed = parseCoordinate(coordinateText, size: game.size)
            coordinateError = nil
            guard game.status == "in_progress" else {
                pendingMove = nil
                return
            }
            pendingMove = typed
            guard let typed else { return }
            Task {
                do {
                    let result = try await transport.validateMove(
                        gameId: gameId,
                        x: typed.x,
                        y: typed.y,
                        color: game.currentColor
                    )
                    // The field may have moved on while this was in
                    // flight; only the point still typed gets an answer.
                    guard parseCoordinate(coordinateText, size: game.size) == typed else { return }
                    // The server sends these as the English sentence,
                    // which is the catalogue key itself (see shared's
                    // validateMove) — an unknown one falls back to the
                    // sentence as sent.
                    coordinateError = result.valid
                        ? nil
                        : result.error.map { String(localized: String.LocalizationValue($0)) }
                            ?? String(localized: "Invalid move")
                } catch {
                    // A failed check is not a failed move — say nothing and
                    // let the play attempt itself report any problem.
                }
            }
        }
    }

    // "D4" or "4-4" -> the point it names, or nil if this board has no
    // such point. Both notations are accepted because both keyboards are:
    // the digits-and-dash plane this field opens on writes the numbered
    // form, a hardware keyboard or dictation may well write the lettered
    // one. Columns skip I, as everywhere else the notation is written,
    // column 1 is A, and row 1 is the bottom of the board.
    private func parseCoordinate(_ text: String, size: Int) -> Point? {
        let columns = Self.reviewColumnLabels.prefix(size)
        let parts = coordinateParts(text)
        let column: Int
        let row: Int
        if let first = parts.first, first.count == 1, let index = columns.firstIndex(of: Character(first)) {
            guard parts.count == 2, let typedRow = coordinateRow(parts[1], size: size) else { return nil }
            column = index
            row = typedRow
        } else {
            guard parts.count == 2,
                  let typedColumn = coordinateNumber(parts[0]), let typedRow = coordinateNumber(parts[1]),
                  typedColumn >= 1, typedColumn <= size
            else { return nil }
            column = typedColumn - 1
            row = typedRow
        }
        guard row >= 1, row <= size else { return nil }
        return Point(x: column, y: size - row)
    }

    // Splits "D4", "D 7", "4-4", "cztery siedem" into their two halves.
    // Dash, comma, full stop and space all separate them: which one arrives
    // depends on the keyboard and on what dictation heard, and none of them
    // means anything else here. "D4" has no separator at all, so a leading
    // column letter is split off by itself.
    private func coordinateParts(_ text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespaces).uppercased()
        guard let first = trimmed.first else { return [] }
        if first.isLetter, trimmed.dropFirst().first?.isNumber == true {
            return [String(first), String(trimmed.dropFirst())]
        }
        // Two letters, no separator: the row named by letter as well as
        // the column ("DG" is D7), so a coordinate can be written without
        // ever leaving the letter keyboard.
        if trimmed.count == 2, trimmed.allSatisfy(\.isLetter) {
            return trimmed.map(String.init)
        }
        return trimmed
            .components(separatedBy: Self.coordinateSeparators)
            .filter { !$0.isEmpty }
    }

    // A row written as a letter counts from the same A-T that names the
    // columns, I skipped in both — so the letters read off one edge of the
    // board or the other, not SGF's own a-s lettering. Otherwise it is a
    // number like any other.
    private func coordinateRow(_ text: String, size: Int) -> Int? {
        if text.count == 1,
           let index = Self.reviewColumnLabels.prefix(size).firstIndex(of: Character(text)) {
            return index + 1
        }
        return coordinateNumber(text)
    }

    // Digits, or the number as a word — dictation writes "7" as "siedem"
    // in Polish, "seven" in English, and there is no way to ask it not to.
    // NumberFormatter reads those back in whatever language the device is
    // set to, so this needs no word list of its own.
    private func coordinateNumber(_ text: String) -> Int? {
        if let value = Int(text) {
            return value
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .spellOut
        formatter.locale = .current
        return formatter.number(from: text.lowercased())?.intValue
    }

    // Plays immediately even with "Confirm moves before playing them" on:
    // that setting guards against a mis-tap on a board, and a coordinate
    // typed out and shown back as "D4 is empty" has already been confirmed
    // by reading it. Asking twice would mean entering the same move twice.
    // The column half of what has been typed so far, whether or not the
    // row is there yet: "D", "D4", "4" and "4-" all name column D. Only
    // for lighting the line on the board — a move still needs both halves.
    private func partialColumn(_ text: String, size: Int) -> Int? {
        guard let first = coordinateParts(text).first else { return nil }
        if first.count == 1, let index = Self.reviewColumnLabels.prefix(size).firstIndex(of: Character(first)) {
            return index
        }
        guard let typed = coordinateNumber(first), typed >= 1, typed <= size else { return nil }
        return typed - 1
    }

    // What is left after the column and any separator — "" while only the
    // column has been typed ("D", "4", "4-"), nil when the text doesn't
    // start with a column of this board at all.
    private func coordinateRest(_ text: String, size: Int) -> String? {
        let parts = coordinateParts(text)
        guard let first = parts.first else { return nil }
        let namesColumn = (first.count == 1 && Self.reviewColumnLabels.prefix(size).contains(Character(first)))
            || coordinateNumber(first).map { $0 >= 1 && $0 <= size } == true
        guard namesColumn else { return nil }
        return parts.dropFirst().joined(separator: " ")
    }

    // Any sheet over the board: while one is up it owns the screen, and
    // the field underneath waits its turn.
    private var isSheetOpen: Bool {
        showActionsSheet || showSettingsSheet || showResultSheet || showTagsSheet
            || showDeleteConfirmation || showResignConfirmation || gameShare != nil
            || game?.pendingInviteResponse == true
    }

    // One runloop hop after the field appears: setting focus in the same
    // pass as the view that takes it is too early, and SwiftUI drops it.
    private func focusCoordinateEntry() {
        guard !isSheetOpen else { return }
        DispatchQueue.main.async { coordinateFocused = true }
    }

    private func playCoordinate(_ game: GameState, point: Point?) {
        guard let point, !isBusy else { return }
        if game.status == "scoring" {
            toggleMarkedGroup(x: point.x, y: point.y, in: game)
        } else {
            pendingMove = nil
            Task { await makeMove(x: point.x, y: point.y) }
        }
        coordinateText = ""
        coordinateError = nil
    }

    // What is at the point just typed, so a VoiceOver user can tell an
    // empty point from an occupied one without the board to read — and
    // what is wrong with what they typed, while it names no point yet.
    private func coordinateEntryStatus(_ game: GameState, point: Point?, isIncomplete: Bool) -> String {
        // D4 is on every board size this app offers, so the example is
        // part of the sentence rather than built from the board — the
        // whole hint, wording and example both, is the translator's.
        guard !coordinateText.trimmingCharacters(in: .whitespaces).isEmpty, !isIncomplete else {
            return String(localized: "Enter a point, for example D4 or 4-4")
        }
        guard let point else {
            let typed = coordinateText.trimmingCharacters(in: .whitespaces).uppercased()
            return String(
                localized: "%@ is not a point on this board",
                defaultValue: "\(typed) is not a point on this board"
            )
        }
        let label = "\(Self.reviewColumnLabels[point.x])\(game.size - point.y)"
        switch displayedBoard(game)[point.y][point.x] {
        case .black:
            return String(localized: "%@ has a black stone", defaultValue: "\(label) has a black stone")
        case .white:
            return String(localized: "%@ has a white stone", defaultValue: "\(label) has a white stone")
        case nil:
            return String(localized: "%@ is empty", defaultValue: "\(label) is empty")
        }
    }

    private func coordinateActionLabel(_ game: GameState, point: Point?) -> String {
        guard let point else { return String(localized: "Play") }
        let label = "\(Self.reviewColumnLabels[point.x])\(game.size - point.y)"
        return game.status == "scoring"
            ? String(localized: "Mark the group at %@", defaultValue: "Mark the group at \(label)")
            : String(localized: "Play %@", defaultValue: "Play \(label)")
    }

    // Mirrors client/src/pages/Game.tsx's describeEntry.
    private func describeEntry(_ entry: some MoveEventDescribable, size: Int) -> String {
        switch entry.eventType {
        case "START":
            return String(localized: "Start of game")
        case "HANDICAP":
            return String(localized: "Handicap stones placed")
        case "PASS":
            let color = reviewColorLabel(entry.color)
            return String(localized: "%@ passed", defaultValue: "\(color) passed")
        case "RESIGN":
            let color = reviewColorLabel(entry.color)
            return String(localized: "%@ resigned", defaultValue: "\(color) resigned")
        case "MOVE":
            let color = reviewColorLabel(entry.color)
            guard let point = entry.point else {
                return String(localized: "%@ played %@", defaultValue: "\(color) played \("")")
            }
            let label = "\(Self.reviewColumnLabels[point.x])\(size - point.y)"
            let captureNote = entry.capturedPoints.isEmpty
                ? ""
                : String(
                    localized: " (captured %lld)",
                    defaultValue: " (captured \(entry.capturedPoints.count))"
                )
            let move = String(localized: "%@ played %@", defaultValue: "\(color) played \(label)")
            return move + captureNote
        default:
            return ""
        }
    }

    // The move chain: a flat, stone-colored circular marker per logged
    // event, reusing BoardGridView's own stone colors/shape (just bigger,
    // 40pt — comfortably fits a 3-digit move number at 13pt bold, matching
    // the equivalent web element's own proportions) rather than a new
    // style. A colorless event (START/HANDICAP) gets a dashed neutral ring
    // instead of a stone fill. Tapping one jumps review straight to it.
    @ViewBuilder
    private func moveChainMarker(_ entry: HistoryEntry, size: Int) -> some View {
        let isCurrent = entry.moveNumber == reviewMoveNumber
        Button {
            goToMove(entry.moveNumber)
        } label: {
            ZStack {
                switch entry.color {
                case .black:
                    // A plain black fill nearly disappears against this
                    // list's own dark-mode background — the same .primary
                    // hairline rim footerStone uses for exactly that reason
                    // (invisible in the one case that needs it, negligible
                    // in the three that don't).
                    Circle()
                        .fill(Color.black)
                        .overlay(Circle().stroke(Color.primary.opacity(0.35), lineWidth: 1))
                case .white:
                    Circle().fill(Color(red: 0.97, green: 0.94, blue: 0.87))
                case nil:
                    Circle().strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        .foregroundStyle(.secondary)
                }
                Text("\(entry.moveNumber)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(entry.color == .black ? .white : (entry.color == .white ? .black : .primary))
            }
            .frame(width: 40, height: 40)
            // The "current" marker is called out with just a bold .primary
            // ring (black in light mode, white in dark) — no shadow/glow —
            // so it reads by the same light/dark contrast the rest of the
            // board already uses, as a single distinct edge rather than a
            // soft effect. Drawn as its own larger circle (not stroked flush
            // against the stone) so the gap between stone edge and ring is
            // equally visible on both black and white markers — flush would
            // have coincided with black's own separate hairline border while
            // leaving white's bare edge looking thinner.
            .overlay(
                Circle()
                    .stroke(Color.primary, lineWidth: isCurrent ? 2.5 : 0)
                    .frame(width: 46, height: 46)
            )
        }
        .buttonStyle(.plain)
        // Without this VoiceOver reads only the number drawn in the marker.
        // The label is the same sentence the line above the list shows once
        // this move is selected, so hearing it and selecting it agree.
        // Text(verbatim:) because describeEntry already returns a localized
        // sentence — interpolating it into a label literal would have
        // SwiftUI look it up as a catalogue key of its own.
        .accessibilityLabel(Text(verbatim: "\(entry.moveNumber). \(describeEntry(entry, size: size))"))
        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
    }

    // Live "what you'll get" preview — mirrors client/src/pages/Game.tsx's
    // live-preview block, using the same applyDeadStones → scoreBoard
    // pipeline (Models/Scoring.swift) the server uses at finalize time.
    private func livePreview(_ game: GameState) -> ScoreResult? {
        guard game.status == "scoring" else { return nil }
        let deadPointsArray = deadKeysInForce(game).compactMap(parsePointKey)
        let sekiPointsArray = sekiKeysInForce(game).compactMap(parsePointKey)
        let (effectiveBoard, effectiveCaptures) = applyDeadStones(game.board, game.captures, deadPointsArray)
        return scoreBoard(effectiveBoard, effectiveCaptures, komi: game.komi, declaredSekiPoints: sekiPointsArray)
    }

    private func territoryKeys(_ points: [Point]) -> Set<String> {
        Set(points.map { "\($0.x),\($0.y)" })
    }

    private func parsePointKey(_ key: String) -> Point? {
        let parts = key.split(separator: ",").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        return Point(x: parts[0], y: parts[1])
    }

    // surfacingErrors is off for the live socket's own refetches — see the
    // catch at the bottom.
    private func load(surfacingErrors: Bool = true) async {
        do {
            if game == nil, history == nil {
                // The very first load of this game in this view's lifetime:
                // fetch the detail and history concurrently, since there's
                // no way yet to know whether it'll turn out finished. This
                // used to depend on a hint passed in from wherever the view
                // was opened from (a list row's cached status) — but every
                // other way into a game (a push-notification deep link, a
                // freshly created game) had no reliable way to supply that
                // hint (nothing to look up on a cold launch before the list
                // has even loaded), silently falling back to the slow
                // sequential path below. Gating on "nothing fetched yet"
                // instead needs no hint from any caller and covers all of
                // them uniformly. Both requests are awaited before either
                // `game` or `history` is assigned, so the board, title, and
                // move chain all appear in the same SwiftUI update rather
                // than the board/title popping in first. Once this first
                // load lands, later reloads (pull-to-refresh, live-socket
                // refetch) fall through to the plain path below, which only
                // ever fetches history for a game already confirmed
                // finished — never repeatedly for one still being played.
                //
                // The history is only for a game that turns out finished, so
                // it is asked for alongside but not waited on unless it is
                // needed: a game still being played shows as soon as its
                // state arrives, and a slow or stuck history request can no
                // longer hold the board back — which it used to, for every
                // game, whatever its status.
                let transport = self.transport
                let gameId = self.gameId
                let historyTask = Task { try? await APIClient.withShortAttempts(attempts: 2) { try await transport.history(gameId: gameId) } }
                let fetchedGame: GameState
                do {
                    fetchedGame = try await APIClient.withShortAttempts { try await transport.state(gameId: gameId) }
                } catch {
                    historyTask.cancel()
                    throw error
                }
                if fetchedGame.status == "finished" {
                    let fetchedHistory = await historyTask.value
                    game = fetchedGame
                    if let fetchedHistory {
                        history = fetchedHistory
                        reviewMoveNumber = openingMoveNumber(fetchedHistory.moves.count)
                    }
                } else {
                    historyTask.cancel()
                    game = fetchedGame
                }
            } else {
                game = try await APIClient.withRetry { try await transport.state(gameId: gameId) }
            }
            // Marks made in scoring stay through a reload while it goes on; they
            // are dropped once it is over.
            if game?.status != "scoring" { pendingDeadKeys = [] }
            // A pending (unconfirmed) move marker only makes sense for the
            // turn it was placed on — a fresh load always means the turn
            // has moved on one way or another (our own confirmed move, the
            // opponent's move arriving live, etc.), mirrors
            // client/src/pages/Game.tsx's own pendingMove-clearing effect.
            pendingMove = nil
            reconcileHosting()
            if game?.status == "finished", history == nil, let fetched = try? await transport.history(gameId: gameId) {
                history = fetched
                reviewMoveNumber = openingMoveNumber(fetched.moves.count)
            }
        } catch {
            // isDeleted only gates load() calls made *after* it flips true —
            // one already in flight when it flips (e.g. a pull-to-refresh or
            // a live-socket refetch that started a moment earlier) still
            // lands here once the game is actually gone, otherwise
            // surfacing a "Game not found" alert that flashes and vanishes
            // right as this view is popping. Checking it again at the one
            // place that actually shows something to the user closes that
            // gap regardless of what triggered the call.
            guard !isDeleted else { return }
            // Navigating away mid-load cancels this task, and the cancelled
            // request would otherwise surface as an "Error — cancelled"
            // alert on the way out.
            guard !APIClient.isCancellation(error) else { return }
            // The live socket refetches on every (re)connect and retries
            // that connection every couple of seconds while the server is
            // unreachable — so surfacing its failures meant an alert that
            // came straight back as fast as it could be dismissed, for as
            // long as the network was flaky. Those refetches say nothing
            // instead: the board simply keeps showing what it already has.
            // A real problem still surfaces from the paths someone
            // actually asked for — the first load (where the alternative
            // is an endless spinner), pull-to-refresh, and each action's
            // own error handling, which is separate from this.
            guard surfacingErrors else { return }
            errorMessage = error.localizedDescription
        }
    }

    // A move is awaiting confirmation when a point is marked on a board
    // this player can move on. Not only when confirm-moves is on: a point
    // is marked by deliberate acts — tapping with that setting on, typing
    // a coordinate, aiming with the turn button — and the last of those
    // marks one either way, because lifting a thumb is not a decision.
    // With the setting off that left a stone on the board that the button
    // offered no way to play.
    /// What makes one turn different from the next: whose turn it is, and
    /// the move behind it. A move changes both; a pass changes the colour.
    private struct TurnKey: Equatable {
        let colour: StoneColor
        let afterX: Int?
        let afterY: Int?

        init(_ game: GameState) {
            colour = game.currentColor
            afterX = game.lastMove?.x
            afterY = game.lastMove?.y
        }
    }

    /// The wait in force for this game, in seconds, or zero for none.
    private func thinkDelay(_ game: GameState) -> Int {
        guard confirmMovesEnabled, game.mainTimeSeconds == nil else { return 0 }
        return thinkWait
    }

    /// Arms the wait when a point is first marked this turn, and leaves an
    /// already-running one alone.
    private func armThinkTime(_ game: GameState) {
        guard pendingMove != nil else { return }
        let key = TurnKey(game)
        guard thinkTurn != key else { return }
        thinkTurn = key
        let delay = thinkDelay(game)
        guard delay > 0 else {
            thinkUntil = nil
            return
        }
        thinkUntil = Date().addingTimeInterval(Double(delay))
    }

    /// The ring round the turn button: what is left of the wait, drawn as
    /// an outline rather than a fill, because the button's own colour says
    /// whose turn it is and must not be argued with.
    @ViewBuilder
    private var thinkRing: some View {
        if thinkUntil != nil {
            Circle()
                .trim(from: 0, to: thinkRingProgress)
                .stroke(Igo5.outline, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                // From the top, clockwise: a clock's own direction, which is
                // what a draining ring is read as.
                .rotationEffect(.degrees(-90))
                .padding(-4)
                .allowsHitTesting(false)
        }
    }

    private func isAwaitingConfirmation(_ game: GameState) -> Bool {
        pendingMove != nil && canAct(game)
    }

    private func confirmPendingMove() async {
        // Still waiting: every way of playing a marked move comes through
        // here, so this one guard is the whole of it.
        guard let point = pendingMove, thinkUntil == nil else { return }
        pendingMove = nil
        coordinateText = ""
        await makeMove(x: point.x, y: point.y)
    }

    // Drops the marked point, and the coordinate typed for it, if any.
    private func cancelPendingMove() {
        guard pendingMove != nil else { return }
        pendingMove = nil
        coordinateText = ""
    }

    // The shake setting used to be an on/off switch that only ever opened
    // Title & tags. Someone who had turned it off keeps it off.
    private func migrateShakeAction() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "go-shake-action") == nil,
              defaults.object(forKey: "go-shake-title-tags") as? Bool == false
        else { return }
        shakeAction = .none
    }

    // With confirm-moves off, a tap plays immediately as before. With it on:
    // a first tap on a valid point just marks it (mirrors dead-marking's own
    // tap-to-toggle interaction); tapping that same marked point again is
    // what actually submits the move; tapping a different valid point just
    // moves the mark there instead. Validity is checked against the server
    // (not replicated client-side) so checks needing full position history
    // — superko — are just as reliable as occupied/turn/suicide. Mirrors
    // client/src/pages/Game.tsx's handlePointClick.
    private func handlePointTap(x: Int, y: Int, in game: GameState) async {
        guard confirmMovesEnabled else {
            await makeMove(x: x, y: y)
            return
        }
        if let pendingMove, pendingMove.x == x, pendingMove.y == y {
            // The second tap on a marked point plays it without going
            // through the button, so the wait is checked here too — or it
            // would be the one way around it.
            guard thinkUntil == nil else { return }
            self.pendingMove = nil
            await makeMove(x: x, y: y)
            return
        }
        do {
            let result = try await transport.validateMove(gameId: gameId, x: x, y: y, color: game.currentColor)
            if result.valid {
                pendingMove = Point(x: x, y: y)
            } else {
                errorMessage = result.error ?? "Invalid move"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func makeMove(x: Int, y: Int) async {
        guard let game, canAct(game), !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let response = try await transport.makeMove(gameId: gameId, x: x, y: y, color: game.currentColor)
            notifyNearbyGuest()
            self.game?.board = response.board
            self.game?.currentColor = response.nextColor
            self.game?.captures = response.captures
            self.game?.lastMove = Point(x: x, y: y)
            self.game?.lastEvent = LastEvent(
                eventType: "MOVE", color: game.currentColor, point: Point(x: x, y: y), capturedPoints: response.capturedPoints
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func pass() async {
        guard let game, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            _ = try await transport.pass(gameId: gameId, color: game.currentColor)
            notifyNearbyGuest()
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // The new game is opened the way a game link opens one, replacing this
    // board with its own.
    // Opening a game that is played on a device, from the list or a link, shows
    // what the server has — which it only stores. So the game is fetched into
    // this phone and the board replaced by the phone's own, where the computer
    // answers and the moves are kept and sent back.
    // Whether the phone can suggest dead stones for the board in scoring: any
    // game the person is scoring (the guest of a nearby game is not: scoring
    // is the host's), with the networks in the build.
    private var canSuggestMarks: Bool {
        guard let game, game.status == "scoring", game.myColor != nil, !isNearbyGuest else { return false }
        return ComputerOpponent.isAvailable
    }

    // Whether it is made without being asked: when the marks are the person's
    // own. Two people scoring together share theirs through the server, so
    // for them it is made when one of them asks, and is that person's marks.
    private var suggestsByItself: Bool {
        guard suggestsDeadStones, canSuggestMarks, !marksSuggested, let game else { return false }
        return !isSharedScoring(game)
    }

    private func suggestMarks(sharing: Bool = false) async {
        guard let game, !isSuggestingMarks else { return }
        isSuggestingMarks = true
        defer {
            isSuggestingMarks = false
            marksSuggested = true
        }
        let cells = game.board.flatMap { row in
            row.map { $0 == .black ? kBlack : ($0 == .white ? kWhite : kEmpty) }
        }
        let size = game.size
        let suggestion: DeadStones.Suggestion
        do {
            suggestion = try await ComputerOpponent.shared.suggestDeadStones(cells: cells, size: size, komi: game.komi)
        } catch {
            announceMarksOutcome(.failed)
            return
        }
        func key(_ p: Int) -> String { "\(p % size),\(p / size)" }
        if sharing {
            // Asked for by one of the two scoring: the marks go to the server
            // as theirs, and both boards follow. The stones it is not sure of
            // are only a ring on this one.
            guard self.game?.status == "scoring" else { return }
            do {
                if !suggestion.dead.isEmpty {
                    let points = suggestion.dead.map { Point(x: $0 % size, y: $0 / size) }
                    try await APIClient.setScoringMarks(gameId: gameId, mode: "dead", points: points, marked: true)
                    await load(surfacingErrors: false)
                }
            } catch {
                guard !APIClient.isCancellation(error) else { return }
                errorMessage = error.localizedDescription
                return
            }
            uncertainKeys = Set(suggestion.uncertain.map(key))
            announceMarksOutcome(suggestion.dead.isEmpty && suggestion.uncertain.isEmpty ? .nothingFound : .suggested)
            return
        }
        // A board nobody has marked: whatever the person has marked is theirs.
        guard self.game?.status == "scoring", pendingDeadKeys.isEmpty, pendingSekiKeys.isEmpty else { return }
        pendingDeadKeys = Set(suggestion.dead.map(key))
        uncertainKeys = Set(suggestion.uncertain.map(key))
        announceMarksOutcome(suggestion.dead.isEmpty && suggestion.uncertain.isEmpty ? .nothingFound : .suggested)
    }

    // What the suggestion says while it works and when it is done: a bar at
    // the top of the screen over whatever is there, translucent and never in
    // the way of a tap, so the board does not move when it comes and goes.
    @ViewBuilder
    private var marksSnackbar: some View {
        if canSuggestMarks, isSuggestingMarks {
            snackbar {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Marking dead stones…")
                }
            }
        } else if canSuggestMarks, marksOutcomeVisible, let marksOutcome {
            snackbar {
                switch marksOutcome {
                case .suggested:
                    Text("Dead stones suggested by KataGo. Stones it isn't sure about have a ring.")
                case .nothingFound:
                    Text("KataGo sees no dead stones here.")
                case .failed:
                    Text("Couldn't suggest dead stones.")
                }
            }
        }
    }

    private func snackbar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .font(.footnote)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .transition(.move(edge: .top).combined(with: .opacity))
    }

    // Shows what the suggestion came to, and takes it away after a few
    // seconds.
    private func announceMarksOutcome(_ outcome: MarksOutcome) {
        marksOutcome = outcome
        marksOutcomeVisible = true
        Task {
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            if marksOutcome == outcome { marksOutcomeVisible = false }
        }
    }

    private func continueGame() async {
        guard let reviewMoveNumber else { return }
        await continueGame(from: reviewMoveNumber)
    }

    /// Whether carrying this game on is a question rather than an action.
    /// A game against a person can go on two ways — as an invitation to
    /// them, or against KataGo here, which is nobody's game but yours and
    /// starts the moment you ask. Anything else has only the one way, and
    /// a question with one answer is not worth asking.
    private func offersSparring(_ game: GameState) -> Bool {
        ComputerOpponent.isAvailable && !isOfflineGameId(gameId) && history != nil
            && asksOpponent(game) && LocalTransport.canSpar(game)
    }

    private func continueOrAsk(from moveNumber: Int) {
        guard let game, offersSparring(game) else {
            Task { await continueGame(from: moveNumber) }
            return
        }
        sparring = SparringChoice(moveNumber: moveNumber)
    }

    /// Who plays on. KataGo leads: it is the answer that needs nobody else
    /// and begins at once, and the one a line being tried out wants.
    @ViewBuilder
    private func sparringSheet(from moveNumber: Int) -> some View {
        VStack(spacing: 16) {
            Text("Who plays on?")
                .font(.headline)
                .padding(.top, 16)
            Picker("KataGo rank", selection: $sparringRank) {
                ForEach(KataGo.ranks, id: \.self) { rank in
                    Text(KataGo.name(rank)).tag(rank)
                }
            }
            Button {
                let rank = sparringRank
                sparring = nil
                Task { await continueGame(from: moveNumber, against: rank) }
            } label: {
                Text("Play against KataGo").frame(maxWidth: .infinity)
            }
            .buttonStyle(.igo5Primary)
            Button {
                sparring = nil
                Task { await continueGame(from: moveNumber) }
            } label: {
                Text(invitationLabel).frame(maxWidth: .infinity)
            }
            .buttonStyle(.igo5Secondary)
            Text("Either way, this game stays as it is, and the new one has no clock.")
                .font(.caption)
                .igo5Explainer()
        }
        .padding()
        .igo5Sheet()
    }

    private var invitationLabel: String {
        guard let game, let name = playerLabel(
            game.myColor == .black ? game.whiteUsername : game.blackUsername,
            katagoRank: game.katagoRank
        ) else { return String(localized: "Invite your opponent") }
        return String(localized: "Invite %@", defaultValue: "Invite \(name)")
    }

    /// `rank` is the sparring partner chosen in the sheet above, when the
    /// question was asked at all: a game against a person going on against
    /// KataGo instead. Without one, a game goes on as it was played.
    private func continueGame(from reviewMoveNumber: Int, against rank: String? = nil) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            // A game the server played against KataGo goes on with the
            // computer on this phone, where it doesn't need the server's —
            // and so does a game against a person, once a partner has been
            // chosen for it.
            if let game, let history, !isOfflineGameId(gameId), ComputerOpponent.isAvailable,
               rank != nil ? LocalTransport.canSpar(game) : LocalTransport.canContinueOnDevice(game) {
                deepLinkRouter.targetGameId = try await LocalTransport().continueServerGame(
                    game, history: history, moveNumber: reviewMoveNumber, against: rank
                )
            } else {
                deepLinkRouter.targetGameId = try await transport.continueGame(gameId: gameId, moveNumber: reviewMoveNumber)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func resign() async {
        guard let game, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        // Mirrors client/src/hooks/useGame.ts's resign(): a definite color
        // resigns as itself; 'both' (a local game) resigns as whoever's turn
        // it currently is.
        let resignColor: StoneColor
        switch game.myColor {
        case .black: resignColor = .black
        case .white: resignColor = .white
        case .both, .none: resignColor = game.currentColor
        }
        do {
            _ = try await transport.resign(gameId: gameId, color: resignColor)
            notifyNearbyGuest()
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // Tapping a stone during scoring toggles its whole connected group
    // (getGroup, Models/Scoring.swift) dead or seki depending on markMode —
    // mirrors client/src/pages/Game.tsx's toggleMarkedGroup/
    // toggleGroupMembership: a second tap on any stone in an
    // already-marked group un-marks it, and marking a group in one set
    // clears it from the other (a group can't be both). In Seki mode, the
    // opposite-color partner group (findSekiPartnerStones) is folded into
    // the same toggle, since a real seki always involves both sides.
    private func toggleMarkedGroup(x: Int, y: Int, in game: GameState) {
        var x = x
        var y = y
        if game.board[y][x] == nil {
            // A seki's shared liberties/eyes are exactly the empty points a
            // player naturally taps to mark it, but getGroup needs a stone
            // to flood-fill from — redirect to whichever neighboring point
            // has one. findSekiPartnerStones already pulls in the other
            // side of the seki from there, so it doesn't matter which
            // neighboring stone we land on.
            guard markMode == .seki else { return }
            let neighbors = [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
            guard let neighbor = neighbors.first(where: {
                $0.0 >= 0 && $0.0 < game.size && $0.1 >= 0 && $0.1 < game.size && game.board[$0.1][$0.0] != nil
            }) else { return }
            x = neighbor.0
            y = neighbor.1
        }
        let point = Point(x: x, y: y)
        var keys = Set(getGroup(game.board, point).map { "\($0.x),\($0.y)" })
        if markMode == .seki {
            keys.formUnion(findSekiPartnerStones(game.board, point).map { "\($0.x),\($0.y)" })
        }

        // A stone the person has decided about is no longer one to check.
        uncertainKeys.subtract(keys)

        // Two players marking together: the change goes to the server, and the
        // board follows the state that comes back — the same one the other
        // player is sent. The rule is the one below: a tap on a group with
        // any stone already marked unmarks the whole group.
        if isSharedScoring(game) {
            let inForce = markMode == .dead ? deadKeysInForce(game) : sekiKeysInForce(game)
            let unmark = keys.contains { inForce.contains($0) }
            let points = keys.compactMap(parsePointKey)
            let mode = markMode == .dead ? "dead" : "seki"
            Task { await sendScoringMarks(mode: mode, points: points, marked: !unmark) }
            return
        }

        switch markMode {
        case .dead:
            let alreadyMarked = keys.contains { pendingDeadKeys.contains($0) }
            for key in keys {
                if alreadyMarked {
                    pendingDeadKeys.remove(key)
                } else {
                    pendingDeadKeys.insert(key)
                }
            }
            if !alreadyMarked {
                pendingSekiKeys.subtract(keys)
            }
        case .seki:
            let alreadyMarked = keys.contains { pendingSekiKeys.contains($0) }
            for key in keys {
                if alreadyMarked {
                    pendingSekiKeys.remove(key)
                } else {
                    pendingSekiKeys.insert(key)
                }
            }
            if !alreadyMarked {
                pendingDeadKeys.subtract(keys)
            }
        }
    }

    private func sendScoringMarks(mode: String, points: [Point], marked: Bool) async {
        do {
            try await APIClient.setScoringMarks(gameId: gameId, mode: mode, points: points, marked: marked)
            await load(surfacingErrors: false)
        } catch {
            guard !APIClient.isCancellation(error) else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func finalizeScoring() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        // Between two players the tick says "I agree with this score", and
        // pressing it again takes that back; the game ends when both have.
        if let game, isSharedScoring(game) {
            do {
                _ = try await APIClient.confirmScoring(gameId: gameId, confirmed: !iHaveConfirmedScore(game))
                await load()
            } catch {
                errorMessage = error.localizedDescription
            }
            return
        }
        let deadPoints = pendingDeadKeys.compactMap(parsePointKey)
        let sekiPoints = pendingSekiKeys.compactMap(parsePointKey)
        do {
            _ = try await transport.finalizeScoring(gameId: gameId, deadPoints: deadPoints, sekiPoints: sekiPoints)
            notifyNearbyGuest()
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func reopenScoring() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let response = try await transport.reopenScoring(gameId: gameId)
            notifyNearbyGuest()
            if response.action == "confirmed" { showResultSheet = false }
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteGame() async {
        guard !isBusy else { return }
        isBusy = true
        // Set before issuing the request, not after it succeeds: the server
        // broadcasts the game-update event as part of handling the delete
        // request itself, so that push can reach this view's own live
        // socket before our own DELETE response even comes back — gating
        // only on success left that whole in-flight window uncovered,
        // exactly like the create-game race did for GameListView.
        isDeleted = true
        defer { isBusy = false }
        do {
            try await transport.deleteGame(gameId: gameId)
            // What was measured about it goes with it; there is nothing left
            // for it to be about.
            GameReviewStore.shared.delete(gameId)
            dismiss()
        } catch {
            isDeleted = false
            errorMessage = error.localizedDescription
        }
    }

    // Mirrors the filename server/src/server.ts's own SGF route suggests
    // via Content-Disposition — recomputed here since fetching as plain
    // text (rather than URLSession's download(for:), which would honor
    // that header for a saved file's name) doesn't pick it up on its own.
    // The same https://<host>/games/<id> address the app itself opens as a
    // Universal Link and the web client serves as a page, so a shared link
    // works for whoever receives it either way.
    private var gameLink: URL? {
        guard var components = URLComponents(string: "\(Config.baseURL.absoluteString)/games/\(gameId)") else {
            return nil
        }
        // The position being looked at, when it is not simply the end.
        // Both clients open ?move= where it says, so a link sent from a
        // review arrives at the move that prompted sending it rather than
        // at the finish, and whoever receives it sees what was meant.
        // The last move needs no parameter: it is where a finished game
        // opens of its own accord.
        if let reviewMoveNumber, let moves = history?.moves.count, reviewMoveNumber < moves - 1 {
            components.queryItems = [URLQueryItem(name: "move", value: String(reviewMoveNumber))]
        }
        return components.url
    }

    // What a shared note or mail is called: the game's own title when it
    // has one, the two players otherwise — the same fallback the game-list
    // row makes when a game is untitled.
    private var shareTitle: String {
        if let title = game?.title, !title.isEmpty {
            return title
        }
        let black = game?.blackUsername ?? String(localized: "Black")
        let white = game?.whiteUsername ?? String(localized: "White")
        return String(localized: "%@ vs %@", defaultValue: "\(black) vs \(white)")
    }

    // A quick note carries no move record, so an untitled game falls back
    // to when it started rather than to the players — the one detail that
    // still tells two otherwise identical notes apart.
    private var quickNoteTitle: String {
        if let title = game?.title, !title.isEmpty {
            return title
        }
        guard let game, let startedLine = startedLine(game) else { return shareTitle }
        return startedLine
    }

    private func exportSgf() async {
        do {
            let sgf = try await transport.sgf(gameId: gameId)
            let safeName = game?.title?
                .replacingOccurrences(of: "[^a-zA-Z0-9-_ ]", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            let filename = "\(safeName?.isEmpty == false ? safeName! : gameId).sgf"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
            try sgf.write(to: url, atomically: true, encoding: .utf8)
            gameShare = GameShare(
                sgfFileURL: url,
                sgfText: sgf,
                gameURL: gameLink,
                title: shareTitle,
                quickNoteTitle: quickNoteTitle
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func respondToInvite(accept: Bool) async {
        guard !isBusy else { return }
        isBusy = true
        // Rejecting deletes the game server-side, so set this before the
        // request goes out — same reasoning as deleteGame(): the server's
        // own broadcast can reach this view's live socket before the
        // response does, and without this a load() already in flight would
        // land on a 404 and flash a "Game not found" error right as this
        // view is popping.
        if !accept {
            isDeleted = true
            // The card goes now, not after the request and the pop: it
            // would otherwise still be on screen as the board slides away,
            // over the games list.
            isLeavingInvite = true
        }
        defer { isBusy = false }
        do {
            try await transport.respondToInvite(gameId: gameId, accept: accept)
            if accept {
                await load()
            } else {
                dismiss()
            }
        } catch {
            if !accept {
                isDeleted = false
                isLeavingInvite = false
            }
            errorMessage = error.localizedDescription
        }
    }

    // Server call is fire-and-forget on its side too — it just re-triggers
    // the computer's move generation and returns immediately, so the eventual
    // move (if any) still arrives the normal way, via the live socket
    // triggering a reload. No local busy/loading state: tapping this
    // repeatedly is harmless (see the server route's own comment) and
    // there's nothing here to visibly wait for either way.
    private func recomputeAiMove() async {
        do {
            try await transport.recomputeAiMove(gameId: gameId)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// Pass is filled with Color.primary (black in light mode, white in dark —
// i.e. always contrasting against the sheet's own background) with
// background-colored text; Resign is the same shape with the two colors
// swapped, plus a thin border so it stays visible against the sheet's own
// (matching) background color. A slightly-rounded rectangle rather than
// .bordered/.borderedProminent's pill shape, per request.
// The label of a .glassProminent button tinted .primary. That style does
// not invert its label colour for such a tint, so it has to be set by
// hand — and setting it to systemBackground unconditionally is what made
// a disabled Pass invisible in the light theme: the glass lightens when
// disabled while the text stayed white. Reading isEnabled here keeps the
// pair matched, and keeps the knowledge in one place rather than beside
// every .disabled() that governs it.

// Review navigation flanking the result button — 32pt, ~62% of that
// button's 52pt. A tap steps one move; a press and hold runs to the end of
// the game in that direction.
// What a shake does on a board, chosen in the game settings.
private enum ShakeAction: String {
    case none, cancelMove, openTitleTags
}

/// The move a continuation would start from, while the question of who
/// plays on is open. A type of its own because a sheet needs something
/// identifiable to be presented over, and the move number alone is not.
private struct SparringChoice: Identifiable {
    let id = UUID()
    let moveNumber: Int
}

private struct ReviewNavButton: View {
    let systemName: String
    let disabled: Bool
    let step: () -> Void
    let jump: () -> Void

    // A Button fires on release however long the press was, so without
    // this a long press would jump to the end of the game and then step
    // one move back off it. Set when the hold fires, consumed by the
    // release that follows it.
    @State private var didJump = false

    // The same switch and the same tick the graph above these buttons
    // makes: stepping to another move feels the same whether the move was
    // chosen on the curve or walked to with a chevron.
    @AppStorage("go-haptics") private var hapticsEnabled = true
    @State private var steps = 0

    var body: some View {
        let icon = Image(systemName: systemName)
            .font(.system(size: 17, weight: .semibold))
            .frame(width: Igo5.compactCircleDiameter, height: Igo5.compactCircleDiameter)
        Group {
            Button(action: tapped) { icon }
                .buttonStyle(.igo5GhostCircle)
        }
        .disabled(disabled)
        // simultaneousGesture rather than .onLongPressGesture: the latter
        // replaces the button's own press handling, taking its glass
        // response with it.
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4)
                // Cleared as each press begins: a hold released off the
                // button never reaches tapped(), and the flag would
                // otherwise sit set and swallow the next tap.
                .onChanged { _ in didJump = false }
                .onEnded { _ in
                    guard !disabled else { return }
                    didJump = true
                    jump()
                    steps += 1
                }
        )
        .sensoryFeedback(trigger: steps) { _, _ in hapticsEnabled ? .selection : nil }
    }

    private func tapped() {
        guard !didJump else {
            didJump = false
            return
        }
        step()
        // A chevron is only there to be pressed when there is somewhere to
        // go — it is disabled at either end of the game — so a press that
        // gets here has moved the board on a move.
        steps += 1
    }
}
