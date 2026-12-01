# Flow rethink — cards on a canvas

Not a port of the v1 UI. v1's problem is structural: it exposes a *file format* (pages in a markdown file, decks in a folder) as the primary mental model, spends its surface area on 21 appearance knobs, and hides the only import path behind a toolbar menu.

## The model: cards

A **card** is one beat — the thing that appears alone on the pane. A **deck** is an ordered canvas of cards. A **file** is the deck's storage on disk.

```
deck ──▶ canvas ──▶ [ card, card, card, … ]      ← what you arrange
                                             └──▶ pane shows exactly one
file  ──▶ markdown, cards separated by ---        ← what it is on disk
```

Three properties this buys:

1. **Every input method fills the same thing.** Paste, import, write: all produce cards. There is one editor, not three.
2. **The canvas is the preview.** Render each card with the same code that renders the pane, at card size. There is no second renderer that can lie. The "exact live mirror" requirement is satisfied by the canvas itself, plus a focused mirror beside the source you're typing in.
3. **The file stays boring.** Markdown, `---` separators, `# ` titles, one file per deck. Portable, greppable, editable in any app, no database, no IDs to go stale.

### What a card is, in the file

```markdown
# Cash application, part 1

- Invoice arrives as PDF
- Agent extracts line items
- **Leaves an audit trail** in watsonx

---

# Exceptions

> If the extraction confidence is under 0.8, route to a human.
```

- `# ` line → card title. Absent → card has no title, and none is invented.
- Everything else → body markdown.
- `---` on its own line → card boundary. **Only** `---`. v1 also splits on `***` and `___` (`Model.swift:1054`), which silently cuts a bold-italic paragraph in half.

## The job

| | Job | When | Failure cost |
|---|---|---|---|
| 1 | Show the next beat, instantly and correctly | during the talk | exposed live, in front of a client |
| 2 | Turn notes I already have into cards | 5 minutes before | panic, fall back to a doc |
| 3 | Change how the pane looks | never, or once | none |

v1 optimises job 3. Cards make job 2 a first-class surface.

## Principles

1. **The front door asks what you're making.** Not "New deck…".
2. **One renderer.** Canvas cards and the pane share it. No scaled thumbnails.
3. **One beat per card.** If a card needs scrolling, that's two cards.
4. **Direct manipulation, no modes.** The pane resizes at its handle; the canvas reorders by dragging cards.
5. **The file model stays behind the curtain.** Extensions and folder paths live in Settings.
6. **Rendering is a contract.** If the editor accepts it, the card renders it.
7. **Opens in the state you present from.** Last deck, pane off, one shortcut to go live.

## The flow

### First run — a chooser, not an empty editor

```
        What are you making?

        ┌────────────┐  ┌────────────┐  ┌────────────┐
        │  From a    │  │  From my   │  │  From      │
        │  deck      │  │  notes     │  │  scratch   │
        │  .pptx     │  │  paste     │  │  canvas    │
        └────────────┘  └────────────┘  └────────────┘
              speaker notes      markdown or rich text      one blank card
              → one card/slide   → split into cards         → start typing
```

All three land in the same place: a canvas of cards, one file on disk.

### From a deck
Pick `.pptx` (or drop it anywhere). Read `ppt/notesSlides`, one card per slide, title from the title placeholder. Then a summary you can act on: **12 slides · 9 with notes · 3 empty**. Empty cards stay, because card order has to match slide order or the presenter loses their place.

### From notes
Paste markdown, or rich text from Notes/Docs. Then the step that makes this work — **how should it split?** with a live count:

| Rule | Result |
|---|---|
| By `---` (already separated) | 14 cards |
| By heading (`#`, `##`) | 22 cards |
| One card per paragraph group | 31 cards |
| One card (don't split) | 1 card |

Show the proposed split *on the canvas* before committing, with cards you can merge or split by hand. Automatic first, manual always available: **split at cursor**, **merge with next**, **new card below**.

### Daily
Last deck opens onto the canvas. Cards are laid out in reading order, each rendered as it will appear. Click a card → the unified editor scrolls to that card and puts the caret there, and the pane follows. The pane always shows the card the caret is inside.

> **Revised after seeing it.** The first build of this gave each card its own editor — click a card, edit that card's title and body in isolation. It felt like a file manager, because it made you think in the card format instead of in prose. There is now **one unified editor** for the whole deck: a single scrollable surface holding the entire markdown source, with `---` visible as real dividers and a small gutter marker (`Card 3`) beside each. The canvas is the outline that navigates it, not a second place to type.

The document is the source of truth; cards are a view of it. The editing surface is one text, the bridge carries the whole text (`setDeckText`, debounced ~400 ms), and each card's character range comes back in `spans` so clicking a card is a scroll into the text. Whichever card the caret sits in is the active card, and the pane follows at ~150 ms after the caret settles.

What's kept from v1's "one page at a time": that the pane follows you. What's dropped: that the writing surface is paginated. Those were two unrelated ideas wearing one feature.

The mirror on the right is the real renderer, not an approximation: the canvas shows the same `renderPreview` PNG the pane draws from.

### Present
⇧⌘P shows the pane on the active card. The editor stays behind it (already content-protected).

### Adjust
Two small windows docked to the pane's bottom-trailing corner, both non-click-through:

- **Resize handle** — drag to resize within the notch constraints.
- **Move handle** — drag to reposition; ghost outlines of *Under camera* and *Bottom* appear, release near one to snap; double-click resets.

v1's global "Move or resize pane" mode exists only because the helper process is never frontmost (`AUDIT.md:29`). Two tiny child windows remove the need for a mode without making the pane body intercept clicks.

## The four concrete fixes

### 1. Markdown that matches what you wrote

Renderer today: bold, bullets, code, strikethrough. Sub-headings render as literal `## foo`, `_snake_case_` is eaten by emphasis, `***x***` breaks, and there is no numbering, links, quotes or escaping.

Target subset, drawn through the pane's own layout manager:

| Syntax | Renders as |
|---|---|
| `# ` | card title (not part of body) |
| `## `, `### ` | subhead, heading colour, smaller |
| `**b**`, `*i*`, `***bi***` | weight / italic / both |
| `- `, `* `, `1. `, indent | bullets and numbered lists, nested |
| `> ` | quote: inset, dimmed, left rule |
| `` `code` `` | monospace, backticks removed |
| `[text](url)` | underlined text, URL dropped |
| `---` | card boundary only — never a rule |

### 2. A resize affordance that works on a click-through window

The pane cannot receive mouse events. A borderless child `NSWindow`, transparent, `ignoresMouseEvents = false`, ~22×22, at the pane's level, pinned to the corner. Being a real window it gets tracking areas, so the handles fade in on hover with no Accessibility permission.

### 3. Glass that looks like glass

| Problem | Line | Fix |
|---|---|---|
| 18% black scrim drawn *over* the content | `:316`, added above content at `:497` | Remove the fill; keep the hairline |
| Triple stroke (6pt @ 0.08, 3pt @ 0.24, 1pt @ 0.10) reads as a heavy rim | `:320-331` | One 1px inner highlight, or none |
| `window.alphaValue = theme.opacity` over the material | `:884` | Express opacity in the material's tint; never alpha the window |
| Material corner radius forced to 0 | `:514-528` | Match the silhouette; keep the mask for the notch bite |

Re-enable a slight text shadow on glass/blur only, so the Contrast panel stops measuring colours that never reach the screen.

### 4. Keep the notch fit exactly

The geometry reads `safeAreaInsets` + `auxiliaryTopLeftArea`/`auxiliaryTopRightArea` (`Pane.swift:570-579`) — nothing model-specific, so it already fits the M4 and any other housing. Port it as **pure functions** in `PaneLayout`, and capture this machine's current outputs as a golden fixture before changing anything, so the rewrite provably does not move the pane by a point.

## The engineering consequence

Cards are only as trustworthy as the parse/serialise round-trip, and v1's is lossy in exactly the ways that break a card model:

- empty cards are dropped (`Model.swift:1071`) — but a blank card is a legitimate beat you're about to fill
- an untitled card whose body starts with `#` gets that line promoted to a title (`:1073-1083`)
- `***` and `___` split cards (`:1054`)
- titles containing newlines corrupt the structure (no escaping)
- `importDeck` writes to disk then assigns in memory without reloading (`:1032-1047`)

So: **the markdown/card layer gets a real contract and tests before any UI is built on it.** Round-trip property: `parse(serialise(cards)) == cards` for every card set, including empty cards and bodies that look like separators or titles.

## What v1 got right and the rewrite keeps

- The notch geometry and the flank/stacked layout.
- `PaneBodyView`'s measure-and-draw through one `NSLayoutManager` — that's what fixed the clipped last line.
- One beat on screen at a time.
- The keyboard set, and hotkeys that need no Accessibility prompt.
- Deck-as-markdown-file: portable, editor-agnostic, greppable. No database.
- The visual language: type scale, olive accent, the hand-drawn feel of the pane.

## Open question

The canvas: **ordered flow** (cards in reading order, drag to reorder, presentation order = canvas order) or **free placement** (cards anywhere in 2D, like Freeform)? Recommendation: ordered flow. The pane advances one card at a time, so order is the product; free placement adds a spatial-memory tax and an ambiguity about what "next" means.

**Tentatively decided:** ordered flow, built that way, with the question left open for a later review rather than blocking on it. If free placement is wanted after all, it becomes an *arrangement* over the same ordered list (positions stored separately, order still authoritative), not a different data model — so nothing built now is wasted.
