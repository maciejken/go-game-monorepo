import Foundation
import UIKit

// Holds the shake-to-play preset for whoever needs it: MainTabView (which
// acts on a shake), the preset editor and the new-game form (which write
// it). Separate from SessionStore because it outlives none of it — it's
// just one row of settings — and keeping it here means an edit made in one
// screen is visible to the gesture immediately, without a refetch.
//
// There are two presets, and which one counts depends on whether anyone is
// signed in. Signed in, it is the server's (it follows the account, and is
// for the games the server plays). Signed out, it is this phone's own, for
// the games the phone plays itself — offline, nearby, the computer on it —
// which needs neither an account nor a connection. They never mix: the
// server's does not apply to a phone with nobody signed in, nor the phone's
// to an account.
@Observable
final class QuickGameStore {
    // The server's.
    var preset: QuickGamePreset?
    // This phone's.
    private(set) var devicePreset: QuickGamePreset?
    // Set by GameBoardView while a board is on screen. A shake there is
    // far more likely to be someone reacting to the game in front of them
    // than a request for a different one, so the gesture stays out of it.
    var isBoardOpen = false

    private static let deviceKey = "go-device-quick-game"

    init() {
        devicePreset = UserDefaults.standard.data(forKey: Self.deviceKey)
            .flatMap { try? JSONDecoder().decode(QuickGamePreset.self, from: $0) }
    }

    /// The preset that counts right now.
    func inForce(signedIn: Bool) -> QuickGamePreset? { signedIn ? preset : devicePreset }

    func isShakeEnabled(signedIn: Bool) -> Bool { inForce(signedIn: signedIn)?.shakeToPlay == true }

    /// Keeps the preset for games played on this phone.
    func saveDevice(_ preset: QuickGamePreset) {
        devicePreset = preset
        if let data = try? JSONEncoder().encode(preset) {
            UserDefaults.standard.set(data, forKey: Self.deviceKey)
        }
    }

    func load() async {
        preset = try? await APIClient.getQuickGamePreset()
    }

    /// Starts a game from a preset wherever it is played, and answers with
    /// its id. A game on this phone needs no account and no network; the
    /// nearby one is offered to the room as soon as it exists, as the
    /// new-game form does.
    func start(_ preset: QuickGamePreset, username: String?) async throws -> String {
        guard preset.isOnDevice else { return try await APIClient.createGame(from: preset) }
        if preset.mode == "computer", !ComputerOpponent.isAvailable { throw ComputerOpponentError.modelsMissing }
        let name = username ?? (preset.mode == "nearby" ? UIDevice.current.name : nil)
        let record = try OfflineGameStore.shared.create(from: preset, myName: name)
        if preset.mode == "nearby" {
            NearbyHost().start(record: record, hostName: name ?? UIDevice.current.name)
        }
        return record.id
    }
}
