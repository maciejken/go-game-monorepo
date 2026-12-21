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
    // The arena reads tinted, the same mark it carries in the picker and on
    // the game's own sheet, so one colour means one thing everywhere.
    var isArena = false
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            Text(tag)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove tag \(tag)")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, onRemove == nil ? 8 : 5)
        .padding(.vertical, 3)
        .background(
            isArena ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.08),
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
                    ForEach(tags, id: \.self) { tag in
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
                    onAdd: { tag, kind in await add(tag, kind: kind) },
                    onMove: { tag, kind in await move(tag, to: kind) }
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

    private func isArena(_ tag: String) -> Bool {
        arena?.caseInsensitiveCompare(tag) == .orderedSame
    }

    @ViewBuilder
    private func chip(_ tag: String) -> some View {
        HStack(spacing: 4) {
            Text(tag)
                .font(.subheadline)
                .lineLimit(1)
            if canEdit {
                Button {
                    Task { await remove(tag) }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityLabel("Remove tag \(tag)")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, canEdit ? 8 : 12)
        .padding(.vertical, 6)
        // The tint is the whole mark, as it is on a suggestion: no glyph
        // beside the word, because the label below says it in words for
        // anyone who is not scanning for a colour.
        .background(
            isArena(tag) ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.08),
            in: Capsule()
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isArena(tag) ? Text("Arena \(tag)") : Text("Tag \(tag)"))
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
    private func move(_ tag: String, to kind: TagKind) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            if isOnDevice {
                try OfflineGameStore.shared.setTagKind(tag, kind)
                let record = try OfflineGameStore.shared.load(gameId)
                onTagsChange(GameTags(tags: record.tagList, arena: record.arena))
            } else {
                try await APIClient.setTagKind(tag: tag, kind: kind)
                // What the move did to this game is already known: the word
                // is on it or it isn't, and the server was just told which
                // sort it is. No endpoint answers "this game's tags" on its
                // own, and refetching the whole game for one field is more
                // than the question needs.
                let carries = tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
                let moved = kind == .arena
                    ? (carries ? tag : arena)
                    : (isArena(tag) ? nil : arena)
                onTagsChange(GameTags(tags: tags, arena: moved))
            }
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
