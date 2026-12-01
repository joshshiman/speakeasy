import {
    ReactNode,
    useEffect,
    useLayoutEffect,
    useRef,
    useState,
} from "react";

// MARK: Icons

const iconPaths: Record<string, string> = {
    search: "m20 20-4.5-4.5M10.5 17a6.5 6.5 0 1 1 0-13 6.5 6.5 0 0 1 0 13Z",
    plus: "M12 5v14M5 12h14",
    trash: "M5 7h14M10 11v5M14 11v5M7 7l1 12h8l1-12M9 7l1-3h4l1 3",
    chevronDown: "m6 9 6 6 6-6",
    chevronUp: "m6 15 6-6 6 6",
    chevronLeft: "m15 18-6-6 6-6",
    chevronRight: "m9 18 6-6-6-6",
    eye: "M3 12s3-5 9-5 9 5 9 5-3 5-9 5-9-5-9-5Zm9 2.5a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5Z",
    eyeOff: "m4 4 16 16M10.6 6.2A9.8 9.8 0 0 1 12 6c6 0 9 6 9 6a15 15 0 0 1-3.1 3.3M6.2 6.8C4 8.3 3 12 3 12s3 6 9 6c1 0 1.9-.2 2.7-.5",
    play: "m9 6 9 6-9 6z",
    pause: "M9 6v12M15 6v12",
    settings: "M12 8.5a3.5 3.5 0 1 0 0 7 3.5 3.5 0 0 0 0-7Zm8 3.5-2-.7a6.8 6.8 0 0 0-.6-1.4l.9-1.9-1.5-1.5-1.9.9a6.8 6.8 0 0 0-1.4-.6L12.8 4h-2l-.7 2a6.8 6.8 0 0 0-1.4.6l-1.9-.9-1.5 1.5.9 1.9a6.8 6.8 0 0 0-.6 1.4l-2 .7v2l2 .7c.2.5.3 1 .6 1.4l-.9 1.9 1.5 1.5 1.9-.9c.4.3.9.5 1.4.6l.7 2h2l.7-2c.5-.2 1-.3 1.4-.6l1.9.9 1.5-1.5-.9-1.9c.3-.4.5-.9.6-1.4l2-.7z",
    check: "m5 12 4 4L19 6",
    folder: "M3.5 6.5h6l1.7 2H20.5v9.8H3.5zM3.5 6.5V5h5l1.5 1.5",
    close: "m6 6 12 12M18 6 6 18",
    ppt: "M4 4h16v12H4zM8 20h8M12 16v4M8 8h4a2 2 0 0 1 0 4H8zm0 0v4",
    pencil: "M4 20h4L19 9l-4-4L4 16v4ZM13.5 6.5l4 4",
    copy: "M8 8h11v11H8zM5 16V5h11",
    file: "M6 3h8l4 4v14H6zM14 3v4h4",
    notes: "M6 3h12v18H6zM9 8h6M9 12h6M9 16h4",
    scratch: "M12 3v4M12 17v4M3 12h4M17 12h4M5.6 5.6l2.8 2.8M15.6 15.6l2.8 2.8M18.4 5.6l-2.8 2.8M8.4 15.6l-2.8 2.8",
    arrowUp: "M12 19V5M6 11l6-6 6 6",
    arrowDown: "M12 5v14M6 13l6 6 6-6",
    arrowLeft: "M19 12H5M11 6l-6 6 6 6",
    arrowRight: "M5 12h14M13 6l6 6-6 6",
    warning: "M12 4 3 20h18L12 4ZM12 10v4M12 17h.01",
    info: "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18ZM12 11v5M12 8h.01",
    text: "M5 6V4h14v2M12 4v16M9 20h6",
    menu: "M5 7h14M5 12h14M5 17h14",
    edit: "M4 20h4L19 9l-4-4L4 16v4ZM13.5 6.5l4 4",
    expand: "M9 4H4v5M15 20h5v-5M4 9l6-6M20 15l-6 6",
    list: "M8 6h12M8 12h12M8 18h12M4 6h.01M4 12h.01M4 18h.01",
};

export function Icon({ name, size = 16 }: { name: string; size?: number }) {
    return (
        <svg
            className="icon"
            width={size}
            height={size}
            viewBox="0 0 24 24"
            fill="none"
            stroke="currentColor"
            strokeWidth="1.7"
            strokeLinecap="round"
            strokeLinejoin="round"
            aria-hidden="true"
            focusable="false"
        >
            <path d={iconPaths[name] ?? iconPaths.file} />
        </svg>
    );
}

// MARK: Modal

const FOCUSABLE =
    'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])';

export function Modal({
    title,
    describedBy,
    onClose,
    children,
    width = 460,
    footer,
    className = "",
}: {
    title: string;
    describedBy?: string;
    onClose: () => void;
    children: ReactNode;
    width?: number;
    footer?: ReactNode;
    className?: string;
}) {
    const panel = useRef<HTMLDivElement>(null);
    const closeRef = useRef(onClose);
    closeRef.current = onClose;

    useEffect(() => {
        const previous = document.activeElement as HTMLElement | null;
        const node = panel.current;
        const focusables = () =>
            node
                ? Array.from(node.querySelectorAll<HTMLElement>(FOCUSABLE)).filter(
                      (element) => element.offsetParent !== null,
                  )
                : [];

        const initial =
            node?.querySelector<HTMLElement>("[data-autofocus]") ?? focusables()[0];
        initial?.focus();

        const onKeyDown = (event: KeyboardEvent) => {
            if (event.key === "Escape") {
                event.preventDefault();
                event.stopPropagation();
                closeRef.current();
                return;
            }
            if (event.key !== "Tab") return;
            const items = focusables();
            if (!items.length) {
                event.preventDefault();
                return;
            }
            const first = items[0];
            const last = items[items.length - 1];
            const active = document.activeElement;
            if (event.shiftKey && (active === first || !node?.contains(active))) {
                event.preventDefault();
                last.focus();
            } else if (!event.shiftKey && active === last) {
                event.preventDefault();
                first.focus();
            }
        };

        document.addEventListener("keydown", onKeyDown, true);
        return () => {
            document.removeEventListener("keydown", onKeyDown, true);
            previous?.focus?.();
        };
    }, []);

    return (
        <div
            className="modal-backdrop"
            onMouseDown={(event) => {
                if (event.target === event.currentTarget) onClose();
            }}
        >
            <div
                ref={panel}
                className={`modal ${className}`.trim()}
                style={{ width }}
                role="dialog"
                aria-modal="true"
                aria-label={title}
                aria-describedby={describedBy}
            >
                <header className="modal-header">
                    <h2>{title}</h2>
                    <button
                        type="button"
                        className="icon-button"
                        onClick={onClose}
                        aria-label="Close"
                        title="Close (Esc)"
                    >
                        <Icon name="close" size={14} />
                    </button>
                </header>
                <div className="modal-body">{children}</div>
                {footer ? <footer className="modal-footer">{footer}</footer> : null}
            </div>
        </div>
    );
}

export function PromptDialog({
    title,
    message,
    initial,
    confirmLabel,
    onSubmit,
    onClose,
}: {
    title: string;
    message?: string;
    initial: string;
    confirmLabel: string;
    onSubmit: (value: string) => void;
    onClose: () => void;
}) {
    const [value, setValue] = useState(initial);
    const input = useRef<HTMLInputElement>(null);
    useEffect(() => {
        input.current?.select();
    }, []);
    const trimmed = value.trim();
    const submit = () => {
        if (trimmed) {
            onSubmit(trimmed);
            onClose();
        }
    };
    const messageID = "prompt-message";
    return (
        <Modal
            title={title}
            onClose={onClose}
            width={400}
            describedBy={message ? messageID : undefined}
            footer={
                <>
                    <button type="button" className="button" onClick={onClose}>
                        Cancel
                    </button>
                    <button
                        type="button"
                        className="button primary"
                        disabled={!trimmed}
                        onClick={submit}
                    >
                        {confirmLabel}
                    </button>
                </>
            }
        >
            {message ? (
                <p className="modal-message" id={messageID}>
                    {message}
                </p>
            ) : null}
            <input
                ref={input}
                data-autofocus
                className="text-field"
                value={value}
                aria-label={title}
                onChange={(event) => setValue(event.target.value)}
                onKeyDown={(event) => {
                    if (event.key === "Enter") {
                        event.preventDefault();
                        submit();
                    }
                }}
            />
        </Modal>
    );
}

export function ConfirmDialog({
    title,
    message,
    confirmLabel,
    destructive,
    onConfirm,
    onClose,
}: {
    title: string;
    message: string;
    confirmLabel: string;
    destructive?: boolean;
    onConfirm: () => void;
    onClose: () => void;
}) {
    return (
        <Modal
            title={title}
            onClose={onClose}
            width={400}
            footer={
                <>
                    <button type="button" className="button" onClick={onClose}>
                        Cancel
                    </button>
                    <button
                        type="button"
                        data-autofocus
                        className={`button ${destructive ? "danger" : "primary"}`}
                        onClick={() => {
                            onConfirm();
                            onClose();
                        }}
                    >
                        {confirmLabel}
                    </button>
                </>
            }
        >
            <p className="modal-message">{message}</p>
        </Modal>
    );
}

// MARK: Menu

export type MenuEntry =
    | { separator: true }
    | {
          label: string;
          icon?: string;
          hint?: string;
          onSelect: () => void;
          disabled?: boolean;
          danger?: boolean;
          checked?: boolean;
      };

/** A floating menu anchored at a point, clamped to the window. Arrow keys move. */
export function Menu({
    x,
    y,
    items,
    onClose,
    minWidth = 220,
}: {
    x: number;
    y: number;
    items: MenuEntry[];
    onClose: () => void;
    minWidth?: number;
}) {
    const ref = useRef<HTMLDivElement>(null);
    const [position, setPosition] = useState({ x, y });
    const closeRef = useRef(onClose);
    closeRef.current = onClose;

    const actionable = items
        .map((item, index) => ({ item, index }))
        .filter(
            (entry): entry is { item: Exclude<MenuEntry, { separator: true }>; index: number } =>
                !("separator" in entry.item) && !entry.item.disabled,
        );

    useLayoutEffect(() => {
        const element = ref.current;
        if (!element) return;
        const rect = element.getBoundingClientRect();
        setPosition({
            x: Math.max(8, Math.min(x, window.innerWidth - rect.width - 8)),
            y: Math.max(8, Math.min(y, window.innerHeight - rect.height - 8)),
        });
    }, [x, y]);

    useEffect(() => {
        const previous = document.activeElement as HTMLElement | null;
        const buttons = () =>
            ref.current
                ? Array.from(
                      ref.current.querySelectorAll<HTMLButtonElement>(
                          'button[role="menuitem"]:not([disabled])',
                      ),
                  )
                : [];
        const first = buttons()[0];
        first?.focus();

        const onPointerDown = (event: MouseEvent) => {
            if (!ref.current?.contains(event.target as Node)) closeRef.current();
        };
        const onKeyDown = (event: KeyboardEvent) => {
            if (event.key === "Escape") {
                event.preventDefault();
                event.stopPropagation();
                closeRef.current();
                return;
            }
            if (event.key === "Tab") {
                event.preventDefault();
                closeRef.current();
                return;
            }
            const all = buttons();
            if (!all.length) return;
            const index = all.indexOf(document.activeElement as HTMLButtonElement);
            if (event.key === "ArrowDown" || event.key === "ArrowUp") {
                event.preventDefault();
                const delta = event.key === "ArrowDown" ? 1 : -1;
                const next = (index + delta + all.length) % all.length;
                all[next].focus();
            } else if (event.key === "Home") {
                event.preventDefault();
                all[0].focus();
            } else if (event.key === "End") {
                event.preventDefault();
                all[all.length - 1].focus();
            }
        };
        window.addEventListener("mousedown", onPointerDown, true);
        window.addEventListener("keydown", onKeyDown, true);
        window.addEventListener("blur", onClose);
        window.addEventListener("resize", onClose);
        return () => {
            window.removeEventListener("mousedown", onPointerDown, true);
            window.removeEventListener("keydown", onKeyDown, true);
            window.removeEventListener("blur", onClose);
            window.removeEventListener("resize", onClose);
            previous?.focus?.();
        };
    }, [onClose]);

    return (
        <div
            ref={ref}
            className="menu"
            style={{ left: position.x, top: position.y, minWidth }}
            role="menu"
            aria-label="Deck menu"
        >
            {items.map((item, index) =>
                "separator" in item ? (
                    <div key={`separator-${index}`} className="menu-separator" role="separator" />
                ) : (
                    <button
                        key={item.label}
                        type="button"
                        role="menuitem"
                        className={`menu-item ${item.danger ? "danger" : ""}`.trim()}
                        disabled={item.disabled}
                        onClick={() => {
                            closeRef.current();
                            item.onSelect();
                        }}
                    >
                        <span className="menu-check">
                            {item.checked ? (
                                <Icon name="check" size={13} />
                            ) : item.icon ? (
                                <Icon name={item.icon} size={14} />
                            ) : null}
                        </span>
                        <span className="menu-label">{item.label}</span>
                        {item.hint ? <span className="menu-hint">{item.hint}</span> : null}
                    </button>
                ),
            )}
            <span className="visually-hidden" aria-live="polite">
                {actionable.length} actions
            </span>
        </div>
    );
}

// MARK: Toasts

export type Toast = {
    id: number;
    kind: "info" | "error";
    message: string;
    title?: string;
    action?: { label: string; run: () => void };
};

export function Toasts({
    toasts,
    dismiss,
}: {
    toasts: Toast[];
    dismiss: (id: number) => void;
}) {
    return (
        <div className="toasts" aria-live="polite" aria-atomic="false">
            {toasts.map((toast) => (
                <div
                    key={toast.id}
                    className={`toast ${toast.kind}`}
                    role={toast.kind === "error" ? "alert" : "status"}
                >
                    <Icon name={toast.kind === "error" ? "warning" : "info"} size={15} />
                    <div className="toast-text">
                        {toast.title ? <strong>{toast.title}</strong> : null}
                        <span>{toast.message}</span>
                    </div>
                    {toast.action ? (
                        <button
                            type="button"
                            className="toast-action"
                            onClick={() => {
                                toast.action?.run();
                                dismiss(toast.id);
                            }}
                        >
                            {toast.action.label}
                        </button>
                    ) : null}
                    <button
                        type="button"
                        className="toast-close"
                        onClick={() => dismiss(toast.id)}
                        aria-label="Dismiss notification"
                    >
                        <Icon name="close" size={12} />
                    </button>
                </div>
            ))}
        </div>
    );
}

// MARK: Controls

export function Toggle({
    checked,
    onChange,
    label,
}: {
    checked: boolean;
    onChange: (value: boolean) => void;
    label: string;
}) {
    return (
        <button
            type="button"
            role="switch"
            aria-checked={checked}
            aria-label={label}
            className={`switch ${checked ? "on" : ""}`.trim()}
            onClick={() => onChange(!checked)}
        >
            <i />
        </button>
    );
}

export function Segmented<T extends string | number>({
    value,
    options,
    onChange,
    label,
    disabled,
}: {
    value: T;
    options: { value: T; label: string; disabled?: boolean; title?: string }[];
    onChange: (value: T) => void;
    label: string;
    disabled?: boolean;
}) {
    const ref = useRef<HTMLDivElement>(null);
    return (
        <div
            ref={ref}
            className={`segmented ${disabled ? "disabled" : ""}`.trim()}
            role="radiogroup"
            aria-label={label}
            onKeyDown={(event) => {
                if (event.key !== "ArrowLeft" && event.key !== "ArrowRight") return;
                event.preventDefault();
                const enabled = options.filter((option) => !option.disabled);
                if (!enabled.length) return;
                const current = enabled.findIndex((option) => option.value === value);
                const delta = event.key === "ArrowRight" ? 1 : -1;
                const next = enabled[(current + delta + enabled.length) % enabled.length];
                onChange(next.value);
                ref.current
                    ?.querySelector<HTMLButtonElement>(
                        `[data-value="${String(next.value)}"]`,
                    )
                    ?.focus();
            }}
        >
            {options.map((option) => (
                <button
                    key={String(option.value)}
                    type="button"
                    role="radio"
                    data-value={String(option.value)}
                    aria-checked={value === option.value}
                    tabIndex={value === option.value ? 0 : -1}
                    className={value === option.value ? "selected" : ""}
                    disabled={disabled || option.disabled}
                    title={option.title}
                    onClick={() => onChange(option.value)}
                >
                    {option.label}
                </button>
            ))}
        </div>
    );
}
