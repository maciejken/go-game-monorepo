import SwiftUI

struct GameListView: View {
    // Whether the Home tab is the one actually showing right now — a game
    // deep link must wait for this before pushing, otherwise the push
    // happens on an invisible NavigationStack (e.g. the app was
    // backgrounded on the Account tab and resumed via a push notification
    // tap) with nothing visible to show for it, and worse, pushing into a
    // NavigationStack that isn't part of the visible view hierarchy yet is
    // exactly the kind of state change that has corrupted this app's
    // navigation before. MainTabView passes this in and flips selectedTab
    // to .home whenever a game link arrives; that change flows down here
    // and re-triggers consumeDeepLink() once it's actually safe to push.
    let isActiveTab: Bool
    // Which server-side list this tab shows: "mine" (games you play in or
    // starred) for Home, "starred" for Favourites. Only the Home tab
    // creates games and consumes game deep links; everything else here is
    // the same list behaviour either way.
    // "mine" or "starred" — set by the star beside the title rather than
    // by which tab you are on, since Favourites no longer has one.
    @State private var scope: String = "mine"
    @Environment(DeepLinkRouter.self) private var deepLinkRouter
    @Environment(SessionStore.self) private var session
    @Environment(Connectivity.self) private var network
    // Holding Home's new-game button starts a game from the shake-to-play
    // preset, whether or not the gesture itself is switched on — a press is
    // an explicit ask, where a shake is one you might not have meant.
    @Environment(QuickGameStore.self) private var quickGame
    @State private var games: [GameSummary] = []
    @State private var hasMore = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var showNewGame = false
    // Whether the sheet about to open should skip the one-switch form. Set
    // at each of the two places that open it, so neither inherits the
    // other's answer.
    @State private var newGameCustomised = false
    @State private var selectedGameId: String?
    @State private var pendingGameId: String?
    @State private var searchText = ""
    // The debounced, long-enough-to-use form of searchText — what actually
    // gets sent. Keeping it separate means typing doesn't refetch on every
    // keystroke, and a 1-2 character query cleanly means "no filter"
    // rather than a request the server would ignore anyway.
    @State private var appliedSearch = ""
    // What the games on this device are filtered by: applied at once, with
    // no debounce, since it costs nothing to look through them (the server's
    // delay is for the server). With nobody signed in there is no minimum
    // length either.
    @State private var deviceSearch = ""
    @State private var isStartingQuickGame = false

    private var isHome: Bool { scope == "mine" }

    private static let pageSize = 20
    // Matches the server's own floor for ?q=.
    private static let minSearchLength = 3

    var body: some View {
        NavigationStack {
            // A plain Button (not NavigationLink) setting selectedGameId,
            // driving the same navigationDestination(item:) used for a
            // freshly created game — mixing NavigationLink's own push
            // mechanism with an item-based one on the same NavigationStack
            // is a known source of real instability (the stack repeatedly
            // appearing/disappearing right after a programmatic push/pop,
            // corrupting UIKit's navigation controller and silently
            // swallowing all touches on whatever's pushed next). One
            // mechanism for the whole stack avoids that entirely.
            //
            // The `selectedGameId == nil` guard additionally prevents a
            // second row's tap from starting a second push while the first
            // one is still mid-transition — device testing showed that
            // exact overlap (two navigation transitions colliding) is what
            // corrupts the stack, and RowButtonStyle's press feedback below
            // makes a first tap's success visible so there's less reason to
            // tap again while it's still animating.
            List {
                // Says why the list is short before anyone wonders where
                // their server games went.
                if session.currentUser == nil {
                    Text("Playing without an account — these games are saved on this device")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if network.isOffline {
                    OfflineNotice(message: String(localized: "Offline — showing games saved on this device"))
                }
                ForEach(games) { game in
                    Button {
                        guard selectedGameId == nil else { return }
                        selectedGameId = game.id
                    } label: {
                        HStack {
                            GameRowView(game: game)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowButtonStyle())
                    // Mirrors the web client's IntersectionObserver-on-a-
                    // sentinel approach with the plain SwiftUI equivalent:
                    // .onAppear on the last row fires exactly when it scrolls
                    // into view, whether that's from scrolling or because the
                    // page is short enough that it's already visible.
                    .onAppear {
                        if game.id == games.last?.id {
                            Task { await loadMore() }
                        }
                    }
                }
            }
            .overlay {
                if games.isEmpty && errorMessage == nil {
                    if !appliedSearch.isEmpty {
                        ContentUnavailableView.search(text: appliedSearch)
                    } else if isHome {
                        ContentUnavailableView("No games yet", systemImage: "circle.grid.cross")
                    } else {
                        ContentUnavailableView(
                            "No favourites yet",
                            systemImage: "star",
                            description: Text("Star a game from its Title & tags sheet to keep it here.")
                        )
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Group {
                    // A tap composes a new game, a press-and-hold starts the
                    // preset game outright. The two live on one button
                    // because they are the same errand. It stays while the
                    // list is filtered to favourites: the filter narrows
                    // what is shown, not what can be started.
                    //
                    // Regular (non-prominent) glass rather than
                    // .glassProminent — prominent fills the shape with a
                    // solid tint (accentColor blue by default), which is
                    // exactly the opaque look being replaced; regular
                    // glass is the translucent one, adaptive in both
                    // themes with no color of its own beyond what shows
                    // through it.
                    Button {
                        newGameCustomised = false
                        showNewGame = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.title2.weight(.semibold))
                            .frame(width: Igo5.heroCircleDiameter, height: Igo5.heroCircleDiameter)
                    }
                    .buttonStyle(.igo5GhostCircle)
                    .shadow(radius: 4, y: 2)
                }
                // On the Group, so it applies to whichever of the two
                // button bodies is built. simultaneousGesture so the
                // button keeps its own press behaviour and highlight.
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                        Task { await startQuickGame() }
                    }
                )
                // The press has no visible result until the game opens, so
                // the tap-back is what says "held long enough".
                .sensoryFeedback(.impact, trigger: isStartingQuickGame) { _, starting in starting }
                .padding(20)
            }
            // A pull means the same thing as the button in the offline
            // notice: try the server again. Lifting the flag is all it
            // takes — the load below is keyed on the attempt that raises,
            // so asking for it twice here would fetch the same page twice.
            .refreshable {
                if network.isOffline {
                    network.retry()
                } else {
                    await loadGames()
                }
            }
            // task(id:) already runs once on appear and again whenever the
            // scope changes, so a plain .task beside it would just fetch
            // the same list twice every time this view appeared.
            // network.attempt rides along so the list reloads when the
            // path returns or Try again is pressed. Folded into this id
            // rather than given a .task of its own, which would fetch the
            // same list twice on every appearance.
            .task(id: ListLoad(scope: scope, attempt: network.attempt)) { await loadGames() }
            // Players are only searched on the server: a game kept on this
            // device has just the person and the computer. So the hint says
            // so wherever only those are listed: with nobody signed in, or
            // with the server out of reach.
            .searchable(
                text: $searchText,
                prompt: session.currentUser == nil || network.isOffline
                    ? LocalizedStringKey("Search titles, tags")
                    : LocalizedStringKey("Search titles, players, tags")
            )
            // The field scrolls with the list rather than collapsing into a
            // toolbar magnifying glass. It was the glass until
            // .searchToolbarBehavior(.minimize) turned out to need three
            // taps on the clear button to dismiss — the first two
            // re-expanded it — which bisecting pinned on that modifier
            // rather than on anything here. Worth revisiting if a later
            // iOS fixes it; the glass stayed reachable at any scroll
            // position, which this does not.
            // Debounced the same way the web client's search input is: the
            // task restarts on every keystroke, and only the last one
            // survives the sleep to actually apply the query.
            .task(id: searchText) {
                let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                // Signed in, the server's own floor applies to the whole
                // list so a short query doesn't filter only half of it;
                // with nobody signed in these are the whole list.
                let local = session.currentUser == nil || query.count >= Self.minSearchLength ? query : ""
                if local != deviceSearch {
                    deviceSearch = local
                    games = merged(serverGames: games.filter { !isOfflineGameId($0.id) })
                }
                let next = query.count >= Self.minSearchLength ? query : ""
                guard next != appliedSearch else { return }
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                appliedSearch = next
                await loadGames()
            }
            // Catches a universal-link target set before this view even
            // existed (cold launch, or arriving while the auth screen was
            // still showing) — a fresh GameListView only gets created once
            // the session check settles, so .task's one-time run at that
            // point is exactly when a link received earlier needs picking
            // up. .onChange below covers a link arriving after that.
            .task { consumeDeepLink() }
            .onChange(of: deepLinkRouter.targetGameId) { _, _ in consumeDeepLink() }
            // Both home-screen quick actions land here, because both of
            // them end on this tab anyway — one opens the form, the other
            // the game it creates.
            .task { consumeQuickAction() }
            .onChange(of: deepLinkRouter.pendingAction) { _, _ in consumeQuickAction() }
            .onChange(of: isActiveTab) { _, active in
                if active {
                    consumeDeepLink()
                    // MainTabView switches to this tab when an action
                    // arrives, so the action often lands while the tab is
                    // still the other one — without this it would sit
                    // unconsumed for good.
                    consumeQuickAction()
                }
            }
            // No live socket here on purpose: this list used to hold one on
            // /ws/games, but re-assigning `games` while a game was pushed,
            // a sheet was open, or a create was mid-flight could tear down
            // the whole NavigationStack (an iOS 26 SwiftUI regression,
            // confirmed on-device), so it had to be gated into skipping
            // exactly the moments anything was happening. What was left
            // only refreshed a list nobody was looking away from anyway —
            // .task on appear plus pull-to-refresh cover that case without
            // the socket's reconnect churn or its navigation hazard.
            // The title says which list this is, because the star alone is
            // easy to miss — and an empty favourites list under "Your
            // Games" reads as "you have no games".
            .navigationTitle(isHome ? Text("Your Games") : Text("Favourites"))
            // The board hides the tab bar for itself (GameBoardView), and
            // the bar is meant to come back when it is popped. On a phone it
            // sometimes did not — after leaving the app with a board open
            // and returning — leaving the list without it until another
            // board was opened and closed. So the list states it too, from
            // the same selection that drives the push: when no board is
            // selected, the bar is visible, said again at the moment of the
            // pop instead of relying on the board's modifier to be undone.
            .toolbar(selectedGameId == nil ? .visible : .hidden, for: .tabBar)
            .toolbar {
                // Stars live on the server, so there is nothing to
                // filter by without an account.
                if session.currentUser != nil {
                    ToolbarItem(placement: .topBarTrailing) { favouritesFilterButton }
                }
            }
            .navigationDestination(item: $selectedGameId) { gameId in
                GameBoardView(gameId: gameId)
                    // A board opened from a push notification and left with
                    // the header's back button (not the edge swipe) was
                    // popped without the stack clearing its selection. The
                    // list then still counted a board as open: row taps were
                    // refused, and the tab bar stayed hidden. The board
                    // saying so itself does not depend on the stack.
                    .onDisappear {
                        if selectedGameId == gameId { selectedGameId = nil }
                    }
            }
            // onDismiss defers navigating until the sheet's dismiss animation
            // has actually finished — setting selectedGameId in the same
            // tick as showNewGame = false races the sheet dismiss against
            // the navigationDestination(item:) push.
            .sheet(isPresented: $showNewGame, onDismiss: {
                if let pendingGameId {
                    selectedGameId = pendingGameId
                    self.pendingGameId = nil
                }
            }) {
                NewGameView(startsCustomised: newGameCustomised) { gameId in
                    pendingGameId = gameId
                    showNewGame = false
                }
            }
            .alert(
                "Couldn't load games",
                isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
            ) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    // Filled only while the filter is on: the star says what the list is
    // showing, not what it could show.
    private var favouritesFilterButton: some View {
        Button {
            scope = isHome ? "starred" : "mine"
        } label: {
            Image(systemName: isHome ? "star" : "star.fill")
                .foregroundStyle(isHome ? Color.secondary : Color.yellow)
        }
        .accessibilityLabel("Show favourites only")
    }

    // Pushes onto this tab's own stack rather than routing through the
    // deep-link router as a shake does: the press happened here, so there's
    // no reason to move the user to Home first.
    private func startQuickGame() async {
        guard !isStartingQuickGame else { return }
        isStartingQuickGame = true
        defer { isStartingQuickGame = false }
        let signedIn = session.currentUser != nil
        // Nobody signed in: the phone's own preset, nothing to fetch.
        if signedIn, quickGame.preset == nil {
            await quickGame.load()
        }
        guard let preset = quickGame.inForce(signedIn: signedIn) else {
            errorMessage = "Couldn't load your quick game preset."
            return
        }
        do {
            let gameId = try await quickGame.start(preset, username: session.currentUser?.username)
            await loadGames()
            selectedGameId = gameId
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // Resets back to page one — used for the initial load, pull-to-refresh,
    // and every live-socket-triggered reload. Simpler than merging updates
    // into whatever pages are currently loaded, at the cost of losing
    // scroll-loaded pages on those refreshes — mirrors Home.tsx's refresh.
    private func loadGames() async {
        // No account, nothing to ask for: the device's own games are the
        // whole list, and a request would only come back 401.
        guard session.currentUser != nil else {
            games = merged(serverGames: [])
            hasMore = false
            errorMessage = nil
            return
        }
        // The server is known to be away — by this screen or by another
        // one. The device's games are the list until that changes, and it
        // changing is what raises network.attempt and brings us back here.
        guard !network.isOffline else {
            games = merged(serverGames: [])
            hasMore = false
            errorMessage = nil
            return
        }
        do {
            // withRetry absorbs a transient failure (e.g. the network still
            // recovering right after resuming from background, which a
            // push-notification-driven open makes fairly common) instead of
            // flashing this screen's error alert for something that
            // resolves itself a couple of seconds later.
            let page = try await APIClient.withRetry {
                try await APIClient.games(scope: scope, limit: Self.pageSize, offset: 0, query: appliedSearch)
            }
            games = merged(serverGames: page.games)
            hasMore = page.hasMore
            errorMessage = nil
        } catch {
            // Leaving this screen mid-load cancels the task; the cancelled
            // request isn't something to alert anyone about.
            guard !APIClient.isCancellation(error) else { return }
            // The server being unreachable is exactly when offline games
            // matter, so they are still listed — the error says the rest of
            // the list is missing, it doesn't hide what the device has.
            games = merged(serverGames: [])
            hasMore = false
            // Being offline isn't a failure to report: the banner says the
            // rest of the list is missing, without an alert on every
            // refresh. Anything else the server says still gets one.
            if APIClient.isUnreachable(error) {
                errorMessage = nil
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    // Offline games live on the device, so they are not a page the server
    // can send: they are merged in here, newest first, and left out of the
    // favourites filter, since a star is a row on the server.
    private func merged(serverGames: [GameSummary]) -> [GameSummary] {
        guard isHome else { return serverGames }
        let local = OfflineGameStore.shared.all()
        let offline = local
            // A published game is in the list twice otherwise. The device's
            // copy is what's left when the server can't be reached, so it
            // is hidden rather than dropped.
            .filter { network.isOffline || session.currentUser == nil || $0.publishedGameId == nil }
            .filter { deviceSearch.isEmpty || $0.matches(deviceSearch) }
            .map(\.summary)
        // By when each game started, matching the order the server pages
        // in — a game last moved in an hour ago is not a newer game, and
        // sorting by that made the list jump about as games were played.
        return (offline + serverGames).sorted { $0.createdAt > $1.createdAt }
    }

    private func loadMore() async {
        // Scrolling to the bottom is a request like any other, so it asks
        // nothing of a server already known to be away. hasMore is false
        // while offline anyway — this is for the server faulting after a
        // page had already been read.
        guard hasMore, !isLoadingMore, !network.isOffline else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await APIClient.games(
                scope: scope, limit: Self.pageSize, offset: games.count, query: appliedSearch
            )
            games.append(contentsOf: page.games.filter { summary in !games.contains { $0.id == summary.id } })
            hasMore = page.hasMore
        } catch {
            guard !APIClient.isCancellation(error) else { return }
            // The banner above says the rest of the list is missing, so an
            // alert saying it again is one too many — the same reading of
            // unreachable that the first page takes.
            guard !APIClient.isUnreachable(error) else {
                hasMore = false
                return
            }
            errorMessage = error.localizedDescription
        }
    }

    // pendingGameId/showNewGame still gate this — pushing into a deep-linked
    // game while the create-game flow is mid-flight is exactly the kind of
    // overlapping push that corrupts this NavigationStack. A game already
    // open (selectedGameId non-nil) is handled by popping it first and
    // pushing the new id after a short delay, rather than assigning the new
    // id directly: confirmed on-device that navigationDestination(item:)
    // does NOT refresh its pushed content for a non-nil-to-different-non-nil
    // change — selectedGameId updates correctly (visible in logging) but the
    // screen keeps showing the old game. Popping to nil first forces an
    // actual pop; the delay stands in for the "wait until the transition
    // has actually finished" a sheet's onDismiss gives for free but a plain
    // stack pop has no equivalent callback for.
    private func consumeQuickAction() {
        guard let action = deepLinkRouter.pendingAction else { return }
        // Progress opens on the Account tab, and MainTabView consumes it
        // there. Returning before the line that clears it matters: this
        // list is still the tab on screen at the moment the action
        // arrives, and clearing it here would leave nothing to act on.
        guard action != .progress else { return }
        // Unlike a game link, neither action cares which way the list is
        // filtered — only that this tab is the one on screen to show the
        // sheet or the new game on.
        guard isActiveTab else { return }
        deepLinkRouter.pendingAction = nil
        switch action {
        case .progress:
            break // Returned above; the switch has to name it all the same.
        case .newGame:
            // Expanded, unlike the + button's: the menu it comes from
            // offers the quick game on the line above, so whoever picked
            // this line picked the settings.
            newGameCustomised = true
            showNewGame = true
        case .quickGame:
            // The same call the lightning button makes, errors and all:
            // a preset that won't load is as likely from here as from a
            // press, and says so the same way.
            Task { await startQuickGame() }
        }
    }

    private func consumeDeepLink() {
        guard let id = deepLinkRouter.targetGameId else { return }
        // MainTabView switches to Home for a game link; this waits until it
        // is the tab on screen. The favourites filter narrows what the list
        // shows, not which games can be opened.
        guard isActiveTab else { return }
        guard pendingGameId == nil, !showNewGame else { return }
        guard selectedGameId != id else { return }
        deepLinkRouter.targetGameId = nil
        if selectedGameId != nil {
            selectedGameId = nil
            Task {
                try? await Task.sleep(nanoseconds: 500_000_000)
                // Only apply if nothing else claimed the now-empty slot
                // during the delay (e.g. a row tap) — avoids clobbering an
                // unrelated navigation that happened to start in that window.
                if selectedGameId == nil {
                    selectedGameId = id
                }
            }
        } else {
            selectedGameId = id
        }
    }
}

// What a fresh page of the list depends on: which scope is shown, and
// whether the server has become worth asking since the last one.
private struct ListLoad: Equatable {
    let scope: String
    let attempt: Int
}

// searchToolbarBehavior is iOS 26+, and there's no pre-26 equivalent —
// older versions simply keep the always-visible field.
// Gives a row a visible press highlight — .plain alone gives zero visual
// feedback on tap, which made it easy to tap twice (once out of
// uncertainty whether the first tap registered) and collide two navigation
// transitions together.
private struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.primary.opacity(0.08) : Color.clear)
    }
}
