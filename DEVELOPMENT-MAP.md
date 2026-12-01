# SpeakEasy — development map

Written after a full read of the tree at `caf6a2f` (2026-10-08). Line references are to that commit. Nothing here is aspirational; every claim was checked against the source.

---

## 1. The 30-second version

SpeakEasy shows presenter notes in a floating window that screen capture can't see (`sharingType = .none`, plus `CGShieldingWindowLevel`). Notes are markdown on disk, one page per `---` chunk. A pane shows one page; an editor edits one page.

The tree contains **two complete applications** that share three files:

```
Sources/{Model,Pane}.swift  ──┬──> build.sh        ──> build/SpeakEasy.app   (AppKit, self-contained)
                              └──> build-native.sh ──> app/native/bin/...    (helper for the Tauri app)
                                                     └─> app/ (React + Rust) ──> speakeasy.app
```

- **`app/`** is the real product per `AUDIT.md:69`. React UI, Rust supervisor, Swift helper process that actually owns the pane and the notes file.
- **`Sources/Editor.swift`, `Settings.swift`, `main.swift`, `DesignSystem.swift` + `build.sh` + `Info.plist`** are the older, self-contained AppKit app. Frozen since `056a459`; the `caf6a2f` overhaul never touched it.
- **`Sources/Model.swift` and `Pane.swift`** are compiled into *both*. Every bug in them ships twice.

---

## 2. Process and data flow

### Tauri path (the product)

```
React (app/src)          Rust (app/src-tauri/src/lib.rs)      Swift helper (app/native/main.swift)
  native_command  ──────> writeln JSON line ───────────────>  stdin readLine() → handle()
                                                                     │ mutates NotesStore / PaneController
  native-state    <────── emit("native-state") <────────────  {"type":"state", ...} on stdout
```

- One-way commands, no request IDs, no acks. The only correlation is a monotonic `editSeq` carried inside every state snapshot and echoed back.
- Rust owns four commands and nothing else: `native_state` (cached snapshot), `native_command` (write a line), `suspend_shortcuts`, `shortcut_status`.
- 48 command verbs live in Swift (`main.swift:385-560`); the frontend uses ~40 of them.
- The helper dies → Rust exits the app (`lib.rs:79-81`). The app dies → stdin EOF → helper saves and quits (`main.swift:366-373`).
- Menus, tray, file IO, PowerPoint import, preferences: all Swift. Rust is a pipe supervisor.

### AppKit path (legacy)

```
NSApplication.run() → AppDelegate builds PaneController + MainWindowController + SettingsController
                        ↑ store.onChange closure drives all three (main.swift:30-44)
```

No IPC, no React. Direct method calls. Same `Pane.swift`/`Model.swift`.

---

## 3. Who owns what

| Thing | Owner | Notes |
| --- | --- | --- |
| Notes pages, current index | `NotesStore` (`Model.swift:678`) | Parses/serialises markdown. Polls mtime every 0.8 s. Autosaves 0.6 s after an edit. |
| Preferences | `UserDefaults.standard`, keys from `enum PrefKey` (`Model.swift:13-58`) | **Unnamespaced and shared by both apps.** Running both at once gives preference tug-of-war and competing Carbon hotkey registrations. |
| Pane window, layout, scroll | `PaneController` (`Pane.swift`) | Both apps construct one. |
| Global hotkeys | `HotKeyManager` (Carbon) in the AppKit app; `tauri-plugin-global-shortcut` in Tauri | Two independent implementations of the same six bindings. The Carbon one persists to `hk_*` keys, the Tauri one to `shortcut.*` keys. Same defaults, two rewriters. |
| Editor UI state | AppKit: `MainWindowController` fields. Tauri: React `useState` + 12 refs (`App.tsx:53-81`) | |
| "Saving…/Saved" | React (`saving` boolean) | Clears on *send*, not on echo. Can claim Saved when it isn't. |
| Edit ordering | `editSeq` high-water mark | Frontend serialises its own `Date.now()`-based sequence. |
| App identity | two bundle ids, same value | `Info.plist` 1.0 vs `tauri.conf.json` 0.1.0. |

### The echo loop, precisely

1. `edit()` writes `draftRef` + `setDraft`, allocates `seq`, stores `pending`, starts a 350 ms timer (`App.tsx:113`).
2. Timer → `flush()` sends one `updatePage{path, index, title, body, seq}` and promotes `pending` → `sentSeq` (`App.tsx:100`).
3. Helper applies it to the `index` **carried in the message**, then echoes full state with `editSeq` (`main.swift:405-414`).
4. Frontend adopts echoed text only if `pending` is empty **and** `native.editSeq >= sentSeq` (`App.tsx:180`).

That design is sound. The bug is step 3: `editSeq` is bumped **before** the deck-path guard, so a discarded edit still satisfies the gate and overwrites what you typed.

---

## 4. File inventory

| File | LOC | Role | State |
| --- | --- | --- | --- |
| `Sources/Model.swift` | 1328 | Prefs keys, Carbon hotkeys, theme + fonts, WCAG contrast math, `NotesStore` (markdown parse/serialise/watch/save), `Renderer` (attributed strings) | Shared, load-bearing |
| `Sources/Pane.swift` | 1116 | `PaneWindow`, notch geometry, flank/stacked layout, `PaneBodyView` measurement+drawing, auto-fit, materials (tint/blur/glass), dots, auto-scroll | Shared, load-bearing |
| `Sources/PowerPoint.swift` | 167 | `.pptx` → pages via `/usr/bin/unzip` + `XMLDocument` | Helper only in practice; `build.sh`'s glob also compiles it into the old app |
| `app/native/main.swift` | 752 | Helper process: stdin command handler, state emitter, status item, `BridgeState` | Product |
| `app/src-tauri/src/lib.rs` | 330 | 4 commands, helper spawn/read/write, hotkey sync, window events | Product |
| `app/src/App.tsx` | 571 | Main window, sidebar, editor, toolbar, drop handling, keyboard | Product |
| `app/src/Settings.tsx` | 404 | 4-tab settings modal (Pane / Appearance / Shortcuts / Notes & files) | Product |
| `app/src/ui.tsx` | 270 | Menu, Dialog, Toasts, Slider, Switch, Segmented, icons | Product |
| `app/src/native.ts` | 136 | Command funnel + event subscriptions + hand-written `NativeState` types | Product — must track `BridgeState` by hand, no codegen |
| `app/src/keys.ts` | 72 | Accelerator parse/display | Product |
| `Sources/Editor.swift` | 1472 | Legacy three-column AppKit window | Legacy, do not extend |
| `Sources/Settings.swift` | 340 | Legacy hotkey recorder + folder picker + quick start | Legacy |
| `Sources/main.swift` | 407 | Legacy AppDelegate, menus, status item | Legacy |
| `Sources/DesignSystem.swift` | 77 | `JaraStyle` colour/font tokens | Legacy |
| `build.sh` | 66 | `swiftc Sources/*.swift` → bundle (glob; any new top-level file breaks it) | Legacy |
| `build-native.sh` | 18 | `swiftc` 4 files → helper binary → copy to resources | Product, **broken on fresh clone** |

---

## 5. The shared-core contract

Anything that changes `Model.swift` or `Pane.swift` changes both apps. These are the seams the two callers rely on:

**`NotesStore`**: `onChange` closure (the only change signal — no notifications, no delegates), `pages`, `index`, `externalRevision`, `path`, `start()`, `saveNow()`, `updatePage(at:title:body:)` (atomic, added for the Tauri bridge), the navigation methods, the page CRUD methods, the deck methods.

**`PaneController`**: `window`, `position`, `isVisible`, `isGrabbable`, `isAdjusting`, `isAutoScrolling`, `canScroll`, `layoutAndRender()`, `applyFrame()`, `setPosition`, `resetFrame`, `setFrameAndSave`, `loadFrame`, `show/hide/toggle`, `scrollBy`, `scrollToEdge`, `toggleAutoScroll`, `beginAdjusting/endAdjusting`, `clamped`, `hasNotch`, static `notchRect(on:)`, and five callbacks (`onFrameChange`, `onVisibilityChange`, `onAutoScrollChange`, `onGrabbableChange`, `onScrollChange`).

`@MainActor` is not used anywhere in `Model.swift` or `Pane.swift`; both timers use the *current* run loop (`Model.swift:952`, `996`), so constructing a `NotesStore` off-main silently disables watching and autosave with no error.

**Fragile couplings** (break these and the app compiles but misbehaves):
- The frontend assumes `updatePage` is atomic and that `editSeq` means "applied".
- `Editor.swift:1150` keys its field reload on `externalRevision`, which only the watcher bumps.
- `Editor.swift:1470` assumes `setBody` is synchronous.
- `App.tsx:238,244` encode `movePage`'s "insertion index computed before removal" convention implicitly.
- `refresh()` in the legacy editor assumes `availableDecks()` ordering is stable.

---

## 6. Ranked defects

### P0 — correctness you'd notice in a demo

1. **`editSeq` acknowledges discarded edits** (`app/native/main.swift:406` before the guard at `:409`). A `updatePage` rejected by a deck switch still satisfies `editSeq >= sentSeq` (`App.tsx:180`), so the stale echo replaces what you typed. Silent text loss.
2. **Empty pages vanish on reload.** `parse` drops empty chunks (`Model.swift:1071`) while `addPage` inserts `Page("","")` (`:1162`). Switch deck or restart and your new blank page is gone. `importDeck` writes then assigns without reloading (`:1032-1047`), so memory and disk disagree until the next read.
3. **Deleting the open notes file in Finder and typing recreates it full of the demo text.** `ensureFileExists` runs inside `saveNow` (`Model.swift:1004`, `:958-964`).
4. **Quit kills the helper before it saves.** `NativeBridge::kill` drops stdin then immediately SIGKILLs (`lib.rs:113-119`) despite a comment saying the helper should exit on its own. ⌘Q loses pending text.
5. **Drag-reorder shows the wrong page in the legacy editor.** When the moved page came from below, `movePage` leaves `index` numerically identical (`Model.swift:1181`), and `refresh` reloads fields only on index change (`Editor.swift:1150`). The list shows page 3, the editor holds page 2, and the next keystroke writes page 2's text into page 3.
6. **Undo crosses page boundaries** in the legacy editor — `loadPageIntoEditor` never calls `undoManager?.removeAllActions()` (`Editor.swift:1161`).

### P1 — broken promises, brittle internals

7. **The Contrast feature is inert on the real pane.** `Pane.swift:876-878` forces `heading = .white`, `text = .white`, `useShadow = false`. The inspector's own preview uses the theme colours (`Editor.swift:149-166`), so preview ≠ pane, and the WCAG badge measures colours that never reach the screen.
8. **`native_command` is a sync command doing blocking pipe IO while holding a mutex** on the main thread (`lib.rs:231`). A stalled helper freezes the UI. It also forms a circular wait with `sync_shortcuts` → `manager.register` (reader thread → main thread) while the main thread may be parked writing to the helper whose drain is that same reader thread.
9. **`EXITING` is set on `ExitRequested` and never cleared** (`lib.rs:317`), so one spurious event permanently turns ⌘W into "quit everything".
10. **`Theme.load()` has no per-key fallback** (`Model.swift:567-592`): a missing key becomes `0`, including `opacity 0` (invisible pane). Only survivable because both entry points merge `factoryDefaults`.
11. **`tintAlpha` is load-only** (`Model.swift:573` vs `:594`): palette alpha is permanently overridden after the first save.
12. **Notes are paired to slides by integer only** (`PowerPoint.swift:55-60`): `notesSlide<N>` ↔ `slide<N>` instead of walking `ppt/slides/_rels/`. Re-edited decks silently get the wrong notes.
13. **The watcher can lose external edits** (`Model.swift:972`): skipped while a save is pending, then overwritten by the in-app save.
14. **`build-native.sh:18` `cp`s into `app/src-tauri/resources/`, which is untracked.** Fresh clone → "No such file or directory".
15. **Two hotkey recorders, neither fully correct.** Legacy never suspends globals while recording so it can't capture a live combo (`Settings.swift:61-106`); its `register` clears the old ref before trying the new one (`Model.swift:202-214`), so a rejected combo leaves *no* hotkey.
16. **`⌘⌫` deletes a page while the body has focus** in the legacy app (menu key equivalent, `main.swift:193`).
17. **Nudging the legacy inspector's Width/Height silently converts Camera/Bottom into Custom** (`Editor.swift:1025-1057` → `Pane.swift:695-703`).

### P2 — quality, a11y, drift

18. No focus trap in modals, unlabelled sliders, `role="menu"` with no arrow keys, hover-only swatch delete, `user-select: none` blocking copy (`ui.tsx`, `styles.css`).
19. `⌘,` handled before the modal check, so Settings stacks over an open prompt with two competing Escape handlers (`App.tsx:288`).
20. Double-clicking an unselected page acts on the currently selected page (`App.tsx:460`).
21. Drag-reorder is wrong whenever search is active (`App.tsx:367-372`).
22. Full deck serialised on every keystroke and emitted on every no-op command (`main.swift:342`, `:557-560`).
23. No CSP (`tauri.conf.json:28`) while the webview can trash files and spawn `unzip`; `bundle.macOS` absent so no `minimumSystemVersion` despite a 12.0 target.
24. `⌘Space` advertised on Auto-Scroll via a stray default mask (`main.swift:219`); legacy Settings window is 420 pt for ~540 pt of content; status menu rebuilt per keystroke.
25. `Pane.swift` dead weight: `peekLabel` built and unconditionally hidden, `bodyAvailable`/`bodyContentH` written never read, `0.18` black scrim drawn *over* the text, no top hairline, crosshair never appears (needs key window).
26. No tests, no CI, no lint config, no LICENSE. `Tests/` exists but is empty and therefore untracked.

---

## 7. Documentation that is currently false

| Claim | Reality |
| --- | --- |
| `README:7-14` — build with `./build.sh`, "No other dependencies" | That builds the *legacy* app. The product needs Node, npm, Rust, and the Tauri CLI. |
| `README:58` — "The default is **See-through**" | `Theme.background = .glass` (`Model.swift:528`), i.e. Liquid Glass, or Blur below macOS 26. `Model.swift:296`'s own comment says tint. Three-way disagreement. |
| `README:114-126` "Layout" | Lists 10 AppKit files; omits all 27 `app/` files, `DesignSystem.swift`, `PowerPoint.swift`, `build-native.sh`, `AUDIT.md`. |
| `README:86-90` — three panes with a collapsible inspector | That's the legacy window. The product has sidebar + editor + a modal Settings sheet. |
| `README:30` — hotkeys go through Carbon's `RegisterEventHotKey` | The shipped app uses `tauri-plugin-global-shortcut`. |
| `README:76` — "The toolbar popup shows the current notes file" | It's a Deck *menu*. |
| `AUDIT.md:26` — "Pending edits are flushed before every navigation" | True for UI commands; false for global-shortcut navigation, which Rust sends straight to the helper (`lib.rs:279-281`). |
| `AUDIT.md:73` — "Nothing native could be compiled" | Binaries and a `.dmg` from that same night are on disk. "Built, not exercised" is the honest claim. |
| `AUDIT.md:41` — pptx import is "one code path, off the main thread" | Only inside `app/`. `Editor.swift:534-572` is an independent main-thread implementation. |

---

## 8. Decisions needed before writing code

1. **Does the AppKit app stay?** If yes, every pane/model change must be verified twice, and the shared `UserDefaults` will keep fighting. If no, move `Editor/Settings/main/DesignSystem.swift`, `build.sh`, `Info.plist` to `legacy/`, keep the three shared files, and rewrite the README around `app/`.
2. **Namespacing `UserDefaults`.** Cheap, and it retires a whole class of "why did my theme change" bug. Requires a migration read of the old keys.
3. **Is the Tauri bridge allowed to grow request IDs?** It would fix error correlation and the `editSeq` gate properly, but it touches both sides plus `native.ts` types.
4. **Does the Contrast feature get resurrected for the real pane, or removed?** Forcing white text was presumably deliberate for readability over arbitrary content — in which case the WCAG panel and Fix Contrast button are dead UI that should go.
5. **Multi-display.** Still single-screen (`Pane.swift:559-565`, `clamped`). README documents the limit; a display picker is the next real pane feature.

---

## 9. Suggested order of attack

1. **Make a fresh clone build.** Add `mkdir -p` to `build-native.sh`, verify `npm run tauri build` end to end, then fix the README's build section. Everything else is unverifiable until this holds.
2. **The P0 correctness set.** `editSeq` ordering, empty-page round-trip, `ensureFileExists`-seeded starter notes, helper kill-before-save, legacy drag/undo. These are small, local, and each one is currently costing data.
3. **Safety net before touching the pane again.** The last commit's bug was a measurement/layout mismatch that no test would have caught and that nothing in the repo could rebuild to verify. A `PaneBodyView` measurement test plus a CI job that compiles both Swift targets, `tsc`s the front end and `cargo check`s the shell is the cheapest insurance available.

An optional fourth: the bridge hardening (request IDs, async `native_command`, no full-deck emit per keystroke). High value, highest blast radius — do it after the safety net exists, not before.
