import { FormEvent, useCallback, useEffect, useMemo, useRef, useState, PointerEvent as ReactPointerEvent } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { getCurrentWebview } from "@tauri-apps/api/webview";
import { open } from "@tauri-apps/plugin-dialog";
import { NativeState, fallbackState, normalizeState, send } from "./native";
import { displayAccelerator, isTyping } from "./keys";
import { ConfirmDialog, Icon, Menu, MenuItem, PromptDialog, Toast, Toasts } from "./ui";
import { Settings, SettingsTab } from "./Settings";

type Draft = { path: string; index: number; title: string; body: string };
type PendingEdit = Draft & { seq: number };

const SAVE_DELAY = 350;

function readFlag(key: string, fallback: boolean) {
  try {
    const value = window.localStorage.getItem(key);
    return value === null ? fallback : value === "1";
  } catch {
    return fallback;
  }
}

function writeFlag(key: string, value: boolean) {
  try { window.localStorage.setItem(key, value ? "1" : "0"); } catch { /* not fatal */ }
}

function firstLine(text: string) {
  return text.split("\n").map((line) => line.trim()).find(Boolean) ?? "";
}

function stripMarkdown(line: string) {
  return line.replace(/^[-*]\s+/, "").replace(/[*_`~]/g, "");
}

function pageLabel(title: string, body: string) {
  if (title.trim()) return { text: title.trim(), untitled: false };
  const line = stripMarkdown(firstLine(body));
  return line ? { text: line.slice(0, 60), untitled: false } : { text: "Untitled page", untitled: true };
}

function speakingTime(words: number) {
  if (words === 0) return "nothing to say yet";
  const seconds = (words / 150) * 60; // a comfortable presenting pace
  if (seconds < 50) return `about ${Math.max(5, Math.round(seconds / 5) * 5)} sec to say`;
  const minutes = Math.round((seconds / 60) * 2) / 2;
  return `about ${minutes} min to say`;
}

export default function App() {
  const [native, setNative] = useState<NativeState>(fallbackState);
  const [connected, setConnected] = useState(false);
  const [draft, setDraft] = useState<Draft>({ path: "", index: 0, title: fallbackState.pages[0].title, body: fallbackState.pages[0].body });
  const [saving, setSaving] = useState(false);
  const [query, setQuery] = useState("");
  const [sidebarCollapsed, setSidebarCollapsed] = useState(() => readFlag("speakeasy.sidebarCollapsed", false));
  const [protectEditor, setProtectEditorState] = useState(() => readFlag("speakeasy.protectEditor", true));
  const [settingsTab, setSettingsTab] = useState<SettingsTab | null>(null);
  const [deckMenu, setDeckMenu] = useState<{ x: number; y: number } | null>(null);
  const [pageMenu, setPageMenu] = useState<{ x: number; y: number; index: number } | null>(null);
  const [prompt, setPrompt] = useState<"newDeck" | "renameDeck" | null>(null);
  const [confirmTrash, setConfirmTrash] = useState(false);
  const [toasts, setToasts] = useState<Toast[]>([]);
  const [drag, setDrag] = useState<{ from: number; to: number } | null>(null);
  const [fileHover, setFileHover] = useState(false);

  const draftRef = useRef(draft);
  const pending = useRef<PendingEdit | null>(null);
  const saveTimer = useRef<number | null>(null);
  const sentSeq = useRef(0);
  const lastSeq = useRef(0);
  const titleInput = useRef<HTMLInputElement>(null);
  const bodyInput = useRef<HTMLTextAreaElement>(null);
  const searchInput = useRef<HTMLInputElement>(null);
  const toastId = useRef(0);
  const dragInfo = useRef<{ from: number; startY: number; active: boolean; to: number } | null>(null);
  const suppressClick = useRef(false);
  const nativeRef = useRef(native);
  nativeRef.current = native;

  // MARK: Toasts

  const dismissToast = useCallback((id: number) => setToasts((all) => all.filter((toast) => toast.id !== id)), []);
  const pushToast = useCallback((toast: Omit<Toast, "id">, timeout = toast.kind === "error" ? 9000 : 5000) => {
    const id = ++toastId.current;
    setToasts((all) => [...all.slice(-3), { ...toast, id }]);
    window.setTimeout(() => dismissToast(id), timeout);
  }, [dismissToast]);

  // MARK: Saving
  //
  // Edits are sent as one updatePage (title and body together) tagged with
  // the deck path, the page index and a sequence number. Incoming state only
  // replaces what is in the editor once the helper has applied everything we
  // have sent, so a slow echo can never overwrite newer typing, and an edit
  // can never land on a different page or deck than the one it was made in.

  const flush = useCallback(() => {
    if (saveTimer.current) {
      window.clearTimeout(saveTimer.current);
      saveTimer.current = null;
    }
    const edit = pending.current;
    if (!edit) return;
    pending.current = null;
    sentSeq.current = edit.seq;
    setSaving(false);
    void send({ command: "updatePage", path: edit.path, index: edit.index, title: edit.title, body: edit.body, seq: edit.seq });
  }, []);

  const edit = useCallback((patch: Partial<Pick<Draft, "title" | "body">>) => {
    const next = { ...draftRef.current, ...patch };
    draftRef.current = next;
    setDraft(next);
    const seq = Math.max(Date.now(), lastSeq.current + 1);
    lastSeq.current = seq;
    pending.current = { ...next, seq };
    setSaving(true);
    if (saveTimer.current) window.clearTimeout(saveTimer.current);
    saveTimer.current = window.setTimeout(flush, SAVE_DELAY);
  }, [flush]);

  /** Every command other than an edit goes through here, so pending typing is saved first. */
  const run = useCallback((command: Record<string, unknown>) => {
    flush();
    return send(command);
  }, [flush]);

  // MARK: Bridge

  useEffect(() => {
    let mounted = true;
    const subscriptions = [
      listen<Record<string, unknown>>("native-state", (event) => {
        if (!mounted) return;
        setConnected(true);
        setNative(normalizeState(event.payload as Partial<NativeState>));
      }),
      listen<{ title?: string; message: string }>("native-error", (event) => {
        if (mounted) pushToast({ kind: "error", title: event.payload.title, message: event.payload.message });
      }),
      listen<{ message: string }>("native-notice", (event) => {
        if (mounted) pushToast({ kind: "info", message: event.payload.message });
      }),
    ];
    void invoke<Record<string, unknown> | null>("native_state").then((state) => {
      if (mounted && state) {
        setConnected(true);
        setNative(normalizeState(state as Partial<NativeState>));
      }
    });
    void send({ command: "state" });
    const flushOnHide = () => flush();
    window.addEventListener("blur", flushOnHide);
    window.addEventListener("beforeunload", flushOnHide);
    return () => {
      mounted = false;
      subscriptions.forEach((subscription) => void subscription.then((dispose) => dispose()));
      window.removeEventListener("blur", flushOnHide);
      window.removeEventListener("beforeunload", flushOnHide);
      flush();
    };
  }, [flush, pushToast]);

  // Keep the editor in step with the helper without fighting the typist.
  useEffect(() => {
    const page = native.pages[native.index];
    if (!page) return;
    const current = draftRef.current;
    const samePage = current.path === native.path && current.index === native.index;
    if (!samePage) {
      flush();
      const next = { path: native.path, index: native.index, title: page.title, body: page.body };
      draftRef.current = next;
      setDraft(next);
      return;
    }
    if (pending.current || native.editSeq < sentSeq.current) return;
    if (page.title !== current.title || page.body !== current.body) {
      const next = { ...current, title: page.title, body: page.body };
      draftRef.current = next;
      setDraft(next);
    }
  }, [native, flush]);

  // MARK: Window

  useEffect(() => {
    void getCurrentWindow().setContentProtected(protectEditor).catch(() => {});
  }, [protectEditor]);

  const setProtectEditor = (value: boolean) => {
    writeFlag("speakeasy.protectEditor", value);
    setProtectEditorState(value);
  };

  const toggleSidebar = useCallback(() => {
    setSidebarCollapsed((collapsed) => {
      writeFlag("speakeasy.sidebarCollapsed", !collapsed);
      return !collapsed;
    });
  }, []);

  // Drop a .pptx to import it, or a markdown file to open it.
  useEffect(() => {
    const unlisten = getCurrentWebview().onDragDropEvent((event) => {
      const payload = event.payload;
      if (payload.type === "enter") {
        setFileHover(payload.paths.some((path) => /\.(pptx|md|markdown|txt)$/i.test(path)));
      } else if (payload.type === "leave") {
        setFileHover(false);
      } else if (payload.type === "drop") {
        setFileHover(false);
        const pptx = payload.paths.find((path) => /\.pptx$/i.test(path));
        const notes = payload.paths.find((path) => /\.(md|markdown|txt)$/i.test(path));
        if (pptx) void run({ command: "importPptx", path: pptx });
        else if (notes) void run({ command: "openFile", path: notes });
        else if (payload.paths.length) pushToast({ kind: "error", title: "Can't open that", message: "Drop a PowerPoint (.pptx) or a markdown notes file (.md)." });
      }
    });
    return () => { void unlisten.then((dispose) => dispose()); };
  }, [run, pushToast]);

  // MARK: Actions

  const pages = native.pages;
  const pageCount = pages.length;

  const selectPage = useCallback((index: number) => run({ command: "select", index }), [run]);
  const addPage = useCallback(() => {
    void run({ command: "addPage", after: nativeRef.current.index });
    window.setTimeout(() => titleInput.current?.focus(), 60);
  }, [run]);
  const duplicatePage = useCallback((index = nativeRef.current.index) => run({ command: "duplicatePage", index }), [run]);
  const movePage = useCallback((from: number, to: number) => {
    if (to === from || to === from + 1) return;
    void run({ command: "movePage", from, to });
  }, [run]);
  const movePageBy = useCallback((index: number, delta: number) => {
    const count = nativeRef.current.pages.length;
    if (delta < 0 && index > 0) movePage(index, index - 1);
    if (delta > 0 && index < count - 1) movePage(index, index + 2);
  }, [movePage]);

  const deletePage = useCallback((index = nativeRef.current.index) => {
    const state = nativeRef.current;
    if (state.pages.length <= 1) return;
    flush();
    // Take what is on screen for the current page, which may be newer than the state.
    const page = index === state.index ? { title: draftRef.current.title, body: draftRef.current.body } : state.pages[index];
    void send({ command: "deletePage", index });
    const label = pageLabel(page.title, page.body);
    pushToast({
      kind: "info",
      message: `Deleted “${label.text}”.`,
      action: { label: "Undo", run: () => void send({ command: "insertPage", index, title: page.title, body: page.body }) },
    }, 8000);
  }, [flush, pushToast]);

  const importPowerPoint = useCallback(async () => {
    const file = await open({ multiple: false, directory: false, title: "Import speaker notes from PowerPoint", filters: [{ name: "PowerPoint", extensions: ["pptx"] }] });
    if (typeof file === "string") void run({ command: "importPptx", path: file });
  }, [run]);

  const openNotesFile = useCallback(async () => {
    const file = await open({ multiple: false, directory: false, title: "Open a notes file", defaultPath: nativeRef.current.deckFolder, filters: [{ name: "Markdown", extensions: ["md", "markdown", "txt"] }] });
    if (typeof file === "string") void run({ command: "openFile", path: file });
  }, [run]);

  const togglePane = useCallback(() => run({ command: "togglePane" }), [run]);
  const openSettings = useCallback((tab: SettingsTab = "pane") => { flush(); setSettingsTab(tab); }, [flush]);

  const shortcutHint = (action: string) => {
    const binding = native.shortcuts.find((item) => item.action === action);
    return binding?.accelerator ? displayAccelerator(binding.accelerator) : "";
  };

  // MARK: Keyboard

  const modalOpen = settingsTab !== null || prompt !== null || confirmTrash;

  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      if (event.defaultPrevented) return;
      const meta = event.metaKey;
      if (meta && event.code === "Comma") {
        event.preventDefault();
        if (settingsTab === null) openSettings();
        return;
      }
      if (modalOpen || deckMenu || pageMenu) return;

      if (event.key === "Escape" && document.activeElement === searchInput.current) {
        setQuery("");
        searchInput.current?.blur();
        return;
      }
      if (!meta) return;

      const plain = !event.shiftKey && !event.altKey && !event.ctrlKey;
      const state = nativeRef.current;
      if (plain) {
        const digit = /^Digit([1-9])$/.exec(event.code);
        if (digit) {
          const index = Number(digit[1]) - 1;
          if (index < state.pages.length) { event.preventDefault(); void selectPage(index); }
          return;
        }
        switch (event.code) {
          case "KeyN": event.preventDefault(); addPage(); return;
          case "KeyD": event.preventDefault(); void duplicatePage(); return;
          case "KeyF": event.preventDefault(); if (sidebarCollapsed) toggleSidebar(); window.setTimeout(() => searchInput.current?.select(), 30); return;
          case "Backslash": event.preventDefault(); toggleSidebar(); return;
          case "BracketLeft": event.preventDefault(); void run({ command: "previous" }); return;
          case "BracketRight": event.preventDefault(); void run({ command: "next" }); return;
          case "Backspace":
            if (!isTyping(event)) { event.preventDefault(); deletePage(); }
            return;
        }
      }
      if (event.shiftKey && !event.altKey && !event.ctrlKey) {
        if (event.code === "KeyN") { event.preventDefault(); flush(); setPrompt("newDeck"); return; }
        if (event.code === "KeyP") { event.preventDefault(); void togglePane(); return; }
      }
      if (event.altKey && !event.ctrlKey && !event.shiftKey) {
        if (event.code === "ArrowDown") { event.preventDefault(); void run({ command: "next" }); return; }
        if (event.code === "ArrowUp") { event.preventDefault(); void run({ command: "previous" }); return; }
      }
      if (event.ctrlKey && !event.altKey && !event.shiftKey) {
        if (event.code === "ArrowUp") { event.preventDefault(); movePageBy(state.index, -1); return; }
        if (event.code === "ArrowDown") { event.preventDefault(); movePageBy(state.index, 1); return; }
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [modalOpen, deckMenu, pageMenu, settingsTab, sidebarCollapsed, addPage, duplicatePage, deletePage, movePageBy, openSettings, run, selectPage, toggleSidebar, togglePane, flush]);

  // MARK: Sidebar list

  const filteredPages = useMemo(() => {
    const needle = query.trim().toLowerCase();
    return pages
      .map((page, index) => (index === native.index && draft.path === native.path && draft.index === native.index
        ? { page: { title: draft.title, body: draft.body }, index }
        : { page, index }))
      .filter(({ page }) => !needle || `${page.title}\n${page.body}`.toLowerCase().includes(needle));
  }, [pages, query, native.index, native.path, draft]);

  function submitSearch(event: FormEvent) {
    event.preventDefault();
    const first = filteredPages[0];
    if (first) void selectPage(first.index);
  }

  // Pointer-driven reordering: works regardless of how the web view treats
  // native drag and drop, and leaves the window's file drop alone.
  function onItemPointerDown(event: ReactPointerEvent, index: number) {
    if (event.button !== 0) return;
    dragInfo.current = { from: index, startY: event.clientY, active: false, to: index };
    const move = (e: PointerEvent) => {
      const info = dragInfo.current;
      if (!info) return;
      if (!info.active && Math.abs(e.clientY - info.startY) < 5) return;
      info.active = true;
      const items = Array.from(document.querySelectorAll<HTMLElement>(".page-item[data-index]"));
      let to = items.length ? Number(items[items.length - 1].dataset.index) + 1 : 0;
      for (const item of items) {
        const rect = item.getBoundingClientRect();
        if (e.clientY < rect.top + rect.height / 2) { to = Number(item.dataset.index); break; }
      }
      info.to = to;
      setDrag({ from: info.from, to });
    };
    const up = () => {
      window.removeEventListener("pointermove", move);
      window.removeEventListener("pointerup", up);
      const info = dragInfo.current;
      dragInfo.current = null;
      if (info?.active) {
        suppressClick.current = true;
        window.setTimeout(() => { suppressClick.current = false; }, 0);
        setDrag(null);
        movePage(info.from, info.to);
      }
    };
    window.addEventListener("pointermove", move);
    window.addEventListener("pointerup", up);
  }

  // MARK: Menus

  const deckMenuItems: MenuItem[] = [
    ...native.decks.map((deck): MenuItem => ({
      label: deck.name,
      checked: deck.path === native.path,
      onSelect: () => { if (deck.path !== native.path) void run({ command: "switchDeck", path: deck.path, name: deck.name }); },
    })),
    { separator: true },
    { label: "New deck…", icon: "plus", hint: "⇧⌘N", onSelect: () => { flush(); setPrompt("newDeck"); } },
    { label: "Import from PowerPoint…", icon: "ppt", onSelect: () => void importPowerPoint() },
    { label: "Open file…", icon: "file", onSelect: () => void openNotesFile() },
    { separator: true },
    { label: `Rename “${native.deck}”…`, icon: "pencil", onSelect: () => { flush(); setPrompt("renameDeck"); } },
    { label: "Duplicate deck", icon: "copy", onSelect: () => void run({ command: "duplicateDeck" }) },
    { label: "Show in Finder", icon: "reveal", onSelect: () => void run({ command: "revealDeck" }) },
    { label: "Open in default editor", icon: "external", onSelect: () => void run({ command: "openDeckExternally" }) },
    { separator: true },
    { label: "Move to Trash…", icon: "trash", danger: true, onSelect: () => { flush(); setConfirmTrash(true); } },
  ];

  const pageMenuItems = (index: number): MenuItem[] => [
    { label: "Rename", icon: "pencil", onSelect: () => { void selectPage(index); window.setTimeout(() => titleInput.current?.select(), 60); } },
    { label: "Duplicate", icon: "copy", hint: "⌘D", onSelect: () => void duplicatePage(index) },
    { label: "New page below", icon: "plus", hint: "⌘N", onSelect: () => { void run({ command: "addPage", after: index }); window.setTimeout(() => titleInput.current?.focus(), 60); } },
    { separator: true },
    { label: "Move up", icon: "arrowUp", hint: "⌃⌘↑", disabled: index === 0, onSelect: () => movePageBy(index, -1) },
    { label: "Move down", icon: "arrowDown", hint: "⌃⌘↓", disabled: index >= pageCount - 1, onSelect: () => movePageBy(index, 1) },
    { separator: true },
    { label: "Delete", icon: "trash", hint: "⌘⌫", danger: true, disabled: pageCount <= 1, onSelect: () => deletePage(index) },
  ];

  // MARK: Render

  const words = `${draft.title} ${draft.body}`.trim().split(/\s+/).filter(Boolean).length;
  const scrollStatus = native.autoScrolling ? "Auto-scrolling on the pane" : native.canScroll ? "Scrolls on the pane" : "Fits on the pane";

  return (
    <div className={`shell ${sidebarCollapsed ? "sidebar-collapsed" : ""}`}>
      <div className="window-drag-strip" data-tauri-drag-region />

      <aside className="sidebar-panel">
        <div className="brand-row" data-tauri-drag-region>
          <img className="brand-logo" src="/speakeasy-app-icon.png" alt="" />
          <div className="wordmark" data-tauri-drag-region>speakeasy</div>
        </div>
        <form className="search-box" onSubmit={submitSearch}>
          <Icon name="search" size={14} />
          <input ref={searchInput} value={query} onChange={(event) => setQuery(event.target.value)} placeholder="Search pages" aria-label="Search pages" />
          {query ? <button type="button" className="search-clear" onClick={() => setQuery("")} aria-label="Clear search"><Icon name="close" size={11} /></button> : <kbd>⌘F</kbd>}
        </form>
        <div className="sidebar-toolbar">
          <span>PAGES{query ? ` · ${filteredPages.length} of ${pageCount}` : ` · ${pageCount}`}</span>
          <button className="icon-button" onClick={addPage} title="New page (⌘N)" aria-label="New page"><Icon name="plus" size={15} /></button>
        </div>
        <div className={`page-list ${drag ? "dragging" : ""}`}>
          {filteredPages.length === 0
            ? <div className="empty-list">No pages match “{query}”.</div>
            : filteredPages.map(({ page, index }) => {
              const label = pageLabel(page.title, page.body);
              const preview = stripMarkdown(page.title.trim() ? firstLine(page.body) : page.body.split("\n").map((l) => l.trim()).filter(Boolean)[1] ?? "");
              const dropBefore = drag && drag.to === index && drag.from !== index && drag.from + 1 !== index;
              const dropAfter = drag && index === pageCount - 1 && drag.to === pageCount && drag.from !== index;
              return (
                <button key={index} data-index={index}
                  className={`page-item ${index === native.index ? "selected" : ""} ${drag?.from === index ? "drag-source" : ""} ${dropBefore ? "drop-before" : ""} ${dropAfter ? "drop-after" : ""}`}
                  onPointerDown={(event) => onItemPointerDown(event, index)}
                  onClick={() => { if (!suppressClick.current) void selectPage(index); }}
                  onDoubleClick={() => window.setTimeout(() => titleInput.current?.select(), 60)}
                  onContextMenu={(event) => { event.preventDefault(); setPageMenu({ x: event.clientX, y: event.clientY, index }); }}>
                  <span className="page-number">{String(index + 1).padStart(2, "0")}</span>
                  <span className="page-text">
                    <span className={`page-name ${label.untitled ? "untitled" : ""}`}>{label.text}</span>
                    {preview && <span className="page-preview">{preview}</span>}
                  </span>
                </button>
              );
            })}
        </div>
        <div className="sidebar-bottom">
          <button className="settings-trigger" onClick={() => openSettings()} title="Settings (⌘,)">
            <Icon name="settings" size={15} />Settings<kbd>⌘,</kbd>
          </button>
        </div>
      </aside>

      <main className="editor-panel">
        <header className="editor-header" data-tauri-drag-region>
          <button type="button" className="icon-button" aria-pressed={sidebarCollapsed} onClick={toggleSidebar}
            title={sidebarCollapsed ? "Show sidebar (⌘\\)" : "Hide sidebar (⌘\\)"} aria-label="Toggle sidebar"><Icon name="panelLeft" size={15} /></button>
          <button className="deck-button" onClick={(event) => {
            const rect = event.currentTarget.getBoundingClientRect();
            setDeckMenu(deckMenu ? null : { x: rect.left, y: rect.bottom + 6 });
          }} onDoubleClick={() => { setDeckMenu(null); flush(); setPrompt("renameDeck"); }} title="Switch, rename or manage decks (double-click to rename)" aria-haspopup="menu">
            <Icon name="file" size={14} /><span className="deck-name">{native.deck}</span><Icon name="chevronDown" size={13} />
          </button>
          <div className="header-spacer" data-tauri-drag-region />
          <button className={`pane-pill ${native.paneVisible ? "on" : ""}`} onClick={() => void togglePane()}
            title={`${native.paneVisible ? "Hide" : "Show"} the pane (⇧⌘P${shortcutHint("togglePane") ? `, or ${shortcutHint("togglePane")} from anywhere` : ""})`}>
            <i className="dot" />{native.paneVisible ? "Pane on" : "Pane off"}
          </button>
          <button className="icon-button" onClick={() => void run({ command: native.paneAdjusting ? "endAdjust" : "adjustPane" })}
            title="Move or resize the pane" aria-label="Move or resize the pane"><Icon name="move" size={15} /></button>
          <button className="icon-button" onClick={() => openSettings("appearance")} title="Pane appearance" aria-label="Pane appearance"><Icon name="palette" size={15} /></button>
        </header>

        <div className="editor-toolbar">
          <div className="toolbar-group">
            <button className="round-button" onClick={() => void run({ command: "previous" })} disabled={native.index === 0} title="Previous page (⌥⌘↑)" aria-label="Previous page"><Icon name="chevronLeft" size={15} /></button>
            <span className="page-position">Page {native.index + 1} of {pageCount}</span>
            <button className="round-button" onClick={() => void run({ command: "next" })} disabled={native.index >= pageCount - 1} title="Next page (⌥⌘↓)" aria-label="Next page"><Icon name="chevronRight" size={15} /></button>
          </div>
          <div className="toolbar-group scroll-controls" title={native.canScroll ? "This page is longer than the pane. These move the pane, not this editor." : "This page fits on the pane without scrolling."}>
            <span className={`fit-chip ${native.canScroll || native.autoScrolling ? "scrolls" : ""}`}>
              <Icon name={native.canScroll || native.autoScrolling ? "arrowDown" : "check"} size={12} />{scrollStatus}
            </span>
            <button className="icon-button" disabled={!native.canScroll} onClick={() => void run({ command: "scrollTop" })} title="Pane: back to top" aria-label="Scroll pane to top"><Icon name="toTop" size={14} /></button>
            <button className="icon-button" disabled={!native.canScroll} onClick={() => void run({ command: "scroll", direction: -1 })} title={`Pane: scroll up${shortcutHint("scrollUp") ? ` (${shortcutHint("scrollUp")})` : ""}`} aria-label="Scroll pane up"><Icon name="arrowUp" size={14} /></button>
            <button className="icon-button" disabled={!native.canScroll} onClick={() => void run({ command: "scroll", direction: 1 })} title={`Pane: scroll down${shortcutHint("scrollDown") ? ` (${shortcutHint("scrollDown")})` : ""}`} aria-label="Scroll pane down"><Icon name="arrowDown" size={14} /></button>
            <button className={`icon-button ${native.autoScrolling ? "active" : ""}`} disabled={!native.canScroll && !native.autoScrolling} onClick={() => void run({ command: "toggleAutoScroll" })}
              title={`Pane: ${native.autoScrolling ? "stop" : "start"} auto-scroll${shortcutHint("toggleAutoScroll") ? ` (${shortcutHint("toggleAutoScroll")})` : ""}`} aria-label="Toggle auto-scroll">
              <Icon name={native.autoScrolling ? "pause" : "play"} size={13} />
            </button>
          </div>
          <div className="toolbar-group">
            <button className="toolbar-button" onClick={() => void duplicatePage()} title="Duplicate page (⌘D)"><Icon name="copy" size={14} />Duplicate</button>
            <button className="toolbar-button" onClick={() => deletePage()} disabled={pageCount <= 1} title={pageCount <= 1 ? "A deck needs at least one page" : "Delete page (⌘⌫)"}><Icon name="trash" size={14} />Delete</button>
          </div>
        </div>

        <div className="document-wrap">
          <input ref={titleInput} className="title-editor" value={draft.title} onChange={(event) => edit({ title: event.target.value })}
            onKeyDown={(event) => {
              if (event.key === "Enter" || (event.key === "ArrowDown" && !event.metaKey && !event.altKey)) {
                event.preventDefault();
                const body = bodyInput.current;
                if (body) { body.focus(); body.setSelectionRange(0, 0); }
              }
            }}
            placeholder="Page title" aria-label="Page title" />
          <textarea ref={bodyInput} className="body-editor" value={draft.body} onChange={(event) => edit({ body: event.target.value })}
            placeholder={"Write the next thing you want to say…\n\n**bold** for emphasis, lines starting with - become bullets."} aria-label="Page notes" spellCheck />
        </div>
        <footer className="document-footer">
          <span>{words} word{words === 1 ? "" : "s"} · {speakingTime(words)}</span>
          <span className="markdown-hint"><code>**bold**</code> <code>*italic*</code> <code>- bullet</code> <code>`code`</code></span>
          <span className={`save-state ${saving ? "saving" : ""}`}>{!connected ? "Connecting to pane…" : saving ? "Saving…" : <><Icon name="check" size={12} />Saved</>}</span>
        </footer>
      </main>

      {native.paneAdjusting && (
        <div className="adjust-banner" role="status">
          <Icon name="move" size={15} />
          <span>Drag the pane to move it. Drag the corner grip to resize. Scroll over it to read ahead.</span>
          <button className="button primary small" onClick={() => void run({ command: "endAdjust" })}>Done</button>
        </div>
      )}

      {fileHover && <div className="drop-overlay"><div><Icon name="ppt" size={28} /><strong>Drop to import</strong><span>PowerPoint files become a new deck. Markdown files open as-is.</span></div></div>}

      {deckMenu && <Menu x={deckMenu.x} y={deckMenu.y} items={deckMenuItems} onClose={() => setDeckMenu(null)} minWidth={250} />}
      {pageMenu && <Menu x={pageMenu.x} y={pageMenu.y} items={pageMenuItems(pageMenu.index)} onClose={() => setPageMenu(null)} />}

      {prompt === "newDeck" && <PromptDialog title="New deck" message={`Creates a new notes file in ${native.deckFolder}.`} initial="Untitled" confirmLabel="Create"
        onSubmit={(name) => void run({ command: "newDeck", name })} onClose={() => setPrompt(null)} />}
      {prompt === "renameDeck" && <PromptDialog title="Rename deck" message="Renames the notes file on disk too." initial={native.deck} confirmLabel="Rename"
        onSubmit={(name) => void run({ command: "renameDeck", name })} onClose={() => setPrompt(null)} />}
      {confirmTrash && <ConfirmDialog title="Move deck to Trash" destructive confirmLabel="Move to Trash"
        message={`“${native.deck}” and its ${pageCount} page${pageCount === 1 ? "" : "s"} will go to the Trash. You can put it back from the Trash in Finder.`}
        onConfirm={() => void run({ command: "trashDeck" })} onClose={() => setConfirmTrash(false)} />}

      {settingsTab && <Settings state={native} tab={settingsTab} setTab={setSettingsTab} onClose={() => setSettingsTab(null)}
        protectEditor={protectEditor} setProtectEditor={setProtectEditor}
        previewTitle={draft.title} previewBody={draft.body}
        onImportPowerPoint={() => void importPowerPoint()} onOpenFile={() => void openNotesFile()} />}

      <Toasts toasts={toasts} dismiss={dismissToast} />
    </div>
  );
}
