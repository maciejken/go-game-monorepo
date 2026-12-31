import SwiftUI

// Lays subviews out left to right, wrapping to a new line when the next one
// wouldn't fit — what a row of tag chips needs and what neither HStack (one
// line, squeezed) nor LazyVGrid (fixed columns, ragged for variable-width
// chips) gives.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var widestRow: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if rowWidth > 0, rowWidth + spacing + size.width > maxWidth {
                totalHeight += rowHeight + spacing
                widestRow = max(widestRow, rowWidth)
                rowWidth = 0
                rowHeight = 0
            }
            rowWidth += (rowWidth > 0 ? spacing : 0) + size.width
            rowHeight = max(rowHeight, size.height)
        }
        widestRow = max(widestRow, rowWidth)
        // The width offered, not the width used — whenever one was offered.
        //
        // Reporting the tighter figure shrink-wrapped the layout to exactly
        // its own content, and SwiftUI then placed it in bounds of that
        // width. That put the last chip of a row exactly on the boundary
        // `placeSubviews` tests with `>`, so a sub-point difference either
        // way — rounding the bounds to the display's pixel grid, or the
        // order the widths were added up in — wrapped a chip that had just
        // been counted as fitting. The height was measured before that
        // wrap and so did not include the row it created, and the stray
        // chip drew over whatever came next: in the progress list, the
        // game's title.
        //
        // It is only ever wrong in one direction, which is why it took a
        // particular row on a particular phone to show it: a layout whose
        // chips overflow the line already reports `maxWidth` and has
        // always been safe.
        //
        // Filling the offered width changes nothing to look at. Every one
        // of these is a row of chips at the leading edge of a column.
        return CGSize(
            width: maxWidth.isFinite ? maxWidth : widestRow,
            height: totalHeight + rowHeight
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// A tag as a capsule: plain on a game-list row, and with an × wherever it
// can be removed.
struct TagChip: View {
    let tag: String
    // The arena wears the yellow with an ink label — the one treatment in
    // this app that says "this is the one that matters", the same as the
    // tab bar's pill and the primary button. An accent tint was tried
    // first and could not be told from a plain chip at this size.
    var isArena = false
    var onRemove: (() -> Void)?

    // Ink on the yellow in both themes, because the yellow does not flip:
    // see the design system. Everything else stays secondary.
    private var label: Color { isArena ? Igo5.ink : .secondary }

    var body: some View {
        HStack(spacing: 4) {
            Text(tag)
                .font(.caption)
                .foregroundStyle(label)
                .lineLimit(1)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(label)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove tag \(tag)")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, onRemove == nil ? 8 : 5)
        .padding(.vertical, 3)
        .background(
            isArena ? Igo5.yellow : Color.primary.opacity(0.08),
            in: Capsule()
        )
        .accessibilityLabel(isArena ? Text("Arena \(tag)") : Text("Tag \(tag)"))
    }
}

// The ⋮ menu's Title & tags sheet: the game's title in an editable field,
// its tags as chips with an × each plus one field for adding another, and a
// star toggling the game in and out of the viewer's favourites. No
// validation of its own beyond a length cap — the server checks both the
// title and every tag, and whatever it rejects is shown under the fields.
//
// Only the two players can edit a title or tags (the server enforces it
// too); anyone else sees them read-only, since the star is open to
// everyone and is reached through this same sheet.
//
// A game held on this device has a title and tags, kept on the device and
// sent up with it if it is published. It has no star and nothing to share:
// favourites are the server's, per account, and the other player's name is
// the only other name on it.
struct TitleTagsSheetView: View {
    let gameId: String
    let title: String?
    let tags: [String]
    // Which of them says what family of games this one belongs to, if any.
    let arena: String?
    let starred: Bool
    let canEdit: Bool
    let isOnDevice: Bool
    let onTitleChange: (String?) -> Void
    let onTagsChange: (GameTags) -> Void
    let onStarredChange: (Bool) -> Void
    // Reported back so the sheet's detent can be exactly as tall as this
    // content, which changes as chips wrap onto more rows.
    @Binding var contentHeight: CGFloat

    @State private var titleDraft = ""
    @State private var errorMessage: String?
    @State private var isBusy = false
    // The title reads as a heading until the pencil is pressed; only then
    // does it become something to type in.
    @State private var isEditingTitle = false
    @FocusState private var titleFieldFocused: Bool

    private var trimmedTitle: String {
        titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ZStack {
                Text("Title & tags")
                    .font(.headline)
                HStack {
                    Spacer()
                    if !isOnDevice { starButton }
                }
            }
            titleRow
            if tags.isEmpty {
                Text("No tags yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                FlowLayout(spacing: 8) {
                    ForEach(orderedTags, id: \.self) { tag in
                        chip(tag)
                    }
                }
            }
            if canEdit {
                TagPicker(
                    selected: tags,
                    arena: arena,
                    isBusy: isBusy,
                    isOnDevice: isOnDevice,
                    onAdd: { tag, kind in await add(tag, kind: kind) }
                )
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .padding()
        .keyboardDoneButton()
        .onAppear { titleDraft = title ?? "" }
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: TagsSheetHeightKey.self, value: proxy.size.height)
            }
        }
        .onPreferenceChange(TagsSheetHeightKey.self) { height in
            contentHeight = height
        }
    }

    @ViewBuilder
    private var titleRow: some View {
        if isEditingTitle {
            HStack(spacing: 8) {
                TextField("Game title", text: $titleDraft)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.done)
                    .focused($titleFieldFocused)
                    .onSubmit { Task { await saveTitle() } }
                Button("Save") { Task { await saveTitle() } }
                    .disabled(isBusy)
            }
        } else {
            HStack(spacing: 8) {
                Text(title?.isEmpty == false ? title! : String(localized: "Untitled game"))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(title?.isEmpty == false ? Color.primary : Color.secondary)
                    .lineLimit(2)
                if canEdit {
                    Button {
                        titleDraft = title ?? ""
                        isEditingTitle = true
                    } label: {
                        Image(systemName: "pencil")
                            .font(.subheadline)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Edit title")
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var starButton: some View {
        Button {
            Task { await toggleStarred() }
        } label: {
            Image(systemName: starred ? "star.fill" : "star")
                .font(.title3)
                .foregroundStyle(starred ? Color.yellow : Color.secondary)
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .accessibilityLabel(starred ? "Remove from favourites" : "Add to favourites")
    }

    /// The arena first, then the rest in the order they were added — the
    /// same order a game card uses, so the sheet and the card agree about
    /// which tag the eye should reach first.
    private var orderedTags: [String] {
        guard let arena, tags.contains(where: { $0.caseInsensitiveCompare(arena) == .orderedSame }) else {
            return tags
        }
        return [arena] + tags.filter { $0.caseInsensitiveCompare(arena) != .orderedSame }
    }

    private func isArena(_ tag: String) -> Bool {
        arena?.caseInsensitiveCompare(tag) == .orderedSame
    }

    @ViewBuilder
    private func chip(_ tag: String) -> some View {
        HStack(spacing: 4) {
            Text(tag)
                .font(.subheadline)
                .foregroundStyle(isArena(tag) ? Igo5.ink : .primary)
                .lineLimit(1)
            if canEdit {
                Button {
                    Task { await remove(tag) }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(isArena(tag) ? Igo5.ink : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityLabel("Remove tag \(tag)")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, canEdit ? 8 : 12)
        .padding(.vertical, 6)
        // The yellow is the whole mark: no glyph beside the word, because
        // the label below says it in words for anyone who is not scanning
        // for a colour.
        .background(
            isArena(tag) ? Igo5.yellow : Color.primary.opacity(0.08),
            in: Capsule()
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isArena(tag) ? Text("Arena \(tag)") : Text("Tag \(tag)"))
        // Held rather than tapped, because the tap on this chip is already
        // spoken for by the × and because naming the family a game belongs
        // to is not something to do by accident. On the tag itself: it is a
        // question about that word, so it is asked where the word is.
        .contextMenu {
            if canEdit {
                if isArena(tag) {
                    Button { Task { await chooseArena(nil) } } label: {
                        Label(String(localized: "No arena"), systemImage: "tag.slash")
                    }
                } else {
                    Button { Task { await chooseArena(tag) } } label: {
                        Label(String(localized: "Make this the arena"), systemImage: "tag")
                    }
                }
            }
        }
    }

    private func saveTitle() async {
        let newTitle = trimmedTitle
        guard !isBusy, newTitle != (title ?? "") else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            if isOnDevice {
                try OfflineGameStore.shared.setTitle(gameId, to: newTitle)
            } else {
                try await APIClient.setTitle(gameId: gameId, title: newTitle)
            }
            onTitleChange(newTitle.isEmpty ? nil : newTitle)
            errorMessage = nil
            // Back to reading it, which also puts the keyboard away: the
            // field stayed open and focused after saving.
            isEditingTitle = false
            titleFieldFocused = false
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func toggleStarred() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await APIClient.setStarred(gameId: gameId, starred: !starred)
            onStarredChange(!starred)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func add(_ tag: String, kind: TagKind) async -> Bool {
        guard !tag.isEmpty, !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            if isOnDevice {
                onTagsChange(try OfflineGameStore.shared.addTag(gameId, tag, kind: kind))
            } else {
                onTagsChange(try await APIClient.addTag(gameId: gameId, tag: tag, kind: kind))
            }
            errorMessage = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    // A change to the vocabulary, not to this game: every game carrying the
    // word moves with it. The game's own tags are reread afterwards all the
    // same, since which of them is the arena may have just changed.
    /// Puts one word up or down, wherever it is kept.
    private func setKind(_ tag: String, _ kind: TagKind) async throws {
        if isOnDevice {
            try OfflineGameStore.shared.setTagKind(tag, kind)
        } else {
            try await APIClient.setTagKind(tag: tag, kind: kind)
        }
    }

    /// Makes one of this game's tags its arena, or leaves it in none.
    ///
    /// The one in hand goes down before the new one comes up, and that
    /// order is the whole trick: a word cannot be promoted while this very
    /// game still has another arena, since that is exactly the clash the
    /// one-arena rule refuses. If the promotion is then refused anyway —
    /// because some *other* game carrying the word has an arena of its own
    /// — the old one goes back up, so a refusal leaves the game as it was
    /// rather than with no arena at all.
    private func chooseArena(_ tag: String?) async {
        guard !isBusy, tag?.caseInsensitiveCompare(arena ?? "") != .orderedSame || tag == nil else { return }
        isBusy = true
        defer { isBusy = false }
        let previous = arena
        do {
            if let previous, tag?.caseInsensitiveCompare(previous) != .orderedSame {
                try await setKind(previous, .other)
            }
            if let tag {
                do {
                    try await setKind(tag, .arena)
                } catch {
                    if let previous { try? await setKind(previous, .arena) }
                    throw error
                }
            }
            onTagsChange(GameTags(tags: tags, arena: tag))
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func remove(_ tag: String) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            if isOnDevice {
                onTagsChange(try OfflineGameStore.shared.removeTag(gameId, tag))
            } else {
                onTagsChange(try await APIClient.removeTag(gameId: gameId, tag: tag))
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct TagsSheetHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
