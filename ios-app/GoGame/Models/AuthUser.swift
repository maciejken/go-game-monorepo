import Foundation

// Mirrors client/src/services/api.ts's AuthUser.
struct AuthUser: Codable, Identifiable {
    let id: String
    let username: String
}

// Mirrors client/src/services/api.ts's UserProfile — any user's public
// info by id, backing the profile page/Account tab.
struct UserProfile: Codable, Identifiable {
    let id: String
    let username: String
    let createdAt: Int
    let acceptsInvitations: Bool
    let gamesPlayed: Int
    let gamesWon: Int
    let gamesLost: Int
    // Whether *you* block this person. Never the other way round: a block
    // is meant to be invisible to whoever it is aimed at, so the server
    // will not answer that question.
    let blocked: Bool
    // A computer opponent's account. Optional so the app still decodes
    // against a server that predates the field.
    let isAi: Bool?

    var isComputer: Bool { isAi == true }
}

// What the server this app is talking to can do. Asked once at launch,
// alongside who is signed in, and what it can do doesn't change while it is
// running. (It still says `gnugo: false`, for an app released before GNU Go
// was retired; nothing here reads it.)
struct ServerFeatures: Codable {
    // Optional: a server that predates it does not send the key, and a
    // missing key in a non-optional property fails the decoding of the
    // whole struct — which would be the sign-in call itself.
    var katago: Bool?
    // Whether a game published from this device may name the computer as
    // its opponent. Absent from a server that predates it, which would
    // keep both seats as the publisher's and lose who the opponent was.
    var importOpponent: Bool?
    // Whether the server's quick game preset can name the computer. Absent
    // from one that predates it, which would keep it as GNU Go.
    var computerPreset: Bool?
    // Whether the server keeps games played on a device as they go. Absent
    // from one that predates it, where only a finished game can be published.
    var sync: Bool?
}
