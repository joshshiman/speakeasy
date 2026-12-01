# Bridge protocol

The contract between the Tauri shell (Rust + React) and the Swift helper. Mirrored in three places by hand; `swift run SpeakEasyChecks protocol` is the reference and will fail the moment Swift drifts.

- Swift: `Sources/SpeakEasyProtocol/Protocol.swift`
- Rust: shell transport, see `app/src-tauri/src/`
- TypeScript: `app/src/bridge.ts`

## Transport

stdin/stdout of the helper process. **One JSON object per line, no framing header.** stdin EOF means "the editor is gone": save and exit 0. `stderr` is for logs and never parsed. Nothing but protocol JSON may be written to stdout — a stray `print` corrupts the channel, which is why the helper routes diagnostics to stderr.

## Three rules

1. **Every request has an `id` and gets exactly one response with that `id`.** No other correlation, no message-text matching.
2. **A revision moves only when a mutation applied.** A rejected edit returns `ok:false` with no revision, so it can never be mistaken for a success. This is the bug that lost typed text in v1.
3. **Snapshots are events, not responses.** State is broadcast when it changes; a command's reply never carries the state.

## Request

```json
{"id": 12, "command": "updateCard", "args": {"id": "…", "title": "…", "body": "…"}}
```

## Response

```json
{"id": 12, "ok": true, "revision": 13}
{"id": 9,  "ok": true, "revision": 13, "result": {"path": "/tmp/card-1.png"}}
{"id": 12, "ok": false, "error": {"code": "cardNotFound", "message": "…"}}
```

Error codes: `unknownCommand`, `missingArgument`, `cardNotFound`, `staleRevision`, `fileUnreadable`, `importFailed`, `internalError`.

## Events

```json
{"event": "snapshot",   "snapshot": { … }}
{"event": "notice",     "message": "12 slides, 9 with notes"}
{"event": "openEditor"}
```

## Snapshot

```json
{
  "revision": 13,
  "deck": {
    "name": "Q3 demo",
    "cards": [
      {"id": "11111111-1111-1111-1111-111111111111", "title": "Cash application", "body": "- Invoice arrives as PDF"}
    ]
  },
  "deckPath": "/Users/joshua/Documents/SpeakEasy Notes/Notes.md",
  "activeCardID": "11111111-1111-1111-1111-111111111111",
  "text": "# Cash application\n\n- Invoice arrives as PDF\n",
  "spans": [{"start": 0, "end": 39}],
  "pane": {
    "visible": true, "position": 0, "canScroll": false,
    "autoScrolling": false, "adjusting": false, "hasNotch": true
  },
  "preferences": {"fontSize": 17, "tintAlpha": 0.78, "autoFit": true}
}
```

`position` is the v1 raw value: `0` under camera, `1` bottom, `2` custom.

`text` is the deck as markdown source — the document the unified editor edits, and exactly what is on disk. Cards are **derived** from it. `spans` is aligned by index with `deck.cards`; each is that card's character range in `text`.

Span offsets are **UTF-16 code units**, not `Character` counts. The consumer is a JavaScript `textarea`, where `selectionStart` and `slice` count UTF-16 units; a grapheme-based offset would drift by one at the first flag emoji, and these are speaker notes.

## Commands

Eighteen, named. Arguments are always an object.

| Command | Args | Effect |
| --- | --- | --- |
| `snapshot` | — | forces a `snapshot` event |
| `setActiveCard` | `id` | the card the pane shows and the editor focuses |
| `updateCard` | `id`, `title`, `body` | replaces both fields atomically |
| `insertCard` | `index`, `title`, `body` | new card at `index` |
| `deleteCard` | `id` | removes it |
| `moveCard` | `id`, `to` | `to` is the destination index **after** removal |
| `advance` | `delta` | `+1`/`-1`; moves the active card |
| `showPane` | `visible` | show/hide the pane window |
| `placePane` | `position` | snap to a position |
| `scroll` | `direction`, `lines` | scroll inside a long card |
| `setPreference` | `key`, `value` | appearance/behaviour pref |
| `renameDeck` | `name` | renames the file on disk |
| `newDeck` | `name` | creates and focuses a new deck |
| `openDeck` | `path` | opens an existing markdown file |
| `importPowerPoint` | `path` | `.pptx` → one card per slide |
| `setDeckText` | `text` | replaces the whole document; cards are re-derived |
| `renderPreview` | `cardId`, `width`, `scale` | writes a PNG of the card **as the pane draws it**; `result.path` |
| `quit` | — | save, exit 0 |

### One document, two views

The document (`text`) is the single source of truth. The canvas and the pane are views of its cards, and the unified editor is the only thing that writes prose. `setDeckText` replaces the whole document — the editor debounces it at ~400 ms and flushes before any navigation. `updateCard` survives for the few programmatic edits (renaming a card from the canvas), where touching one card is clearer than rewriting the file.

### Why `renderPreview` exists

The canvas shows cards, and there is exactly one markdown renderer: the Swift one that draws the pane. So the helper renders. The canvas displays the PNG. Cards are cached by `(card content, style, width, scale)` hash, so a style change re-renders in a batch and typing re-renders one card. This is what stops the canvas from being a second, drifting implementation — the failure mode v1 had with its scaled-and-approximate inspector preview.

### Shutdown handshake

1. Shell sends `quit`.
2. Helper saves, responds `ok`, exits 0.
3. Shell waits up to 2 s, then terminates, then kills as a last resort. Never kill before the save.
