# SpeakEasy

Speaker notes that screen-sharing tools can't see.

A pane floats above whatever you're demoing, showing one page of notes at a time. The window sets `NSWindow.sharingType = .none`, so Zoom, Teams, Meet, QuickTime and `screencapture` all skip it — the same mechanism password managers use to stay out of screenshots. You see your notes; the room sees your demo.

## Build

```
./build.sh
open build/SpeakEasy.app
```

Needs the Xcode command line tools (`xcode-select --install`). No other dependencies. To keep it around: `cp -R build/SpeakEasy.app /Applications/`.

## Hotkeys

| Default | Action |
| --- | --- |
| `⌃⌥→` | Next page |
| `⌃⌥←` | Previous page |
| `⌃⌥H` | Hide / show the pane |
| `⌃⌥↓` `⌃⌥↑` | Scroll inside a long page |

All reconfigurable in Settings (⌘,). They're registered through Carbon's `RegisterEventHotKey`, which means **no Accessibility permission prompt** — unlike the `NSEvent` global monitor approach, which needs you to grant input monitoring.

## The pane

Shows the current page's heading and body, a row of dots for where you are in the deck, and a dimmed line along the bottom telling you what's coming next. That last one matters more than it sounds: knowing the next beat is most of what a presenter display is for.

**Moving and resizing has no mode.** While SpeakEasy is the frontmost app the pane is grabbable — drag it anywhere, drag the grip at its top-right corner to resize. Switch to any other app and it's click-through again, instantly. There's nothing to enable and nothing to get stuck in. Pane → Reset Pane Position puts it back.

Long pages shrink to fit, down to a floor you set, then scroll. A small ▾ ▴ or ↕ next to the dots tells you there's more text; scroll resets to the top whenever you change page.

## Background: Liquid Glass

Three background modes, in the inspector:

**Liquid Glass** (macOS 26+) uses `NSGlassEffectView`, which genuinely samples the desktop behind the window. Worth knowing why it's the AppKit class and not SwiftUI's `.glassEffect`: the SwiftUI modifier only samples its *own* window's backing store, so on a transparent floating panel it has nothing to work with and degrades to a flat dark slab. Two window properties are load-bearing here — `backgroundColor = .clear` and `isOpaque = false`. With an opaque window the material samples the window instead of the desktop.

**Blur** uses `NSVisualEffectView` with behind-window blending. Also samples the desktop, works on every supported macOS, and is the automatic fallback below macOS 26.

**Solid** is a plain fill, including fully transparent if you drop the tint's alpha to zero — pair that with the text shadow for notes that float directly over your slides.

The public glass API looks slightly milkier than the system volume/brightness HUD. Matching that exactly requires private Core Animation filters, which this app deliberately doesn't touch — they break on OS updates, and this is something you rely on in front of clients.

## The main window

Three panes, and it edits **one page at a time**:

- **Left:** your pages. Click to jump the pane to it, drag to reorder, `+` / `−` to add and delete.
- **Middle:** that page's title and body. Nothing else.
- **Right:** a collapsible inspector with a live preview of the pane against a stand-in desktop, presets, and appearance controls. Advanced options tuck behind a disclosure.

The selected page and the page on screen are always the same thing, so there's no hidden state to reason about.

## Writing notes

Notes are stored as plain markdown at `~/Documents/speaker-notes.md`, pages separated by `---`, headings as `# `. That's a storage format — **the interface never shows you a delimiter.** You get a title field and a body field per page.

`**bold**` works, and lines starting with `-` become bullets. Edits autosave after about half a second. The file is also watched, so editing it in your own editor still works; unsaved changes in the app are never clobbered by the watcher. Pages → Open Notes File in External Editor if you'd rather work there.

Keep pages to one screen each. If a page needs scrolling, that's usually a signal to split it.

## Before you rely on it

**Check the invisibility once on your own setup.** Start a screen share and look at the shared output on a second device, or use the meeting tool's own self-preview. You should see your screen with no pane on it. Quick local check:

```
screencapture -x /tmp/check.png && open /tmp/check.png
```

The pane should be absent from that file.

Two real limits. It only hides from software capture — a phone camera pointed at your screen sees everything, and so does anyone sitting next to you. And it lives on whichever display is `NSScreen.main`, repositioning when your display arrangement changes; if you present from a second monitor, check which screen it lands on.

## Layout

```
Sources/Model.swift      preferences, hotkeys, theme, the notes document
Sources/Pane.swift       the click-through pane
Sources/Editor.swift     main window: pages, editor, inspector
Sources/Settings.swift   hotkeys, notes file, quick start
Sources/main.swift       app delegate, menus, status item
Info.plist               bundle metadata
build.sh                 swiftc -> build/SpeakEasy.app, plus icon generation
Resources/icon-art.jpeg  source artwork
Tools/make-icons.py      regenerates the icon PNGs from that artwork
```

## Icons

`build.sh` turns `Resources/icon-source.png` into `AppIcon.icns` with `sips` and `iconutil`, both of which ship with macOS.

To change the artwork, replace `Resources/icon-art.jpeg` and run `python3 Tools/make-icons.py` (needs Pillow). It lifts the glyph off its background by luminance, so it wants dark line work on a light, roughly flat background.

The menu bar icon is a template image, so macOS recolors it for light and dark automatically. Detailed line art goes muddy at 18 points, so the script thickens the strokes before downscaling. If it still looks murky — particularly on a non-Retina display, where you only get the 18px version — delete `Resources/MenuBarIcon.png` and `Resources/MenuBarIcon@2x.png` and rebuild. The code falls back to the `hand.point.up` SF Symbol, which is drawn for that size.
