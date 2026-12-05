import SwiftUI

private enum AppTab: Hashable {
    case home
    case account
}

// Replaces the old direct GameListView root once logged in: a bottom tab
// bar with Home (the game list) and Account (the logged-in user's own
// profile) — icon-only per request, no text labels. Favourites had a tab
// of its own until they became a tag: the star beside the list's title
// filters by it, which is a filter on the list rather than a second list.
struct MainTabView: View {
    @Environment(SessionStore.self) private var session
    @Environment(DeepLinkRouter.self) private var deepLinkRouter
    @Environment(\.scenePhase) private var scenePhase
    @State private var syncTask: Task<Void, Never>?
    @State private var selectedTab: AppTab = .home
    // A /profile/<id> universal link can point at someone else's profile,
    // not just the signed-in user's own — pushed on top of the Account
    // tab's own (self) profile root via the same item-based navigation
    // pattern GameListView uses for game ids.
    @State private var linkedProfileId: String?
    @State private var quickGame = QuickGameStore()
    @State private var quickGameError: String?
    @State private var isCreatingQuickGame = false

    // Before iOS 26 the bar hangs a symbol from a baseline of its own, which
    // puts the person about 6 pt higher than the numeral beside it (a plain
    // image, centred in its box). Drawn into the same 26 pt box as the
    // numeral, the symbol lands on the same line.
    private var accountTabImage: Image {
        if #available(iOS 26.0, *) {
            return Image(systemName: "person")
        }
        let box = CGSize(width: 26, height: 26)
        let symbol = UIImage(
            systemName: "person.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 23, weight: .regular)
        )?.withRenderingMode(.alwaysTemplate)
        guard let symbol else { return Image(systemName: "person") }
        let centred = UIGraphicsImageRenderer(size: box).image { _ in
            symbol.draw(at: CGPoint(x: (box.width - symbol.size.width) / 2, y: (box.height - symbol.size.height) / 2))
        }
        return Image(uiImage: centred.withRenderingMode(.alwaysTemplate))
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            GameListView(isActiveTab: selectedTab == .home)
                // The app's own numeral rather than a house: the games
                // list is the app, and the icon says which app you are in.
                .tabItem { Image("TabHome") }
                .tag(AppTab.home)

            NavigationStack {
                Group {
                    if let myId = session.currentUser?.id {
                        ProfileView(userId: myId)
                    } else {
                        // Playing without an account: this tab is how to
                        // get one, or sign back in.
                        AuthView(offersOfflinePlay: false)
                    }
                }
                .navigationDestination(item: $linkedProfileId) { id in
                    ProfileView(userId: id)
                }
            }
            .tabItem { accountTabImage }
            .tag(AppTab.account)
        }
        .environment(quickGame)
        // The app's one shake detector. GameBoardView listens for the same
        // notification to open its Title & tags sheet; the two never
        // collide, since this one stands down while a board is open.
        .shakeSource()
        .onShake { Task { await startQuickGame() } }
        .task {
            guard session.currentUser != nil else { return }
            await quickGame.load()
        }
        .alert(
            "Couldn't start a game",
            isPresented: Binding(get: { quickGameError != nil }, set: { if !$0 { quickGameError = nil } })
        ) {
            Button("OK") { quickGameError = nil }
        } message: {
            Text(quickGameError ?? "")
        }
        // Paints the selection pill yellow; see TabSelectionTint for why
        // this cannot be done with .tint() or the appearance proxy.
        .task { TabSelectionTint.repaint() }
        .onChange(of: selectedTab) { _, _ in TabSelectionTint.repaint() }
        // Finished games played on this phone go up to the account by
        // themselves: when the app opens, when it comes back, when someone
        // signs in, and a minute after a game is seen to finish (the
        // minute is the publisher's own grace — see GamePublisher).
        .task { publishDueGames() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { publishDueGames() }
        }
        .onChange(of: session.currentUser?.id) { _, _ in publishDueGames() }
        .onReceive(NotificationCenter.default.publisher(for: .offlineGameFinished)) { _ in
            Task {
                try? await Task.sleep(nanoseconds: 65_000_000_000)
                publishDueGames()
            }
        }
        // A change to a game kept on this phone goes up a moment later, once
        // the person has stopped touching it (see GameSyncer).
        .onReceive(NotificationCenter.default.publisher(for: .offlineGameSaved)) { _ in
            guard session.features.sync == true else { return }
            syncTask?.cancel()
            syncTask = Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled else { return }
                publishDueGames()
            }
        }
        .task { consumeProfileDeepLink() }
        .onChange(of: deepLinkRouter.targetProfileId) { _, _ in consumeProfileDeepLink() }
        // GameListView (the Home tab) does the actual push onto its own
        // NavigationStack whenever targetGameId is set — but that stack is
        // invisible if Home isn't the selected tab (e.g. a push notification
        // tapped while sitting on Account/Profile), so this just makes sure
        // the tab bar actually shows it. Safe to run alongside GameListView's
        // own consumption of the same value: this only ever touches
        // selectedTab, never targetGameId itself.
        .onChange(of: deepLinkRouter.targetGameId) { _, newValue in
            if newValue != nil {
                selectedTab = .home
            }
        }
        // Same job for a quick action: GameListView acts on it, but only
        // while it is the tab on screen.
        .onChange(of: deepLinkRouter.pendingAction) { _, newValue in
            if newValue != nil {
                selectedTab = .home
            }
        }
        .task {
            if deepLinkRouter.pendingAction != nil {
                selectedTab = .home
            }
        }
    }

    // The one-open-short-game limits, the opponent's availability and whether
    // the saved opponent still accepts invitations are all decided by the
    // create endpoint, so a shake can legitimately fail — hence the alert
    // rather than silence. Routing through deepLinkRouter reuses the same
    // path a game link takes, including its pop-then-push handling.
    private func startQuickGame() async {
        guard !quickGame.isBoardOpen, !isCreatingQuickGame else { return }
        guard let preset = quickGame.inForce(signedIn: session.currentUser != nil), preset.shakeToPlay else { return }
        isCreatingQuickGame = true
        defer { isCreatingQuickGame = false }
        do {
            deepLinkRouter.targetGameId = try await quickGame.start(preset, username: session.currentUser?.username)
        } catch {
            quickGameError = error.localizedDescription
        }
    }

    private func publishDueGames() {
        guard session.currentUser != nil, !session.isOffline else { return }
        // A server that keeps games as they go replaces the one that only
        // takes them finished.
        if session.features.sync == true {
            let name = session.currentUser?.username
            Task { await GameSyncer.shared.sync(username: name) }
            return
        }
        let takesComputer = session.features.importOpponent == true
        Task { await GamePublisher.shared.publishDueGames(serverTakesComputer: takesComputer) }
    }

    private func consumeProfileDeepLink() {
        guard let id = deepLinkRouter.targetProfileId else { return }
        deepLinkRouter.targetProfileId = nil
        selectedTab = .account
        linkedProfileId = id
    }
}
