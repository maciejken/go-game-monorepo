import Foundation

// The ranks a KataGo opponent can play like, weakest first. The list that is
// actually checked is KATAGO_RANKS in server/src/katago.ts; this is the same
// list, for the pickers.
enum KataGo {
    /// Below 20k, the weakest first: "b1" plays the least well, "b6" is only a
    /// little looser than 20k. The human network stops at 20k, so these are
    /// that player made less careful (KataLevel), not ranks it knows.
    static let beginnerRanks = (1...3).map { "b\($0)" }
    static let ranks = beginnerRanks + (1...20).reversed().map { "\($0)k" } + (1...9).map { "\($0)d" }
    static let defaultRank = "5k"
    /// The weakest level offered, for whoever has not said what they want:
    /// the 20k player at its loosest that still plays Go rather than
    /// rolling dice. How much looser than that is worth offering was
    /// measured, not guessed — see KataLevel.
    static let weakestRank = beginnerRanks[0]

    /// What a level is called where a person reads it: "5k", "Beginner 2".
    static func name(_ rank: String) -> String {
        // Any "b<n>", not only the ones still offered: a game played
        // against a level since retired still names it, and its header
        // should say Beginner 5 rather than the label itself.
        guard rank.hasPrefix("b"), let n = Int(rank.dropFirst()) else { return rank }
        return String(localized: "Beginner \(n)")
    }

    /// The opponent, as a game names its seat.
    static func label(_ rank: String) -> String { "KataGo \(name(rank))" }
}

// The one saved new-game configuration behind the shake-to-play gesture,
// stored server-side (see quick_game_presets) so it follows the account
// rather than the device. Mirrors the fields the new-game form collects;
// shaking turns these into a plain POST /api/games, so every rule that
// endpoint enforces still applies when the game is actually created.
struct QuickGamePreset: Codable, Equatable {
    var mode: String
    var size: Int
    var handicap: Int
    var komi: Double
    // nil is "unlimited" — the same null the server stores for a game
    // without a clock, rather than a third string to keep in sync.
    var timeControl: String?
    // The rank KataGo plays like, for the "computer" mode.
    var katagoRank: String?
    var color: String
    var opponentUsername: String?
    // The arena stamped onto every game this preset starts. One tag, and an
    // arena: the preset already fixes the mode, the size, the opponent and
    // the rank, so the games it starts are one family — which is what an
    // arena names. nil for a preset that names none.
    var arena: String?
    var shakeToPlay: Bool
    /// Whether anybody saved this, or it is the one the server hands an
    /// account that never has. Read from a response only — it is sent back
    /// when a preset is saved, where the server ignores it. A server that
    /// predates the field says nothing, which is read as a saved preset:
    /// leaving a real one alone is the safer of the two mistakes.
    var saved: Bool?

    // Only used until the first fetch lands; the server has its own copy
    // of these defaults for a user who has never saved one. Local here
    // because it is the one mode every server can start.
    static let fallback = QuickGamePreset(
        mode: "local",
        size: 9,
        handicap: 0,
        komi: 6.5,
        timeControl: "standard",
        katagoRank: nil,
        color: "black",
        opponentUsername: nil,
        arena: nil,
        shakeToPlay: false
    )

    // The modes that never reach the server: the game is made and kept on
    // this phone, so the preset is too. (The server would not know them.) A
    // game against the computer here keeps its rank in `katagoRank`.
    //
    // The computer was an exception for a while — the server kept it as a
    // preference, since it costs nothing to store a rank it never plays.
    // But the web client cannot start that game, so a preset it was told
    // about was a preset it could not use, and the account was holding a
    // setting for one client only. Now the rule has no exceptions: the
    // account holds the games the server plays, the phone holds the games
    // the phone plays. Presets saved before this still say "computer" and
    // are still read; nothing writes a new one.
    static let deviceModes = ["offline", "nearby", "computer"]

    /// What a phone starts from before anyone has saved a preset: a small
    /// board against the computer. Unlike `fallback` this is a real default
    /// and not a stand-in — it is the quick game offered to someone who has
    /// never opened the preset editor, so it has to be a game worth
    /// starting.
    ///
    /// 9x9 because it finishes, and everything but the mode the same as the
    /// web client's own default, so the two clients open on the same game
    /// save for the one part only this one can play. The clock is among
    /// them and is never kept: a game played on the phone has nowhere to
    /// hold one, which is why the form does not offer it for these modes.
    static let deviceFallback = QuickGamePreset(
        mode: "computer",
        size: 9,
        handicap: 0,
        komi: 6.5,
        timeControl: "standard",
        katagoRank: KataGo.weakestRank,
        color: "black",
        opponentUsername: nil,
        arena: nil,
        shakeToPlay: false
    )

    /// This app's default game in place of the server's, for an account
    /// that never saved a preset. Only the mode and the level it implies —
    /// every other setting stays the server's, so the two clients differ in
    /// the mode and nothing else.
    ///
    /// A build without the networks has no such game, and there the
    /// server's own default stands.
    func withThisAppsDefaultMode() -> QuickGamePreset {
        guard ComputerOpponent.isAvailable else { return self }
        var copy = self
        copy.mode = "computer"
        copy.katagoRank = KataGo.weakestRank
        return copy
    }

    var isOnDevice: Bool { Self.deviceModes.contains(mode) }

    // A preset saved before the computer was one opponent says "katago",
    // which the server used to play: the same opponent, now played on the
    // phone. One saved for GNU Go, which is retired, is the plain game. A
    // server not yet told so still sends both.
    func readingRetiredModes() -> QuickGamePreset {
        var copy = self
        if copy.mode == "katago" { copy.mode = "computer" }
        if copy.mode == "gnugo" { copy.mode = "local" }
        return copy
    }

    // createGame takes "unlimited" where the preset stores nil.
    var timeControlName: String { timeControl ?? "unlimited" }
}
