import SwiftUI

// The settings a shake starts a game with, reached from the profile. Same
// fields as NewGameView minus the title (a quick game isn't named) and
// plus the gesture's own switch. Saved on every change rather than behind a
// Save button: each control is one field of one row, and a half-saved
// preset is less useful than an immediately-saved one.
//
// What it edits is decided by the game, not by who is signed in: the modes
// the server plays are kept on the account, the modes the phone plays
// itself are kept on the phone. So every field below asks
// `preset.isOnDevice` rather than `isSignedIn` — a game on the phone has
// its own rules about tags whoever is signed in, and no use for a clock of
// a day a move. Only the two server modes need an account, so only they
// are hidden without one.
struct QuickGamePresetView: View {
    @Environment(QuickGameStore.self) private var quickGame
    @Environment(SessionStore.self) private var session

    @State private var preset = QuickGamePreset.deviceFallback
    @State private var isLoaded = false
    @State private var errorMessage: String?
    @State private var usernameSuggestions: [APIClient.UsernameSearchResult] = []
    @State private var usernameSearchTask: Task<Void, Never>?

    private static let boardSizes = [9, 13, 19]

    private var isSignedIn: Bool { session.currentUser != nil }

    private var maxHandicap: Int { preset.size == 19 ? 9 : 5 }
    private var handicapOptions: [Int] { [0] + Array(2...maxHandicap) }
    private var komiOptions: [Double] { preset.handicap > 0 ? [0.5, 0] : [6.5, 5.5, 0.5, 0] }

    var body: some View {
        Form {
            Section {
                Toggle("Shake to play", isOn: binding(\.shakeToPlay))
            } footer: {
                Text("Shake the phone to start a game with these settings. Ignored while a game is open.")
            }

            Section {
                if let arena = preset.arena {
                    FlowLayout(spacing: 6) {
                        TagChip(tag: arena, isArena: true) { remove() }
                    }
                }
                // The same picker the new-game form and a game's own
                // Title & tags sheet use, offering only arenas: the preset
                // already fixes the mode, the size, the opponent and the
                // rank, so what it stamps on every game it starts is the
                // family they belong to, and a label on all of them alike
                // would say nothing that tells them apart.
                //
                // Only while there is one to choose. With an arena in hand
                // the picker has nothing to draw, and a view that draws
                // nothing is still a row in a List: an empty line under a
                // separator, which is what it left behind.
                if preset.arena == nil {
                    TagPicker(
                        selected: [],
                        arenasOnly: true,
                        isOnDevice: preset.isOnDevice,
                        onAdd: { tag, _ in addArena(tag) }
                    )
                        // Without this the row separator is inset to
                        // wherever SwiftUI thinks the row's content starts,
                        // which leaves a stub of a line rather than a
                        // full-width rule like every other row.
                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                }
            } footer: {
                // A section of their own so the explanation sits under the
                // picker rather than under the mode and everything that
                // follows it. The second half is the part that isn't
                // guessable: a tag here reaches further than the games.
                Text("Added to every game you start with these settings, and what your progress chart is of to begin with.")
            }

            Section {
                Picker("Mode", selection: binding(\.mode)) {
                    // The games the server plays, which need an account.
                    if isSignedIn {
                        Text("Local").tag("local")
                        Text("Remote").tag("remote")
                    }
                    // And the games this phone plays itself, which need
                    // nothing but the app — signed in or not, since these
                    // are kept here either way. A preset already naming the
                    // computer keeps the row even in a build without the
                    // networks, so it can be read and changed rather than
                    // silently becoming another mode.
                    if ComputerOpponent.isAvailable || preset.mode == "computer" {
                        Text("Vs. Computer (KataGo)").tag("computer")
                    }
                    Text("Offline").tag("offline")
                    Text("Nearby").tag("nearby")
                }
                if preset.mode == "computer" {
                    Picker("KataGo rank", selection: katagoRankBinding) {
                        ForEach(KataGo.ranks, id: \.self) { rank in
                            Text(KataGo.name(rank)).tag(rank)
                        }
                    }
                }
                if preset.mode == "remote" {
                    TextField("Opponent username", text: opponentBinding)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    ForEach(usernameSuggestions, id: \.username) { suggestion in
                        Button {
                            preset.opponentUsername = suggestion.username
                            usernameSuggestions = []
                            save()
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
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
            }

            if preset.mode != "local" && preset.mode != "offline" {
                Section("Your color") {
                    Picker("Color", selection: binding(\.color)) {
                        Text("Black").tag("black")
                        Text("White").tag("white")
                        Text("Random").tag("random")
                    }
                    .pickerStyle(.segmented)
                }
            }

            Section("Board") {
                Picker("Size", selection: binding(\.size)) {
                    ForEach(Self.boardSizes, id: \.self) { size in
                        Text("\(size)\u{00D7}\(size)").tag(size)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Handicap", selection: binding(\.handicap)) {
                    ForEach(handicapOptions, id: \.self) { handicap in
                        Text(handicap == 0 ? "None" : "\(handicap)").tag(handicap)
                    }
                }

                Picker("Komi", selection: binding(\.komi)) {
                    ForEach(komiOptions, id: \.self) { option in
                        Text(formatKomi(option)).tag(option)
                    }
                }
            }

            // No section header: the picker's own label already says
            // "Time control", and the two read as a stutter.
            Section {
                Picker("Time control", selection: timeControlBinding) {
                    Text("10 minutes").tag("standard")
                    // A day a move is for a game whose other side is
                    // somewhere else, on their own device. Nothing this
                    // phone keeps is like that — the players share the one
                    // screen, or KataGo answers in a second — so it isn't
                    // offered there.
                    if !preset.isOnDevice {
                        Text("24h per move").tag("correspondence")
                    }
                    Text("Unlimited").tag("unlimited")
                }
            }

        }
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneButton()
        .navigationTitle("Quick game preset")
        // A pushed page of the Account tab takes the whole screen, the way
        // the board does when it is pushed from the list: the bar is for
        // moving between the two tabs, not for leaving a page you opened.
        .toolbar(.hidden, for: .tabBar)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !isLoaded else { return }
            // The account's is fetched first so that `inForce` has it to
            // consider; the phone's own still wins if there is one.
            if isSignedIn, let loaded = try? await APIClient.getQuickGamePreset() {
                quickGame.preset = loaded
            }
            preset = Self.editable(quickGame.inForce(signedIn: isSignedIn))
            isLoaded = true
        }
    }

    // Every control writes through here: it applies the change, fixes up
    // whatever it invalidates (the same cross-field rules the new-game
    // form has), and saves.
    private func binding<Value>(_ keyPath: WritableKeyPath<QuickGamePreset, Value>) -> Binding<Value> {
        Binding(
            get: { preset[keyPath: keyPath] },
            set: { newValue in
                preset[keyPath: keyPath] = newValue
                reconcile()
                save()
            }
        )
    }

    private var opponentBinding: Binding<String> {
        Binding(
            get: { preset.opponentUsername ?? "" },
            set: { newValue in
                preset.opponentUsername = newValue
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                usernameSearchTask?.cancel()
                usernameSearchTask = Task {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard !Task.isCancelled else { return }
                    usernameSuggestions = trimmed.isEmpty
                        ? []
                        : ((try? await APIClient.searchUsernames(query: trimmed)) ?? [])
                }
                // Only saved once it's a plausible name — the server
                // rejects a remote preset with an empty opponent.
                if !trimmed.isEmpty { save() }
            }
        )
    }

    private var katagoRankBinding: Binding<String> {
        Binding(
            get: { preset.katagoRank ?? KataGo.defaultRank },
            set: { newValue in
                preset.katagoRank = newValue
                save()
            }
        )
    }

    private var timeControlBinding: Binding<String> {
        Binding(
            get: { preset.timeControlName },
            set: { newValue in
                preset.timeControl = newValue == "unlimited" ? nil : newValue
                save()
            }
        )
    }

    // Mirrors NewGameView's own cross-field behaviour: a bigger handicap
    // than the board allows, a komi that stops being offered once there's
    // a handicap.
    private func reconcile() {
        if preset.handicap > maxHandicap {
            preset.handicap = maxHandicap
        }
        if preset.handicap > 0 && !komiOptions.contains(preset.komi) {
            preset.komi = 0.5
        }
        if preset.mode != "remote" {
            usernameSuggestions = []
        }
        // See the time-control picker: the option isn't there for a game
        // the phone keeps, so changing to one of those modes gives up a
        // preset's 24h a move.
        if preset.isOnDevice && preset.timeControl == "correspondence" {
            preset.timeControl = nil
        }
    }

    // The server applies the same rules it applies to a tag on a game —
    // charset, length, cap, case-insensitive dedupe — and answers with
    // what it stored, so a rejected tag simply doesn't come back.
    private func addArena(_ raw: String) -> Bool {
        // On the phone nothing answers for the rules, so they are applied
        // here; the server's own are applied by the server.
        guard let tag = preset.isOnDevice ? OfflineGameStore.cleanTag(raw) : raw.trimmingCharacters(in: .whitespacesAndNewlines),
              !tag.isEmpty else { return false }
        guard preset.arena?.caseInsensitiveCompare(tag) != .orderedSame else { return true }
        preset.arena = tag
        save()
        return true
    }

    private func remove() {
        preset.arena = nil
        save()
    }

    // The default names the computer, which a build made without the
    // networks cannot play; there, the other game on the phone stands in.
    private static func editable(_ preset: QuickGamePreset?) -> QuickGamePreset {
        var preset = preset ?? .deviceFallback
        if preset.mode == "computer" && !ComputerOpponent.isAvailable { preset.mode = "offline" }
        // A preset saved before 24h a move stopped being offered for these
        // modes, so that the picker has a row to show as selected.
        if preset.isOnDevice && preset.timeControl == "correspondence" { preset.timeControl = nil }
        return preset
    }

    // Saved where the game it describes is played — see the note at the
    // top. Saving one of the server's clears the phone's, which otherwise
    // goes on being the quick game.
    private func save() {
        guard !preset.isOnDevice else {
            quickGame.saveDevice(preset)
            return
        }
        Task {
            do {
                // Adopting the response, not the request: the server
                // normalizes out-of-range values rather than failing, so
                // what it stored is the truth.
                let saved = try await APIClient.setQuickGamePreset(preset)
                preset = saved
                quickGame.preset = saved
                // Only now: the server refuses some presets outright (a
                // remote one with no opponent), and clearing first would
                // throw away the phone's quick game for a save that never
                // happened.
                quickGame.clearDevice()
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func formatKomi(_ value: Double) -> String {
        value == 0 ? "None" : value.truncatingRemainder(dividingBy: 1) == 0
            ? String(Int(value))
            : String(format: "%.1f", value)
    }
}
