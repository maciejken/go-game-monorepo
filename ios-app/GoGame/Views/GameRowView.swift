import SwiftUI

// Mirrors the metadata line built by client/src/pages/Home.tsx's
// GameListItem (metaParts/metaRows) for parity with the web client's list.
struct GameRowView: View {
    let game: GameSummary
    @Environment(SessionStore.self) private var session

    /// A game kept here that the server has never been told about. Only
    /// marked while signed in: signed out there is nowhere to publish to,
    /// and the line above the list already says where these games live.
    private var isOnlyHere: Bool {
        session.currentUser != nil && game.isUnpublished == true
    }

    private var metaParts: [String] {
        var parts = ["\(game.size)x\(game.size)"]
        if game.myColor != .both {
            let black = playerLabel(game.blackUsername, katagoRank: game.katagoRank) ?? "—"
            let white = playerLabel(game.whiteUsername, katagoRank: game.katagoRank) ?? "—"
            parts.append(String(localized: "%@ vs %@", defaultValue: "\(black) vs \(white)"))
        }
        if game.handicap > 0 {
            parts.append(String(localized: "handicap %lld", defaultValue: "handicap \(game.handicap)"))
        }
        let komi = game.komi.truncatingRemainder(dividingBy: 1) == 0
            ? String(Int(game.komi))
            : String(format: "%.1f", game.komi)
        parts.append(
            game.komi == 0
                ? String(localized: "no komi")
                : String(localized: "komi %@", defaultValue: "komi \(komi)")
        )
        parts.append(timeDetail(game.timeControl))
        if game.status == "finished" {
            parts.append(game.shortResult ?? String(localized: "no result"))
        }
        return parts
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title = game.title, !title.isEmpty {
                Text(title)
                    .font(.headline)
            }
            Text(metaParts.joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            // Read-only here (the game's own Tags sheet is where they're
            // edited) so a row that turned up via a tag search shows why.
            // A game this phone has never told the server about is marked
            // first in the same line, wearing the same capsule the tags do
            // (TagChip): it reads as one more thing that is true of the
            // game, which is what it is.
            if isOnlyHere || !game.tagList.isEmpty {
                FlowLayout(spacing: 6) {
                    if isOnlyHere {
                        Image(systemName: "iphone")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                            .accessibilityLabel(Text("Only on this phone"))
                    }
                    ForEach(game.orderedTags, id: \.self) { tag in
                        TagChip(tag: tag, isArena: game.isArena(tag))
                    }
                }
                .padding(.top, 2)
            }
        }
    }
}
