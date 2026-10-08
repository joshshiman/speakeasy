import { ReactNode, useEffect, useLayoutEffect, useRef, useState } from "react";

// MARK: Icons

const iconPaths: Record<string, string> = {
  search: "m20 20-4.5-4.5M10.5 17a6.5 6.5 0 1 1 0-13 6.5 6.5 0 0 1 0 13Z",
  plus: "M12 5v14M5 12h14",
  trash: "M5 7h14M10 11v5M14 11v5M7 7l1 12h8l1-12M9 7l1-3h4l1 3",
  chevronDown: "m6 9 6 6 6-6",
  chevronUp: "m6 15 6-6 6 6",
  chevronLeft: "m15 18-6-6 6-6",
  chevronRight: "m9 18 6-6-6-6",
  panelLeft: "M4 5h16v14H4zM9 5v14",
  eye: "M3 12s3-5 9-5 9 5 9 5-3 5-9 5-9-5-9-5Zm9 2.5a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5Z",
  eyeOff: "m4 4 16 16M10.6 6.2A9.8 9.8 0 0 1 12 6c6 0 9 6 9 6a15 15 0 0 1-3.1 3.3M6.2 6.8C4 8.3 3 12 3 12s3 6 9 6c1 0 1.9-.2 2.7-.5",
  play: "m9 6 9 6-9 6z",
  pause: "M9 6v12M15 6v12",
  settings: "M12 8.5a3.5 3.5 0 1 0 0 7 3.5 3.5 0 0 0 0-7Zm8 3.5-2-.7a6.8 6.8 0 0 0-.6-1.4l.9-1.9-1.5-1.5-1.9.9a6.8 6.8 0 0 0-1.4-.6L12.8 4h-2l-.7 2a6.8 6.8 0 0 0-1.4.6l-1.9-.9-1.5 1.5.9 1.9a6.8 6.8 0 0 0-.6 1.4l-2 .7v2l2 .7c.2.5.3 1 .6 1.4l-.9 1.9 1.5 1.5 1.9-.9c.4.3.9.5 1.4.6l.7 2h2l.7-2c.5-.2 1-.3 1.4-.6l1.9.9 1.5-1.5-.9-1.9c.3-.4.5-.9.6-1.4l2-.7z",
  keyboard: "M4 6h16v12H4zM7 10h.1M10 10h.1M13 10h.1M16 10h.1M7 14h10",
  check: "m5 12 4 4L19 6",
  folder: "M3.5 6.5h6l1.7 2H20.5v9.8H3.5zM3.5 6.5V5h5l1.5 1.5",
  close: "m6 6 12 12M18 6 6 18",
  ppt: "M4 4h16v12H4zM8 20h8M12 16v4M8 8h4a2 2 0 0 1 0 4H8zm0 0v4",
  pencil: "M4 20h4L19 9l-4-4L4 16v4ZM13.5 6.5l4 4",
  copy: "M8 8h11v11H8zM5 16V5h11",
  reveal: "M3.5 6.5h6l1.7 2H20.5v9.8H3.5zM12 11v5M9.5 13.5 12 16l2.5-2.5",
  external: "M14 4h6v6M20 4l-9 9M18 14v6H4V6h6",
  file: "M6 3h8l4 4v14H6zM14 3v4h4",
  move: "M12 3v18M3 12h18M12 3l-3 3M12 3l3 3M12 21l-3-3M12 21l3-3M3 12l3-3M3 12l3 3M21 12l-3-3M21 12l-3 3",
  reset: "M4 12a8 8 0 1 0 2.3-5.7M4 4v4h4",
  arrowUp: "M12 19V5M6 11l6-6 6 6",
  arrowDown: "M12 5v14M6 13l6 6 6-6",
  toTop: "M6 5h12M12 19V9M7 13l5-5 5 5",
  toBottom: "M6 19h12M12 5v10M7 11l5 5 5-5",
  warning: "M12 4 3 20h18L12 4ZM12 10v4M12 17h.01",
  info: "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18ZM12 11v5M12 8h.01",
  palette: "M12 3a9 9 0 1 0 0 18c1 0 1.5-.8 1.5-1.5 0-.9-.7-1.2-.7-2 0-.8.7-1.5 1.5-1.5H17a4 4 0 0 0 4-4c0-5-4-9-9-9ZM7.5 11h.01M10 7.5h.01M14.5 7.5h.01",
  monitor: "M3 5h18v11H3zM8 20h8M12 16v4",
  text: "M5 6V4h14v2M12 4v16M9 20h6",
  undo: "M9 14 4 9l5-5M4 9h11a5 5 0 0 1 0 10h-3",
};

export function Icon({ name, size = 16 }: { name: string; size?: number }) {
  return (
    <svg className="icon" width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor"
      strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
      <path d={iconPaths[name] ?? iconPaths.file} />
    </svg>
  );
}

// MARK: Modal

export function Modal({ title, onClose, children, width = 440, footer, className = "" }: {
  title: string;
  onClose: () => void;
  children: ReactNode;
  width?: number;
  footer?: ReactNode;
  className?: string;
}) {
  const panel = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const previous = document.activeElement as HTMLElement | null;
    const first = panel.current?.querySelector<HTMLElement>("[data-autofocus], input, button, select, textarea");
    first?.focus();
    return () => previous?.focus?.();
  }, []);

  return (
    <div className="modal-backdrop" onMouseDown={(event) => { if (event.target === event.currentTarget) onClose(); }}>
      <div ref={panel} className={`modal ${className}`} style={{ width }} role="dialog" aria-modal="true" aria-label={title}
        onKeyDown={(event) => { if (event.key === "Escape") { event.stopPropagation(); onClose(); } }}>
        <header className="modal-header">
          <h2>{title}</h2>
          <button className="icon-button" onClick={onClose} aria-label="Close"><Icon name="close" size={14} /></button>
        </header>
        <div className="modal-body">{children}</div>
        {footer && <footer className="modal-footer">{footer}</footer>}
      </div>
    </div>
  );
}

export function PromptDialog({ title, message, initial, confirmLabel, onSubmit, onClose }: {
  title: string;
  message?: string;
  initial: string;
  confirmLabel: string;
  onSubmit: (value: string) => void;
  onClose: () => void;
}) {
  const [value, setValue] = useState(initial);
  const input = useRef<HTMLInputElement>(null);
  useEffect(() => { input.current?.select(); }, []);
  const trimmed = value.trim();
  const submit = () => { if (trimmed) { onSubmit(trimmed); onClose(); } };
  return (
    <Modal title={title} onClose={onClose} width={400} footer={<>
      <button className="button" onClick={onClose}>Cancel</button>
      <button className="button primary" disabled={!trimmed} onClick={submit}>{confirmLabel}</button>
    </>}>
      {message && <p className="modal-message">{message}</p>}
      <input ref={input} data-autofocus className="text-field" value={value} onChange={(event) => setValue(event.target.value)}
        onKeyDown={(event) => { if (event.key === "Enter") { event.preventDefault(); submit(); } }} />
    </Modal>
  );
}

export function ConfirmDialog({ title, message, confirmLabel, destructive, onConfirm, onClose }: {
  title: string;
  message: string;
  confirmLabel: string;
  destructive?: boolean;
  onConfirm: () => void;
  onClose: () => void;
}) {
  return (
    <Modal title={title} onClose={onClose} width={400} footer={<>
      <button className="button" onClick={onClose}>Cancel</button>
      <button data-autofocus className={`button ${destructive ? "danger" : "primary"}`} onClick={() => { onConfirm(); onClose(); }}>{confirmLabel}</button>
    </>}>
      <p className="modal-message">{message}</p>
    </Modal>
  );
}

// MARK: Menus

export type MenuItem =
  | { separator: true }
  | { label: string; icon?: string; hint?: string; onSelect: () => void; disabled?: boolean; danger?: boolean; checked?: boolean };

/** A floating menu anchored at a point, clamped to the window. */
export function Menu({ x, y, items, onClose, minWidth = 210 }: {
  x: number; y: number; items: MenuItem[]; onClose: () => void; minWidth?: number;
}) {
  const ref = useRef<HTMLDivElement>(null);
  const [pos, setPos] = useState({ x, y });

  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    const rect = el.getBoundingClientRect();
    setPos({
      x: Math.max(8, Math.min(x, window.innerWidth - rect.width - 8)),
      y: Math.max(8, Math.min(y, window.innerHeight - rect.height - 8)),
    });
  }, [x, y]);

  useEffect(() => {
    const close = (event: MouseEvent) => { if (!ref.current?.contains(event.target as Node)) onClose(); };
    const key = (event: KeyboardEvent) => { if (event.key === "Escape") { event.stopPropagation(); onClose(); } };
    const blur = () => onClose();
    window.addEventListener("mousedown", close, true);
    window.addEventListener("keydown", key, true);
    window.addEventListener("blur", blur);
    window.addEventListener("resize", blur);
    return () => {
      window.removeEventListener("mousedown", close, true);
      window.removeEventListener("keydown", key, true);
      window.removeEventListener("blur", blur);
      window.removeEventListener("resize", blur);
    };
  }, [onClose]);

  return (
    <div ref={ref} className="menu" style={{ left: pos.x, top: pos.y, minWidth }} role="menu">
      {items.map((item, i) => "separator" in item
        ? <div key={i} className="menu-separator" />
        : <button key={i} role="menuitem" className={`menu-item ${item.danger ? "danger" : ""}`} disabled={item.disabled}
            onClick={() => { onClose(); item.onSelect(); }}>
            <span className="menu-check">{item.checked ? <Icon name="check" size={13} /> : item.icon ? <Icon name={item.icon} size={14} /> : null}</span>
            <span className="menu-label">{item.label}</span>
            {item.hint && <span className="menu-hint">{item.hint}</span>}
          </button>)}
    </div>
  );
}

// MARK: Toasts

export type Toast = { id: number; kind: "info" | "error"; message: string; title?: string; action?: { label: string; run: () => void } };

export function Toasts({ toasts, dismiss }: { toasts: Toast[]; dismiss: (id: number) => void }) {
  return (
    <div className="toasts" aria-live="polite">
      {toasts.map((toast) => (
        <div key={toast.id} className={`toast ${toast.kind}`}>
          <Icon name={toast.kind === "error" ? "warning" : "info"} size={15} />
          <div className="toast-text">
            {toast.title && <strong>{toast.title}</strong>}
            <span>{toast.message}</span>
          </div>
          {toast.action && <button className="toast-action" onClick={() => { toast.action!.run(); dismiss(toast.id); }}>{toast.action.label}</button>}
          <button className="toast-close" onClick={() => dismiss(toast.id)} aria-label="Dismiss"><Icon name="close" size={12} /></button>
        </div>
      ))}
    </div>
  );
}

// MARK: Form controls

export function Toggle({ checked, onChange, label }: { checked: boolean; onChange: (value: boolean) => void; label: string }) {
  return (
    <button type="button" role="switch" aria-checked={checked} aria-label={label}
      className={`switch ${checked ? "on" : ""}`} onClick={() => onChange(!checked)}><i /></button>
  );
}

export function Segmented<T extends string | number>({ value, options, onChange, disabled }: {
  value: T;
  options: { value: T; label: string; disabled?: boolean; title?: string }[];
  onChange: (value: T) => void;
  disabled?: boolean;
}) {
  return (
    <div className={`segmented ${disabled ? "disabled" : ""}`} role="radiogroup">
      {options.map((option) => (
        <button key={String(option.value)} type="button" role="radio" aria-checked={value === option.value}
          className={value === option.value ? "selected" : ""} disabled={disabled || option.disabled} title={option.title}
          onClick={() => onChange(option.value)}>{option.label}</button>
      ))}
    </div>
  );
}

/**
 * A range input that stays smooth while dragging: it shows its own value
 * immediately and sends at most one update every ~60ms, then follows the
 * native value again once you let go.
 */
export function Slider({ value, min, max, step, onChange, format }: {
  value: number; min: number; max: number; step: number;
  onChange: (value: number) => void;
  format: (value: number) => string;
}) {
  const [local, setLocal] = useState(value);
  const dragging = useRef(false);
  const last = useRef(0);
  const trailing = useRef<number | null>(null);

  useEffect(() => { if (!dragging.current) setLocal(value); }, [value]);
  useEffect(() => () => { if (trailing.current) window.clearTimeout(trailing.current); }, []);

  const push = (next: number) => {
    setLocal(next);
    const now = Date.now();
    if (trailing.current) window.clearTimeout(trailing.current);
    if (now - last.current > 60) {
      last.current = now;
      onChange(next);
    } else {
      trailing.current = window.setTimeout(() => { last.current = Date.now(); onChange(next); }, 70);
    }
  };

  return (
    <div className="slider">
      <input type="range" min={min} max={max} step={step} value={local}
        onPointerDown={() => { dragging.current = true; }}
        onPointerUp={() => { dragging.current = false; }}
        onBlur={() => { dragging.current = false; }}
        onChange={(event) => push(Number(event.target.value))} />
      <output>{format(local)}</output>
    </div>
  );
}
