import SwiftUI

// A user's public profile by id — used both for the Account tab's own
// (self) profile and for a /profile/<id> universal link to someone else's.
struct ProfileView: View {
    let userId: String
    @Environment(SessionStore.self) private var session
    // Whether finished games played on this phone go up by themselves.
    @AppStorage(GamePublisher.syncKey) private var syncGames = true
    @State private var profile: UserProfile?
    @State private var errorMessage: String?
    @State private var passwordChanged = false
    @State private var acceptsInvitations = false
    @State private var acceptsInvitationsError: String?
    @State private var recoveryPassword = ""
    @State private var recoveryError: String?
    @State private var isRequestingRecoveryCode = false
    @State private var isUpdatingBlock = false
    @State private var blockError: String?
    @State private var showReport = false
    @State private var showDeleteAccount = false
    @State private var deletePassword = ""
    @State private var deleteError: String?
    @State private var isDeletingAccount = false

    // Only ever relevant on your own profile — viewing someone else's has
    // no reason to expose a way to change their password.
    private var isOwnProfile: Bool {
        session.currentUser?.id == userId
    }

    var body: some View {
        Group {
            if let profile {
                List {
                    Section {
                        LabeledContent("Username", value: profile.username)
                        LabeledContent("Joined", value: joinedDateText(profile.createdAt))
                        LabeledContent("Games played", value: "\(profile.gamesPlayed)")
                        LabeledContent("Won", value: "\(profile.gamesWon)")
                        LabeledContent("Lost", value: "\(profile.gamesLost)")
                    }
                    // Somebody else's profile: the one thing you can do to
                    // them. Phrased as a plain toggle of a state you can
                    // see, so it is obvious which way round it currently
                    // is before you press anything.
                    // Neither offered for a computer opponent: its name was given to
                    // it by the server, it writes nothing, and blocking a
                    // computer opponent that never invites anybody would
                    // do nothing at all.
                    if !isOwnProfile && !profile.isComputer {
                        Section {
                            // Spelled out as two buttons rather than one
                            // with a conditional title: a literal is what
                            // both SwiftUI's localization and the locale
                            // checker (scripts/build-locales.mjs) look for.
                            if profile.blocked {
                                Button("Unblock") {
                                    Task { await setBlocked(false, username: profile.username) }
                                }
                                .disabled(isUpdatingBlock)
                            } else {
                                Button("Block", role: .destructive) {
                                    Task { await setBlocked(true, username: profile.username) }
                                }
                                .disabled(isUpdatingBlock)
                            }
                            // Blocking is a decision about your own games;
                            // reporting asks somebody to look at a name or
                            // something written in a game. Both are offered,
                            // because they answer different questions.
                            Button("Report") {
                                showReport = true
                            }
                            .sheet(isPresented: $showReport, onDismiss: { Task { await load() } }) {
                                ReportSheet(username: profile.username)
                            }
                            if let blockError {
                                Text(blockError)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                            }
                        } footer: {
                            if profile.blocked {
                                Text("They can't invite you to games. They aren't told.")
                            } else {
                                Text("Blocking stops them inviting you to games. They aren't told.")
                            }
                        }
                    }
                    if isOwnProfile {
                        // Optimistic — flips immediately, reverts with an
                        // error message if the request fails, rather than
                        // waiting on a round-trip for a single boolean.
                        Section {
                            Toggle(
                                "Accept invitations",
                                isOn: Binding(
                                    get: { acceptsInvitations },
                                    set: { newValue in
                                        acceptsInvitations = newValue
                                        acceptsInvitationsError = nil
                                        Task {
                                            do {
                                                try await APIClient.setAcceptsInvitations(newValue)
                                            } catch {
                                                acceptsInvitations = !newValue
                                                acceptsInvitationsError = error.localizedDescription
                                            }
                                        }
                                    }
                                )
                            )
                            if let acceptsInvitationsError {
                                Text(acceptsInvitationsError)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                            }
                        }
                        Section {
                            Toggle("Sync games to my account", isOn: $syncGames)
                        } footer: {
                            Text("Keeps the games you play on this phone on your account as you go, so you can carry on with them on your other devices. Turn off to publish finished games yourself, one by one.")
                        }
                        Section {
                            BlockedUsersPicker()
                        } header: {
                            Text("Blocked players")
                        } footer: {
                            Text("They can't invite you, and don't know it. Remove a name to let them again.")
                        }
                        Section {
                            NavigationLink {
                                QuickGamePresetView()
                            } label: {
                                Text("Quick game preset")
                            }
                            // Sits with the preset because it is a chart
                            // of games played under it — change one and
                            // the other shows a different set.
                            NavigationLink {
                                ProgressChartView()
                            } label: {
                                Text("Progress")
                            }
                        }
                        Section {
                            NavigationLink {
                                ChangePasswordView(username: profile.username) {
                                    passwordChanged = true
                                }
                            } label: {
                                Text("Change password")
                            }
                        } footer: {
                            if passwordChanged {
                                Text("Password changed.")
                                    .foregroundStyle(.green)
                            }
                        }
                        Section {
                            SecureField("Current password", text: $recoveryPassword)
                                .textContentType(.password)

                            if let recoveryError {
                                Text(recoveryError)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                            }
                            Button("Get a new recovery code") {
                                Task { await requestRecoveryCode() }
                            }
                            .disabled(isRequestingRecoveryCode || recoveryPassword.isEmpty)
                        } header: {
                            Text("Recovery code")
                        } footer: {
                            Text("A code that sets a new password when you've forgotten yours. A new one replaces the last.")
                        }
                        // Published here as well as on the support page, so a
                        // problem — or a report nobody has answered — has
                        // somewhere to go that doesn't depend on the app
                        // being able to send it.
                        Section {
                            Link(
                                "Contact support",
                                destination: URL(string: "mailto:\(Config.supportEmail)")!
                            )
                        } footer: {
                            Text(verbatim: Config.supportEmail)
                        }
                        Section {
                            Button("Log out", role: .destructive) {
                                Task { await session.logout() }
                            }
                        }
                        // Last on the screen, behind a confirmation and
                        // the password, and honest about what survives:
                        // games played against other people are their
                        // games too and stay, with nothing on them that
                        // says who this was.
                        Section {
                            Button("Delete account", role: .destructive) {
                                showDeleteAccount = true
                            }
                        } footer: {
                            Text("Deletes your account and the games you played alone. Games against other players stay with them, without your name.")
                        }
                    }
                }
            } else {
                ProgressView()
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneButton()
        .navigationTitle("Profile")
        .task(id: userId) { await load() }
        // Said, then gone: a confirmation that stays until the screen is
        // closed stops being about what just happened.
        .task(id: passwordChanged) {
            guard passwordChanged else { return }
            try? await Task.sleep(for: .seconds(4))
            passwordChanged = false
        }
        .sheet(isPresented: $showDeleteAccount) {
            deleteAccountSheet
                .presentationDetents([.height(352)])
        }
        .alert(
            "Error",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // Typing the password again is the confirmation: a "sure?" button is
    // easy to press by accident, and the server asks for it regardless.
    private var deleteAccountSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Delete account")
                .font(.headline)
            Text("This cannot be undone. Your account and the games you played alone are deleted; games against other players stay with them, without your name.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            SecureField("Current password", text: $deletePassword)
                .textContentType(.password)
                .textFieldStyle(.roundedBorder)

            if let deleteError {
                Text(deleteError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Button(role: .destructive) {
                Task { await deleteAccount() }
            } label: {
                Text("Delete account")
            }
            .buttonStyle(.igo5Ghost)
            .disabled(isDeletingAccount || deletePassword.isEmpty)
            Spacer(minLength: 0)
        }
        .igo5Sheet()
        .keyboardDoneButton()
    }

    private func requestRecoveryCode() async {
        guard !isRequestingRecoveryCode else { return }
        isRequestingRecoveryCode = true
        defer { isRequestingRecoveryCode = false }
        do {
            let code = try await APIClient.newRecoveryCode(password: recoveryPassword)
            recoveryPassword = ""
            recoveryError = nil
            session.recoveryCodeToShow = code
        } catch {
            recoveryError = error.localizedDescription
        }
    }

    private func deleteAccount() async {
        guard !isDeletingAccount else { return }
        isDeletingAccount = true
        defer { isDeletingAccount = false }
        do {
            try await APIClient.deleteAccount(password: deletePassword)
            deletePassword = ""
            showDeleteAccount = false
            // The session went with the account; this just catches the app
            // up with that.
            await session.logout()
        } catch {
            deleteError = error.localizedDescription
        }
    }

    private func load() async {
        do {
            profile = try await APIClient.withRetry { try await APIClient.getUser(id: userId) }
            acceptsInvitations = profile?.acceptsInvitations ?? false
        } catch {
            // Navigating back out of a still-loading profile cancels this
            // task, and the cancelled request would otherwise surface as an
            // "Error — cancelled" alert on the way out.
            guard !APIClient.isCancellation(error) else { return }
            errorMessage = error.localizedDescription
        }
    }

    // Re-reads the profile afterwards rather than patching the flag in
    // place: blocking can delete a pending invitation between the two, so
    // more than this one boolean may have changed.
    private func setBlocked(_ blocked: Bool, username: String) async {
        guard !isUpdatingBlock else { return }
        isUpdatingBlock = true
        blockError = nil
        defer { isUpdatingBlock = false }
        do {
            if blocked {
                try await APIClient.block(username: username)
            } else {
                try await APIClient.unblock(username: username)
            }
            await load()
        } catch {
            blockError = error.localizedDescription
        }
    }

    private func joinedDateText(_ epochMs: Int) -> String {
        Date(timeIntervalSince1970: Double(epochMs) / 1000)
            .formatted(date: .long, time: .omitted)
    }
}
