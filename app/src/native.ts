// The desktop app is a view of state owned by the Swift helper
// (app/native/main.swift). This file is the typed edge of that bridge.

import { invoke } from "@tauri-apps/api/core";

export type Page = { title: string; body: string };
export type Deck = { name: string; path: string };
export type CustomPalette = { id: string; name: string; color: string };

export type PanePrefs = {
  background: number; // 0 see-through, 1 blur, 2 liquid glass
  glassAvailable: boolean;
  opacity: number;
  tintAlpha: number;
  fontSize: number;
  minFontSize: number;
  autoFit: boolean;
  fontDesign: number; // 0 system, 1 rounded, 2 mono, 3 serif
  fontWeight: number; // 0 regular .. 3 bold
  cornerRadius: number;
  padding: number;
  lineSpacing: number;
  paraSpacing: number;
  hairline: boolean;
  scrollLines: number;
  autoScrollSpeed: number;
};

export type ShortcutBinding = {
  action: string;
  label: string;
  accelerator: string;
  defaultAccelerator: string;
};

export type NativeState = {
  deck: string;
  path: string;
  deckFolder: string;
  decks: Deck[];
  pages: Page[];
  index: number;
  paneVisible: boolean;
  panePosition: number; // 0 under camera, 1 bottom, 2 custom
  hasNotch: boolean;
  paneAdjusting: boolean;
  canScroll: boolean;
  autoScrolling: boolean;
  panePalette: string;
  customPalettes: CustomPalette[];
  prefs: PanePrefs;
  shortcuts: ShortcutBinding[];
  editSeq: number;
};

export const fallbackState: NativeState = {
  deck: "Notes",
  path: "",
  deckFolder: "~/Documents/SpeakEasy Notes",
  decks: [],
  pages: [{ title: "Welcome to speakeasy", body: "Start writing here.\n\nYour notes stay private, even while you present." }],
  index: 0,
  paneVisible: false,
  panePosition: 1,
  hasNotch: false,
  paneAdjusting: false,
  canScroll: false,
  autoScrolling: false,
  panePalette: "graphite",
  customPalettes: [],
  prefs: {
    background: 0,
    glassAvailable: false,
    opacity: 0.94,
    tintAlpha: 0.78,
    fontSize: 17,
    minFontSize: 11,
    autoFit: true,
    fontDesign: 0,
    fontWeight: 1,
    cornerRadius: 22,
    padding: 20,
    lineSpacing: 0.16,
    paraSpacing: 0.26,
    hairline: true,
    scrollLines: 3,
    autoScrollSpeed: 22,
  },
  shortcuts: [],
  editSeq: 0,
};

/** Fill in anything an older helper build did not send. */
export function normalizeState(raw: Partial<NativeState> & Record<string, unknown>): NativeState {
  const legacyDecks = Array.isArray(raw.availableDecks)
    ? (raw.availableDecks as string[]).map((name) => ({ name, path: name }))
    : [];
  return {
    ...fallbackState,
    ...raw,
    decks: raw.decks ?? legacyDecks,
    prefs: { ...fallbackState.prefs, ...(raw.prefs ?? {}) },
    shortcuts: raw.shortcuts ?? [],
    customPalettes: raw.customPalettes ?? [],
    panePosition: typeof raw.panePosition === "number" ? raw.panePosition : fallbackState.panePosition,
    editSeq: raw.editSeq ?? 0,
  } as NativeState;
}

export function send(value: Record<string, unknown>) {
  return invoke("native_command", { command: value }).catch((error) => {
    console.error("native_command failed", value, error);
  });
}

export const builtInPalettes = [
  { raw: 0, id: "graphite", label: "Graphite", rgb: [18, 20, 26] },
  { raw: 1, id: "ocean", label: "Ocean", rgb: [10, 46, 61] },
  { raw: 2, id: "plum", label: "Plum", rgb: [46, 20, 41] },
  { raw: 3, id: "forest", label: "Forest", rgb: [13, 41, 28] },
] as const;

export const positions = [
  { raw: 0, label: "Under camera" },
  { raw: 1, label: "Bottom" },
  { raw: 2, label: "Custom" },
];

export const backgrounds = [
  { raw: 0, label: "See-through", detail: "Translucent panel. Nothing behind it is blurred." },
  { raw: 1, label: "Blur", detail: "Frosted. Softens whatever is behind the pane." },
  { raw: 2, label: "Liquid Glass", detail: "Refracts the desktop. Needs macOS 26." },
];

export const typefaces = ["System", "Rounded", "Monospaced", "Serif"];
export const weights = ["Regular", "Medium", "Semibold", "Bold"];
