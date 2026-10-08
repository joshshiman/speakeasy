import { CSSProperties, ReactNode, useEffect, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { open } from "@tauri-apps/plugin-dialog";
import {
  NativeState, PanePrefs, ShortcutBinding, backgrounds, builtInPalettes, positions, send, typefaces, weights,
} from "./native";
import { captureAccelerator, displayAccelerator } from "./keys";
import { Icon, Modal, Segmented, Slider, Toggle } from "./ui";

export type SettingsTab = "pane" | "appearance" | "shortcuts" | "notes";

const tabs: { id: SettingsTab; label: string; icon: string }[] = [
  { id: "pane", label: "Pane", icon: "monitor" },
  { id: "appearance", label: "Appearance", icon: "palette" },
  { id: "shortcuts", label: "Shortcuts", icon: "keyboard" },
  { id: "notes", label: "Notes & files", icon: "folder" },
];

export function paletteColor(state: NativeState): string {
  const custom = state.customPalettes.find((palette) => palette.id === state.panePalette);
  if (custom) return custom.color;
  const builtIn = builtInPalettes.find((palette) => palette.id === state.panePalette) ?? builtInPalettes[0];
  const [r, g, b] = builtIn.rgb;
  return `#${[r, g, b].map((v) => v.toString(16).padStart(2, "0")).join("")}`;
}

function hexToRgba(hex: string, alpha: number) {
  const value = parseInt(hex.replace("#", ""), 16);
  if (Number.isNaN(value)) return `rgba(18,20,26,${alpha})`;
  return `rgba(${(value >> 16) & 255},${(value >> 8) & 255},${value & 255},${alpha})`;
}

const fontStacks = [
  "-apple-system, BlinkMacSystemFont, system-ui, sans-serif",
  "ui-rounded, 'SF Pro Rounded', -apple-system, system-ui, sans-serif",
  "ui-monospace, SFMono-Regular, Menlo, monospace",
  "ui-serif, 'New York', Georgia, serif",
];
const fontWeights = [400, 500, 600, 700];

/** An approximation of the pane, drawn over a stand-in desktop. */
export function PanePreview({ state, title, body }: { state: NativeState; title: string; body: string }) {
  const p = state.prefs;
  const scale = 0.72;
  const style: CSSProperties = {
    background: hexToRgba(paletteColor(state), p.tintAlpha),
    opacity: p.opacity,
    borderRadius: p.cornerRadius * scale,
    padding: p.padding * scale,
    fontFamily: fontStacks[p.fontDesign] ?? fontStacks[0],
    fontWeight: fontWeights[p.fontWeight] ?? 500,
    fontSize: p.fontSize * scale,
    lineHeight: 1 + p.lineSpacing + 0.12,
    boxShadow: p.hairline ? "inset 0 0 0 1px rgba(255,255,255,.18)" : "none",
    backdropFilter: p.background === 1 ? "blur(14px)" : p.background === 2 ? "blur(6px) saturate(1.6)" : "none",
    WebkitBackdropFilter: p.background === 1 ? "blur(14px)" : p.background === 2 ? "blur(6px) saturate(1.6)" : "none",
  };
  return (
    <div className="preview-desktop">
      <div className="preview-window"><i /><i /><i /></div>
      <div className="preview-pane" style={style}>
        {title && <div className="preview-title" style={{ fontSize: (p.fontSize + 2) * scale }}>{title}</div>}
        <div className="preview-body">{(body || "Your notes will appear here.")
          .split("\n")
          .map((line) => line.replace(/^\s*[-*]\s+/, "•  ").replace(/(\*\*|__|~~|`)/g, ""))
          .join("\n")}</div>
      </div>
    </div>
  );
}

export function Settings({ state, tab, setTab, onClose, protectEditor, setProtectEditor, previewTitle, previewBody, onImportPowerPoint, onOpenFile }: {
  state: NativeState;
  tab: SettingsTab;
  setTab: (tab: SettingsTab) => void;
  onClose: () => void;
  protectEditor: boolean;
  setProtectEditor: (value: boolean) => void;
  previewTitle: string;
  previewBody: string;
  onImportPowerPoint: () => void;
  onOpenFile: () => void;
}) {
  return (
    <Modal title="Settings" onClose={onClose} width={760} className="settings-modal">
      <div className="settings-layout">
        <nav className="settings-nav">
          {tabs.map((item) => (
            <button key={item.id} className={tab === item.id ? "selected" : ""} onClick={() => setTab(item.id)}>
              <Icon name={item.icon} size={15} />{item.label}
            </button>
          ))}
        </nav>
        <div className="settings-content">
          {tab === "pane" && <PaneTab state={state} />}
          {tab === "appearance" && <AppearanceTab state={state} title={previewTitle} body={previewBody} />}
          {tab === "shortcuts" && <ShortcutsTab state={state} />}
          {tab === "notes" && <NotesTab state={state} protectEditor={protectEditor} setProtectEditor={setProtectEditor}
            onImportPowerPoint={onImportPowerPoint} onOpenFile={onOpenFile} />}
        </div>
      </div>
    </Modal>
  );
}

function Row({ label, detail, children }: { label: string; detail?: string; children: ReactNode }) {
  return (
    <div className="settings-row">
      <div className="settings-row-label"><span>{label}</span>{detail && <small>{detail}</small>}</div>
      <div className="settings-row-control">{children}</div>
    </div>
  );
}

function Section({ title, children, action }: { title: string; children: ReactNode; action?: ReactNode }) {
  return (
    <section className="settings-section">
      <div className="settings-section-title"><h3>{title}</h3>{action}</div>
      {children}
    </section>
  );
}

const setPref = (key: keyof PanePrefs, value: number | boolean) => send({ command: "setPref", key, value });

// MARK: Pane

function PaneTab({ state }: { state: NativeState }) {
  const p = state.prefs;
  const positionNote = state.panePosition === 0
    ? (state.hasNotch
        ? "Hugs the camera housing so you read while looking at the lens."
        : "No camera housing on this display, so it sits just under the menu bar.")
    : state.panePosition === 1
      ? "A strip along the bottom, clear of toolbars and browser tabs."
      : "Wherever you last dragged it.";
  return (
    <>
      <Section title="Visibility">
        <Row label="Show the pane" detail="Invisible to screen sharing and recordings either way.">
          <Toggle label="Show the pane" checked={state.paneVisible} onChange={(on) => send({ command: on ? "showPane" : "hidePane" })} />
        </Row>
      </Section>
      <Section title="Position">
        <Row label="Place the pane" detail={positionNote}>
          <Segmented value={state.panePosition} onChange={(raw) => send({ command: "setPosition", raw })}
            options={positions.map((position) => ({ value: position.raw, label: position.label }))} />
        </Row>
        <Row label="Move or resize by hand" detail="The pane becomes draggable until you click back into this window.">
          <div className="button-row">
            <button className={`button ${state.paneAdjusting ? "primary" : ""}`}
              onClick={() => send({ command: state.paneAdjusting ? "endAdjust" : "adjustPane" })}>
              <Icon name="move" size={14} />{state.paneAdjusting ? "Done" : "Move or resize…"}
            </button>
            <button className="button" onClick={() => send({ command: "resetPosition" })}><Icon name="reset" size={14} />Reset</button>
          </div>
        </Row>
      </Section>
      <Section title="Scrolling long pages">
        <Row label="Scroll step" detail="How far each scroll shortcut moves.">
          <Slider value={p.scrollLines} min={1} max={12} step={1} onChange={(v) => setPref("scrollLines", v)}
            format={(v) => `${v} line${v === 1 ? "" : "s"}`} />
        </Row>
        <Row label="Auto-scroll speed" detail="Stops at the end of the page, on page change, or when you scroll by hand.">
          <Slider value={p.autoScrollSpeed} min={4} max={160} step={1} onChange={(v) => setPref("autoScrollSpeed", v)}
            format={(v) => `${Math.round(v)} pt/s`} />
        </Row>
        <Row label="Shrink to fit first" detail="Long pages get smaller, down to the minimum size, before they scroll.">
          <Toggle label="Shrink to fit first" checked={p.autoFit} onChange={(on) => setPref("autoFit", on)} />
        </Row>
      </Section>
    </>
  );
}

// MARK: Appearance

function AppearanceTab({ state, title, body }: { state: NativeState; title: string; body: string }) {
  const p = state.prefs;
  const [name, setName] = useState("");
  const [color, setColor] = useState("#39404b");
  const isBuiltIn = builtInPalettes.some((palette) => palette.id === state.panePalette);

  return (
    <>
      <PanePreview state={state} title={title} body={body} />
      <Section title="Colour" action={<button className="link-button" onClick={() => send({ command: "resetAppearance" })}>Reset appearance</button>}>
        <div className="palette-row">
          {builtInPalettes.map((palette) => (
            <button key={palette.id} className={`swatch ${state.panePalette === palette.id ? "selected" : ""}`}
              style={{ background: `rgb(${palette.rgb.join(",")})` }} title={palette.label} aria-label={palette.label}
              onClick={() => send({ command: "setPalette", raw: palette.raw })} />
          ))}
          {state.customPalettes.map((palette) => (
            <span key={palette.id} className="custom-swatch">
              <button className={`swatch ${state.panePalette === palette.id ? "selected" : ""}`} style={{ background: palette.color }}
                title={palette.name} aria-label={palette.name} onClick={() => send({ command: "applyCustomPalette", id: palette.id })} />
              <button className="swatch-delete" aria-label={`Delete ${palette.name}`} title={`Delete ${palette.name}`}
                onClick={() => send({ command: "deleteCustomPalette", id: palette.id })}><Icon name="close" size={9} /></button>
            </span>
          ))}
          <span className="palette-name">{isBuiltIn
            ? builtInPalettes.find((palette) => palette.id === state.panePalette)?.label
            : state.customPalettes.find((palette) => palette.id === state.panePalette)?.name}</span>
        </div>
        <form className="custom-palette-form" onSubmit={(event) => {
          event.preventDefault();
          if (!name.trim()) return;
          void send({ command: "addCustomPalette", name: name.trim(), color });
          setName("");
        }}>
          <input type="color" value={color} onChange={(event) => setColor(event.target.value)} aria-label="Custom colour" />
          <input className="text-field small" value={name} onChange={(event) => setName(event.target.value)} placeholder="Name a custom colour" />
          <button className="button" disabled={!name.trim()} type="submit"><Icon name="plus" size={13} />Add</button>
        </form>
        <Row label="Fill opacity" detail="Lower lets more of your screen show through.">
          <Slider value={p.tintAlpha} min={0} max={1} step={0.01} onChange={(v) => setPref("tintAlpha", v)} format={(v) => `${Math.round(v * 100)}%`} />
        </Row>
        <Row label="Pane opacity" detail="Fades everything, text included.">
          <Slider value={p.opacity} min={0.3} max={1} step={0.01} onChange={(v) => setPref("opacity", v)} format={(v) => `${Math.round(v * 100)}%`} />
        </Row>
        <Row label="Background" detail={backgrounds[p.background]?.detail}>
          <Segmented value={p.background} onChange={(raw) => setPref("background", raw)}
            options={backgrounds.map((background) => ({
              value: background.raw, label: background.label,
              disabled: background.raw === 2 && !p.glassAvailable,
              title: background.raw === 2 && !p.glassAvailable ? "Needs macOS 26" : undefined,
            }))} />
        </Row>
        <Row label="Edge highlight" detail="A hairline around the pane, like system panels.">
          <Toggle label="Edge highlight" checked={p.hairline} onChange={(on) => setPref("hairline", on)} />
        </Row>
      </Section>
      <Section title="Text">
        <Row label="Size">
          <Slider value={p.fontSize} min={10} max={48} step={0.5} onChange={(v) => setPref("fontSize", v)} format={(v) => `${v} pt`} />
        </Row>
        <Row label="Minimum size" detail={p.autoFit ? "The smallest long pages will shrink to before scrolling." : "Shrink to fit is off (Pane tab)."}>
          <Slider value={p.minFontSize} min={8} max={Math.max(8, p.fontSize)} step={0.5} onChange={(v) => setPref("minFontSize", v)} format={(v) => `${v} pt`} />
        </Row>
        <Row label="Typeface">
          <Segmented value={p.fontDesign} onChange={(raw) => setPref("fontDesign", raw)}
            options={typefaces.map((label, raw) => ({ value: raw, label }))} />
        </Row>
        <Row label="Weight">
          <Segmented value={p.fontWeight} onChange={(raw) => setPref("fontWeight", raw)}
            options={weights.map((label, raw) => ({ value: raw, label }))} />
        </Row>
        <Row label="Line spacing">
          <Slider value={p.lineSpacing} min={0} max={1} step={0.02} onChange={(v) => setPref("lineSpacing", v)} format={(v) => `${Math.round(v * 100)}%`} />
        </Row>
        <Row label="Paragraph spacing">
          <Slider value={p.paraSpacing} min={0} max={1.5} step={0.02} onChange={(v) => setPref("paraSpacing", v)} format={(v) => `${Math.round(v * 100)}%`} />
        </Row>
      </Section>
      <Section title="Shape">
        <Row label="Corner radius">
          <Slider value={p.cornerRadius} min={0} max={40} step={1} onChange={(v) => setPref("cornerRadius", v)} format={(v) => `${v} pt`} />
        </Row>
        <Row label="Padding">
          <Slider value={p.padding} min={6} max={48} step={1} onChange={(v) => setPref("padding", v)} format={(v) => `${v} pt`} />
        </Row>
      </Section>
    </>
  );
}

// MARK: Shortcuts

const inAppShortcuts: [string, string][] = [
  ["New page", "⌘N"],
  ["New deck", "⇧⌘N"],
  ["Duplicate page", "⌘D"],
  ["Delete page (outside the text)", "⌘⌫"],
  ["Previous / next page", "⌥⌘↑  ⌥⌘↓"],
  ["Move page up / down", "⌃⌘↑  ⌃⌘↓"],
  ["Jump to page 1–9", "⌘1 … ⌘9"],
  ["Search pages", "⌘F"],
  ["Show or hide the pane", "⇧⌘P"],
  ["Toggle the sidebar", "⌘\\"],
  ["Settings", "⌘,"],
];

function ShortcutsTab({ state }: { state: NativeState }) {
  const [recording, setRecording] = useState<string | null>(null);
  const [problem, setProblem] = useState<{ action: string; message: string } | null>(null);
  const [failed, setFailed] = useState<string[]>([]);

  useEffect(() => {
    void invoke<{ failed: string[] }>("shortcut_status").then((status) => setFailed(status.failed)).catch(() => {});
    const unlisten = listen<{ failed: string[] }>("shortcut-status", (event) => setFailed(event.payload.failed));
    return () => { void unlisten.then((dispose) => dispose()); };
  }, []);

  // Recording: pause the global shortcuts so the current combination reaches
  // us instead of firing, and swallow every key until we have one.
  useEffect(() => {
    if (!recording) return;
    void invoke("suspend_shortcuts", { suspended: true }).catch(() => {});
    const onKey = (event: KeyboardEvent) => {
      event.preventDefault();
      event.stopPropagation();
      const result = captureAccelerator(event);
      if (result.kind === "pending") return;
      if (result.kind === "cancel") { setRecording(null); return; }
      if (result.kind === "invalid") { setProblem({ action: recording, message: result.reason }); return; }
      const clash = state.shortcuts.find((binding) => binding.action !== recording && binding.accelerator === result.accelerator);
      if (clash) {
        setProblem({ action: recording, message: `Already used for “${clash.label}”.` });
        return;
      }
      setProblem(null);
      void send({ command: "setShortcut", action: recording, accelerator: result.accelerator });
      setRecording(null);
    };
    window.addEventListener("keydown", onKey, true);
    return () => {
      window.removeEventListener("keydown", onKey, true);
      void invoke("suspend_shortcuts", { suspended: false }).catch(() => {});
    };
  }, [recording, state.shortcuts]);

  const row = (binding: ShortcutBinding) => {
    const isRecording = recording === binding.action;
    const isDefault = binding.accelerator === binding.defaultAccelerator;
    return (
      <div key={binding.action} className="shortcut-row">
        <div className="settings-row-label">
          <span>{binding.label}</span>
          {problem?.action === binding.action && <small className="warning-text">{problem.message}</small>}
          {failed.includes(binding.action) && !isRecording && (
            <small className="warning-text"><Icon name="warning" size={11} /> macOS or another app already uses this. Pick another.</small>
          )}
        </div>
        <div className="shortcut-controls">
          <button className={`key-field ${isRecording ? "recording" : ""} ${binding.accelerator ? "" : "empty"}`}
            onClick={() => { setProblem(null); setRecording(isRecording ? null : binding.action); }}>
            {isRecording ? "Press keys…  (Esc to cancel)" : binding.accelerator ? displayAccelerator(binding.accelerator) : "Off"}
          </button>
          <button className="icon-button" title="Turn off" aria-label={`Turn off ${binding.label}`} disabled={!binding.accelerator}
            onClick={() => send({ command: "setShortcut", action: binding.action, accelerator: "" })}><Icon name="close" size={12} /></button>
          <button className="icon-button" title="Restore default" aria-label={`Restore default for ${binding.label}`} disabled={isDefault}
            onClick={() => send({ command: "resetShortcut", action: binding.action })}><Icon name="reset" size={13} /></button>
        </div>
      </div>
    );
  };

  return (
    <>
      <Section title="Global shortcuts" action={<button className="link-button" onClick={() => send({ command: "resetShortcuts" })}>Restore all defaults</button>}>
        <p className="settings-note">These work from any app, mid-demo. No Accessibility permission needed.</p>
        {state.shortcuts.length === 0
          ? <p className="settings-note">Rebuild the native helper (npm run build:native) to customise these.</p>
          : state.shortcuts.map(row)}
      </Section>
      <Section title="In this window">
        <div className="shortcut-reference">
          {inAppShortcuts.map(([label, keys]) => <div key={label}><span>{label}</span><kbd>{keys}</kbd></div>)}
        </div>
      </Section>
    </>
  );
}

// MARK: Notes & files

function NotesTab({ state, protectEditor, setProtectEditor, onImportPowerPoint, onOpenFile }: {
  state: NativeState;
  protectEditor: boolean;
  setProtectEditor: (value: boolean) => void;
  onImportPowerPoint: () => void;
  onOpenFile: () => void;
}) {
  const chooseFolder = async () => {
    const folder = await open({ directory: true, multiple: false, defaultPath: state.deckFolder, title: "Choose your notes folder" });
    if (typeof folder === "string") void send({ command: "setDeckFolder", path: folder });
  };
  return (
    <>
      <Section title="Notes folder">
        <p className="settings-note">Every markdown file in this folder shows up as a deck. Pages are separated by <code>---</code>, titles are <code># headings</code>.</p>
        <div className="path-field" title={state.deckFolder}><Icon name="folder" size={14} /><span>{state.deckFolder}</span></div>
        <div className="button-row">
          <button className="button" onClick={() => void chooseFolder()}>Change folder…</button>
          <button className="button" onClick={() => send({ command: "revealFolder" })}><Icon name="reveal" size={14} />Show in Finder</button>
        </div>
      </Section>
      <Section title="Bring notes in">
        <div className="button-row">
          <button className="button" onClick={onImportPowerPoint}><Icon name="ppt" size={14} />Import from PowerPoint…</button>
          <button className="button" onClick={onOpenFile}><Icon name="file" size={14} />Open a markdown file…</button>
        </div>
        <p className="settings-note">You can also drop a .pptx or .md file onto the window.</p>
      </Section>
      <Section title="Privacy">
        <Row label="Hide this window from screen sharing" detail="On by default, so sharing your whole screen never shows the editor either. Turn off to demo speakeasy itself.">
          <Toggle label="Hide this window from screen sharing" checked={protectEditor} onChange={setProtectEditor} />
        </Row>
      </Section>
    </>
  );
}
