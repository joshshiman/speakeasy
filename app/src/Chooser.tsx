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
        title: "From a deck",
        subtitle: ".pptx",
        hint: "Speaker notes become cards",
        icon: "ppt",
    },
    {
        id: "notes",
        title: "From my notes",
        subtitle: "Paste",
        hint: "Markdown or rich text, split into cards",
        icon: "notes",
    },
    {
        id: "scratch",
        title: "From scratch",
        subtitle: "Canvas",
        hint: "One blank card, start typing",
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
            <header className="chooser-header">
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
                <div className="chooser-intro">
                    <p className="section-label">First things first</p>
                    <h1>What are you making?</h1>
                    <p className="chooser-lede">
                        Every path lands in the same place: an ordered canvas of cards, one
                        markdown file on disk.
                    </p>
                </div>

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
                                <Icon name={entry.icon} size={22} />
                            </span>
                            <span className="door-title">{entry.title}</span>
                            <span className="door-subtitle">{entry.subtitle}</span>
                            <span className="door-hint">{entry.hint}</span>
                        </button>
                    ))}
                </div>

                <div ref={detail} className="chooser-detail" aria-live="polite">
                    {door === null ? (
                        <p className="chooser-prompt">
                            Pick a door above. You can merge, split and reorder cards after.
                        </p>
                    ) : null}

                    {door === "deck" ? (
                        <section className="detail-panel" aria-label="Import a deck">
                            <div className="detail-heading">
                                <h2>Bring the speaker notes over</h2>
                                <p>
                                    One card per slide, title from the slide title. Empty
                                    slides stay, so card order matches slide order.
                                </p>
                            </div>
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
                                <Icon name="ppt" size={15} />
                                {busy ? "Reading slides…" : "Choose a .pptx…"}
                            </button>
                            <p className="detail-note">
                                You will get a summary you can act on: slides, how many have
                                notes, how many are empty.
                            </p>
                        </section>
                    ) : null}

                    {door === "notes" ? (
                        <section className="detail-panel notes-panel" aria-label="Paste notes">
                            <div className="notes-layout">
                                <div className="notes-source">
                                    <label className="section-label" htmlFor="notes-paste">
                                        Paste your notes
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
                                    <legend className="section-label">
                                        How should it split?
                                    </legend>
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
                                            <span className="split-detail">{option.detail}</span>
                                            <span className="split-count">
                                                {counts[option.value]}
                                            </span>
                                        </label>
                                    ))}
                                    <p className="split-footnote" aria-live="polite">
                                        {cards.length === 0
                                            ? "No cards yet"
                                            : `${cards.length} card${cards.length === 1 ? "" : "s"} with this rule`}
                                    </p>
                                </fieldset>
                            </div>

                            {cards.length > 0 ? (
                                <div className="split-preview">
                                    <p className="section-label">Proposed cards</p>
                                    <ol>
                                        {cards.slice(0, 6).map((card, index) => {
                                            const summary = cardSummary({
                                                id: String(index),
                                                title: card.title,
                                                body: card.body,
                                            });
                                            return (
                                                <li key={`${index}-${summary.text}`}>
                                                    <span className="preview-index">
                                                        {String(index + 1).padStart(2, "0")}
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
                                    </ol>
                                    {cards.length > 6 ? (
                                        <p className="preview-more">
                                            and {cards.length - 6} more
                                        </p>
                                    ) : null}
                                </div>
                            ) : null}

                            <div className="detail-actions">
                                <label className="name-field">
                                    <span className="section-label">Deck name</span>
                                    <input
                                        className="text-field"
                                        value={deckName}
                                        placeholder="From my notes"
                                        onChange={(event) => setDeckName(event.target.value)}
                                    />
                                </label>
                                <button
                                    type="button"
                                    className="button primary"
                                    disabled={busy || cards.length === 0}
                                    onClick={() => void buildFromNotes()}
                                >
                                    {busy
                                        ? "Building cards…"
                                        : `Create ${cards.length || ""} card${cards.length === 1 ? "" : "s"}`}
                                </button>
                            </div>
                        </section>
                    ) : null}

                    {door === "scratch" ? (
                        <section className="detail-panel" aria-label="Start from scratch">
                            <div className="detail-heading">
                                <h2>One blank card</h2>
                                <p>
                                    Nothing to import. The canvas starts with one beat you can
                                    fill in now.
                                </p>
                            </div>
                            <label className="name-field">
                                <span className="section-label">Deck name</span>
                                <input
                                    data-autofocus
                                    className="text-field"
                                    value={deckName}
                                    placeholder="Untitled deck"
                                    onChange={(event) => setDeckName(event.target.value)}
                                    onKeyDown={(event) => {
                                        if (event.key === "Enter") void buildFromScratch();
                                    }}
                                />
                            </label>
                            <button
                                type="button"
                                className="button primary"
                                disabled={busy}
                                onClick={() => void buildFromScratch()}
                            >
                                <Icon name="plus" size={14} />
                                {busy ? "Building…" : "Create canvas"}
                            </button>
                        </section>
                    ) : null}
                </div>
            </main>

            <footer className="chooser-footer">
                <span className="chooser-note">
                    Cards are markdown on disk. Plain text, greppable, editable anywhere.
                </span>
            </footer>
        </div>
    );
}
