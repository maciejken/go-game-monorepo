import Foundation

// Which color (if either) the logged-in viewer plays in a game — 'both'
// covers a local game where one account plays both sides. Mirrors
// client/src/services/api.ts's MyColor.
// How a time control reads in a line of game details: "time ∞", "time 10m",
// "time 24h/move". nil is how the server stores "unlimited".
func timeDetail(_ timeControl: TimeControl?) -> String {
    let value: String
    switch timeControl {
    case .standard: value = String(localized: "10m")
    case .correspondence: value = String(localized: "24h/move")
    case nil: value = String(localized: "∞")
    }
    return String(localized: "time %@", defaultValue: "time \(value)")
}

// The computer's account is plain "katago" on the server; wherever a name is
// shown it is "KataGo 5k", as a game kept on the phone already names it.
func playerLabel(_ username: String?, katagoRank: String?) -> String? {
    guard let username else { return nil }
    if username == "katago", let katagoRank {
        return KataGo.label(katagoRank)
    }
    return username
}

enum MyColor: String, Codable {
    case black
    case white
    case both
}

// Mirrors client/src/services/api.ts's StoredTimeControl — 'unlimited' is
// never actually stored (a null timeControl means that), so it has no case
// here, matching the TS type.
enum TimeControl: String, Codable {
    case standard
    case correspondence
}

// Mirrors client/src/services/api.ts's GameSummary — the shape returned by
// GET /api/games.
struct GameSummary: Codable, Identifiable {
    let id: String
    let size: Int
    let handicap: Int
    let komi: Double
    let title: String?
    let status: String
    let result: String?
    let shortResult: String?
    let createdAt: Int
    let updatedAt: Int
    let blackUsername: String?
    let whiteUsername: String?
    let blackUserId: String?
    let whiteUserId: String?
    let myColor: MyColor?
    let isAiOpponent: Bool
    // Set for a game against KataGo; nil from a server that predates it.
    var katagoRank: String?
    let timeControl: TimeControl?
    let starred: Bool
    // Optional so the app still decodes against a server that predates
    // tags; tagList is what the views read.
    let tags: [String]?
    // Which of them says what family of games this one belongs to, so a row
    // can mark it the way the game's own sheet does. nil from a server that
    // predates arenas, and for a game in none.
    var arena: String?
    // True for a game kept on this phone that the server has never been
    // told about. Not part of what the server sends, and nil from it: a
    // game it knows about has been published by definition.
    let isUnpublished: Bool?

    var tagList: [String] { tags ?? [] }

    func isArena(_ tag: String) -> Bool {
        arena?.caseInsensitiveCompare(tag) == .orderedSame
    }

    /// The arena first, then the rest in the order they were added. A card
    /// is scanned rather than read, and the one tag that says which family
    /// of games this is should be the one the eye reaches first.
    var orderedTags: [String] {
        guard let arena, tagList.contains(where: { $0.caseInsensitiveCompare(arena) == .orderedSame }) else {
            return tagList
        }
        return [arena] + tagList.filter { $0.caseInsensitiveCompare(arena) != .orderedSame }
    }
}
