import SwiftUI

// Mirrors the metadata line built by client/src/pages/Home.tsx's
// GameListItem (metaParts/metaRows) for parity with the web client's list.
struct GameRowView: View {
    let game: GameSummary

    private var metaParts: [String] {
        var parts = ["\(game.size)x\(game.size)"]
        if game.myColor != .both {
            let black = playerName(game.blackUsername)
            let white = playerName(game.whiteUsername)
            parts.append(String(localized: "%@ vs %@", defaultValue: "\(black) vs \(white)"))
        }
        if game.isAiOpponent, let level = game.gnugoLevel {
            parts.append(String(localized: "level %lld", defaultValue: "level \(level)"))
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
        let time = game.timeControl.map(timeControlLabel) ?? String(localized: "∞")
        parts.append(String(localized: "Time: %@", defaultValue: "Time: \(time)"))
        if game.status == "finished" {
            parts.append(game.shortResult ?? String(localized: "no result"))
        }
        return parts
    }

    // KataGo is named with its rank, "KataGo 19k", as a game kept on the
    // device already names it; on the server its account is plain "katago".
    private func playerName(_ username: String?) -> String {
        guard let username else { return "—" }
        if username == "katago", let rank = game.katagoRank {
            return "KataGo \(rank)"
        }
        return username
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
            if !game.tagList.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(game.tagList, id: \.self) { tag in
                        TagChip(tag: tag)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func timeControlLabel(_ timeControl: TimeControl) -> String {
        switch timeControl {
        case .standard: return String(localized: "10m")
        case .correspondence: return String(localized: "24h/move")
        }
    }
}
