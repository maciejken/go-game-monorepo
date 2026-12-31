import Foundation

// A game named only well enough to offer it as a link: the one this game
// was continued from, or one continued from it.
struct GameLink: Codable, Identifiable, Equatable {
    let id: String
    let title: String?
    /// Epoch milliseconds, for naming a game that was never given a title.
    let createdAt: Int?
    /// Which move of the game being looked at this one branches at. nil for
    /// a variation made before the branch point was written down, and from
    /// a server that predates the field.
    var continuedFromMove: Int?
}

// Mirrors client/src/services/api.ts's resultBreakdown shape.
struct ResultBreakdown: Codable {
    let black: Double
    let white: Double
}

// A lean slice of client/src/services/api.ts's GameStateResponse — only the
// fields this slice's board view actually uses (no clocks, undo negotiation,
// AI level, or scoring breakdown yet). Codable ignores the rest of the JSON
// the server sends, so nothing here needs to change if the server's response
// shape doesn't; more fields can be added later without server changes.
struct GameState: Codable {
    let id: String
    let size: Int
    let handicap: Int
    // var, not let: the Title & tags sheet writes the new title straight
    // back here rather than refetching the whole game for one field.
    var title: String?
    let status: String
    var board: Board
    let blackUsername: String?
    let whiteUsername: String?
    let blackUserId: String?
    let whiteUserId: String?
    var currentColor: StoneColor
    var captures: Captures
    // var, not let: a game held on another device is answered from that
    // device's side, and the host rewrites this to the guest's colour
    // before sending it (see PeerHostService).
    var myColor: MyColor?
    // True only for the invited side of a remote-game invite that hasn't
    // been responded to yet — drives the accept/reject confirmation sheet.
    let pendingInviteResponse: Bool
    var lastMove: Point?
    // Independent of lastMove: describable even when the most recent event
    // left no stone to point at, i.e. a pass. nil only when nothing has
    // happened yet (a fresh non-handicap game).
    var lastEvent: LastEvent?
    let result: String?
    let shortResult: String?
    // Only non-nil for a scoring-based finish (a resignation/timeout has no
    // point count to break down). Mirrors client/src/services/api.ts's
    // resultBreakdown.
    let resultBreakdown: ResultBreakdown?
    // Reopen-scoring negotiation state + whether the opponent is the computer —
    // mirrors client/src/services/api.ts's pendingReopenBy/isAiOpponent,
    // used by the reopen-scoring button's label/behavior (immediate for a
    // local or AI game, request-then-confirm between two real players).
    let pendingReopenBy: StoneColor?
    // var with a default so the places that build a GameState without them
    // (the game held on this device) keep compiling and leave them empty.
    var scoringMarks: ScoringMarks? = nil
    var scoringConfirmedBy: [StoneColor]? = nil
    let isAiOpponent: Bool
    // The computer ran out of time on this position and the server has stopped
    // waiting for it. Optional so the app still decodes against a server
    // that predates the field, where a stalled game simply looks like a
    // thinking one, as it always did.
    let aiStalled: Bool?
    // The rank KataGo was created to play like; nil for any other game, and
    // from a server that predates it.
    var katagoRank: String?
    // The game this one was continued from, and the games continued from it:
    // a position tried again is a game of its own, and these are what lead
    // back and forth between them. Both nil from a server that predates them.
    var continuedFrom: String?
    /// Which move of that game this one carries on from. nil for a game
    /// continued before the branch point was written down, and from a
    /// server that predates it — a variation then says only that it came
    /// from somewhere, which is what it used to say about every one.
    var continuedFromMove: Int?
    var continuations: [GameLink]?
    let komi: Double
    // Epoch milliseconds. Optional so the app still decodes against a
    // server that predates this field being added to GET /api/games/:id.
    let createdAt: Int?
    // Short shared labels both players can edit, searchable from the game
    // list. Optional for the same reason as createdAt above.
    var tags: [String]?
    // Which of those tags names the family of games this one belongs to —
    // one at most. Sent separately so a tag stays a plain string
    // everywhere else. Optional for a server that predates it.
    var arena: String?
    // Whether this game is one of the viewer's favourites. Optional for the
    // same reason as the two fields above.
    var starred: Bool?

    var tagList: [String] { tags ?? [] }

    func isArena(_ tag: String) -> Bool {
        arena?.caseInsensitiveCompare(tag) == .orderedSame
    }

    // Clock fields — mirrors client/src/services/api.ts's ClockFields. A
    // null timeControl/mainTimeSeconds means the game is untimed, matching
    // the web client's own `isTimed = mainTimeSeconds !== null` check.
    let timeControl: TimeControl?
    let mainTimeSeconds: Int?
    let byoyomiSeconds: Int?
    let byoyomiPeriods: Int?
    let blackTimeRemainingMs: Int?
    let whiteTimeRemainingMs: Int?
    let blackPeriodsLeft: Int?
    let whitePeriodsLeft: Int?
    let turnStartedAt: Int?
}

// What sort of tag a word is. An arena names the family of games a game is
// one of — one to a game, and what a progress chart is drawn of; everything
// else is an ordinary tag. The sort belongs to the word rather than to any
// one game, so moving it between the two is done once, wherever it appears.
enum TagKind: String, Codable, Hashable {
    case arena
    case other
}

// A game's tags and which of them is its arena, as the tag endpoints
// answer. The arena, when there is one, is also in the first list.
struct GameTags: Codable {
    let tags: [String]
    let arena: String?

    func isArena(_ tag: String) -> Bool {
        arena?.caseInsensitiveCompare(tag) == .orderedSame
    }
}

// Mirrors client/src/services/api.ts's MoveResponse.
struct MoveResponse: Codable {
    let board: Board
    let capturedPoints: [Point]
    let nextColor: StoneColor
    let captures: Captures
}

// Mirrors client/src/services/api.ts's ValidateMoveResponse.
struct ValidateMoveResponse: Codable {
    let valid: Bool
    let error: String?
}

// Mirrors client/src/services/api.ts's PassResponse.
struct PassResponse: Codable {
    let status: String
    let result: String?
    let nextColor: StoneColor
}

// Mirrors client/src/services/api.ts's ResignResponse.
struct ResignResponse: Codable {
    let status: String
    let result: String?
}

// Mirrors client/src/services/api.ts's FinalizeScoringResponse.
// Two players scoring together share these, and which of them have said the
// score is right (client/src/services/api.ts's scoringMarks and
// scoringConfirmedBy). nil in every other game — against the computer or on
// one device the marks stay on the device — and from a server that predates
// them, so a game decodes either way.
struct ScoringMarks: Codable, Equatable {
    var dead: [Point]
    var seki: [Point]
}

struct ConfirmScoringResponse: Codable {
    let status: String
    let result: String?
}

struct FinalizeScoringResponse: Codable {
    let status: String
    let result: String?
    let captures: Captures
}

// Mirrors client/src/services/api.ts's ReopenScoringResponse — a union of
// three shapes ('requested'/'cancelled'/'confirmed'), collapsed into one
// struct with optional fields since Codable ignores whichever aren't present.
struct ReopenScoringResponse: Codable {
    let action: String
    let pendingReopenBy: StoneColor?
    let status: String?
}

// One entry in a user's own tag vocabulary: what sort of tag it is, which
// is the row of the picker it belongs on, and how often it has been used,
// which is the order the suggestions come back in.
struct TagSuggestion: Decodable, Hashable {
    let tag: String
    let kind: TagKind
    let count: Int
}
