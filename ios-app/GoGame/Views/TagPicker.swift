import SwiftUI

// Picking a tag, wherever that is done: the tags this user has used before
// as capsules with a +, most-used first, and a field for a new one that
// stays out of the way until the + at the end of the row asks for it.
//
// It only offers; what happens to a chosen tag is the caller's business —
// the game's own sheet sends it to the server, the new-game form keeps it
// until the game exists. Whatever is already chosen is passed in, so the
// row never offers a tag that is on the game already.
struct TagPicker: View {
    let selected: [String]
    // The arena among the chosen tags, if one has been picked. A game is in
    // one arena at a time, so with one in hand the arena row has nothing
    // left to offer and the Arena button is not drawn.
    var arena: String?
    var isBusy = false
    // For a game, or a preset, kept on this phone: the vocabulary is the
    // tags on the games here, and there is no server to ask.
    var isOnDevice = false
    // Returns whether the tag was taken, which is what decides if the
    // field clears itself or stays put with what was typed.
    let onAdd: (String, TagKind) async -> Bool
    // Moving a word to the other row, which is a change to the vocabulary
    // rather than to this game: nil where the caller cannot make it.
    var onMove: ((String, TagKind) async -> Void)?

    @State private var suggestions: [TagSuggestion] = []
    @State private var draft = ""
    @State private var isAddingTag = false
    @FocusState private var fieldFocused: Bool

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // What the server accepts — MAX_TAG_LENGTH in server/src/server.ts, and the
    // web client's maxLength on the same field.
    private static let maxTagLength = 16

    private var offered: [TagSuggestion] {
        let taken = Set(selected.map { $0.lowercased() })
        return suggestions.filter { !taken.contains($0.tag.lowercased()) }
    }

    // One row each, arenas above. Once a game has an arena the row above is
    // empty: the way to a different one is to take this one off first.
    private var offeredArenas: [TagSuggestion] {
        arena == nil ? offered.filter { $0.kind == .arena } : []
    }

    private var offeredOther: [TagSuggestion] {
        offered.filter { $0.kind == .other }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Two rows, so which sort a tag is can be read off where it
            // sits rather than from a mark on it. The arena row is left
            // out entirely when it would be empty: an empty row above a
            // full one reads as something missing.
            if !offeredArenas.isEmpty {
                suggestionsRow(offeredArenas, kind: .arena)
                    .accessibilityLabel(Text("Arenas"))
            }
            suggestionsRow(offeredOther, kind: .other, showsNewTag: true)
                .accessibilityLabel(Text("Other tags"))
            if isAddingTag {
                newTagField
            }
        }
        // Again whenever the chosen tags change: adding one changes the
        // order of the list, and removing one from its last game takes it
        // off the list.
        .task(id: SuggestionKey(selected: selected, isOnDevice: isOnDevice)) { await loadSuggestions() }
    }

    private func suggestionsRow(
        _ shown: [TagSuggestion],
        kind: TagKind,
        showsNewTag: Bool = false
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(shown, id: \.tag) { suggestion in
                    Button {
                        Task { _ = await add(suggestion.tag, kind: kind) }
                    } label: {
                        suggestionChip(suggestion)
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                    // Moving a word to the other row is not a change to
                    // this game, so it is not one of the taps: it is held
                    // for, where a rename or a delete would be.
                    .contextMenu {
                        if let onMove {
                            Button {
                                Task {
                                    await onMove(suggestion.tag, kind == .arena ? .other : .arena)
                                    // The rows are drawn from the
                                    // vocabulary, and it has just changed.
                                    await loadSuggestions()
                                }
                            } label: {
                                // The same words the web client puts on the
                                // arrow beside a chip, naming the tag: the
                                // menu is open over one chip, but a held
                                // menu can be read apart from what opened it.
                                Label(
                                    String(
                                        format: kind == .arena
                                            ? String(localized: "Move %@ down to the other tags")
                                            : String(localized: "Move %@ up to the arenas"),
                                        suggestion.tag
                                    ),
                                    systemImage: kind == .arena ? "arrow.down" : "arrow.up"
                                )
                            }
                        }
                    }
                }
                if showsNewTag {
                    newTagButton
                }
            }
            .padding(.horizontal, 1)
        }
    }

    private var newTagButton: some View {
        Button {
            // A second press closes it again, so the chip that
            // opened the field is also the way out of it.
            isAddingTag.toggle()
            fieldFocused = isAddingTag
            if !isAddingTag { draft = "" }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isAddingTag ? "xmark" : "plus")
                Text("New tag").lineLimit(1)
            }
            // A chip is one line, however little room the row gives
            // it: it keeps its own width and the row scrolls instead.
            .fixedSize()
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            // The secondary button's look (see the design system):
            // no fill, a border and a label in the same colour. A
            // capsule like the tags beside it, and the border is
            // drawn inside the shape so the chip is no taller than
            // they are.
            .foregroundStyle(Igo5.outline)
            .overlay(Capsule().strokeBorder(Igo5.outline, lineWidth: Igo5.borderWidth))
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }

    // Drawn at a fixed size rather than left to the symbol's own metrics:
    // a glyph that decides its own height decides its button's height
    // too, which is what had these two buttons disagreeing. 15pt is under
    // the text's line height, so the word sets the height and both
    // buttons match whether or not they carry an icon.
    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .resizable()
            .scaledToFit()
            .frame(width: 15, height: 15)
    }

    private func suggestionChip(_ suggestion: TagSuggestion) -> some View {
        HStack(spacing: 4) {
            Text(suggestion.tag)
                .font(.subheadline)
                .lineLimit(1)
            Image(systemName: "plus")
                .font(.caption)
                .foregroundStyle(Color.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        // The tint is what an arena is marked by here, as it is on the
        // chips of a game. No glyph beside the word: the row it sits on
        // already says which sort it is, and the two together say it twice.
        .background(
            suggestion.kind == .arena ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.08),
            in: Capsule()
        )
        .accessibilityLabel(Text("Add tag \(suggestion.tag)"))
    }

    // Arena makes the word the family this game belongs to; Add makes it an
    // ordinary label. Two buttons rather than a switch, so which one was
    // pressed is the whole answer. Arena is absent once the game has one,
    // for the same reason its row above is.
    private var newTagField: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Add a tag", text: $draft)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.done)
                .focused($fieldFocused)
                .onSubmit { Task { _ = await add(trimmedDraft, kind: .other) } }
                // Stops at the length the server accepts, rather than letting
                // the player type past it and find out when Add is refused.
                .onChange(of: draft) { _, typed in
                    if typed.count > Self.maxTagLength {
                        draft = String(typed.prefix(Self.maxTagLength))
                    }
                }

            // No Cancel here: the chip that opened this closes it again,
            // and a third button crowds the row enough to wrap the first
            // onto two lines and shove it out of line with Add.
            HStack(spacing: 8) {
                if arena == nil {
                    Button {
                        Task { _ = await add(trimmedDraft, kind: .arena) }
                    } label: {
                        // No icon: a glyph is drawn small beside a word
                        // whatever size it is given, and matching one to
                        // the plus was two fixes deep already. The word
                        // says it.
                        Text("Arena").lineLimit(1)
                    }
                    .buttonStyle(.igo5Secondary)
                    .disabled(isBusy || trimmedDraft.isEmpty)
                }
                Button {
                    Task { _ = await add(trimmedDraft, kind: .other) }
                } label: {
                    // Spelled out with titleAndIcon below, because a
                    // prominent button drops a Label's icon once it is
                    // enabled and keeps it while disabled — so the +
                    // appeared only on the button you couldn't press.
                    Label {
                        Text("Add").lineLimit(1)
                    } icon: {
                        icon("plus")
                    }
                    .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.igo5Primary)
                .disabled(isBusy || trimmedDraft.isEmpty)
            }
        }
    }

    private func add(_ tag: String, kind: TagKind) async -> Bool {
        guard !tag.isEmpty else { return false }
        guard await onAdd(tag, kind) else { return false }
        draft = ""
        isAddingTag = false
        return true
    }

    private func loadSuggestions() async {
        if isOnDevice {
            suggestions = OfflineGameStore.shared.tagSuggestions()
            return
        }
        // A vocabulary that fails to load is a row with only the + on it,
        // not an error worth saying anything about.
        suggestions = (try? await APIClient.tagSuggestions()) ?? suggestions
    }

    private struct SuggestionKey: Hashable {
        let selected: [String]
        let isOnDevice: Bool
    }
}
