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
    // For a quick game preset, which carries one arena and nothing else:
    // the preset already fixes the mode, the size, the opponent and the
    // rank, so a label on every game it starts alike would say nothing that
    // tells them apart. Offering an ordinary tag there would also let a
    // word the vocabulary calls ordinary be taken for an arena, which it
    // would then not be on any game started from the preset.
    var arenasOnly = false
    var isBusy = false
    // For a game, or a preset, kept on this phone: the vocabulary is the
    // tags on the games here, and there is no server to ask.
    var isOnDevice = false
    // Returns whether the tag was taken, which is what decides if the
    // field clears itself or stays put with what was typed.
    // These rows only ever add. Which of a game's tags is its arena is
    // asked and answered in the sheet's own Arena row, where the question
    // is "which one" and the choices are the tags the game actually has.
    let onAdd: (String, TagKind) async -> Bool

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
            if arenasOnly {
                // One arena and nothing else. With one in hand there is
                // nothing left to offer and nothing to write, so the row
                // goes entirely — the chip's × above is how it is changed.
                if arena == nil {
                    suggestionsRow(offeredArenas, kind: .arena, showsNewTag: true)
                        .accessibilityLabel(Text("Arenas"))
                }
            } else {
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
            }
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
        // Ink on the yellow, which does not flip between themes; the plain
        // chips keep the label colour they have always had.
        let label: Color = suggestion.kind == .arena ? Igo5.ink : .secondary
        return HStack(spacing: 4) {
            Text(suggestion.tag)
                .font(.subheadline)
                .foregroundStyle(suggestion.kind == .arena ? Igo5.ink : .primary)
                .lineLimit(1)
            Image(systemName: "plus")
                .font(.caption)
                .foregroundStyle(label)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        // The same yellow a chosen arena wears on the game itself, so one
        // colour means one thing wherever a tag is drawn. No glyph beside
        // the word: the row it sits on already says which sort it is.
        .background(
            suggestion.kind == .arena ? Igo5.yellow : Color.primary.opacity(0.08),
            in: Capsule()
        )
        .accessibilityLabel(Text("Add tag \(suggestion.tag)"))
    }

    // Arena makes the word the family this game belongs to; Add makes it an
    // ordinary label. Two buttons rather than a switch, so which one was
    // pressed is the whole answer. Arena is absent once the game has one,
    // for the same reason its row above is.
    private var draftField: some View {
        // The placeholder says which of the two is being written, since in
        // the preset it is the only thing on screen that could.
        TextField(
            arenasOnly ? String(localized: "Add arena") : String(localized: "Add a tag"),
            text: $draft
        )
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .submitLabel(.done)
            .focused($fieldFocused)
            .onSubmit { Task { _ = await add(trimmedDraft, kind: arenasOnly ? .arena : .other) } }
            // Stops at the length the server accepts, rather than letting
            // the player type past it and find out when Add is refused.
            .onChange(of: draft) { _, typed in
                if typed.count > Self.maxTagLength {
                    draft = String(typed.prefix(Self.maxTagLength))
                }
            }
    }

    @ViewBuilder
    private var newTagField: some View {
        if arenasOnly {
            // One line: with a single affirmative action there is nothing to
            // put under the field, and a full-width button carrying one word
            // is a lot of button for "take this". A glyph with no word
            // beside it gets a circle, sized to the field it sits next to.
            HStack(spacing: 8) {
                draftField
                Button {
                    Task { _ = await add(trimmedDraft, kind: .arena) }
                } label: {
                    icon("plus")
                        .frame(width: Igo5.fieldCircleDiameter, height: Igo5.fieldCircleDiameter)
                }
                .buttonStyle(.igo5PrimaryCircle)
                .disabled(isBusy || trimmedDraft.isEmpty)
                .accessibilityLabel(Text("Arena"))
            }
        } else {
            twoButtonField
        }
    }

    private var twoButtonField: some View {
        VStack(alignment: .leading, spacing: 8) {
            draftField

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
