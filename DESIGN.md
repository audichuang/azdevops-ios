---
version: 1
name: Bluedeck
description: Native SwiftUI client for Azure DevOps on iPhone and iPad. System chrome (grouped lists, sidebar, sheets, Liquid Glass) carries the structure; one indigo-blue accent marks what is selected or tappable, and a GitHub-like status palette says what state a PR, vote, check or diff line is in. Content is dense and text-first; colour is spent on state, never on decoration.
source: App/Sources/Views/Shared/Theme.swift is the source of truth. Keys ending in -dark are the dark-mode half of the same Theme token.

colors:
  accent: "#2F5BEA"                # Theme.accent, also Assets AccentColor
  accent-dark: "#7A9BFF"
  accent-soft: "#E8EEFD"           # Theme.accentSoft (declared, not used yet)
  accent-soft-dark: "#1A2547"
  pr-draft: "#59636E"              # also the neutral Tone
  pr-draft-dark: "#9198A1"
  pr-completed: "#8250DF"          # merged / auto-complete = purple
  pr-completed-dark: "#B48CFF"
  pr-abandoned: "#CF222E"
  pr-abandoned-dark: "#F85149"
  pr-conflict: "#BC4C00"
  pr-conflict-dark: "#F0883E"
  vote-approved: "#1A7F37"         # also checkPass
  vote-approved-dark: "#3FB950"
  vote-approved-suggest: "#4D7A00"
  vote-approved-suggest-dark: "#8DCB4A"
  vote-waiting: "#BC4C00"
  vote-waiting-dark: "#F0883E"
  vote-rejected: "#CF222E"         # also checkFail and error text
  vote-rejected-dark: "#F85149"
  check-running: "#9A6700"
  check-running-dark: "#D29922"
  green-on-tint: "#116329"
  green-on-tint-dark: "#3FB950"
  lime-on-tint: "#3A5C00"
  lime-on-tint-dark: "#A3D96A"
  orange-on-tint: "#953800"
  orange-on-tint-dark: "#F0883E"
  red-on-tint: "#A40E26"
  red-on-tint-dark: "#FF7B72"
  purple-on-tint: "#6639BA"
  purple-on-tint-dark: "#C9A6FF"
  blue-on-tint: "#1F45C4"
  blue-on-tint-dark: "#9DB5FF"
  yellow-on-tint: "#7D4E00"
  yellow-on-tint-dark: "#E3B341"
  gray-on-tint: "#424A53"
  gray-on-tint-dark: "#B1B8C0"
  diff-add-bg: "#E6FFEC"
  diff-add-bg-dark: "#0F2A1B"
  diff-add-word: "#ACF2BD"
  diff-add-word-dark: "#1D5C34"
  diff-del-bg: "#FFEBE9"
  diff-del-bg-dark: "#33151A"
  diff-del-word: "#FFCECB"
  diff-del-word-dark: "#6E2630"
  diff-hunk-bg: "#DDF4FF"
  diff-hunk-bg-dark: "#132339"
  diff-text: "#1F2328"
  diff-text-dark: "#E6EDF3"
  diff-line-number: "#6E7781"
  diff-line-number-dark: "#8B949E"
  code-bg: "#FFFFFF"
  code-bg-dark: "#0D1117"
  canvas: systemGroupedBackground
  surface: secondarySystemGroupedBackground

typography:                       # Dynamic Type text styles; never fixed point sizes outside code
  screen-title: largeTitle.bold
  row-title: body.semibold        # Theme.Font.rowTitle
  row-meta: subheadline           # Theme.Font.rowMeta, secondary colour
  row-caption: caption            # Theme.Font.rowCaption, secondary colour
  section-head: footnote.semibold
  pill: caption.semibold
  id: caption.monospacedDigit     # "!123", "#4567"
  branch: caption.monospaced
  sha: caption.monospaced
  code: system monospaced, 12pt compact / 13pt regular, user range 11-16

rounded:
  pill: capsule                   # Pill, toasts, glass chips
  control: 10                     # file / commit tiles, selected file row
  card: 14                        # board card, board column, inline panels, login fields
  hero: 20                        # PR header block
  icon-tile: 22                   # login app mark

spacing:                          # 4pt grid
  xxs: 2
  xs: 4
  s: 8
  m: 12
  l: 16
  xl: 24
  xxl: 32

sizes:
  row-min-height: 60
  avatar-row: 28
  avatar-stack: 20
  reviewer-avatar: 26
  type-stripe: 4.5               # board card left edge
  diff-gutter: 44
  sidebar-width: 260-340 (ideal 300)

components:
  pill:
    fill: "{tone.fill} at 12% opacity"
    text: "{tone.text} (*OnTint colour)"
    typography: "{typography.pill}"
    rounded: "{rounded.pill}"
    padding: 3 8
  board-card:
    background: "{colors.surface}"
    rounded: "{rounded.card}"
    stripe: "work item type colour, {sizes.type-stripe} wide, left edge"
    border: "primary 8% at 0.6pt; selected: accent at 2pt"
    shadow: "black 5%, radius 3, y 1"
    padding: 11 12
  glass-chip:
    material: ".glassEffect(.regular)"
    rounded: "{rounded.pill}"
    padding: 9 14
---

# Bluedeck design

## Overview

Bluedeck is a work tool people open between meetings to review a PR, vote, or move a card. Each screen answers "what needs me and what state is it in" at a glance, so the design spends almost nothing on decoration and nearly all of its colour on state.

- The frame is stock iOS 26: `insetGrouped` and `plain` lists, a `.sidebar` list on iPad, sheets, `ContentUnavailableView`, Liquid Glass for floating controls.
- Inside that frame, a choice that has a shape is drawn, not listed: a branch route (`RouteNode`/`RouteLink`), a workflow track, a commit graph per merge strategy, priority as signal bars. Plain system pickers and toggles are for independent settings with no relationship between the options.
- There is one brand colour, the accent blue. It means *selected*, *tappable* or *active PR*, and nothing else.
- Status colours come from GitHub's Primer palette (green approve, orange waiting, red reject, purple merged), so people who use GitHub already know what they mean.
- Work item type and state colours come from the Azure DevOps server, not from us, so the board looks the way the team configured it.
- UI copy is Traditional Chinese (`草稿`, `衝突`, `已核准`). Identifiers stay as the server sends them: `!123`, branch names, SHAs, in monospaced type.

## Colors

### Accent
- `accent` (#2F5BEA / dark #7A9BFF) is the same value in `Theme.accent` and the `AccentColor` asset, so `.tint`, `Color.accentColor` and `Theme.accent` all agree.
- Selection is a translucent accent fill, not a solid one: 14% for a selected file row, 15–18% for sidebar rows and filter chips, and 10% for a drop target, which also gets a 2pt dashed accent border.
- An active PR uses the accent (`prActive = accent`). Don't invent a separate "open" colour.

### Status
| Meaning | Token | Used for |
|---|---|---|
| Approved / passing | `voteApproved` | approve vote, passing check, viewed files done |
| Approved with suggestions | `voteApprovedSuggest` | lime, kept distinct from plain approve |
| Waiting / warning | `voteWaiting`, `prConflict` | waiting-for-author vote, merge conflicts, WIP over limit |
| Rejected / failed / error | `voteRejected`, `prAbandoned` | reject vote, failed check, error text |
| Running | `checkRunning` | in-progress policy or build |
| Merged / auto-complete | `prCompleted` | completed PR, auto-complete set |
| Draft / neutral | `prDraft` | draft PR, abandoned pill |
| No vote | `.secondary` | `voteNone` |

### Text on tints (*OnTint)
A status colour on a 12% tint of itself drops to about 4.3:1 contrast. Pill text therefore uses the darker (light mode) or brighter (dark mode) `*OnTint` partner: `greenOnTint`, `orangeOnTint` and the rest. Always go through `Tone`, which pairs `fill` with `text`; don't pair them by hand.

### Server-driven colours
- Work item type and state colours come from `WorkItemStyle.typeColor` / `stateColor`, which read the server's hex first.
- `Theme.witFallback` and the state-name switch only apply when the server sent nothing. Don't use them directly in views.
- A pill on a server colour uses the `Pill(text:systemImage:tint:)` initializer, which keeps the tinted fill and primary text, because we can't promise contrast for a colour we don't choose.

### Surfaces
- Page: `systemGroupedBackground`. Cards and rows on it: `secondarySystemGroupedBackground`.
- Inline panels inside a detail page (PR sections, card fields): `.fill.quinary` or `.fill.tertiary`, not a new colour.
- Board column: `quaternarySystemFill` at 75%. Board lane container: `tertiarySystemFill` at 45%.

### Diff and code
The diff palette follows GitHub: line background, a stronger word-level highlight, and a gutter tint for added and deleted lines, plus a blue hunk header. Code and diff text use `diffText` on `codeBG` rather than `.primary`, so the diff stays readable whatever surface sits behind it.

### Show relationships, don't list them
When a screen holds two or more things that relate (a branch merging into another, a state moving to the next, a count against a limit), draw the relationship instead of stacking one form row per value. The user's example: source and target branches are a route with an arrow, not two pickers. Existing pieces to reuse:
- `RouteNode` + `RouteLink` (`Shared/Route.swift`): hollow start node, arrow labelled with what travels (commits, files, the starting SHA), filled end node. Used by Create PR and Create branch.
- `MergeStrategyGraph`: a 64×30 commit graph showing what the target branch looks like after each merge strategy.
- `CardDetailView.stateTrack`: the work item's states as stops on a line in server order; tap a stop to move there. Shown only for 2–5 non-removed states; the state menu stays for longer workflows.
- `PriorityPicker`: P1–P4 as signal-bar chips in the board's priority colours; tapping the chosen one clears it.

Every drawn control keeps a 44pt tap target and an accessibility label/selected trait. Form rows are still right for independent settings (title, draft toggle).

## Typography

- Only Dynamic Type styles. Rows use `Theme.Font.rowTitle` / `rowMeta` / `rowCaption`, with meta and caption in `.secondary`. Code is the one exception and uses a fixed monospaced size, because Dynamic Type would break column alignment; the user changes it with the in-app font size control instead.
- Weight ladder: regular for body, `.medium` for unselected chips and labels, `.semibold` for titles, pills, section heads and selected chips, and `.bold` only for the login title.
- Numbers that change or line up (IDs, counts, WIP) use `.monospacedDigit()`. Branches and SHAs are `.monospaced()`, truncated in the middle so both ends of `feature/…/x` stay visible.
- Titles get at most 2 lines in lists; meta lines get 1.

## Layout

- iPhone: tab-based `NavigationStack`s.
- iPad (regular width): one `NavigationSplitView`, `.balanced`, with a sidebar (260–340pt, ideal 300) and **one** detail column. A deeper level expands inside the sidebar's disclosure tree or pushes inside the detail column's own `NavigationStack`. Never add a third column; the user rejected stacked columns.
- Side detail that has to sit next to content (the board card) uses `.inspector`, not a column.
- Width decisions are made on measured width, not on device type. `-debugWidth 340` (iPhone) and `688` (iPad half split) are the two widths every screen must survive.
- Spacing sits on the 4pt grid: 4 between meta items, 8 inside a pill or chip, 12 between avatar and text and as panel padding, 16 for page and hero padding.

## Elevation & depth

- Mostly flat. Depth comes from grouped-list layering (canvas → surface → fill), not shadows.
- The only shadow is on board cards (black 5%, radius 3, y 1), because cards are dragged and need to read as lifted objects.
- Liquid Glass (`.glassEffect(.regular, in: .capsule)`) is for controls that float over content: the board move toast and demo notice, the column picker chips, the board picker. Use `.regularMaterial` capsules for small overlays inside scrolling content (diff and PR floating bars). Don't put glass on rows, cards or anything in the scroll flow.
- Primary call-to-action buttons use `.buttonStyle(.glassProminent)` (see `ErrorBanner`).

## Shapes

- Capsule: pills, chips, toasts, floating bars.
- 10: compact tappable tiles (file rows, commit tiles, file/review buttons in the diff header).
- 14: cards, board columns, inline panels, login text fields.
- 20: the PR header block. 22: the login app mark.
- Circles: avatars, and the vote badge on `ReviewerAvatar`.
- Don't add new radii. If something doesn't fit 10 or 14, it should probably be a capsule.

## Components

**`PullRequestRow`**: 28pt avatar; a title of up to 2 lines; meta `!id · source → target`; a caption with relative time, status pills, then up to 4 reviewer avatars overlapping by 6pt. Minimum height 60. The whole row is one accessibility element.

**`Pill`**: the status tag everywhere (draft, conflict, auto-complete, completed, work item type/state). It takes an SF Symbol and short text, 1–4 characters of Chinese. Pick a `Tone` by meaning (table above), not by the colour you want.

**`Avatar` / `ReviewerAvatar`**: the server image loaded with the PAT; otherwise initials on a gradient drawn from a fixed 8-colour palette hashed by identity id, so the same person always gets the same colour. `ReviewerAvatar` adds a vote badge at the bottom-right: a white glyph on the vote colour with a 1.5pt background-coloured ring.

**Board card (`BoardCardView`)**: surface fill, radius 14, a 4.5pt type-colour stripe on the left, a hairline border that becomes a 2pt accent border when selected, and the one system shadow.

**Board column / WIP badge**: count or `count/limit` in monospaced digits. When over the limit it adds a warning triangle and uses the warning tone.

**Vote control**: labels and verbs come from `Vote.label`, `actionLabel` and `actionSubtitle`, and the symbol from `Vote.symbol`. Reuse them so the wording stays consistent.

**`ErrorBanner`**: `ContentUnavailableView` with a `載入失敗` title, the error text, and a `重試` glass-prominent button. Use it for every failed load, not custom error views. Empty states use `ContentUnavailableView` too (for example `.search(text:)`).

**Diff viewer**: unified on narrow widths and split when the diff pane is wide enough, measured on the pane itself. Gutter 44pt. Word-level highlights sit on the line tint. Lines wrap by default (`diff.wrapLines`); turning wrap off is the only way a diff scrolls sideways.

**Markdown (web renderer)**: descriptions and comments render in a `WKWebView` styled by `web/src/style.css`, which uses system fonts (`-apple-system-body`), 10px radius on code blocks, tables and details, and its own light/dark variables.

## Do's and Don'ts

### Do
- Add new colours as light/dark pairs in `Theme.swift` with a comment on what they mean, then reference the token.
- Reach state colours through `Tone` / `Vote.tint` / `WorkItemStyle` so meaning stays in one place.
- Check both appearances and both test widths (340, 688) with `axe` screenshots after a visual change.
- Keep the Chinese UI wording consistent with the existing labels (`已核准`, `等待作者`, `重試`).

### Don't
- Don't use the accent for anything that isn't selection, a link or an action.
- Don't hard-code work item type colours; the server's colours win.
- Don't put plain status colours as text on their own tint; use `*OnTint` through `Tone`.
- Don't add a third iPad column, shadows on non-draggable things, glass inside lists, or custom fonts.
- Don't use fixed point sizes for UI text (only code and tiny badge glyphs use them).
- Don't make a page pan in two directions. Pages scroll vertically only; long code and diff lines wrap, keeping their line number on the first row. The user found free up/down/left/right panning made pages feel unplanned. Horizontal scrolling is only for a single strip of chips, columns or breadcrumbs.

## Iteration guide

1. Change one component at a time and name it by its Swift type.
2. Reuse a token or system style first; add a `Theme` token only when two or more places need the same new value.
3. Verify in `-demo` mode with the deep-link launch arguments (`-openPR`, `-openCard`, `-debugWidth`) in light and dark mode.

## Known gaps

- `Theme.Space`, `Theme.Radius` and `Theme.Breakpoint` are declared but unused: views hard-code 2/4/8/12/16 padding and radii 10/14/16/20 instead. `Theme.Radius` (8/16/20) doesn't match what ships (10/14). This document describes what ships.
- `Theme.Breakpoint.threePane` (1100) contradicts the one-content-column rule; it is dead code, not a layout to build.
- `Theme.accentSoft`, `Theme.canvas`, `Theme.surface` and `Theme.Size.typeStripe` (4, while the card draws 4.5) are unused; views call the system colours directly.
- The markdown renderer's link tint (`--tint` #0a66d8 / dark #4ea1ff in `web/src/style.css`) is close to the app accent but not the same.
