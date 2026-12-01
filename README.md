# SpeakEasy

Speaker notes that screen-sharing tools can't see.

A pane floats above whatever you're demoing and shows one card of notes at a time. The window sets `NSWindow.sharingType = .none` and sits at shield level, so Zoom, Teams, Meet, QuickTime and `screencapture` all skip it — the same mechanism password managers use to stay out of screenshots. You see your notes; the room sees your demo.

> **Status.** This is the `rewrite` branch, and it runs end to end: `npm install && npm run build:native && cd app && npm run tauri dev` starts the shell, the helper and the pane. Every Swift layer has a check suite (`swift run SpeakEasyChecks`), the Rust transport has cargo tests, and `npm run build` typechecks the frontend. What is still rough is the product rather than the plumbing: free 2D placement versus the ordered flow is undecided (DESIGN-FLOW.md), and the pane is the only view that has been judged by eye.

## Cards on a canvas

A **card** is one beat — the thing that appears alone on the pane. A **deck** is an ordered canvas of cards, and that order is the presentation order. A **file** is the deck on disk: plain markdown, cards separated by `---`, the title on a `# ` line.

Three things follow from that:

- **Every way in fills the same thing.** Paste, import a `.pptx`, or type from scratch, and you get cards in one editor — not three.
- **The canvas is the preview.** The helper draws each card with the same renderer that draws the pane, at card size, and the canvas shows that image. There is no second renderer to drift out of sync.
- **The file stays boring.** One markdown file per deck, readable and greppable, editable in any app. No database, and no card IDs on disk.

An empty card is legitimate: it's a beat you haven't written yet, and it survives a save and reload.

## Architecture

Three processes, one contract.

```
React (app/src)  ──invoke──▶  Rust (app/src-tauri)  ──JSON line──▶  Swift helper
                 ◀──event──                        ◀──snapshot───
```

React is the canvas and the editor. Rust is the supervisor: it spawns the helper, writes commands to its stdin, reads its stdout, and owns the global shortcuts. The Swift helper owns the pane window and the notes file, and does the markdown rendering.

The wire format is one JSON object per line in each direction, with no framing header. Every request carries an `id` and gets exactly one response with that `id`. State arrives as a separate `snapshot` event, never as a command reply, and a revision number moves only when a mutation actually applied — so a rejected edit can never be mistaken for a save. `stderr` is for logs and is never parsed. Closing the helper's stdin means the editor is gone, which is its signal to save and exit.

`PROTOCOL.md` has the whole contract: all eighteen commands, the events, the snapshot shape, the error codes and the shutdown handshake.

## Build

Needs macOS 12 or later, the Xcode command line tools (`xcode-select --install` — Command Line Tools are enough, full Xcode is not), Node 20 or later, and a Rust toolchain from [rustup](https://rustup.rs).

From a fresh clone:

```
cd app
npm install
npm run build:native     # swiftc → app/native/bin, then into the bundle resources
npm run tauri dev
```

`npm run tauri dev` starts Vite on port 1420 and the Tauri window against it, with hot reload in the frontend. A release bundle plus installer:

```
cd app
npm run tauri build       # → app/src-tauri/target/release/bundle/
```

From the repository root, `make help` lists one-word versions of all of the above: `make dev`, `make build`, `make native`, `make app`, `make rust`, `make checks`.

## Checks

There is no `Tests/` directory and no test framework. This machine has Command Line Tools and no Xcode, so `XCTest` and `swift-testing` don't exist; the package ships a dependency-free assertion harness instead, as an executable target. Same idea, no dependency:

```
swift build
swift run SpeakEasyChecks            # all four suites
swift run SpeakEasyChecks protocol   # just one: cards, layout, render, protocol
```

`protocol` is the reference copy of the wire contract — it fails the moment the Swift side drifts from `PROTOCOL.md`. The others cover the card round-trip, notch and snap geometry, and the renderer. `make checks` builds and runs everything.

## Hotkeys

| Default | Action |
| --- | --- |
| `⌃⌥→` | Next card |
| `⌃⌥←` | Previous card |
| `⌃⌥H` | Hide / show the pane |
| `⌃⌥↓` `⌃⌥↑` | Scroll inside a long card |
| `⌃⌥Space` | Start / stop auto-scroll |

Global shortcuts are registered by `tauri-plugin-global-shortcut`, which on macOS uses Carbon hot keys — so there's **no Accessibility permission prompt**, unlike the `NSEvent` global-monitor approach, which needs input monitoring granted.

**Heads up on `⌃⌥Space`:** macOS uses it by default for "Select next source in Input menu." If it's taken, SpeakEasy says so rather than leaving a dead hotkey — free it in System Settings → Keyboard → Keyboard Shortcuts → Input Sources, or record a different combination in Settings.

Auto-scroll creeps the current card upward at the speed you set. It stops at the end of the card, when you change card, when you scroll by hand, and when you hide the pane.

## The pane

The current card's heading and body, a row of dots for where you are, and a hint next to them when there's more text than fits. Long cards shrink to fit down to a floor you set, then scroll, and scroll resets to the top whenever you change card.

**Moving and resizing has no mode.** Two small handle windows dock to the pane's bottom-trailing corner and are the only clickable part of it: drag the corner to resize, drag the move handle to reposition. Ghost outlines of *Under camera* and *Bottom* appear while you drag, and releasing near one snaps to it; double-click the handle to reset. Because the pane body itself stays click-through, everything you click in the app underneath still works.

## Position

Three positions, picked in Settings.

**Under camera** is the default on a Mac with a notch. The pane rises to the top of the screen either side of the camera housing, with a bite cut out so the notch shows through — so you read your notes while looking down the lens instead of at the bottom of the screen. This is the good idea; I borrowed it from [Oculta](https://apps.apple.com/app/oculta-invisible-notes/id6749683499).

In this position the layout uses the strips beside the notch, which would otherwise be dead space: the card's heading sits in the left flank and the progress dots in the right one. The body then gets the full width below the housing, and gains back the vertical room a separate header row would have cost. If the pane is too narrow for the flanks to be useful, it falls back to the stacked layout on its own.

On a notched MacBook the menu bar is already split by the housing, so the space either side of it is usually empty and the pane covers very little. On a display with no camera housing, Under camera tucks just below the menu bar instead — same eye-line idea, so plugging into a monitor mid-call doesn't move your notes somewhere surprising.

**Bottom** is a strip across the bottom, clear of app toolbars and browser tabs. Better for a screen-share demo, where the top of the screen has content in it.

**Custom** is set for you the moment you drag the pane, so hand-placing it never fights the automatic positioning. Double-clicking the move handle puts it back to the default for your display.

Nothing about the notch geometry is hardcoded per model: `ScreenMetrics` takes `frame`, `visibleFrame`, `safeAreaInsets.top` and `auxiliaryTopLeftArea` / `auxiliaryTopRightArea` and derives the housing from them, so the cut-out lines up on any Mac that has one and is skipped on any that doesn't. It's plain data, which is why the checks can build a 14-inch M4, a display with no housing, and a 6K monitor without plugging any of them in.

## Background

Three fills. **Tint** is a translucent panel colour in the tone macOS uses for dark panels, with a hairline edge and **no blur** — nothing behind the pane is softened, so you read your notes and watch your product in the same space. **Blur** uses `NSVisualEffectView` with behind-window blending, which does obscure what's behind it. **Liquid Glass** (macOS 26+) uses `NSGlassEffectView`.

Worth recording why glass is the AppKit class and not SwiftUI's `.glassEffect`: the SwiftUI modifier samples only its *own* window's backing store, so on a transparent floating panel it has nothing to work with and degrades to a flat dark slab. The AppKit class samples the actual desktop. Two window properties are load-bearing for both glass and blur — `backgroundColor = .clear` and `isOpaque = false`. With an opaque window the material samples the window instead of the desktop. Opacity belongs in the material's tint, never in `window.alphaValue`: fading the window fades the text with it.

Glass also looks milkier than the system volume/brightness HUD. Matching that exactly needs private Core Animation filters, which this app deliberately doesn't touch — they break on OS updates, and this is something you stand in front of clients with.

## Contrast

Because the pane can be see-through, your text sits over content nobody knows in advance. So contrast is measured rather than eyeballed: the appearance settings show the measured WCAG 2.1 ratio next to the text and heading colours, with a ✓ or ⚠.

The number is the **worst case**. The fill is composited over both a white and a black backdrop and the poorer of the two results is reported, so if it passes, any backdrop passes. WCAG AA for body text is 4.5:1.

## Writing notes

Notes are plain markdown in your notes folder (default `~/Documents/SpeakEasy Notes/`), one file per deck, cards separated by `---`, titles on `# ` lines. That's a storage format — **the interface never shows you a delimiter.** You get a title field and a body field per card.

Only `---` on its own line separates cards. v1 also split on `***` and `___`, which quietly cut a bold-italic paragraph in half; that's gone.

Edits save themselves as you type. The file is also watched, so editing it in your own editor shows up in the app rather than fighting it.

Keep a card to one screen. If it needs scrolling, that's usually two cards.

## Before you rely on it

**Check the invisibility once on your own setup.** Start a screen share and look at the shared output on a second device, or use the meeting tool's own self-preview. You should see your screen with no pane on it. Quick local check:

```
screencapture -x /tmp/check.png && open /tmp/check.png
```

The pane should be absent from that file.

Two real limits. It only hides from software capture — a phone camera pointed at your screen sees everything, and so does anyone sitting next to you. And it lives on the main display, repositioning when your display arrangement changes; if you present from a second monitor, check which screen it lands on.

## Layout

```
Package.swift            SwiftPM package: model, layout, render, protocol, checks
Sources/
  SpeakEasyModel/        Card, Deck — the card model and its file format
  SpeakEasyLayout/       ScreenMetrics, SnapPosition — notch math as pure data
  SpeakEasyRender/       the renderer's style vocabulary, shared with the pane
  SpeakEasyProtocol/     wire types, mirrored by Rust and TypeScript by hand
  SpeakEasyChecks/       the check harness — `swift run SpeakEasyChecks`
app/
  src/                   React canvas and editor (Vite, TypeScript)
  src-tauri/             Rust shell: helper spawn and transport, global shortcuts
  native/                where build-native.sh puts the helper binary
Resources/               icon artwork
Tools/                   make-icons.py, regenerates the icon set from that artwork
.github/workflows/       CI: Swift package, frontend, Rust shell
PROTOCOL.md              the shell ⇄ helper contract
DESIGN-FLOW.md           why v2 is cards on a canvas
DEVELOPMENT-MAP.md       a map of the v1 tree, kept as history
AUDIT.md                 the v1 bug audit, kept as history
build-native.sh          swiftc → the helper binary the bundle ships
Makefile                 one-word shortcuts for everything above
```

There is no `Tests/` directory: `Sources/SpeakEasyChecks` is the test story, and it's an executable because there's no Xcode here to provide a test module.

## Icons

`Tools/make-icons.py` lifts the glyph off `Resources/icon-art.jpeg` by luminance and writes the app tile and the menu bar template, so it wants dark line work on a light, roughly flat background. It needs Pillow. The `.icns` in `app/src-tauri/icons/` comes from `Resources/icon-source.png` via `sips` and `iconutil`, both of which ship with macOS.

The menu bar icon is a template image, so macOS recolours it for light and dark automatically. Detailed line art goes muddy at 18 points, so the script thickens the strokes before downscaling.
