---
name: design-system
description: Igo5's colours, buttons and component rules across the iOS app and the web client. Use when adding or restyling any UI control, picking a colour, or deciding how a new component should look.
---

# Igo5 design system

The identity comes from the app icon: a blocky black 5 on yellow. Everything
below follows from that, and from one fact about the yellow.

## The one rule about the yellow

`#FFD43B` is a **background** colour. Black on it reads at about 13:1. The same
yellow as text or a thin line on white reads at about **1.4:1**, which fails
every contrast threshold there is.

So: yellow fills, with black on top. Yellow is only allowed to be a foreground
colour against a dark ground, where it reaches about 13:1. This is why the
secondary button changes colour between themes while the primary one does not.

## Tokens

| Token | Light | Dark | Notes |
|---|---|---|---|
| `yellow` | `#FFD43B` | `#FFD43B` | The icon's yellow. Fill only. |
| `ink` | `#111111` | `#111111` | The icon's black. Only ever sits on the yellow, so it does not flip. |
| `outline` | `#111111` | `#FFD43B` | Border and label of a secondary button. |
| `destructive` | system red | system red | Reached through `role: .destructive`, never set by hand. |
| `cornerRadius` | 12 | | One radius for every button, so two side by side are the same shape. |
| `borderWidth` | 1.5 | | |
| button padding | 12 vertical, 16 horizontal | | The same box for all three variants. |
| `disabledOpacity` | 0.4 | | Dim the whole button; never grey it out. Apply it *after* the background, or it only reaches the label. |
| `pressedOpacity` | 0.75 | | |

Dimming rather than greying is deliberate: an earlier grey disabled state became
invisible against the light background, and the bug took a while to spot.

## Buttons

Three variants. Every one of them shares the same padding and the same corner
radius, so a column of mixed buttons lines up and nothing shifts when one
changes variant. Only circular icon buttons are exempt, because a circle is not
a rounded rectangle that got the radius wrong.

**Primary** — the affirmative action: Log in, Add, Pass, Accept, Done, Send.
Yellow with an ink label, in both themes: tinted glass on iOS 26
(`.glassEffect(.regular.tint(Igo5.yellow), in:)`) so it catches the light like
the ghost does, and a flat fill below that. The tint holds the colour in both
themes — checked, because tinted glass is translucent and could have washed
out against a dark sheet. One per screen as a rule. Where it is
the main action of a form, give the label `.frame(maxWidth: .infinity)` so it
spans (a sheet does that for all its buttons, see Sheet anatomy); a primary
button that wraps only its own word reads as a chip dropped into the row.

**The primary is always the default**: where a screen or dialog has one, it is
what Enter does, even when it is the safe choice (Cancel in a destructive
confirm) rather than the action that was asked for. On the web that means the
form's submit button, or `autoFocus` where there is no form. On the recovery
code screen Copy is the primary and Done the secondary, so that the default
keeps a code that is shown only once instead of leaving it.

**Secondary** — the alternative that still deserves an edge: Share, Register,
Reopen scoring, Try again. Transparent background, so the page's own
colour shows through, with a 1.5pt border and a label in `outline`.

**Ghost** — glass: no colour of its own, just the surface behind it blurred and
lifted. For what you should be able to find but not be invited towards: Skip,
Cancel, and every destructive action. Real Liquid Glass on iOS 26, a thin
material below it, both in the same rounded rectangle as the other two. Give the
Button `role: .destructive` and the label turns red by itself:

```swift
Button(role: .destructive) { … } label: { Text("Resign") }
    .buttonStyle(.igo5Ghost)
```

The role is already how SwiftUI is told what a button does, so the colour
follows the meaning rather than being set at each call site, and a ghost that
is *not* destructive keeps the `outline` colour.

Destructive actions used to be a red filled button (Delete account) or a red
system capsule (Resign, Reject, Delete game). A red fill shouts as loudly as the
primary and competes with it; red on glass is findable without inviting.

The hierarchy survives the background: the primary is the only filled one, the
secondary is the only bordered one, and the ghost borrows whatever is beneath
it.

Plain text buttons inside a `List` row (Forgot password?, Play without an
account, Block on a profile) stay as list rows. They are rows, not buttons, and
styling them would flatten the hierarchy.

### iOS

Defined in `ios-app/GoGame/Views/DesignSystem.swift`:

```swift
Button { … } label: { Text("Pass").frame(maxWidth: .infinity) }
    .buttonStyle(.igo5Primary)

Button("Share") { … }
    .buttonStyle(.igo5Secondary)

Button(role: .destructive) { … } label: { Text("Resign") }
    .buttonStyle(.igo5Ghost)
```

Do not use `.borderedProminent`, `.glassProminent` or `.bordered` for these
roles any more. They were the reason the app had a blue button on one screen, a
white one on another and a hand-rolled black one on a third. Collapsing them
removed five `if #available(iOS 26.0, *)` pairs and a bespoke `ActionButtonStyle`,
since these styles look the same on every version.

### Circular icon buttons

A glyph with no word beside it gets a circle, not the rounded rectangle with the
wrong radius. Same two meanings and the same colours as the rest.

**Sizes are the call site's job, and they are not the same numbers the system
used.** `.glass` and `.glassProminent` pad their label by roughly 7pt a side;
these styles draw the circle at the frame they are given. Measured off a
screenshot: a 52pt label rendered 66pt, a 44pt label rendered 58pt. So use the
tokens, which are what the glass versions actually rendered at:

- `Igo5.heroCircleDiameter` (58) — the turn marker, the result button, the +
  that starts a game, the tick that ends scoring.
- `Igo5.compactCircleDiameter` (46) — the review arrows, about 80% of hero.

Anything converted from a glass style and left at its old frame will come out
roughly 14pt smaller than it was, which is exactly how the + and the finalize
tick shrank the first time.


```swift
Button(action: finalize) { icon }.buttonStyle(.igo5PrimaryCircle)
Button(action: step) { icon }.buttonStyle(.igo5GhostCircle)
```

- **Finalize** (the tick that ends scoring) is primary. It is the affirmative
  action of that phase, the same as Pass is during play.
- **Review arrows** are ghost. They are navigation, they repeat, and they should
  recede.
- **The + that starts a game** is ghost, by request. Note that by this system's
  own rule — one primary per screen, the affirmative action — it has the better
  claim to primary than anything else on the game list.

### The centre button

The circle in the middle of the footer is one slot that says whatever the game
needs it to say. At rest it is an indicator that happens to be tappable — the
turn marker, whose fill carries the colour whose turn it is, or the short
result, which opens the result sheet — and in those states it takes neither of
the circle styles.

But when the game enters a state with one obvious thing to do, that slot
becomes the action, in `.igo5PrimaryCircle`, and whatever shared the row with
it stands down. It is a contextual dispatcher: what it does depends on the
temporary state the game is in, and that is deliberate rather than a lapse in
the one-primary-per-screen rule. In such a state it *is* the one primary, by
being the only action offered.

The first of these is the review hint. With a hint up, the board shows the
position before the move played with the suggestion on it instead, so the
prev/next arrows have nothing truthful to step through; they are hidden, and
the centre button starts the variation that plays the suggestion out
(`arrow.turn.down.right`, the same glyph the links to continued games use).
Dismissing the hint restores the arrows and the result.

Two things this costs, both accepted. The result sheet is unreachable while a
hint is up — one tap of the hint's own dismiss brings it back. And the rule
above has to be read as "indicators at rest", not "indicators always".

Why it is worth it: the centre of the footer is the easiest place on the
screen for a thumb, and an action put anywhere else competes with whatever is
near it. The first attempt put *Try it* in the verdict row, where it was
pressed by mistake; moving it to its own line below helped only until the eye
noticed both were still on the same centre line. Giving the action the slot
the thumb is already going to solves what moving it around could not.

`Color.accentColor` is still the system blue — there is no `AccentColor` asset in
the catalogue, and there should not be one. Setting it to the yellow would tint
every link, toggle and selected glyph in the app yellow, which is the failing
1.4:1 case above.

### Web

The tokens above are CSS custom properties in `client/src/index.css`
(`--igo5-yellow`, `--igo5-ink`, `--igo5-outline`, `--igo5-destructive`), with the
outline and the destructive red redefined under `prefers-color-scheme: dark`. The
buttons are in `client/src/App.css`:

```tsx
<button className="btn btn-primary">…</button>
<button className="btn btn-secondary">…</button>
<button className="btn btn-ghost">…</button>
<button className="btn btn-ghost btn-destructive">…</button>
```

`.btn` is full width by default. `.btn-stack` is a column of them that stops
growing on a wide screen. As on iOS, a ghost that is not destructive takes the
outline colour. There is no role to turn the label red, so add
`.btn-destructive` by hand.

- **Log in and register:** the submit is primary, the switch to the other form is
  secondary and says only "Register" or "Log in", and "Forgot password?" is a
  link (`.auth-link`), the web's version of the plain list row.
- **Dialogs** (`DialogProvider.tsx`): an alert's OK is primary. A confirm is two
  equal buttons side by side: Cancel is primary, because backing out is the safe
  choice, and the action is a destructive ghost. Everything the web asks to have
  confirmed destroys or cuts off something; a confirm for a harmless action
  would need the dialog to learn the difference first. Cancel also takes the
  focus when the dialog opens, so Enter backs out. The message is
  left-aligned, its first line level with the icon.

- **Result modal** (`Game.tsx`): laid out like the iOS result sheet, with
  Reopen scoring (in all its wordings) secondary and, under it, Continue
  playing the primary, with the focus, explained in a caption beneath. Close
  is a ghost. Where there is nothing to continue (a
  spectator), Close is the primary. The iOS sheet has the same two buttons
  and no Close.

- **A move awaiting confirmation** (both clients): the turn button shows
  Finalize's tick on the player's stone and plays the move, and a compact ghost
  cancel button sits beside it, spaced like the review arrows around the result:
  on the right, or on the left by a setting. The turn button stays centred.

Not converted yet: the new game, settings and tags modals
(`.modal-action`), New game on the home page, the header buttons, and anything
still in the purple `--accent` (sliders, the selected stone's ring, "+ New
tag"). The `--series-*` palette used by the charts is separate and validated for
its own purpose; do not reuse the yellow as a chart series colour.

## Sheet anatomy

A sheet that asks something reads top to bottom as **title, description,
buttons**:

1. **Title** — what is being asked or shown, in a few words: `.headline`,
   centred.
2. **Summary or description** — what follows from it: `.subheadline`, regular
   weight, secondary colour, aligned by its length (below). Close under the
   title, 8pt, so the two read as one block.
3. **Buttons** — a column, 16pt below the text, in the variants above.

**The sheet decides how wide its buttons are**, not each button: every one
takes the sheet's width less its margin, whatever its variant or label. Two
side by side share that width equally. On iOS end the sheet's content with
`.igo5Sheet()` instead of `.padding()`, and leave `.frame(maxWidth:
.infinity)` off the labels. On the web the modal is a flex column, which
stretches its buttons already. Buttons that belong to a field, like Share and
Add under the new-tag field, are not the sheet's actions and keep their own
width.

The title and the description are two strings in the catalogue, not one with
both sentences:

```swift
VStack(spacing: 16) {
    VStack(spacing: 8) {
        Text("Resign this game?")
            .font(.headline)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        Text("This cannot be undone.")
            .font(.subheadline)
            .igo5Explainer()
    }
    Button(role: .destructive) { … } label: { … }
        .buttonStyle(.igo5Ghost)
    Button { … } label: { … }
        .buttonStyle(.igo5Primary)
}
.igo5Sheet()
```

The delete and resign confirmations are the models.

## Column width

On the web, cards and full-width buttons share one width,
`--column-width` (320px, in `client/src/index.css`), less on a screen too
narrow for it. It holds for every card whatever it shows (a game, a report, a
user) and for what sits in the column with them, like the game search. A card
is never as wide as its own text: give a list of cards `width: 100%`, since a
parent that centres its children would shrink it, and cap it or its page with
the token rather than a number. On iOS a list row spans the list already.

## Text alignment

Length decides. Text that fits on **one line is centred**; text that takes
**two lines or more is aligned to the leading edge**, level with the controls
around it, because a centred paragraph gives the eye a new starting point on
every line. A short line pushed to the leading edge looks just as wrong, as if
it had come loose from the title above it. A sheet's title stays centred
whatever its length.

- **iOS:** `.igo5Explainer()` (in `DesignSystem.swift`) measures which case it
  is, so the same string can be centred in English and leading in German. Use it
  for a sheet's description and for the note under a button (the caption under
  Continue playing).
- **Web:** there is no equivalent; `#root` centres everything by inheritance,
  so a paragraph long enough to wrap needs its own `text-align: left`. A dialog
  message is the exception: it sits beside an icon and is leading at any length.

Not following this yet: on iOS the invitation and the notes shown during scoring
(centred paragraphs) and the delete account sheet (a leading title); on the web
the explanations on the forgot password and recovery code screens (centred).
Fix them when you are next changing them.

## Text fields (web)

One rule in `client/src/App.css` styles every text, password and search input and
every textarea, so a new field needs no class. It is the buttons' box: the same
12px radius and 1.5px border, about the same height, 12px by 14px padding.

- **Zero specificity.** The rule is wrapped in `:where()`, so a class that needs
  something of its own (the room for the password's eye, the search's width) wins
  without a fight. Don't restate the border, radius, font or colours per field.
- **16px text.** iOS Safari zooms the page into a field with anything smaller.
  Watch for a parent rule that sets `font: inherit` on an input and undoes it.
- **Focus** is a thicker border in the outline colour: ink in light, yellow in
  dark. Never yellow on white.
- **Labels** sit above their field, aligned to its left edge (`.auth-form`).
- **In a flex row**, a field's wrapper needs `min-width: 0` too, or the input's
  natural width pushes it past the edge, as the new game form's Opponent field
  did.

Dropdowns (`select`) are still the browser's own. The iOS app uses the system's
text fields, which this does not change.

## The tab bar's selection pill

It is yellow, with an ink glyph, so the tab you are on reads like the primary
button. Getting there took a detour worth recording, because every documented
route fails on iOS 26:

- `.tint(Igo5.yellow)` colours the **glyph** and leaves the capsule grey. In
  light mode that is a yellow glyph on a near-white pill: the unreadable case.
- `UITabBarAppearance.selectionIndicatorTintColor` is ignored.
- `UITabBarAppearance.selectionIndicatorImage` is ignored.

The reason is that the pill is no longer a view with a background colour. It is
drawn by the Liquid Glass renderer: `_UILiquidLensView` wrapping SDF shader
views. Underneath that sits an ordinary `_UITabSelectionView`, and colouring
*that* shows through the glass, which is what `TabSelectionTint.swift` does —
it walks the window for that class and sets `backgroundColor`, a public
property. No private API is called.

Two things to know about it. It is **fragile**: if Apple renames or
restructures that view, the walk finds nothing and the pill returns to system
grey, which is the right way for it to fail. And the lens is rebuilt as the
selection moves, so the paint is reapplied on selection change and once more
after the animation settles.

The **selected** glyph is the one part the appearance proxy does reach, via
`TabSelectionTint.configureAppearance()`, called from the app's `init` because a
proxy set after the bar exists does not apply to it.

The **unselected** glyph cannot be coloured at all, which is an odd asymmetry
but a measured one. `stackedLayoutAppearance.normal.iconColor` is ignored.
`UITabBar.appearance().unselectedItemTintColor` is ignored. Setting `tintColor`
on its image view during the same walk that paints the pill does nothing to the
glyph *and* degrades the pill from `#FFD43B` to roughly `(219, 167, 0)`. So it
stays the system's colour: black in light, white in dark. Checked on iOS 27.0.

The alternative, if this ever breaks and the colour matters more than the
system bar's behaviour, is a hand-built tab bar: full control, at the cost of
the minimise-on-scroll behaviour, the iPadOS adaptation and the accessibility
defaults that come free with the real one.

## Sheet heights

A `.presentationDetents([.height(230)])` is a guess, and the buttons above
already proved it wrong once: when they grew, the delete sheet truncated its own
question with an ellipsis. It would have broken anyway the first time a
translation ran longer than the English, and Polish and German usually do.

Use `.fittedSheetHeight()` from `DesignSystem.swift`, which measures the content
and sets the detent from it. One restriction: the content must size itself. A
`Spacer` inside expands to fill whatever was proposed, so the measurement just
reports the height the sheet already had and never changes. Two sheets still use
fixed heights for that reason (delete account, recovery code); if you remove
their `Spacer`, switch them over.

## Native controls

Most of them can take the yellow, and each was worth checking rather than
assuming — two plausible routes turned out to be dead ends:

- **Toggle** — yellow, set once for the whole app by `.toggleStyle(.igo5Switch)`
  on `RootView`. Do not add `.tint()` per toggle, and do not reach for
  `UISwitch.appearance().onTintColor`: it is ignored, because SwiftUI's Toggle
  on iOS 26 is not that switch any more. A toggle style propagates through the
  environment the way `.tint()` does but lands only on toggles, which is what
  makes it safe — an app-wide `.tint()` of this yellow would turn every text
  button into yellow-on-white at 1.4:1. The knob stays white, so the "on" state
  is carried by its position as well as the colour.
- **Segmented picker** — yellow, set by `Igo5.configureSegmentedAppearance()`
  at launch. There is no SwiftUI style API for it, so the selected pill is only
  reachable through the UIKit appearance proxy, which here *is* honoured —
  unlike the tab bar's. The proxy is global, which suits an app with one
  segmented control (Dead/Seki during scoring). Only the colour is set; the
  font is left alone so the labels keep following Dynamic Type.
- **Text field** — `.tint()` only reaches the caret and the selection. Not
  applied; the caret is not worth a brand colour.

Worth knowing alongside the tab bar above: the appearance proxy that the tab
bar ignores is the very thing that works for a segmented control.

One thing the eye will tell you wrongly: the segmented pill looks darker than
the toggle track. Both are `#FFD43B` exactly, sampled from a screenshot. The
pill carries an ink label across it and sits against the control's grey trough,
while the toggle's yellow is a sliver beside a white knob. Don't "fix" it by
introducing a second yellow.

## Checking a change

Styles are easy to get wrong in one theme only. Build a throwaway SwiftUI app in
the scratchpad that renders the controls in every state (enabled, disabled,
pressed), install it in the simulator, and screenshot it in both appearances:

```sh
xcrun simctl ui booted appearance light   # then dark
xcrun simctl io booted screenshot out.png
```

This is how the buttons above were checked, and it is faster than logging into
the real app to reach the screen a control lives on.

On the web, run the server against a scratch database (`DB_PATH`) with Vite in
front of it, and screenshot each screen at phone width with Playwright, once with
`colorScheme: 'light'` and once with `'dark'`.
