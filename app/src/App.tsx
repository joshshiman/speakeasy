import { FormEvent, useEffect, useMemo, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { confirm, message } from "@tauri-apps/plugin-dialog";

type Page = { title: string; body: string };
type NativeState = {
  deck: string;
  path: string;
  deckFolder: string;
  pages: Page[];
  index: number;
  paneVisible: boolean;
  panePosition: string;
  canScroll: boolean;
  autoScrolling: boolean;
  availableDecks: string[];
  panePalette: string;
  lastError: string | null;
};

const fallback: NativeState = {
  deck: "Notes.md",
  path: "",
  deckFolder: "~/Documents/SpeakEasy Notes/",
  pages: [{ title: "Welcome to SpeakEasy", body: "Start writing here.\n\nYour notes stay private, even while you present." }],
  index: 0,
  paneVisible: false,
  panePosition: "Bottom",
  canScroll: false,
  autoScrolling: false,
  availableDecks: ["Notes.md"],
  panePalette: "graphite",
  lastError: null,
};

const palettes = [
  { id: "graphite", label: "graphite" },
  { id: "ocean", label: "ocean" },
  { id: "plum", label: "plum" },
  { id: "forest", label: "forest" },
];

function Icon({ name, size = 16 }: { name: string; size?: number }) {
  const paths: Record<string, string> = {
    search: "m20 20-4.5-4.5M10.5 17a6.5 6.5 0 1 1 0-13 6.5 6.5 0 0 1 0 13Z",
    plus: "M12 5v14M5 12h14",
    trash: "M5 7h14M10 11v5M14 11v5M7 7l1 12h8l1-12M9 7l1-3h4l1 3",
    chevron: "m9 18 6-6-6-6",
    chevronLeft: "m15 18-6-6 6-6",
    chevronRight: "m9 18 6-6-6-6",
    panel: "M4 5h16v14H4zM15 5v14",
    eye: "M3 12s3-5 9-5 9 5 9 5-3 5-9 5-9-5-9-5Zm9 2.5a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5Z",
    eyeOff: "m4 4 16 16M10.6 6.2A9.8 9.8 0 0 1 12 6c6 0 9 6 9 6a15 15 0 0 1-3.1 3.3M6.2 6.8C4 8.3 3 12 3 12s3 6 9 6c1 0 1.9-.2 2.7-.5",
    play: "m9 6 9 6-9 6z",
    pause: "M8 6v12M16 6v12",
    settings: "M12 8.5a3.5 3.5 0 1 0 0 7 3.5 3.5 0 0 0 0-7Zm8 3.5-2-.7a6.8 6.8 0 0 0-.6-1.4l.9-1.9-1.5-1.5-1.9.9a6.8 6.8 0 0 0-1.4-.6L12.8 4h-2l-.7 2a6.8 6.8 0 0 0-1.4.6l-1.9-.9-1.5 1.5.9 1.9a6.8 6.8 0 0 0-.6 1.4l-2 .7v2l2 .7c.2.5.3 1 .6 1.4l-.9 1.9 1.5 1.5 1.9-.9c.4.3.9.5 1.4.6l.7 2h2l.7-2c.5-.2 1-.3 1.4-.6l1.9.9 1.5-1.5-.9-1.9c.3-.4.5-.9.6-1.4l2-.7z",
    clock: "M12 7v5l3 2M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0Z",
    keyboard: "M4 6h16v12H4zM7 10h.1M10 10h.1M13 10h.1M16 10h.1M7 14h10",
    check: "m5 12 4 4L19 6",
    arrow: "M5 12h13M13 6l6 6-6 6",
    folder: "M3.5 6.5h6l1.7 2H20.5v9.8H3.5zM3.5 6.5V5h5l1.5 1.5",
    close: "m6 6 12 12M18 6 6 18",
    ppt: "M4 4h16v16H4zM8 8h5a3 3 0 0 1 0 6H8zm0 0v10M8 14h5",
  };
  return <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d={paths[name] ?? paths.panel} /></svg>;
}

async function command(value: Record<string, unknown>) {
  return invoke("native_command", { command: value });
}

export default function App() {
  const [native, setNative] = useState<NativeState>(fallback);
  const [query, setQuery] = useState("");
  const [dirty, setDirty] = useState(false);
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [deckMenuOpen, setDeckMenuOpen] = useState(false);
  const [sidebarCollapsed, setSidebarCollapsed] = useState(false);
  const saveTimer = useRef<number | null>(null);
  const currentPage = native.pages[native.index] ?? fallback.pages[0];

  useEffect(() => {
    let mounted = true;
    const unlisten = listen<NativeState>("native-state", (event) => {
      if (mounted) {
        setNative(event.payload);
        if (event.payload.lastError) {
          void message(event.payload.lastError, { title: "PowerPoint import failed", kind: "error" });
        }
      }
    });
    void invoke<NativeState | null>("native_state").then((state) => {
      if (mounted && state) setNative(state);
    });
    void command({ command: "state" });
    return () => {
      mounted = false;
      void unlisten.then((dispose) => dispose());
      if (saveTimer.current) window.clearTimeout(saveTimer.current);
    };
  }, []);

  useEffect(() => {
    const close = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        setSettingsOpen(false);
        setDeckMenuOpen(false);
      }
    };
    window.addEventListener("keydown", close);
    return () => window.removeEventListener("keydown", close);
  }, []);

  const filteredPages = useMemo(() => native.pages.map((page, index) => ({ page, index })).filter(({ page }) => {
    const value = `${page.title} ${page.body}`.toLowerCase();
    return value.includes(query.toLowerCase());
  }), [native.pages, query]);

  function updateLocalPage(patch: Partial<Page>) {
    setNative((previous) => ({
      ...previous,
      pages: previous.pages.map((page, index) => index === previous.index ? { ...page, ...patch } : page),
    }));
    setDirty(true);
    if (saveTimer.current) window.clearTimeout(saveTimer.current);
    saveTimer.current = window.setTimeout(() => {
      const nextPage = { ...currentPage, ...patch };
      void command({ command: "setTitle", title: nextPage.title });
      void command({ command: "setBody", body: nextPage.body });
      setDirty(false);
    }, 500);
  }

  async function selectPage(index: number) {
    await command({ command: "select", index });
  }

  async function createBlankDeck() {
    setDeckMenuOpen(false);
    await command({ command: "newDeck", name: "Untitled" });
  }

  async function importPowerPoint() {
    setDeckMenuOpen(false);
    try {
      await command({ command: "choosePptx" });
    } catch (error) {
      await message(String(error), { title: "PowerPoint import failed", kind: "error" });
    }
  }

  async function addPage() {
    await command({ command: "addPage" });
  }

  async function removePage() {
    if (native.pages.length > 1 && await confirm("Delete this page?", { title: "Delete page", kind: "warning" })) {
      await command({ command: "deletePage" });
    }
  }

  function toggleSidebar() {
    setSidebarCollapsed((collapsed) => !collapsed);
    setSettingsOpen(false);
  }

  async function togglePane() {
    await command({ command: "togglePane" });
  }

  function submitSearch(event: FormEvent) {
    event.preventDefault();
    const first = filteredPages[0];
    if (first) void selectPage(first.index);
  }

  return (
    <div className={`jara-shell ${sidebarCollapsed ? "sidebar-collapsed" : ""}`} data-tauri-drag-region>
      <div className="window-drag-strip" data-tauri-drag-region />
      <aside className="sidebar-panel">
        <div className="brand-row">
           <img className="brand-logo" src="/speakeasy-app-icon.png" alt="speakeasy" />
           <div className="wordmark">speakeasy</div>
        </div>
        <form className="search-box" onSubmit={submitSearch}><Icon name="search" size={15} /><input value={query} onChange={(event) => setQuery(event.target.value)} placeholder="Search notes" /></form>
        <div className="sidebar-toolbar"><span>NOTES</span><button className="icon-button" onClick={addPage} title="New page"><Icon name="plus" size={16} /></button></div>
        <div className="page-list">
          {filteredPages.length === 0 ? <div className="empty-list">No notes found.</div> : filteredPages.map(({ page, index }) => (
            <button key={`${index}-${page.title}`} className={`page-item ${index === native.index ? "selected" : ""}`} onClick={() => void selectPage(index)}>
              <span className="page-number">{String(index + 1).padStart(2, "0")}</span><span className="page-name">{page.title || "Untitled page"}</span>
            </button>
          ))}
        </div>
          <div className="sidebar-bottom">
          <button className={`settings-trigger ${settingsOpen ? "active" : ""}`} onClick={() => setSettingsOpen((open) => !open)}><Icon name="settings" size={15} />Settings<Icon name="chevron" size={13} /></button>
        </div>
        {settingsOpen && <div className="settings-popover">
          <div className="settings-popover-header"><strong>Presenter</strong><button onClick={() => setSettingsOpen(false)} aria-label="Close settings"><Icon name="close" size={14} /></button></div>
           <section className="pane-preview-card"><div className="preview-top"><span>{native.panePosition}</span><span>palette</span></div><h3>{currentPage.title || "Untitled page"}</h3><p>{currentPage.body || "Your notes will appear here."}</p></section>
           <div className="settings-palette"><span>Palette</span><div className="palette-grid">{palettes.map((palette) => <button key={palette.id} className={`palette-swatch palette-${palette.id} ${native.panePalette === palette.id ? "selected" : ""}`} aria-label={palette.label} title={palette.label} onClick={() => void command({ command: "setPalette", raw: palettes.indexOf(palette) })} />)}</div></div>
           <button className={`pane-toggle settings-pane-toggle ${native.paneVisible ? "on" : ""}`} onClick={togglePane}><i className={native.paneVisible ? "dot live" : "dot"} />{native.paneVisible ? "Pane live" : "Show pane"}</button>
          <div className="settings-position"><span>Position</span><div className="segmented"><button className={native.panePosition === "Under camera" ? "selected" : ""} onClick={() => void command({ command: "setPosition", raw: 0 })}>Camera</button><button className={native.panePosition === "Bottom" ? "selected" : ""} onClick={() => void command({ command: "setPosition", raw: 1 })}>Bottom</button><button className={native.panePosition === "Custom" ? "selected" : ""} onClick={() => void command({ command: "setPosition", raw: 2 })}>Custom</button></div></div>
        </div>}
      </aside>

      <main className="editor-panel">
          <header className="editor-header">
           <button className="sidebar-collapse editor-sidebar-collapse" onClick={toggleSidebar} aria-label={sidebarCollapsed ? "Expand notes panel" : "Collapse notes panel"}><Icon name="chevron" size={15} /></button>
          <div className="deck-select-wrap"><select value={native.deck} onChange={(event) => void command({ command: "switchDeck", name: event.target.value })}>{native.availableDecks.map((deck) => <option key={deck}>{deck}</option>)}</select><Icon name="chevron" size={14} /></div>
           <div className="editor-header-actions"><div className="new-deck-wrap"><button className="small-button" onClick={() => setDeckMenuOpen((open) => !open)} aria-expanded={deckMenuOpen}><Icon name="plus" size={14} />New deck</button>{deckMenuOpen && <div className="new-deck-menu"><button onClick={() => void createBlankDeck()}><Icon name="plus" size={14} />New deck</button><button onClick={() => void importPowerPoint()}><Icon name="ppt" size={14} />Import from PowerPoint</button></div>}</div></div>
        </header>
        <div className="editor-toolbar"><div className="toolbar-left"><button className="round-button" onClick={() => void command({ command: "previous" })}><Icon name="chevronLeft" size={16} /></button><span className="page-position">Page {native.index + 1} of {native.pages.length}</span><button className="round-button" onClick={() => void command({ command: "next" })}><Icon name="chevronRight" size={16} /></button></div>          <div className="toolbar-right"><button className="toolbar-button" onClick={removePage}><Icon name="trash" size={14} />Delete page</button></div></div>
        <div className="document-wrap"><input className="title-editor" value={currentPage.title} onChange={(event) => updateLocalPage({ title: event.target.value })} placeholder="Page title" /><textarea className="body-editor" value={currentPage.body} onChange={(event) => updateLocalPage({ body: event.target.value })} placeholder="Write the next thing you want to say…" /></div>
      </main>


    </div>
  );
}
