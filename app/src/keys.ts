// Accelerators are stored the way Tauri's global-shortcut plugin parses them:
// modifiers first, then one W3C key code, joined by "+".
// e.g. "Control+Alt+ArrowRight". KeyboardEvent.code already uses those names.

const modifierCodes = new Set([
  "ShiftLeft", "ShiftRight", "ControlLeft", "ControlRight", "AltLeft", "AltRight",
  "MetaLeft", "MetaRight", "CapsLock", "Fn", "FnLock",
]);

const supported = /^(Key[A-Z]|Digit[0-9]|F([1-9]|1[0-9]|2[0-4])|Arrow(Up|Down|Left|Right)|Numpad[0-9]|Space|Enter|Tab|Backspace|Delete|Home|End|PageUp|PageDown|Backquote|Minus|Equal|BracketLeft|BracketRight|Backslash|Semicolon|Quote|Comma|Period|Slash)$/;

const keyNames: Record<string, string> = {
  ArrowLeft: "←", ArrowRight: "→", ArrowUp: "↑", ArrowDown: "↓",
  Space: "Space", Enter: "↩", Tab: "⇥", Backspace: "⌫", Delete: "⌦",
  Home: "Home", End: "End", PageUp: "Page Up", PageDown: "Page Down",
  Backquote: "`", Minus: "-", Equal: "=", BracketLeft: "[", BracketRight: "]",
  Backslash: "\\", Semicolon: ";", Quote: "'", Comma: ",", Period: ".", Slash: "/",
};

export type Captured =
  | { kind: "pending" }            // only modifiers so far
  | { kind: "cancel" }             // Escape
  | { kind: "invalid"; reason: string }
  | { kind: "ok"; accelerator: string };

export function captureAccelerator(event: KeyboardEvent): Captured {
  if (event.code === "Escape") return { kind: "cancel" };
  if (modifierCodes.has(event.code)) return { kind: "pending" };
  if (!supported.test(event.code)) return { kind: "invalid", reason: "That key can't be used for a global shortcut." };

  const mods: string[] = [];
  if (event.ctrlKey) mods.push("Control");
  if (event.altKey) mods.push("Alt");
  if (event.shiftKey) mods.push("Shift");
  if (event.metaKey) mods.push("Super");

  const functionKey = /^F\d+$/.test(event.code);
  const onlyShift = mods.length === 1 && mods[0] === "Shift";
  if (!functionKey && (mods.length === 0 || onlyShift)) {
    return { kind: "invalid", reason: "Add ⌃, ⌥ or ⌘. Without one, the shortcut would fire every time you type that key." };
  }
  return { kind: "ok", accelerator: [...mods, event.code].join("+") };
}

export function displayAccelerator(accelerator: string): string {
  if (!accelerator) return "";
  let mods = "";
  let key = "";
  for (const token of accelerator.split("+")) {
    switch (token.toLowerCase()) {
      case "control": case "ctrl": mods += "⌃"; break;
      case "alt": case "option": mods += "⌥"; break;
      case "shift": mods += "⇧"; break;
      case "super": case "command": case "cmd": case "meta": mods += "⌘"; break;
      default:
        if (keyNames[token]) key = keyNames[token];
        else if (/^Key[A-Z]$/.test(token)) key = token.slice(3);
        else if (/^Digit\d$/.test(token)) key = token.slice(5);
        else if (/^Numpad\d$/.test(token)) key = `Num ${token.slice(6)}`;
        else key = token;
    }
  }
  return mods + key;
}

/** Is the event's target somewhere the user is typing? */
export function isTyping(event: KeyboardEvent): boolean {
  const target = event.target as HTMLElement | null;
  if (!target) return false;
  const tag = target.tagName;
  return tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || target.isContentEditable;
}
