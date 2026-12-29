import Foundation

// Offline games live on the device as one JSON file each: the event log,
// plus the few things that can't be derived from it (the title, and the
// outcome of scoring once it has been finalised).
//
// The log is the source of truth, exactly as it is on the server — the
// board, whose turn it is and how the game ended are all replayed from it
// by GameFlow rather than stored alongside and left to disagree.

// An event as it sits on disk. GameEvent is an enum with associated values,
// which Codable can encode, but not into anything a person would want to
// read in a file or debug by eye.
struct StoredGameEvent: Codable {
    let type: String
    let color: StoneColor?
    let point: Point?
    let points: [Point]?

    init(_ event: GameEvent) {
        switch event {
        case let .handicap(points):
            self.type = "handicap"
            self.color = nil
            self.point = nil
            self.points = points
        case let .move(color, point):
            self.type = "move"
            self.color = color
            self.point = point
            self.points = nil
        case let .pass(color):
            self.type = "pass"
            self.color = color
            self.point = nil
            self.points = nil
        case let .resign(color):
            self.type = "resign"
            self.color = color
            self.point = nil
            self.points = nil
        }
    }

    var event: GameEvent? {
        switch type {
        case "handicap":
            return .handicap(points: points ?? [])
        case "move":
            guard let color, let point else { return nil }
            return .move(color: color, point: point)
        case "pass":
            guard let color else { return nil }
            return .pass(color: color)
        case "resign":
            guard let color else { return nil }
            return .resign(color: color)
        default:
            return nil
        }
    }
}

// The computer's seat in a game played on the device against it: which side
// it takes and how strong a person it plays like ("5k", "1d", the same
// labels the server's KataGo opponent uses). Nothing else about it is kept:
// the moves are chosen when its turn comes, from the log alone.
struct ComputerSeat: Codable, Equatable {
    var rank: String
    var colour: StoneColor
}

// A clock for a game this phone referees. The same byoyomi rules the server
// keeps (ClockRules, which is shared/src/clock.ts), and the same three
// presets — what differs is when it runs.
//
// It runs while the board is open and parks when it is not: `startedAt` is
// when the side to move began thinking, or nil while the clock is parked.
// Nobody is waiting on the other side of a game this phone keeps, so time
// away from it is not time spent thinking, and nobody can open a game to
// find they lost it overnight. Ten minutes here means ten minutes of play.
struct StoredClock: Codable {
    /// Standard or correspondence: the same name the board and the game
    /// list read a server game's clock by. An untimed game has no clock at
    /// all rather than a clock that says so, which is why there is no
    /// third case here.
    var timeControl: TimeControl
    var black: ClockState
    var white: ClockState
    var startedAt: Int?
    /// How much of a byoyomi period the side to move had already used when
    /// the clock was parked, so that coming back to the board takes that
    /// period up where it was left instead of handing out a fresh one.
    /// Only ever set while parked, and only ever in byoyomi — main time is
    /// charged as it goes, so it leaves nothing behind. Absent in a clock
    /// written before this existed, which is a clock mid-main-time.
    var periodUsedMs: Int?
}

struct OfflineGameRecord: Codable {
    let id: String
    var title: String?
    let size: Int
    let handicap: Int
    let komi: Double
    let createdAt: Int
    var updatedAt: Int
    var events: [StoredGameEvent]
    // Marked during the scoring phase and kept, so reopening scoring starts
    // from what was already marked rather than a blank board.
    var deadPoints: [Point]
    var sekiPoints: [Point]
    // Who is playing each colour, when there is anything to say: the signed-
    // in user's name goes on the side they took, and the other side is left
    // to its colour. Absent in games saved before names existed, which is
    // why these are optional.
    var blackName: String?
    var whiteName: String?
    // The id this game was given when it was published to the server, once
    // it has been. The device's own copy stays as it is — publishing sends
    // a finished game up, it doesn't move it.
    var publishedGameId: String?
    // The game this one was continued from, when it is a variation of
    // another — somewhere a different move was tried. Carried up when it is
    // published so the progress series can leave variations out of the
    // results. nil for a game begun from an empty board.
    var continuedFrom: String?
    // Which move of that game it carries on from. Absent in variations made
    // before this was kept, where the branch point cannot be recovered: the
    // new game's own moves have been added to the ones it inherited and
    // nothing marks where one ends.
    var continuedFromMove: Int?
    // Set only for a game shared with a nearby device: the colour this
    // device plays, the guest taking the other. nil means nobody else is
    // playing and both colours are this player's.
    var hostColor: StoneColor?
    // Set for a game against the computer on this device. Absent in every
    // game saved before it existed, which is why it is optional.
    var computer: ComputerSeat?
    // Short labels the person put on the game, sent up with it when it is
    // published. Absent in games saved before tags were kept here.
    var tags: [String]?
    // Which of those tags says what family of games this one belongs to.
    // Its own field rather than a flag on the list, so a game cannot be in
    // two arenas at once — there is nowhere to write a second. Absent in
    // every game saved before arenas, and in any game that is in none.
    var arena: String?
    // Only set once scoring has been finalised: a resignation's result is
    // derivable from the log, a counted one is not.
    var scoredResult: String?
    var scoredBlack: Double?
    var scoredWhite: Double?
    // The clock, for a game that has one. Absent in every game saved before
    // these games had clocks, and in every untimed one, which is why it is
    // optional.
    var clock: StoredClock?
    // The side whose clock ran out. Kept beside the log for the same reason
    // a counted result is: nothing was played, so the log cannot say it.
    var timedOut: StoneColor?

    var configuration: GameConfiguration {
        GameConfiguration(size: size, handicap: handicap, komi: komi)
    }

    var gameEvents: [GameEvent] {
        events.compactMap(\.event)
    }

    var tagList: [String] { tags ?? [] }

    func isArena(_ tag: String) -> Bool {
        arena?.caseInsensitiveCompare(tag) == .orderedSame
    }

    /// What the person is called in their own seat: the one that is not the
    /// computer's, or either of the two when they hold both.
    var personName: String? {
        guard let computer else { return blackName ?? whiteName }
        return computer.colour == .black ? whiteName : blackName
    }

    /// The id the server knows this game by when it keeps it (sync): the
    /// device's own, without the prefix that says where the game lives.
    var serverId: String {
        id.hasPrefix(offlineGameIdPrefix) ? String(id.dropFirst(offlineGameIdPrefix.count)) : id
    }


    /// How this game ended, when it ended in a way its log cannot say: a
    /// count, or a clock running out. SGF's own notation, which is what the
    /// server sends too, so one renderer serves both.
    var storedResult: String? {
        if let scoredResult { return scoredResult }
        guard let timedOut else { return nil }
        return timedOut == .black ? "W+T" : "B+T"
    }

    var isFinished: Bool {
        storedResult != nil || GameFlow.replay(gameEvents, configuration: configuration).status == .finished
    }


    /// Whether the list's search finds this game: the query is somewhere in
    /// its title or in a tag, ignoring case. Not the players: there are two,
    /// the person and the computer or nobody, and no one searches for those.
    func matches(_ query: String) -> Bool {
        let fields = [title].compactMap { $0 } + tagList
        return fields.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    // Which side this device plays: one colour once the game is shared with
    // a nearby device or played against the computer, both while it is
    // nobody else's.
    var myColor: MyColor {
        if let computer {
            return computer.colour == .black ? .white : .black
        }
        switch hostColor {
        case .black: return .black
        case .white: return .white
        case nil: return .both
        }
    }
}

enum OfflineGameStoreError: LocalizedError {
    case notFound
    case invalidTag
    case tooManyTags
    case alreadyInArena(String)

    // The same wording the server answers with for the same refusals, so a
    // tag is turned down in the same words wherever it is added.
    var errorDescription: String? {
        switch self {
        case .notFound:
            return "Game not found"
        case .invalidTag:
            return String(
                format: String(localized: "A tag must be 1-%@ characters of letters, numbers, spaces, - or _"),
                String(OfflineGameStore.maxTagLength)
            )
        case .tooManyTags:
            return String(
                format: String(localized: "A game can have at most %@ tags"),
                String(OfflineGameStore.maxTagsPerGame)
            )
        case .alreadyInArena(let arena):
            return String(format: String(localized: "This game is already in the arena %@"), arena)
        }
    }
}

// Every offline game id starts with this, which is how the app knows to
// reach for the device rather than the network — see GameTransports.
let offlineGameIdPrefix = "offline-"

extension Notification.Name {
    /// A game kept on this phone has changed, or been deleted.
    static let offlineGameSaved = Notification.Name("go-offline-game-saved")
}

func isOfflineGameId(_ id: String) -> Bool {
    id.hasPrefix(offlineGameIdPrefix)
}

final class OfflineGameStore {
    static let shared = OfflineGameStore()

    private let directory: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.directory = base.appendingPathComponent("OfflineGames", isDirectory: true)
        }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    private func url(for id: String) -> URL {
        // Ids are generated here and always "offline-<uuid>", so they can't
        // contain a path separator — but a file name is built from one, so
        // this doesn't take that on trust.
        let safe = id.replacingOccurrences(of: "/", with: "_")
        return directory.appendingPathComponent("\(safe).json")
    }

    func create(
        size: Int,
        handicap: Int,
        komi: Double?,
        title: String?,
        blackName: String? = nil,
        whiteName: String? = nil,
        hostColor: StoneColor? = nil,
        computer: ComputerSeat? = nil,
        tags: [String] = [],
        arena: String? = nil,
        timeControl: String? = nil
    ) throws -> OfflineGameRecord {
        let configuration = GameConfiguration(size: size, handicap: handicap, komi: komi)
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let record = OfflineGameRecord(
            id: offlineGameIdPrefix + UUID().uuidString.lowercased(),
            title: title?.isEmpty == true ? nil : title,
            size: size,
            handicap: handicap,
            komi: configuration.komi,
            createdAt: now,
            updatedAt: now,
            events: GameFlow.openingEvents(configuration: configuration).map(StoredGameEvent.init),
            deadPoints: [],
            sekiPoints: [],
            blackName: blackName,
            whiteName: whiteName,
            hostColor: hostColor,
            computer: computer,
            tags: tags.isEmpty ? nil : tags,
            arena: arena,
            scoredResult: nil,
            scoredBlack: nil,
            scoredWhite: nil,
            // Parked until the board opens, which is the only time it runs.
            clock: Self.clock(for: timeControl),
            timedOut: nil
        )
        try save(record)
        return record
    }

    /// Both sides' clocks as the chosen time control starts them, or nil
    /// where there is no clock to keep: an unlimited game, and a game saved
    /// before these games had one.
    // A clock of a day a move is for a game whose other side is somewhere
    // else, on their own device. A game kept here is not one of those, so
    // the forms don't offer it and a preset saved before they stopped
    // offering it starts an untimed game, like no time control at all.
    private static func clock(for timeControl: String?) -> StoredClock? {
        guard let timeControl, let name = TimeControl(rawValue: timeControl), name != .correspondence,
              let preset = resolveTimeControl(timeControl) else { return nil }
        let start = ClockState(
            remainingMs: preset.mainTimeSeconds * 1000,
            periodsLeft: preset.byoyomiPeriods
        )
        return StoredClock(timeControl: name, black: start, white: start, startedAt: nil)
    }

    /// A new game for a preset whose mode is played on this device. `myName`
    /// is what the person is called in their seat (nil: the seat shows as
    /// Black or White).
    func create(from preset: QuickGamePreset, title: String? = nil, myName: String?) throws -> OfflineGameRecord {
        switch preset.mode {
        case "computer":
            let rank = preset.katagoRank ?? KataGo.defaultRank
            let mine: StoneColor = preset.color == "random"
                ? [.black, .white].randomElement()!
                : (preset.color == "white" ? .white : .black)
            let computerName = KataGo.label(rank)
            return try create(
                size: preset.size,
                handicap: preset.handicap,
                komi: preset.komi,
                title: title,
                blackName: mine == .black ? myName : computerName,
                whiteName: mine == .white ? myName : computerName,
                computer: ComputerSeat(rank: rank, colour: mine == .black ? .white : .black),
                tags: preset.arena.map { [$0] } ?? [],
                arena: preset.arena,
                timeControl: preset.timeControl
            )
        case "nearby":
            let hostColor: StoneColor = preset.color == "white" ? .white : .black
            return try create(
                size: preset.size,
                handicap: preset.handicap,
                komi: preset.komi,
                title: title,
                blackName: hostColor == .black ? myName : nil,
                whiteName: hostColor == .white ? myName : nil,
                hostColor: hostColor,
                tags: preset.arena.map { [$0] } ?? [],
                arena: preset.arena,
                timeControl: preset.timeControl
            )
        default:
            // One device, both colours.
            return try create(
                size: preset.size,
                handicap: preset.handicap,
                komi: preset.komi,
                title: title,
                blackName: myName,
                whiteName: myName,
                tags: preset.arena.map { [$0] } ?? [],
                arena: preset.arena,
                timeControl: preset.timeControl
            )
        }
    }

    func load(_ id: String) throws -> OfflineGameRecord {
        guard let data = FileManager.default.contents(atPath: url(for: id).path) else {
            throw OfflineGameStoreError.notFound
        }
        return try decoder.decode(OfflineGameRecord.self, from: data)
    }

    func save(_ record: OfflineGameRecord, touching: Bool = true) throws {
        var updated = record
        if touching {
            updated.updatedAt = Int(Date().timeIntervalSince1970 * 1000)
        }
        // Written whole, to a temporary file, then moved into place: a
        // crash mid-write leaves the previous game intact rather than a
        // half-written log that replays into nonsense.
        let data = try encoder.encode(updated)
        let destination = url(for: record.id)
        let temporary = destination.appendingPathExtension("writing")
        try data.write(to: temporary, options: .atomic)
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        // A change, which is what sends a game up. Saving that it has been
        // sent is not one.
        if touching {
            NotificationCenter.default.post(name: .offlineGameSaved, object: record.id)
        }
    }

    /// Puts a name on the seat of the person whose game this is, where there is
    /// none. A game started with nobody signed in has no names, and shows as
    /// Black and White; once it is kept on an account it is that account's
    /// owner who played it. The computer's seat has its own name, a nearby
    /// game has the host's, and a name already there is left alone. Not a
    /// change to the game, so it is not sent.
    func claimSeats(_ id: String, for name: String) throws {
        var record = try load(id)
        guard record.hostColor == nil, !name.isEmpty else { return }
        let before = (record.blackName, record.whiteName)
        if let computer = record.computer {
            if computer.colour == .black {
                record.whiteName = record.whiteName ?? name
            } else {
                record.blackName = record.blackName ?? name
            }
        } else {
            record.blackName = record.blackName ?? name
            record.whiteName = record.whiteName ?? name
        }
        guard (record.blackName, record.whiteName) != before else { return }
        try save(record, touching: false)
    }

    // The server's rule for a title (sanitizeTitle): trimmed, a hundred
    // characters at most, and empty means none.
    func setTitle(_ id: String, to title: String) throws {
        var record = try load(id)
        let trimmed = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        record.title = trimmed.isEmpty ? nil : trimmed
        try save(record)
    }

    // The server's rules for a tag (sanitizeTag, MAX_TAG_LENGTH,
    // MAX_TAGS_PER_GAME): runs of whitespace collapse to one space, 1 to 16
    // characters, starting with a letter or number and then letters,
    // numbers, spaces, - or _; at most 12 to a game, and a tag is the same
    // tag whatever its case.
    static let maxTagLength = 16
    static let maxTagsPerGame = 12

    static func cleanTag(_ raw: String) -> String? {
        let words = raw.split(whereSeparator: { $0.isWhitespace })
        let tag = words.joined(separator: " ")
        guard !tag.isEmpty, tag.count <= maxTagLength,
              tag.range(of: #"^[\p{L}\p{N}][\p{L}\p{N} _-]*$"#, options: .regularExpression) != nil
        else { return nil }
        return tag
    }

    /// Adds a tag and answers with the game's tags and its arena. Adding
    /// one it already has is not an error; adding a second arena is, and
    /// the error names the one already there, since taking that one off is
    /// the way through.
    @discardableResult
    func addTag(_ id: String, _ raw: String, kind: TagKind = .other) throws -> GameTags {
        var record = try load(id)
        guard let tag = Self.cleanTag(raw) else { throw OfflineGameStoreError.invalidTag }
        // A word the games here already call an arena is one wherever it
        // appears, whatever the caller asked for — the same rule the server
        // keeps in its vocabulary, read off the games instead.
        let known = arenaWords()
        let settled: TagKind = known.contains(tag.lowercased()) ? .arena : kind
        if settled == .arena, let arena = record.arena, arena.caseInsensitiveCompare(tag) != .orderedSame {
            throw OfflineGameStoreError.alreadyInArena(arena)
        }
        var tags = record.tagList
        if !tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            guard tags.count < Self.maxTagsPerGame else { throw OfflineGameStoreError.tooManyTags }
            tags.append(tag)
        }
        record.tags = tags
        if settled == .arena {
            record.arena = tag
        }
        try save(record)
        return GameTags(tags: tags, arena: record.arena)
    }

    @discardableResult
    func removeTag(_ id: String, _ tag: String) throws -> GameTags {
        var record = try load(id)
        let tags = record.tagList.filter { $0.caseInsensitiveCompare(tag) != .orderedSame }
        record.tags = tags.isEmpty ? nil : tags
        if record.isArena(tag) {
            record.arena = nil
        }
        try save(record)
        return GameTags(tags: tags, arena: record.arena)
    }

    /// Every word the games kept here call an arena, lowercased.
    func arenaWords() -> Set<String> {
        Set(all().compactMap { $0.arena?.lowercased() })
    }

    /// Moves a word between the picker's two rows across every game kept
    /// here, which is what makes it one sort of tag everywhere.
    ///
    /// Promoting is refused when some game would then be in two arenas, and
    /// the refusal names the arena standing in the way; demoting never
    /// clashes with anything.
    func setTagKind(_ raw: String, _ kind: TagKind) throws {
        guard let tag = Self.cleanTag(raw) else { throw OfflineGameStoreError.invalidTag }
        let carrying = all().filter { record in
            record.tagList.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
        }
        if kind == .arena,
           let clash = carrying.compactMap({ $0.arena }).first(where: { $0.caseInsensitiveCompare(tag) != .orderedSame }) {
            throw OfflineGameStoreError.alreadyInArena(clash)
        }
        for var record in carrying {
            record.arena = kind == .arena ? tag : (record.isArena(tag) ? nil : record.arena)
            try save(record)
        }
    }

    /// The tags on the games kept here, most used first, each with the sort
    /// of tag it is: what the picker offers when there is no account to ask.
    func tagSuggestions() -> [TagSuggestion] {
        var counts: [String: (tag: String, count: Int)] = [:]
        for tag in all().flatMap(\.tagList) {
            let key = tag.lowercased()
            counts[key] = (counts[key]?.tag ?? tag, (counts[key]?.count ?? 0) + 1)
        }
        let arenas = arenaWords()
        return counts.values
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag.localizedCaseInsensitiveCompare($1.tag) == .orderedAscending }
            .map { TagSuggestion(tag: $0.tag, kind: arenas.contains($0.tag.lowercased()) ? .arena : .other, count: $0.count) }
    }

    func delete(_ id: String) throws {
        try? FileManager.default.removeItem(at: url(for: id))
        NotificationCenter.default.post(name: .offlineGameSaved, object: nil)
    }

    // Newest first, matching the order the games list uses.
    func all() -> [OfflineGameRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { file in
                guard let data = FileManager.default.contents(atPath: file.path) else { return nil }
                return try? decoder.decode(OfflineGameRecord.self, from: data)
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }
}

// What POST /api/games/import is sent: the moves and settings of a finished
// game, and the computer's seat when it played one. The result is not in
// it; the server counts the game from the moves.
struct PublishedGameBody: Encodable {
    struct Event: Encodable {
        let type: String
        let color: String?
        let x: Int?
        let y: Int?
    }

    struct Opponent: Encodable {
        let engine: String
        let rank: String
        // The computer's colour.
        let colour: String
    }

    let size: Int
    let handicap: Int
    let komi: Double
    let title: String?
    // When the game began on the device, in epoch milliseconds. A game may
    // be played with no signal and published days later, so the time it
    // arrives says nothing about when it was played — and the progress
    // chart now asks what hour of the day a game was played at.
    let startedAt: Int
    let events: [Event]
    let deadPoints: [Point]
    let sekiPoints: [Point]
    let tags: [String]
    // Which of them is the arena, so a game published from this phone keeps
    // the family it belonged to here. Without it the word would arrive as
    // an ordinary tag unless the account already called it an arena.
    let arena: String?
    let opponent: Opponent?
    // The game this one was continued from, if any, and where it branched.
    let continuedFrom: String?
    let continuedFromMove: Int?
}

extension OfflineGameRecord {
    func publishedBody(tags: [String]) -> PublishedGameBody {
        PublishedGameBody(
            size: size,
            handicap: handicap,
            komi: komi,
            title: title,
            startedAt: createdAt,
            events: events.map { event in
                PublishedGameBody.Event(type: event.type, color: event.color?.rawValue, x: event.point?.x, y: event.point?.y)
            },
            deadPoints: deadPoints,
            sekiPoints: sekiPoints,
            tags: tags,
            arena: arena,
            opponent: computer.map { PublishedGameBody.Opponent(engine: "katago", rank: $0.rank, colour: $0.colour.rawValue) },
            continuedFrom: continuedFrom,
            continuedFromMove: continuedFromMove
        )
    }
}

extension OfflineGameRecord {
    // The list shows server games and offline ones side by side, so an
    // offline game has to describe itself in the same shape.
    var summary: GameSummary {
        let flow = GameFlow.replay(gameEvents, configuration: configuration)
        let status = storedResult != nil ? GameStatus.finished : flow.status
        return GameSummary(
            id: id,
            size: size,
            handicap: handicap,
            komi: komi,
            title: title,
            status: status.rawValue,
            result: nil,
            shortResult: storedResult ?? flow.shortResult,
            createdAt: createdAt,
            updatedAt: updatedAt,
            blackUsername: displayName(blackName, colour: .black),
            whiteUsername: displayName(whiteName, colour: .white),
            blackUserId: nil,
            whiteUserId: nil,
            myColor: myColor,
            isAiOpponent: computer != nil,
            katagoRank: computer?.rank,
            timeControl: clock?.timeControl,
            starred: false,
            tags: tagList,
            arena: arena,
            isUnpublished: publishedGameId == nil
        )
    }
}

// A side's label: the name recorded for it, or just its colour. The two mix
// freely — the signed-in player's name on one side, "White" on the other.
func displayName(_ name: String?, colour: StoneColor) -> String {
    if let name, !name.isEmpty {
        return name
    }
    return colour == .black ? String(localized: "Black") : String(localized: "White")
}
