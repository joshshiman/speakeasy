import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
    bridge,
    bridgeErrorMessage,
    nextSnapshot,
    type BridgeEvent,
    type CommandArgs,
    type CommandName,
    type CommandResult,
    type Snapshot,
} from "./bridge";
import { Canvas } from "./Canvas";
import { Chooser } from "./Chooser";
import { DeckEditor, type RevealRequest, type SaveState } from "./DeckEditor";
import { Settings } from "./Settings";
import { cardSummary, cardWords, countWords, speakingTime } from "./text";
import {
    Icon,
    Menu,
    PromptDialog,
    Toasts,
    type MenuEntry,
    type Toast,
} from "./ui";
import { styleKey } from "./preview";

type Mode = "auto" | "chooser" | "canvas";

const SAVE_DELAY = 400;
const ACTIVE_DELAY = 150;

function wantsChooser(): boolean {
    if (typeof window === "undefined") return false;
    try {
        return new URLSearchParams(window.location.search).has("chooser");
    } catch {
        return false;
    }
}

export default function App() {
    const [snapshot, setSnapshot] = useState<Snapshot | null>(null);
    /** The local document. Optimistic while typing; the server's text wins when clean. */
    const [doc, setDoc] = useState("");
    const [saveState, setSaveState] = useState<SaveState>("saved");
    const [mode, setMode] = useState<Mode>(() =>
        wantsChooser() ? "chooser" : "auto",
    );
    const [started, setStarted] = useState(false);
    const [filter, setFilter] = useState("");
    const [rail, setRail] = useState(true);
    const [reveal, setReveal] = useState<RevealRequest | null>(null);
    const [settings, setSettings] = useState(false);
    const [renaming, setRenaming] = useState(false);
    const [deckMenu, setDeckMenu] = useState<{ x: number; y: number } | null>(
        null,
    );
    const [toasts, setToasts] = useState<Toast[]>([]);

    const snapshotRef = useRef<Snapshot | null>(null);
    const docRef = useRef("");
    const dirtyRef = useRef(false);
    const baseRevision = useRef(0);
    const toastID = useRef(0);
    const revealToken = useRef(0);
    const caretTimer = useRef<number | null>(null);
    const caretPending = useRef<string | null>(null);

    // MARK: Notices

    const dismissToast = useCallback((id: number) => {
        setToasts((all) => all.filter((toast) => toast.id !== id));
    }, []);

    const pushToast = useCallback(
        (toast: Omit<Toast, "id">, timeout?: number) => {
            toastID.current += 1;
            const id = toastID.current;
            setToasts((all) => [...all.slice(-3), { ...toast, id }]);
            const life = timeout ?? (toast.kind === "error" ? 9000 : 5000);
            window.setTimeout(() => dismissToast(id), life);
        },
        [dismissToast],
    );

    const pushToastRef = useRef(pushToast);
    pushToastRef.current = pushToast;

    // MARK: Document saving

    /**
     * One serialised save lane. `setDeckText` replaces the whole document, so
     * requests must not overlap: each one waits for the previous, then keeps
     * going while the local document is ahead of the last acknowledged save.
     */
    const save = useMemo(() => {
        let chain: Promise<void> = Promise.resolve();
        let timer: number | null = null;

        const send = async (): Promise<boolean> => {
            if (!dirtyRef.current) return true;
            const text = docRef.current;
            setSaveState("saving");
            try {
                const result = await bridge.request("setDeckText", { text });
                if (result.revision !== null) {
                    baseRevision.current = Math.max(
                        baseRevision.current,
                        result.revision,
                    );
                }
                if (docRef.current === text) {
                    dirtyRef.current = false;
                    setSaveState("saved");
                }
                return true;
            } catch (error) {
                setSaveState("dirty");
                pushToastRef.current({
                    kind: "error",
                    title: "The deck did not save",
                    message: bridgeErrorMessage(error),
                });
                return false;
            }
        };

        const push = (): Promise<void> => {
            if (timer !== null) {
                window.clearTimeout(timer);
                timer = null;
            }
            chain = chain.then(async () => {
                while (dirtyRef.current) {
                    if (!(await send())) return;
                }
            });
            return chain;
        };

        const schedule = () => {
            if (timer !== null) window.clearTimeout(timer);
            timer = window.setTimeout(() => {
                timer = null;
                void push();
            }, SAVE_DELAY);
        };

        return { push, schedule };
    }, []);

    const editDoc = useCallback(
        (next: string) => {
            docRef.current = next;
            dirtyRef.current = true;
            setDoc(next);
            setSaveState("dirty");
            save.schedule();
        },
        [save],
    );

    // MARK: Requests

    const request = useCallback(
        async <K extends CommandName,>(
            command: K,
            args: CommandArgs[K],
        ): Promise<CommandResult<K> | undefined> => {
            try {
                return await bridge.request(command, args);
            } catch (error) {
                pushToast({ kind: "error", message: bridgeErrorMessage(error) });
                return undefined;
            }
        },
        [pushToast],
    );

    /** Text edits on the helper are only safe once local typing has landed. */
    const mutate = useCallback(
        async <K extends CommandName,>(
            command: K,
            args: CommandArgs[K],
        ): Promise<CommandResult<K> | undefined> => {
            await save.push();
            return request(command, args);
        },
        [request, save],
    );

    // MARK: Card state

    const setActive = useCallback((id: string) => {
        if (snapshotRef.current?.activeCardID === id) return;
        void bridge.request("setActiveCard", { id }).catch(() => undefined);
    }, []);

    /** Canvas click: the pane follows, and the caret lands in that card. */
    const goTo = useCallback(
        (id: string) => {
            revealToken.current += 1;
            setReveal({ id, token: revealToken.current, focus: true });
            setActive(id);
            void save.push();
        },
        [save, setActive],
    );

    /** Canvas focus and arrow keys move the caret but keep keyboard focus. */
    const alignTo = useCallback(
        (id: string) => {
            revealToken.current += 1;
            setReveal({ id, token: revealToken.current, focus: false });
            setActive(id);
        },
        [setActive],
    );

    /** Caret moves are chatty; only the card that settles becomes active. */
    const caretCard = useCallback(
        (id: string) => {
            caretPending.current = id;
            if (caretTimer.current !== null) {
                window.clearTimeout(caretTimer.current);
            }
            caretTimer.current = window.setTimeout(() => {
                caretTimer.current = null;
                const target = caretPending.current;
                caretPending.current = null;
                if (target) setActive(target);
            }, ACTIVE_DELAY);
        },
        [setActive],
    );

    /**
     * Adopt the helper's document only when it is genuinely ahead of the last
     * revision this client saved, the text differs, and nothing local is in
     * flight. Never mid-keystroke: the caret is the user's.
     */
    const adopt = useCallback((next: Snapshot) => {
        if (next.text === docRef.current) {
            baseRevision.current = Math.max(baseRevision.current, next.revision);
            return;
        }
        if (dirtyRef.current) return;
        if (next.revision <= baseRevision.current) return;
        docRef.current = next.text;
        baseRevision.current = next.revision;
        setDoc(next.text);
        setSaveState("saved");
    }, []);

    // MARK: Connection

    useEffect(() => {
        const off = bridge.onEvent((event: BridgeEvent) => {
            if (event.event === "snapshot") {
                snapshotRef.current = event.snapshot;
                setSnapshot(event.snapshot);
                adopt(event.snapshot);
            } else if (event.event === "notice") {
                pushToast({ kind: "info", message: event.message });
            } else if (event.event === "openEditor") {
                const id = snapshotRef.current?.activeCardID;
                if (id) goTo(id);
            } else if (event.event === "exit") {
                pushToast({
                    kind: "error",
                    title: "The pane stopped",
                    message: event.reason,
                });
            }
        });
        void bridge.start();
        void bridge.request("snapshot", {}).catch((error: unknown) =>
            pushToast({
                kind: "error",
                title: "The pane is not answering",
                message: bridgeErrorMessage(error),
            }),
        );
        return off;
    }, [adopt, goTo, pushToast]);

    // A deck with cards always has an active one.
    useEffect(() => {
        if (!snapshot) return;
        if (!snapshot.deck.cards.length) return;
        if (snapshot.activeCardID) return;
        void bridge
            .request("setActiveCard", { id: snapshot.deck.cards[0].id })
            .catch(() => undefined);
    }, [snapshot]);

    // The chooser owns the screen only until a deck exists or it is dismissed.
    useEffect(() => {
        if (!started && snapshot && snapshot.deck.cards.length > 0) {
            setStarted(true);
        }
    }, [snapshot, started]);

    useEffect(
        () => () => {
            if (caretTimer.current !== null) {
                window.clearTimeout(caretTimer.current);
            }
        },
        [],
    );

    // MARK: Actions

    const togglePane = useCallback(() => {
        const current = snapshotRef.current;
        if (!current || !current.deck.cards.length) return;
        void request("showPane", { visible: !current.pane.visible });
    }, [request]);

    const revealNewCard = useCallback(async () => {
        const next = await nextSnapshot().catch(() => null);
        const id = next?.activeCardID;
        if (id) goTo(id);
    }, [goTo]);

    const insertAfter = useCallback(
        async (id: string) => {
            const cards = snapshotRef.current?.deck.cards ?? [];
            const index = cards.findIndex((card) => card.id === id);
            if (index < 0) return;
            await mutate("insertCard", { index: index + 1, title: "", body: "" });
            await revealNewCard();
        },
        [mutate, revealNewCard],
    );

    const addCard = useCallback(async () => {
        const count = snapshotRef.current?.deck.cards.length ?? 0;
        await mutate("insertCard", { index: count, title: "", body: "" });
        await revealNewCard();
    }, [mutate, revealNewCard]);

    const deleteCard = useCallback(
        (id: string) => {
            void mutate("deleteCard", { id });
        },
        [mutate],
    );

    const moveCard = useCallback(
        (id: string, to: number) => {
            void mutate("moveCard", { id, to });
        },
        [mutate],
    );

    // MARK: Keyboard

    useEffect(() => {
        const onKeyDown = (event: KeyboardEvent) => {
            const mod = event.metaKey || event.ctrlKey;
            if (!mod) return;
            const key = event.key.toLowerCase();

            if (event.shiftKey && key === "p") {
                if (!snapshotRef.current) return;
                event.preventDefault();
                togglePane();
                return;
            }
            if (event.key === ",") {
                event.preventDefault();
                setDeckMenu(null);
                setSettings(true);
                return;
            }
            if (key === "s") {
                event.preventDefault();
                void save.push();
                return;
            }
            if (key === "f") {
                const input = document.querySelector<HTMLInputElement>(
                    'input[aria-label="Filter cards"]',
                );
                if (!input) return;
                event.preventDefault();
                input.focus();
                input.select();
            }
        };
        window.addEventListener("keydown", onKeyDown, true);
        return () => window.removeEventListener("keydown", onKeyDown, true);
    }, [save, togglePane]);

    // MARK: Render

    if (!snapshot) {
        return (
            <div className="boot">
                <div className="boot-brand">
                    <span className="brand-mark" aria-hidden="true" />
                    <span className="wordmark">SpeakEasy</span>
                </div>
                <p role="status">Connecting to the pane…</p>
                {bridge.mode === "mock" ? (
                    <span className="mode-badge">Browser preview</span>
                ) : null}
            </div>
        );
    }

    const showingChooser =
        mode === "chooser" || (mode === "auto" && !started);

    if (showingChooser) {
        return (
            <>
                <Chooser
                    canCancel={snapshot.deck.cards.length > 0}
                    onCancel={() => setMode("canvas")}
                    onComplete={() => {
                        setStarted(true);
                        setMode("canvas");
                        setFilter("");
                    }}
                    onError={(message) => pushToast({ kind: "error", message })}
                />
                <Toasts toasts={toasts} dismiss={dismissToast} />
            </>
        );
    }

    const cards = snapshot.deck.cards;
    const activeIndex = cards.findIndex(
        (card) => card.id === snapshot.activeCardID,
    );
    const activeCard = activeIndex >= 0 ? cards[activeIndex] : null;
    const activeWords = activeCard ? cardWords(activeCard) : 0;
    const totalWords = countWords(doc);
    const renderStyle = styleKey(snapshot.preferences);

    const deckMenuItems: MenuEntry[] = [
        {
            label: "Rename deck…",
            icon: "pencil",
            onSelect: () => setRenaming(true),
        },
        {
            label: rail ? "Hide card outline" : "Show card outline",
            icon: "list",
            checked: rail,
            onSelect: () => setRail((open) => !open),
        },
        { separator: true },
        {
            label: "Start over…",
            icon: "scratch",
            hint: "Chooser",
            onSelect: () => {
                void save.push().then(() => {
                    setFilter("");
                    setMode("chooser");
                });
            },
        },
        {
            label: "Settings…",
            icon: "settings",
            hint: "⌘,",
            onSelect: () => setSettings(true),
        },
    ];

    return (
        <div className="app">
            <header className="topbar" data-tauri-drag-region>
                <div className="brand-row" data-tauri-drag-region>
                    <span className="brand-mark" aria-hidden="true" />
                    <span className="wordmark">SpeakEasy</span>
                    <span className="topbar-divider" aria-hidden="true" />
                    <button
                        type="button"
                        className="deck-button"
                        aria-haspopup="menu"
                        aria-expanded={deckMenu !== null}
                        title="Deck menu (click) or rename (double-click)"
                        onClick={(event) => {
                            const rect =
                                event.currentTarget.getBoundingClientRect();
                            setDeckMenu(
                                deckMenu
                                    ? null
                                    : { x: rect.left, y: rect.bottom + 6 },
                            );
                        }}
                        onDoubleClick={() => {
                            setDeckMenu(null);
                            setRenaming(true);
                        }}
                    >
                        <Icon name="file" size={14} />
                        <span className="deck-name">{snapshot.deck.name}</span>
                        <Icon name="chevronDown" size={13} />
                    </button>
                    <button
                        type="button"
                        className="icon-button"
                        onClick={() => setRenaming(true)}
                        aria-label="Rename deck"
                        title="Rename deck"
                    >
                        <Icon name="pencil" size={14} />
                    </button>
                </div>

                <div className="topbar-spacer" data-tauri-drag-region />

                <div className="topbar-actions">
                    <span className="position-chip">
                        {activeCard
                            ? `Card ${activeIndex + 1} of ${cards.length}`
                            : `${cards.length} cards`}
                    </span>
                    <button
                        type="button"
                        className={`icon-button ${rail ? "on" : ""}`.trim()}
                        aria-pressed={rail}
                        aria-label="Card outline"
                        title="Show or hide the card outline"
                        onClick={() => setRail((open) => !open)}
                    >
                        <Icon name="list" size={15} />
                    </button>
                    <button
                        type="button"
                        className={`pane-pill ${snapshot.pane.visible ? "on" : ""}`.trim()}
                        aria-pressed={snapshot.pane.visible}
                        aria-label={
                            snapshot.pane.visible
                                ? "Hide presenter pane"
                                : "Show presenter pane"
                        }
                        title={`${snapshot.pane.visible ? "Hide" : "Show"} the pane (⇧⌘P)`}
                        onClick={togglePane}
                    >
                        <i className="dot" aria-hidden="true" />
                        {snapshot.pane.visible ? "Pane on" : "Pane off"}
                    </button>
                    <button
                        type="button"
                        className={`button present ${snapshot.pane.visible ? "on" : ""}`.trim()}
                        onClick={togglePane}
                        aria-pressed={snapshot.pane.visible}
                        disabled={cards.length === 0}
                        title="Present the active card (⇧⌘P)"
                    >
                        <Icon
                            name={snapshot.pane.visible ? "pause" : "play"}
                            size={14}
                        />
                        {snapshot.pane.visible ? "Presenting" : "Present"}
                        <kbd>⇧⌘P</kbd>
                    </button>
                    <button
                        type="button"
                        className="icon-button"
                        onClick={() => setSettings(true)}
                        aria-label="Settings"
                        title="Settings (⌘,)"
                    >
                        <Icon name="settings" size={15} />
                    </button>
                </div>
            </header>

            <main className={`workspace ${rail ? "with-rail" : ""}`.trim()}>
                <DeckEditor
                    text={doc}
                    spans={snapshot.spans}
                    cards={cards}
                    activeID={snapshot.activeCardID}
                    reveal={reveal}
                    saveState={saveState}
                    onChangeText={editDoc}
                    onCaretCard={caretCard}
                    onGoToCard={goTo}
                    onFlush={() => void save.push()}
                />

                {rail ? (
                    <Canvas
                        cards={cards}
                        activeID={snapshot.activeCardID}
                        filter={filter}
                        compact
                        onFilterChange={setFilter}
                        renderStyle={renderStyle}
                        onSelect={alignTo}
                        onGoTo={goTo}
                        onMove={moveCard}
                        onInsertAfter={(id) => void insertAfter(id)}
                        onAddCard={() => void addCard()}
                        onDelete={deleteCard}
                    />
                ) : null}
            </main>

            <footer className="statusbar">
                <span className="status-left">
                    {activeCard ? (
                        <>
                            <span className="status-dot" aria-hidden="true" />
                            Card {activeIndex + 1} · {activeWords} word
                            {activeWords === 1 ? "" : "s"} ·{" "}
                            {speakingTime(activeWords)}
                        </>
                    ) : (
                        "No active card"
                    )}
                </span>
                <span className="status-right">
                    {cards.length} card{cards.length === 1 ? "" : "s"} ·{" "}
                    {totalWords} word{totalWords === 1 ? "" : "s"} in the deck
                    {bridge.mode === "mock" ? (
                        <span className="mode-badge" title="Running outside Tauri">
                            Browser preview
                        </span>
                    ) : null}
                </span>
            </footer>

            {deckMenu ? (
                <Menu
                    x={deckMenu.x}
                    y={deckMenu.y}
                    items={deckMenuItems}
                    onClose={() => setDeckMenu(null)}
                />
            ) : null}

            {settings ? (
                <Settings
                    mode={bridge.mode}
                    deckName={snapshot.deck.name}
                    deckPath={snapshot.deckPath}
                    position={snapshot.pane.position}
                    onPlace={(position) => void request("placePane", { position })}
                    onRename={() => {
                        setSettings(false);
                        setRenaming(true);
                    }}
                    onClose={() => setSettings(false)}
                />
            ) : null}

            {renaming ? (
                <PromptDialog
                    title="Rename deck"
                    message="Renames the notes file on disk too."
                    initial={snapshot.deck.name}
                    confirmLabel="Rename"
                    onSubmit={(name) => void mutate("renameDeck", { name })}
                    onClose={() => setRenaming(false)}
                />
            ) : null}

            <Toasts toasts={toasts} dismiss={dismissToast} />
        </div>
    );
}
