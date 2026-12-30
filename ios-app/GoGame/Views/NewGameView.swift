import SwiftUI
import UIKit

// Native Form port of client/src/pages/Home.tsx's new-game modal — the web
// version uses hand-built range sliders with tick marks; SwiftUI's own
// Picker/Stepper cover the same fields with standard iOS controls instead.
private struct ExplainerHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct NewGameView: View {
    /// Opens with the full form rather than the one switch, even when a
    /// quick game is saved. What the icon's New game action asks for: the
    /// quick game has an action of its own right above it in that menu, so
    /// reaching for this one is reaching for the settings.
    var startsCustomised = false
    var onCreated: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @Environment(Connectivity.self) private var network
    @Environment(QuickGameStore.self) private var quickGame

    @State private var title = ""
    // The settings below are stand-ins, not defaults: seedFromPreset
    // replaces every one of them with the quick game's own as the sheet
    // appears. They are what the form shows only in the moment before a
    // preset has been fetched.
    @State private var mode = "remote" // "offline" | "nearby" | "local" | "remote" | "computer"
    // Without an account there is nothing else to pick, and the picker
    // shows only these two.
    // Nearby games come in two halves: one device offers the game, the
    // other joins it.
    @State private var nearbyRole = "host" // "host" | "join"
    @State private var guest = NearbyGuest()
    @State private var boardSize = 19
    @State private var handicap = 0
    @State private var komi: Double = 6.5
    @State private var timeControl = "unlimited" // "standard" | "correspondence" | "unlimited"
    @State private var opponentUsername = ""
    @State private var color = "black" // "black" | "white" | "random"
    // KataGo, played by the app on this device: the same opponent whether
    // or not anyone is signed in.
    @State private var computerRank = KataGo.defaultRank
    @State private var isCreating = false
    @State private var errorMessage: String?
    // A create-game failure specific to the opponent field (not found,
    // opted out of invitations, self-invite) — shown under that field
    // rather than the form's generic error, and cleared as soon as the
    // username changes rather than lingering until the next submit.
    @State private var opponentError: String?
    @State private var usernameSearchTask: Task<Void, Never>?
    @State private var usernameSuggestions: [APIClient.UsernameSearchResult] = []
    // The name last chosen from the suggestions. Filling it in changes the
    // field like typing does, and searching for it would put the list back
    // under a field that has just been answered — see the onChange below.
    @State private var pickedUsername: String?
    // Saves this form as the quick game preset when the game is created.
    // Whether a shake then starts one is the preset's own switch, in the
    // profile: saving settings and binding a gesture to them are two
    // decisions, and this sheet only makes the first.
    @State private var saveAsPreset = false
    @State private var tags: [String] = []
    // Which of them is the arena. Its own field, as it is on a game: one at
    // most, and a game cannot be in two.
    @State private var arena: String?
    // Whether the preset's settings have been put into the form yet.
    @State private var seeded = false
    // Turned on to leave the one-switch form for the full one.
    @State private var customising = false
    // The short sheet is the switch row and the bars around it (this scales
    // with text size) plus the explainer, whose height is measured because
    // a translation can wrap it onto more lines.
    @ScaledMetric(relativeTo: .body) private var compactSheetBase: CGFloat = 150
    @State private var explainerHeight: CGFloat = 40
    private var compactSheetHeight: CGFloat { compactSheetBase + explainerHeight }

    private var isSignedIn: Bool { session.currentUser != nil }

    /// Whether a game the server keeps can be started at all right now. An
    /// unreachable server counts as much as no account: the remembered
    /// session is still here, so isSignedIn stays true, but nothing can be
    /// asked of it. Offering those modes anyway only gets as far as the
    /// Create button and a network error.
    private var canPlayOnServer: Bool { isSignedIn && !network.isOffline }

    // Whether there is a quick game that can be started right now. Not
    // whether a shake would start one: that switch is the gesture's, and
    // turning the gesture off is no reason to stop offering the settings
    // it was saved with. It used to be read here as "a preset was saved
    // on purpose", because the server hands a default to every account
    // and that flag was the only thing telling the two apart — but it
    // answered the wrong question, and the default is a game worth
    // starting anyway.
    private var canUsePreset: Bool {
        guard let preset = quickGame.inForce(signedIn: isSignedIn) else { return false }
        // A game this phone plays itself needs nothing but the app, and
        // the networks when it is the computer it plays against.
        if preset.isOnDevice {
            return preset.mode != "computer" || ComputerOpponent.isAvailable
        }
        // A game the server plays needs the server, and somebody signed in
        // to play it as.
        return canPlayOnServer
    }
    private var fromPreset: Bool { canUsePreset && !customising }

    private func setCustomising(_ value: Bool) {
        errorMessage = nil
        withAnimation(.smooth) { customising = value }
    }

    private static let boardSizes = [9, 13, 19]

    private var maxHandicap: Int { boardSize == 19 ? 9 : 5 }
    private var handicapOptions: [Int] { [0] + Array(2...maxHandicap) }
    private var komiOptions: [Double] { handicap > 0 ? [0.5, 0] : [6.5, 5.5, 0.5, 0] }

    var body: some View {
        NavigationStack {
            Form {
                // One switch and nothing else when a quick game was saved: the
                // sheet stays short, and turning the switch off gives the
                // rest of the form (and the full sheet) back.
                if canUsePreset {
                    Section {
                        Toggle("Start my quick game", isOn: Binding(
                            get: { fromPreset },
                            set: { setCustomising(!$0) }
                        ))
                        if fromPreset, let errorMessage {
                            Text(errorMessage).foregroundStyle(.red)
                        }
                    } footer: {
                        Text("Starts a game with your quick game settings. Turn this off to choose the settings yourself.")
                            .background(GeometryReader { proxy in
                                Color.clear.preference(key: ExplainerHeightKey.self, value: proxy.size.height)
                            })
                    }
                }

                if !fromPreset {
                    Section {
                        TextField("Title (optional)", text: $title)
                        if !tags.isEmpty {
                            FlowLayout(spacing: 6) {
                                ForEach(tags, id: \.self) { tag in
                                    TagChip(tag: tag, isArena: arena?.caseInsensitiveCompare(tag) == .orderedSame) {
                                        tags.removeAll { $0 == tag }
                                        if arena?.caseInsensitiveCompare(tag) == .orderedSame { arena = nil }
                                    }
                                }
                            }
                        }
                        // The same picker the game's own Title & tags sheet
                        // uses. Without the move action: the vocabulary is
                        // reachable from a game that exists, and a form that
                        // may be cancelled is no place to change it.
                        TagPicker(
                            selected: tags,
                            arena: arena,
                            isOnDevice: QuickGamePreset.deviceModes.contains(mode)
                        ) { tag, kind in addTag(tag, kind: kind) }
                            // Without this the row separator is inset to
                            // wherever SwiftUI thinks the row's content starts,
                            // which leaves a stub of a line rather than a
                            // full-width rule like every other row.
                            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                        Picker("Mode", selection: $mode) {
                            // The first two are games the server keeps: a
                            // local game belongs to an account, and a remote
                            // one needs somebody to invite.
                            if canPlayOnServer {
                                Text("Local").tag("local")
                                Text("Remote").tag("remote")
                            }
                            // KataGo comes from the app, not the server: the
                            // networks are in it, so it needs no account and
                            // no network. Absent from a build made without
                            // them.
                            if ComputerOpponent.isAvailable {
                                Text("Vs. Computer (KataGo)").tag("computer")
                            }
                            Text("Offline").tag("offline")
                            Text("Nearby").tag("nearby")
                        }
                        .onChange(of: mode) { _, newMode in
                            if newMode == "nearby" && nearbyRole == "join" {
                                guest.startLooking(as: playerName)
                            } else {
                                guest.stop()
                            }
                            if newMode != "remote" {
                                usernameSuggestions = []
                                opponentError = nil
                            }
                            dropCorrespondenceOnDevice()
                        }
                        if mode == "computer" {
                            Picker("KataGo rank", selection: $computerRank) {
                                ForEach(KataGo.ranks, id: \.self) { rank in
                                    Text(KataGo.name(rank)).tag(rank)
                                }
                            }
                        }
                        // Effectively only ever populated by a creation failure
                        // (see create()'s catch below), so it belongs right
                        // under the control that caused it rather than at the
                        // bottom of an unrelated form.
                        if let errorMessage {
                            Text(errorMessage).foregroundStyle(.red)
                        }
                        if mode == "remote" {
                            TextField("Opponent username", text: $opponentUsername)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .onChange(of: opponentUsername) { _, newValue in
                                    usernameSearchTask?.cancel()
                                    opponentError = nil
                                    let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !trimmed.isEmpty else { return }
                                    // Any non-empty query is sent — the server
                                    // itself narrows a 1-2 character query to
                                    // recent opponents rather than the whole
                                    // user base, only searching everyone once
                                    // there's a 3rd character. Debounced
                                    // lightly, since it drives a list that
                                    // appears while typing.
                                    // A name that was just picked is not a question,
                                    // so it is not searched for; the next edit is.
                                    if let picked = pickedUsername {
                                        if picked == trimmed { return }
                                        pickedUsername = nil
                                    }
                                    usernameSearchTask = Task {
                                        try? await Task.sleep(nanoseconds: 300_000_000)
                                        guard !Task.isCancelled else { return }
                                        usernameSuggestions = (try? await APIClient.searchUsernames(query: trimmed)) ?? []
                                    }
                                }
                            ForEach(usernameSuggestions, id: \.username) { suggestion in
                                Button {
                                    selectSuggestion(suggestion)
                                } label: {
                                    HStack {
                                        Text(suggestion.username)
                                        if suggestion.isAi {
                                            Text("(computer)").foregroundStyle(.secondary)
                                        } else if suggestion.username == session.currentUser?.username {
                                            Text("(you)").foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .foregroundStyle(.primary)
                            }
                            if let opponentError {
                                Text(opponentError).foregroundStyle(.red)
                            }
                        }
                    }

                    if mode == "remote" || mode == "computer" || (mode == "nearby" && nearbyRole == "host") {
                        Section("Your color") {
                            Picker("Color", selection: $color) {
                                Text("Black").tag("black")
                                Text("White").tag("white")
                                Text("Random").tag("random")
                            }
                            .pickerStyle(.segmented)
                        }
                    }

                    Section("Board") {
                        Picker("Size", selection: $boardSize) {
                            ForEach(Self.boardSizes, id: \.self) { size in
                                Text("\(size)\u{00D7}\(size)").tag(size)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: boardSize) { _, newSize in
                            let newMax = newSize == 19 ? 9 : 5
                            if handicap > newMax { handicap = newMax }
                        }

                        Picker("Handicap", selection: $handicap) {
                            ForEach(handicapOptions, id: \.self) { h in
                                Text(h == 0 ? "None" : "\(h)").tag(h)
                            }
                        }
                        .onChange(of: handicap) { _, newHandicap in
                            if newHandicap > 0 && !komiOptions.contains(komi) { komi = 0.5 }
                        }

                        Picker("Komi", selection: $komi) {
                            ForEach(komiOptions, id: \.self) { option in
                                Text(formatKomi(option)).tag(option)
                            }
                        }
                    }

                    if mode == "nearby" {
                        Section("Nearby") {
                            Picker("Nearby", selection: $nearbyRole) {
                                Text("Host a game").tag("host")
                                Text("Join a game").tag("join")
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .onChange(of: nearbyRole) { _, role in
                                if role == "join" {
                                    guest.startLooking(as: playerName)
                                } else {
                                    guest.stop()
                                }
                            }

                            if nearbyRole == "join" {
                                nearbyJoinRows
                            }
                        }
                    }

                    // No section header: the picker's own label already says
                    // "Time control", and the two read as a stutter.
                    Section {
                        Picker("Time control", selection: $timeControl) {
                            Text("10 minutes").tag("standard")
                            // A day a move is for a game whose other side is
                            // somewhere else, on their own device. Nothing
                            // this phone keeps is like that — the players
                            // share the one screen, or KataGo answers in a
                            // second — so it isn't offered there.
                            if !QuickGamePreset.deviceModes.contains(mode) {
                                Text("24h per move").tag("correspondence")
                            }
                            Text("Unlimited").tag("unlimited")
                        }
                    }

                    // Every mode can be kept somewhere now — the phone's
                    // own games on the phone, the server's on the account —
                    // so there is no mode this switch has to be withheld for.
                    Section {
                        Toggle("Save as preset", isOn: $saveAsPreset)
                    } footer: {
                        Text("Saves these settings as your quick game preset when the game starts. Whether a shake starts one is the preset's own switch.")
                    }
                }
            }
            .onPreferenceChange(ExplainerHeightKey.self) { explainerHeight = $0 }
            // Joining is the guest's "Start": the board opens as soon as
            // the host lets it in.
            .onChange(of: guest.phase) { _, phase in
                if case let .joined(gameId) = phase {
                    onCreated(gameId)
                }
            }
            .onDisappear {
                // Browsing stops with the sheet, but a game that was
                // actually joined keeps its connection — the board it just
                // opened is playing over it.
                if case .joined = guest.phase { return }
                guest.stop()
            }
            .onAppear(perform: seedFromPreset)
            .scrollDismissesKeyboard(.interactively)
            .keyboardDoneButton()
            .navigationTitle("New Game")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if mode != "nearby" || nearbyRole == "host" {
                        Button("Start") { Task { await create() } }
                            .disabled(isCreating)
                    }
                }
            }
        }
        // Both sizes stay available and the switch picks between them, so
        // the sheet grows and shrinks as one motion with the form instead
        // of jumping when the list of sizes changes. Dragging the sheet is
        // the switch by another hand: up turns it off, down turns it on.
        // Where the preset can't be started there is no short size, and
        // pulling down closes the sheet.
        .presentationDetents(
            canUsePreset ? [.height(compactSheetHeight), .large] : [.large],
            selection: Binding(
                get: { fromPreset ? .height(compactSheetHeight) : .large },
                set: { detent in
                    if detent == .large {
                        if fromPreset { setCustomising(true) }
                    } else if !fromPreset && canUsePreset {
                        setCustomising(false)
                    }
                }
            )
        )
    }

    // What the other device shows this player as. The remembered session's
    // name when there is one, the device's own name otherwise — a game
    // offered by "iPhone" is still easier to pick out of a list than one
    // offered by nobody.
    private var playerName: String {
        if let username = session.currentUser?.username, !username.isEmpty {
            return username
        }
        return UIDevice.current.name
    }

    @ViewBuilder
    private var nearbyJoinRows: some View {
        switch guest.phase {
        case .joining:
            HStack(spacing: 8) {
                ProgressView()
                Text("Joining…")
            }
        case let .failed(reason):
            Text(reason).foregroundStyle(.red)
        default:
            if guest.games.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Looking for games nearby…")
                }
            } else {
                ForEach(guest.games) { game in
                    Button {
                        guest.join(game)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(game.title ?? game.hostName)
                            Text(nearbyGameSummary(game))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func nearbyGameSummary(_ game: NearbyGame) -> String {
        let colour = game.yourColor == .black ? String(localized: "Black") : String(localized: "White")
        var parts = [game.hostName, "\(game.size)×\(game.size)"]
        if game.handicap > 0 {
            parts.append(String(format: String(localized: "handicap %lld"), game.handicap))
        }
        parts.append(String(format: String(localized: "you play %@"), colour))
        return parts.joined(separator: " · ")
    }

    // Saved only once the game itself was created, so a form that the
    // server rejected can't become the preset. A failure here is silent:
    // the game exists either way, and the preset is a convenience.
    // Where a preset goes is decided by the game, not by who is signed
    // in: the phone keeps the games it plays itself, the account keeps the
    // games the server plays. Saving one clears the other, so only ever
    // one of them is the quick game.
    private func saveQuickPreset(opponent: String) async {
        let preset = formPreset(opponent: opponent)
        guard !preset.isOnDevice else {
            quickGame.saveDevice(preset)
            return
        }
        guard let saved = try? await APIClient.setQuickGamePreset(preset) else { return }
        quickGame.preset = saved
        // After the save, not before: a refused preset should leave the
        // phone's own quick game where it was.
        quickGame.clearDevice()
    }

    // The form as a preset: what the quick game is, and what the games
    // kept on this phone are made from.
    private func formPreset(opponent: String) -> QuickGamePreset {
        QuickGamePreset(
            mode: mode,
            size: boardSize,
            handicap: handicap,
            komi: komi,
            timeControl: timeControl == "unlimited" ? nil : timeControl,
            katagoRank: mode == "computer" ? computerRank : nil,
            color: color,
            opponentUsername: mode == "remote" ? opponent : nil,
            arena: arena,
            // Carried over rather than set: this sheet changes what the
            // quick game is, not whether a shake starts it.
            shakeToPlay: quickGame.inForce(signedIn: isSignedIn)?.shakeToPlay ?? false
        )
    }

    // Trim, dedupe and cap here so the list on screen matches what will be
    // sent; the server still has the last word on a tag's charset and
    // length, and quietly drops anything it won't store.
    // Kept here rather than sent anywhere: the game is created with these
    // in one request, so until then they are just a list.
    private func addTag(_ raw: String, kind: TagKind) -> Bool {
        // A game kept on this phone has nobody to refuse a tag later, so
        // the server's rules are applied here.
        let tag = QuickGamePreset.deviceModes.contains(mode)
            ? (OfflineGameStore.cleanTag(raw) ?? "")
            : raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty, tags.count < 12 else { return false }
        // The picker offers no second arena while one is held, so this is
        // the belt to that brace rather than a refusal anybody will meet.
        guard kind != .arena || arena == nil else { return false }
        if !tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            tags.append(tag)
        }
        if kind == .arena {
            arena = tag
        }
        return true
    }

    // What the form starts as: the quick game's own settings. Turning the
    // switch off, or pulling the sheet up, then shows the game that was
    // about to be started rather than a form of stock defaults, and the
    // settings are a starting point to change instead of a form to fill
    // in. The preset is the one thing the person has said about what game
    // they like, so it is the only thing this reads — a form that guessed
    // from anything else was guessing.
    //
    // Once, because the sheet is a form that is being filled in: a second
    // appearance must not wipe what has been typed into it. Before the
    // first fetch lands there is nothing to seed from and the stock
    // defaults stand, which is the state the whole form used to open in.
    private func seedFromPreset() {
        guard !seeded, let preset = quickGame.inForce(signedIn: isSignedIn) else { return }
        seeded = true
        // Before the fields, so that what follows fills a form that is
        // already open. The settings are seeded either way: they are the
        // starting point for customising, not just what a quick game runs.
        customising = startsCustomised
        mode = startableMode(preset.mode)
        // In this order on purpose: the board's size caps the handicap,
        // and the handicap decides which komi are offered, so each of the
        // three corrects the next as it is set. A preset's own numbers
        // already agree — the server holds a saved one to these same
        // rules, and the form that wrote it to the pickers — so setting
        // them in the order the rules run leaves them as they were saved.
        boardSize = preset.size
        handicap = preset.handicap
        komi = preset.komi
        timeControl = preset.timeControlName
        dropCorrespondenceOnDevice()
        color = preset.color
        computerRank = preset.katagoRank ?? KataGo.defaultRank
        opponentUsername = preset.opponentUsername ?? ""
        tags = preset.arena.map { [$0] } ?? []
        arena = preset.arena
    }

    /// The preset's mode, or the nearest thing this phone can start right
    /// now: a game the server keeps needs somebody signed in, and the
    /// computer needs the networks to be in the build. Offline is what is
    /// left, and it needs nothing at all. This is which games can be
    /// played, not which settings to open with — the only question the
    /// preset cannot answer for itself.
    // 24h a move is only offered for the games the server keeps (see the
    // picker), so a mode that leaves it behind leaves the setting behind
    // too — a preset saved with it included.
    private func dropCorrespondenceOnDevice() {
        guard QuickGamePreset.deviceModes.contains(mode), timeControl == "correspondence" else { return }
        timeControl = "unlimited"
    }

    private func startableMode(_ mode: String) -> String {
        guard QuickGamePreset.deviceModes.contains(mode) else {
            return canPlayOnServer ? mode : "offline"
        }
        return mode == "computer" && !ComputerOpponent.isAvailable ? "offline" : mode
    }

    // Selecting the computer's or your own username switches mode instead
    // of filling in an opponent — those aren't real remote opponents, and
    // assigning `mode` re-triggers its own .onChange above, unlike a route
    // that skipped straight to creating the game.
    private func selectSuggestion(_ suggestion: APIClient.UsernameSearchResult) {
        usernameSuggestions = []
        opponentError = nil
        if suggestion.isAi {
            opponentUsername = ""
            // Choosing KataGo chooses its mode — unless this build cannot play
            // it (it is played on the phone). GNU Go is retired: it stays in
            // the list for the games it played, and there is nothing to
            // switch to.
            if suggestion.engine == "katago", ComputerOpponent.isAvailable { mode = "computer" }
        } else if suggestion.username == session.currentUser?.username {
            opponentUsername = ""
            mode = "local"
        } else {
            pickedUsername = suggestion.username
            opponentUsername = suggestion.username
        }
    }

    private func formatKomi(_ value: Double) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(value)) : String(format: "%.1f", value)
    }

    private func create() async {
        errorMessage = nil
        opponentError = nil
        let trimmedOpponent = opponentUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fromPreset && mode == "remote" && trimmedOpponent.isEmpty {
            opponentError = "Opponent's username is required for a remote game"
            return
        }
        isCreating = true
        defer { isCreating = false }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if fromPreset, let preset = quickGame.inForce(signedIn: isSignedIn) {
                onCreated(try await quickGame.start(preset, username: session.currentUser?.username))
                return
            }
            // The games kept on this device never reach the server, so none
            // of the remote-only options apply. An offline one has one
            // device and both colours (with nobody signed in the sides show
            // as Black and White); one against the computer has the other
            // seat taken and the log kept here, the computer answering from
            // the networks in the app (see LocalTransport); a nearby one has
            // the other seat open, refereed here and played over the link
            // (see NearbyHost).
            if QuickGamePreset.deviceModes.contains(mode) {
                let preset = formPreset(opponent: "")
                let myName = mode == "nearby" ? playerName : session.currentUser?.username
                let record = try OfflineGameStore.shared.create(
                    from: preset,
                    title: trimmedTitle.isEmpty ? nil : trimmedTitle,
                    myName: myName
                )
                // The preset carries only the arena, so the form's other
                // tags go on afterwards — the same call the game's own
                // sheet makes, and it applies the same rules.
                for tag in tags where arena?.caseInsensitiveCompare(tag) != .orderedSame {
                    try OfflineGameStore.shared.addTag(record.id, tag)
                }
                if mode == "nearby" {
                    NearbyHost().start(record: record, hostName: playerName)
                }
                if saveAsPreset {
                    await saveQuickPreset(opponent: "")
                }
                onCreated(record.id)
                return
            }
            let gameId = try await APIClient.createGame(
                size: boardSize,
                handicap: handicap,
                komi: komi,
                title: trimmedTitle.isEmpty ? nil : trimmedTitle,
                mode: mode,
                timeControl: timeControl,
                color: mode == "remote" ? color : nil,
                opponentUsername: mode == "remote" ? trimmedOpponent : nil,
                tags: tags,
                arena: arena
            )
            if saveAsPreset {
                await saveQuickPreset(opponent: trimmedOpponent)
            }
            onCreated(gameId)
        } catch {
            if mode == "remote" && !fromPreset {
                opponentError = error.localizedDescription
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }
}
