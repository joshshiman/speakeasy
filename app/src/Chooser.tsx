import {
    useEffect,
    useMemo,
    useRef,
    useState,
    type ChangeEvent,
    type KeyboardEvent,
} from "react";
import {
    bridge,
    bridgeErrorMessage,
    nextSnapshot,
    type Snapshot,
} from "./bridge";
import { SPLIT_RULES, cardSummary, splitNotes, type SplitRule } from "./text";
import { Icon } from "./ui";

type Door = "deck" | "notes" | "scratch";

const DOORS: {
    id: Door;
    title: string;
    subtitle: string;
    hint: string;
    icon: string;
}[] = [
    {
        id: "deck",
        title: "PowerPoint deck",
        subtitle: "",
        hint: "One card per slide of speaker notes",
        icon: "ppt",
    },
    {
        id: "notes",
        title: "Paste notes",
        subtitle: "",
        hint: "Split into cards as you go",
        icon: "notes",
    },
    {
        id: "scratch",
        title: "Blank card",
        subtitle: "",
        hint: "Start with nothing",
        icon: "scratch",
    },
];

type ChooserProps = {
    canCancel: boolean;
    onCancel: () => void;
    onComplete: () => void;
    onError: (message: string) => void;
};

export function Chooser({ canCancel, onCancel, onComplete, onError }: ChooserProps) {
    const [door, setDoor] = useState<Door | null>(null);
    const [notes, setNotes] = useState("");
    const [rule, setRule] = useState<SplitRule>("separator");
    const [deckName, setDeckName] = useState("");
    const [busy, setBusy] = useState(false);
    const detail = useRef<HTMLDivElement>(null);
    const fileInput = useRef<HTMLInputElement>(null);
    const doors = useRef<HTMLDivElement>(null);

    const counts = useMemo(() => {
        const next: Record<SplitRule, number> = {
            separator: 0,
            heading: 0,
            paragraph: 0,
            single: 0,
        };
        for (const option of SPLIT_RULES) {
            next[option.value] = splitNotes(notes, option.value).length;
        }
        return next;
    }, [notes]);

    const cards = useMemo(() => splitNotes(notes, rule), [notes, rule]);

    useEffect(() => {
        if (!door) return;
        const node = detail.current?.querySelector<HTMLElement>("[data-autofocus]");
        node?.focus();
    }, [door]);

    const fail = (error: unknown) => {
        setBusy(false);
        onError(bridgeErrorMessage(error));
    };

    const pickDeck = async () => {
        if (bridge.mode !== "tauri") {
            fileInput.current?.click();
            return;
        }
        try {
            const { open } = await import("@tauri-apps/plugin-dialog");
            const selected = await open({
                multiple: false,
                directory: false,
                filters: [{ name: "PowerPoint", extensions: ["pptx"] }],
            });
            if (typeof selected !== "string") return;
            await importDeck(selected);
        } catch (error) {
            fail(error);
        }
    };

    const importDeck = async (path: string) => {
        setBusy(true);
        try {
            await bridge.request("importPowerPoint", { path });
            setBusy(false);
            onComplete();
        } catch (error) {
            fail(error);
        }
    };

    const onFileChosen = (event: ChangeEvent<HTMLInputElement>) => {
        const file = event.target.files?.[0];
        event.target.value = "";
        if (file) void importDeck(file.name);
    };

    const finishWithCards = async (snapshot: Snapshot) => {
        const first = snapshot.deck.cards[0];
        if (first && snapshot.activeCardID !== first.id) {
            await bridge.request("setActiveCard", { id: first.id });
        }
        setBusy(false);
        onComplete();
    };

    const buildFromNotes = async () => {
        if (!cards.length) return;
        setBusy(true);
        try {
            const name =
                deckName.trim() ||
                cards.find((card) => card.title.trim())?.title.trim() ||
                "From my notes";
            await bridge.request("newDeck", { name });
            for (let index = 0; index < cards.length; index += 1) {
                const card = cards[index];
                await bridge.request("insertCard", {
                    index,
                    title: card.title,
                    body: card.body,
                });
            }
            const snapshot = await nextSnapshot();
            await finishWithCards(snapshot);
        } catch (error) {
            fail(error);
        }
    };

    const buildFromScratch = async () => {
        setBusy(true);
        try {
            const name = deckName.trim() || "Untitled deck";
            await bridge.request("newDeck", { name });
            await bridge.request("insertCard", { index: 0, title: "", body: "" });
            setBusy(false);
            onComplete();
        } catch (error) {
            fail(error);
        }
    };

    const onDoorKeys = (event: KeyboardEvent<HTMLDivElement>) => {
        if (event.key !== "ArrowRight" && event.key !== "ArrowLeft") return;
        const buttons = Array.from(
            doors.current?.querySelectorAll<HTMLButtonElement>("button.door") ?? [],
        );
        if (!buttons.length) return;
        event.preventDefault();
        const index = buttons.indexOf(document.activeElement as HTMLButtonElement);
        const delta = event.key === "ArrowRight" ? 1 : -1;
        const next = buttons[(index + delta + buttons.length) % buttons.length];
        next?.focus();
    };

    return (
        <div className="chooser">
            <header className="chooser-bar">
                <div className="chooser-brand">
                    <span className="brand-mark" aria-hidden="true" />
                    <span className="wordmark">SpeakEasy</span>
                </div>
                {canCancel ? (
                    <button type="button" className="link-button" onClick={onCancel}>
                        Back to deck
                    </button>
                ) : null}
            </header>

            <main className="chooser-main">
                <div
                    ref={doors}
                    className="doors"
                    role="group"
                    aria-label="How to start"
                    onKeyDown={onDoorKeys}
                >
                    {DOORS.map((entry) => (
                        <button
                            key={entry.id}
                            type="button"
                            className={`door ${door === entry.id ? "selected" : ""}`.trim()}
                            aria-pressed={door === entry.id}
                            onClick={() => setDoor(entry.id)}
                        >
                            <span className="door-icon" aria-hidden="true">
                                <Icon name={entry.icon} size={17} />
                            </span>
                            <span>
                                <span className="door-title">{entry.title}</span>
                                <span className="door-hint">{entry.hint}</span>
                            </span>
                        </button>
                    ))}
                </div>

                <div ref={detail} className="chooser-detail" aria-live="polite">
                    {door === "deck" ? (
                        <section className="detail-panel" aria-label="Import a deck">
                            <input
                                ref={fileInput}
                                type="file"
                                accept=".pptx,application/vnd.openxmlformats-officedocument.presentationml.presentation"
                                hidden
                                onChange={onFileChosen}
                            />
                            <button
                                type="button"
                                className="button primary"
                                data-autofocus
                                disabled={busy}
                                onClick={() => void pickDeck()}
                            >
                                {busy ? "Reading slides…" : "Choose a .pptx…"}
                            </button>
                            <p className="detail-note">
                                Empty slides stay, so card order matches slide order.
                            </p>
                        </section>
                    ) : null}

                    {door === "notes" ? (
                        <section className="detail-panel notes-panel" aria-label="Paste notes">
                            <div className="notes-layout">
                                <div className="notes-source">
                                    <label className="section-label" htmlFor="notes-paste">
                                        Notes
                                    </label>
                                    <textarea
                                        id="notes-paste"
                                        data-autofocus
                                        className="paste-area"
                                        value={notes}
                                        placeholder={
                                            "# Opening\n\nThe thing I want to say first.\n\n---\n\n# Next beat\n\n- A point\n- Another point"
                                        }
                                        onChange={(event) => setNotes(event.target.value)}
                                        spellCheck
                                    />
                                </div>

                                <fieldset className="split-panel">
                                    <legend className="section-label">Split</legend>
                                    {SPLIT_RULES.map((option) => (
                                        <label
                                            key={option.value}
                                            className={`split-option ${rule === option.value ? "selected" : ""}`.trim()}
                                        >
                                            <input
                                                type="radio"
                                                name="split-rule"
                                                value={option.value}
                                                checked={rule === option.value}
                                                onChange={() => setRule(option.value)}
                                            />
                                            <span className="split-label">{option.label}</span>
                                            <span className="split-count">
                                                {counts[option.value]}
                                            </span>
                                        </label>
                                    ))}
                                </fieldset>
                            </div>

                            {cards.length > 0 ? (
                                <ol className="split-preview">
                                    {cards.slice(0, 4).map((card, index) => {
                                        const summary = cardSummary({
                                            id: String(index),
                                            title: card.title,
                                            body: card.body,
                                        });
                                        return (
                                            <li key={`${index}-${summary.text}`}>
                                                <span className="preview-index">
                                                    {index + 1}
                                                </span>
                                                <span
                                                    className={
                                                        summary.untitled
                                                            ? "untitled"
                                                            : undefined
                                                    }
                                                >
                                                    {summary.text}
                                                </span>
                                            </li>
                                        );
                                    })}
                                    {cards.length > 4 ? (
                                        <li className="preview-more">
                                            and {cards.length - 4} more
                                        </li>
                                    ) : null}
                                </ol>
                            ) : null}

                            <div className="detail-actions">
                                <input
                                    className="text-field"
                                    aria-label="Deck name"
                                    value={deckName}
                                    placeholder="Deck name"
                                    onChange={(event) => setDeckName(event.target.value)}
                                />
                                <button
                                    type="button"
                                    className="button primary"
                                    disabled={busy || cards.length === 0}
                                    onClick={() => void buildFromNotes()}
                                >
                                    {busy
                                        ? "Building…"
                                        : `Create ${cards.length || ""} card${cards.length === 1 ? "" : "s"}`}
                                </button>
                            </div>
                        </section>
                    ) : null}

                    {door === "scratch" ? (
                        <section className="detail-panel" aria-label="Start from scratch">
                            <div className="detail-actions">
                                <input
                                    data-autofocus
                                    className="text-field"
                                    aria-label="Deck name"
                                    value={deckName}
                                    placeholder="Untitled deck"
                                    onChange={(event) => setDeckName(event.target.value)}
                                    onKeyDown={(event) => {
                                        if (event.key === "Enter") void buildFromScratch();
                                    }}
                                />
                                <button
                                    type="button"
                                    className="button primary"
                                    disabled={busy}
                                    onClick={() => void buildFromScratch()}
                                >
                                    {busy ? "Building…" : "Create"}
                                </button>
                            </div>
                        </section>
                    ) : null}
                </div>
            </main>
        </div>
    );
}
