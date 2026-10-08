# Desktop app audit, September 2026

What I found going through the Tauri app (`app/`), its Swift helper (`app/native/main.swift`) and the shared pane code (`Sources/Pane.swift`, `Sources/Model.swift`), and what changed as a result. Everything in the "Fixed" and "Added" tables is implemented in this pass.

## The pane: long notes getting cut off

**Symptom:** a long page lost its last lines, and scrolling did nothing.

**Cause:** the body was a wrapping `NSTextField`, but its height was measured with `NSAttributedString.boundingRect`. The text field's cell insets its text by a few points, so it wraps narrower than the measurement assumed. A long page ended up with more lines than we'd made room for, and the text field silently clipped the extras. Because the measurement said everything fit, `maxScroll` was 0, so the scroll hotkeys, auto-scroll and the ▾ hint all thought there was nothing to scroll. The longer the page, the more lines went missing.

**Fix:** the body is now `PaneBodyView`, which measures and draws with the same `NSLayoutManager`, so the two can't disagree. The view is only as tall as the visible area and draws the text shifted by the scroll offset. That means a very long page never turns into an oversized layer. The auto-fit loop now uses the same geometry as the final layout, so it no longer shrinks text more than it needs to.

Related pane fixes:

| Problem | Fix |
| --- | --- |
| Blank lines were a different height from text lines (the newline had no font) | Newlines carry the body font and spacing |
| `~~strike~~` came out monospaced, and `` `code` `` kept its backticks | Strikethrough is a real strikethrough; code drops the backticks and is set monospaced |
| Switching decks didn't reset the scroll if the page number matched | The scroll is keyed on file + page |
| No way to scroll the pane with the trackpad | While the pane is grabbable, the trackpad or mouse wheel scrolls it |

## Desktop app: bugs fixed

| Area | Problem | Fix |
| --- | --- | --- |
| Autosave | The save fired 500ms after typing and wrote to *whatever page was current by then*. If you switched page in that window, the old page's text overwrote the new page. | Edits are sent as one `updatePage` tagged with deck path, page index and a sequence number. Pending edits are flushed before every navigation. |
| Autosave | The title and body were sent as two commands. The state echoed back between them held the old body, so the text box flickered and a keystroke could be lost. | One command. Incoming state only replaces the editor once the helper has applied every edit sent (`editSeq`). |
| Errors | `lastError` was a field on the state, so one failure was re-sent with every later update: a stream of identical dialogs. Every error was also titled "PowerPoint import failed". | Errors and notices are one-off messages with their own titles, shown as toasts |
| Moving the pane | The pane only becomes draggable while its app is frontmost. The helper is a background process that never is, so the pane could never be moved or resized, and "Custom" position was unreachable. | "Move or resize pane" (toolbar, Settings, menu bar item) makes it grabbable until you click back into the editor |
| Quit | "Quit" in the menu bar item quit only the helper. The editor stayed open, driving nothing. | When the helper exits, the app exits |
| Crash or force-quit | If the desktop app died, the helper kept the pane on screen with nothing controlling it | The helper quits when its stdin closes |
| Closing the window | Closing the editor quit everything, pane included | Closing hides the editor; the pane keeps running. The Dock icon or "Open speakeasy" brings the editor back, and ⌘Q quits. |
| "Open speakeasy" | Hardcoded to `/Applications/speakeasy.app`, so it did nothing in dev builds or from any other location | Asks the running app to show its window |
| Window dragging | `data-tauri-drag-region` needs `core:window:allow-start-dragging`, which wasn't granted | Permission added (plus toggle-maximize for double-click) |
| Screen sharing | The pane was invisible to capture, but the editor window, which shows the same notes, wasn't | The editor is content-protected by default, with a toggle in Settings → Notes & files |
| Deck names | Deck switching matched on file name without extension, so `Notes.md` and `Notes.txt` collided | Decks are switched by path |
| Rename to same name | Renaming to the current name produced "Name 2"; changing only the case failed on APFS | Same name is a no-op; case-only renames go through a temporary name |
| Palettes | Picking a colour silently reset the background mode and opacity | Palettes only set the colour |
| Delete page | Deleting a page above the current one jumped your selection | You stay on the page you were on |
| Delete page | The button did nothing on the last page, with no explanation | Disabled, with a tooltip |
| PowerPoint import | The `importPptx` path mapped slides differently from the menu path and ran on the main thread | One code path, off the main thread, with a summary toast ("12 slides, 9 with notes") |
| Menu bar item | The menu was rebuilt on every keystroke | Built when opened |

## Desktop app: added

| Feature | Where |
| --- | --- |
| **Rename deck** | Deck menu → Rename…, or double-click the deck name. Renames the file on disk. |
| **Settings as a modal** | ⌘, or the sidebar button. Tabs: Pane, Appearance, Shortcuts, Notes & files. Esc or click outside to close. |
| Deck menu | Switch deck (✓ on current), New, Import from PowerPoint, Open file, Rename, Duplicate, Show in Finder, Open in default editor, Move to Trash (with confirmation) |
| New deck asks for a name | Instead of always making "Untitled" |
| Every pane appearance setting | Colour (built-in and custom), fill opacity, pane opacity, See-through/Blur/Liquid Glass, edge highlight, text size, minimum size, typeface, weight, line and paragraph spacing, corner radius, padding, reset to defaults. All with a live preview. |
| Custom global shortcuts | Record, turn off, or restore each one. Global shortcuts pause while recording so the current combo reaches the recorder. Duplicate combos are refused, and combos macOS won't register are flagged. The menu bar item shows your current keys. |
| Pane controls in the editor | Pane on/off pill, move/resize, scroll top/up/down, auto-scroll play/pause, plus a "Fits on the pane" / "Scrolls on the pane" indicator for the current page |
| Scroll settings | Scroll step, auto-scroll speed, shrink-to-fit on/off |
| Page management | Right-click a page: Rename, Duplicate, New page below, Move up/down, Delete. Drag to reorder. Delete has an 8-second Undo. |
| Sidebar | Untitled pages fall back to their first line; second-line preview; page count; search shows "3 of 12"; clear button; ⌘F |
| Editor footer | Word count, speaking time at ~150 wpm, markdown hints, Saving…/Saved |
| File drop | Drop a `.pptx` to import it, or a `.md` to open it |
| Notes folder | Shown in Settings with Change… and Show in Finder |
| Keyboard | ⌘N page, ⇧⌘N deck, ⌘D duplicate, ⌘⌫ delete (outside text), ⌥⌘↑/↓ or ⌘[ ⌘] prev/next, ⌃⌘↑/↓ move page, ⌘1–9 jump, ⇧⌘P pane, ⌘\ sidebar, ⌘, settings. Enter or ↓ in the title jumps to the body. |
| Remembered UI state | Sidebar collapsed, window protection |

## Not done, on purpose or for later

- **Launch at login.** It needs either a Tauri plugin or `SMAppService` wiring on the Tauri side. Easy to add, but it's a new dependency, so it's your call.
- **Next-page peek on the pane.** The label exists but is hidden, and I left that as you had it. It's a one-line change if you want it back as a setting.
- **Multiple displays.** The pane still follows `NSScreen.main`. A "which display" picker would be the next pane feature worth adding.
- **Old AppKit app** (`build.sh`, `Sources/Editor.swift`, `Sources/Settings.swift`, `Sources/main.swift`). It shares `Pane.swift`/`Model.swift`, so it gets the scroll fix too, but I didn't extend its UI. Worth deciding whether it's retired now that the Tauri app is the real one.

## Build and check

Nothing native could be compiled where I worked. The TypeScript typechecks and the web bundle builds clean, and the UI was exercised in a browser against a mock bridge. The Swift and Rust changes were reviewed line by line but not compiled.

```
cd app
npm run build:native      # Swift helper -> app/native/bin + src-tauri/resources
npm run tauri dev         # or: npm run tauri build
```

Worth checking once:

1. A page long enough to overflow: every line is there, ⌃⌥↓ scrolls to the very last line, and ▾ becomes ▴ at the end.
2. Type in a page, then hit ⌥⌘↓ immediately: the text stays on the page you typed it in.
3. Rename a deck, then look in Finder: the file is renamed.
4. Move or resize → drag the pane → Done. Position shows Custom.
5. Settings → Shortcuts: change one, then use it from another app.
6. Close the editor window: the pane stays. Click the Dock icon: the editor comes back. Menu bar → Quit: everything quits.
7. Start a screen share: neither the pane nor the editor appears in it.
