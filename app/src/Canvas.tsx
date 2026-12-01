import { useMemo, useRef, useState, type DragEvent, type KeyboardEvent } from "react";
import type { Card } from "./bridge";
import { cardSummary, estimateScrolls } from "./text";
import { useCardPreview } from "./preview";
import { ConfirmDialog, Icon } from "./ui";

const CARD_WIDTH = 340;
const CARD_SCALE = 2;

/**
 * Destination index *after removal*, which is what `moveCard` takes.
 * Works on the full deck even when the user is looking at a filtered subset:
 * the drop target is a card id, not a visible position.
 */
export function moveDestination(
    cards: Card[],
    movingID: string,
    targetID: string,
    after: boolean,
): number | null {
    if (movingID === targetID) return null;
    const without = cards.filter((card) => card.id !== movingID);
    const target = without.findIndex((card) => card.id === targetID);
    if (target < 0) return null;
    return target + (after ? 1 : 0);
}

type CanvasProps = {
    cards: Card[];
    activeID: string | null;
    filter: string;
    compact?: boolean;
    onFilterChange: (value: string) => void;
    renderStyle: string;
    /** Make this card the one the pane shows. */
    onSelect: (id: string) => void;
    /** Put the caret in this card's section of the document. */
    onGoTo: (id: string) => void;
    onMove: (id: string, to: number) => void;
    onInsertAfter: (id: string) => void;
    onAddCard: () => void;
    onDelete: (id: string) => void;
};

function CardTile({
    card,
    index,
    active,
    tabbable,
    renderStyle,
    onSelect,
    onGoTo,
    onDragStart,
    onDragEnd,
    onDragOver,
    onDrop,
    drop,
    dragging,
    register,
}: {
    card: Card;
    index: number;
    active: boolean;
    tabbable: boolean;
    renderStyle: string;
    onSelect: (id: string) => void;
    onGoTo: (id: string) => void;
    onDragStart: (event: DragEvent<HTMLDivElement>, id: string) => void;
    onDragEnd: () => void;
    onDragOver: (event: DragEvent<HTMLDivElement>, id: string) => void;
    onDrop: (event: DragEvent<HTMLDivElement>, id: string) => void;
    drop: "before" | "after" | null;
    dragging: boolean;
    register: (id: string, node: HTMLDivElement | null) => void;
}) {
    const summary = cardSummary(card);
    const preview = useCardPreview(card, CARD_WIDTH, CARD_SCALE, renderStyle);
    const scrolls = estimateScrolls(card);

    return (
        <div
            ref={(node) => register(card.id, node)}
            role="option"
            aria-selected={active}
            aria-current={active ? "true" : undefined}
            aria-label={`Card ${index + 1}: ${summary.text}`}
            tabIndex={tabbable ? 0 : -1}
            data-card-id={card.id}
            className={[
                "card",
                active ? "active" : "",
                dragging ? "dragging" : "",
                drop === "before" ? "drop-before" : "",
                drop === "after" ? "drop-after" : "",
            ]
                .filter(Boolean)
                .join(" ")}
            draggable
            onClick={() => onGoTo(card.id)}
            onDoubleClick={() => onGoTo(card.id)}
            onFocus={() => onSelect(card.id)}
            onDragStart={(event) => onDragStart(event, card.id)}
            onDragEnd={onDragEnd}
            onDragOver={(event) => onDragOver(event, card.id)}
            onDragLeave={(event) => {
                if (!event.currentTarget.contains(event.relatedTarget as Node | null)) {
                    // The parent clears the indicator on the next dragover.
                }
            }}
            onDrop={(event) => onDrop(event, card.id)}
        >
            <div className="card-frame">
                {preview.url ? (
                    <img
                        src={preview.url}
                        alt=""
                        draggable={false}
                        aria-hidden="true"
                    />
                ) : (
                    <div className="card-placeholder" aria-hidden="true">
                        <span>Rendering…</span>
                    </div>
                )}
                {preview.pending && preview.url ? (
                    <span className="card-refreshing" aria-hidden="true" />
                ) : null}
            </div>
            <div className="card-caption">
                <span className="card-number">{String(index + 1).padStart(2, "0")}</span>
                <span className={`card-title ${summary.untitled ? "untitled" : ""}`}>
                    {summary.text}
                </span>
                <span
                    className={`fit-chip ${scrolls ? "scrolls" : ""}`}
                    title={
                        scrolls
                            ? "Estimated to be longer than the pane. The pane scrolls."
                            : "Estimated to fit on the pane."
                    }
                >
                    <Icon name={scrolls ? "arrowDown" : "check"} size={11} />
                    {scrolls ? "Scrolls" : "Fits"}
                </span>
            </div>
        </div>
    );
}

export function Canvas({
    cards,
    activeID,
    filter,
    compact = false,
    onFilterChange,
    renderStyle,
    onSelect,
    onGoTo,
    onMove,
    onInsertAfter,
    onAddCard,
    onDelete,
}: CanvasProps) {
    const grid = useRef<HTMLDivElement>(null);
    const nodes = useRef(new Map<string, HTMLDivElement>());
    const [dragID, setDragID] = useState<string | null>(null);
    const [drop, setDrop] = useState<{ id: string; after: boolean } | null>(null);
    const [confirmDelete, setConfirmDelete] = useState(false);

    const visible = useMemo(() => {
        const query = filter.trim().toLowerCase();
        if (!query) return cards;
        return cards.filter((card) =>
            `${card.title}\n${card.body}`.toLowerCase().includes(query),
        );
    }, [cards, filter]);

    const activeIndex = cards.findIndex((card) => card.id === activeID);
    const activeCard = activeIndex >= 0 ? cards[activeIndex] : null;
    const anchorID = visible.some((card) => card.id === activeID)
        ? activeID
        : visible[0]?.id ?? null;

    const register = (id: string, node: HTMLDivElement | null) => {
        if (node) nodes.current.set(id, node);
        else nodes.current.delete(id);
    };

    const focusCard = (id: string) => {
        const node = nodes.current.get(id);
        node?.focus();
        node?.scrollIntoView({ block: "nearest", inline: "nearest" });
    };

    const selectVisible = (id: string) => {
        onSelect(id);
        focusCard(id);
    };

    const step = (delta: number) => {
        if (!visible.length) return;
        const current = visible.findIndex((card) => card.id === activeID);
        let next: number;
        if (current < 0) {
            next = delta > 0 ? 0 : visible.length - 1;
        } else {
            next = Math.max(0, Math.min(current + delta, visible.length - 1));
        }
        selectVisible(visible[next].id);
    };

    const reorder = (delta: number) => {
        if (!activeCard) return;
        const to = activeIndex + delta;
        if (to < 0 || to >= cards.length) return;
        onMove(activeCard.id, to);
        const node = nodes.current.get(activeCard.id);
        node?.scrollIntoView({ block: "nearest" });
    };

    const onKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
        if (event.defaultPrevented) return;
        const reorderModifier = event.metaKey || event.ctrlKey;

        switch (event.key) {
            case "ArrowRight":
            case "ArrowDown":
                event.preventDefault();
                if (reorderModifier) reorder(1);
                else step(1);
                break;
            case "ArrowLeft":
            case "ArrowUp":
                event.preventDefault();
                if (reorderModifier) reorder(-1);
                else step(-1);
                break;
            case "Home":
                event.preventDefault();
                if (visible.length) selectVisible(visible[0].id);
                break;
            case "End":
                event.preventDefault();
                if (visible.length) selectVisible(visible[visible.length - 1].id);
                break;
            case "Enter":
                if (activeCard) {
                    event.preventDefault();
                    onGoTo(activeCard.id);
                }
                break;
            default:
                break;
        }
    };

    const onDragStart = (event: DragEvent<HTMLDivElement>, id: string) => {
        setDragID(id);
        setDrop(null);
        event.dataTransfer.effectAllowed = "move";
        event.dataTransfer.setData("text/plain", id);
    };

    const onDragOver = (event: DragEvent<HTMLDivElement>, id: string) => {
        if (!dragID || dragID === id) return;
        event.preventDefault();
        event.dataTransfer.dropEffect = "move";
        const rect = event.currentTarget.getBoundingClientRect();
        const after = event.clientY > rect.top + rect.height / 2;
        setDrop((current) =>
            current && current.id === id && current.after === after
                ? current
                : { id, after },
        );
    };

    const onDrop = (event: DragEvent<HTMLDivElement>, id: string) => {
        event.preventDefault();
        const moving = dragID ?? event.dataTransfer.getData("text/plain") ?? null;
        if (moving) {
            const after =
                drop && drop.id === id
                    ? drop.after
                    : event.clientY >
                        event.currentTarget.getBoundingClientRect().top +
                            event.currentTarget.getBoundingClientRect().height / 2;
            const to = moveDestination(cards, moving, id, after);
            if (to !== null) {
                onMove(moving, to);
                focusCard(moving);
            }
        }
        setDragID(null);
        setDrop(null);
    };

    const dropAtEnd = (event: DragEvent<HTMLDivElement>) => {
        if (!dragID) return;
        event.preventDefault();
        onMove(dragID, cards.length);
        focusCard(dragID);
        setDragID(null);
        setDrop(null);
    };

    const shown = filter.trim() ? `${visible.length} of ${cards.length}` : `${cards.length}`;

    return (
        <section
            className={`canvas ${compact ? "compact" : ""}`.trim()}
            aria-label="Deck canvas"
        >
            <header className="canvas-toolbar">
                <div className="canvas-title">
                    <h2 className="section-label">Canvas</h2>
                    <span className="canvas-count" aria-live="polite">
                        {shown} card{cards.length === 1 ? "" : "s"}
                    </span>
                </div>
                <div className="filter-box">
                    <Icon name="search" size={14} />
                    <input
                        type="search"
                        value={filter}
                        placeholder="Filter cards"
                        aria-label="Filter cards"
                        onChange={(event) => onFilterChange(event.target.value)}
                    />
                    {filter ? (
                        <button
                            type="button"
                            className="filter-clear"
                            onClick={() => onFilterChange("")}
                            aria-label="Clear filter"
                            title="Clear filter"
                        >
                            <Icon name="close" size={11} />
                        </button>
                    ) : null}
                </div>
            </header>

            <div className="active-bar">
                <div className="active-summary">
                    <span className="section-label">Active</span>
                    {activeCard ? (
                        <>
                            <span className="active-position">
                                {String(activeIndex + 1).padStart(2, "0")} /{" "}
                                {String(cards.length).padStart(2, "0")}
                            </span>
                            <span className="active-name">{cardSummary(activeCard).text}</span>
                        </>
                    ) : (
                        <span className="active-name muted">No card selected</span>
                    )}
                </div>
                <div className="active-actions" role="toolbar" aria-label="Active card actions">
                    <button
                        type="button"
                        className="toolbar-button"
                        onClick={() => activeCard && onGoTo(activeCard.id)}
                        disabled={!activeCard}
                        title="Put the caret in this card (Enter)"
                    >
                        <Icon name="text" size={14} />
                        <span className="toolbar-label">Document</span>
                    </button>
                    <button
                        type="button"
                        className="icon-button"
                        onClick={() => reorder(-1)}
                        disabled={!activeCard || activeIndex <= 0}
                        aria-label="Move card earlier"
                        title="Move card earlier (⌘←)"
                    >
                        <Icon name="arrowLeft" size={14} />
                    </button>
                    <button
                        type="button"
                        className="icon-button"
                        onClick={() => reorder(1)}
                        disabled={!activeCard || activeIndex >= cards.length - 1}
                        aria-label="Move card later"
                        title="Move card later (⌘→)"
                    >
                        <Icon name="arrowRight" size={14} />
                    </button>
                    <button
                        type="button"
                        className="toolbar-button"
                        onClick={() => activeCard && onInsertAfter(activeCard.id)}
                        disabled={!activeCard}
                        title="Insert a blank card after this one"
                    >
                        <Icon name="plus" size={14} />
                        <span className="toolbar-label">Insert below</span>
                    </button>
                    <button
                        type="button"
                        className="icon-button danger-quiet"
                        onClick={() => setConfirmDelete(true)}
                        disabled={!activeCard || cards.length <= 1}
                        aria-label="Delete card"
                        title={
                            cards.length <= 1
                                ? "A deck needs at least one card"
                                : "Delete card"
                        }
                    >
                        <Icon name="trash" size={14} />
                    </button>
                </div>
            </div>

            {cards.length === 0 ? (
                <div className="canvas-empty">
                    <Icon name="notes" size={26} />
                    <h3>This deck has no cards yet</h3>
                    <p>Add one and start typing. A blank card is a legitimate beat.</p>
                    <button type="button" className="button primary" onClick={onAddCard}>
                        <Icon name="plus" size={14} />
                        Add a card
                    </button>
                </div>
            ) : visible.length === 0 ? (
                <div className="canvas-empty">
                    <Icon name="search" size={24} />
                    <h3>No cards match “{filter.trim()}”</h3>
                    <button type="button" className="button" onClick={() => onFilterChange("")}>
                        Clear filter
                    </button>
                </div>
            ) : (
                <div className="canvas-scroll">
                    <div
                        ref={grid}
                        className={`card-grid ${dragID ? "dragging" : ""}`.trim()}
                        role="listbox"
                        aria-label="Deck cards. Use arrow keys to move, Enter to edit."
                        onKeyDown={onKeyDown}
                    >
                        {visible.map((card) => {
                            const index = cards.findIndex((entry) => entry.id === card.id);
                            const active = card.id === activeID;
                            return (
                                <CardTile
                                    key={card.id}
                                    card={card}
                                    index={index}
                                    active={active}
                                    tabbable={card.id === anchorID}
                                    renderStyle={renderStyle}
                                    onSelect={onSelect}
                                    onGoTo={onGoTo}
                                    onDragStart={onDragStart}
                                    onDragEnd={() => {
                                        setDragID(null);
                                        setDrop(null);
                                    }}
                                    onDragOver={onDragOver}
                                    onDrop={onDrop}
                                    drop={
                                        drop && drop.id === card.id
                                            ? drop.after
                                                ? "after"
                                                : "before"
                                            : null
                                    }
                                    dragging={dragID === card.id}
                                    register={register}
                                />
                            );
                        })}
                        {dragID ? (
                            <div
                                className="drop-tail"
                                onDragOver={(event) => event.preventDefault()}
                                onDrop={dropAtEnd}
                                aria-hidden="true"
                            >
                                Drop here to move to the end
                            </div>
                        ) : null}
                    </div>
                </div>
            )}

            {confirmDelete && activeCard ? (
                <ConfirmDialog
                    title="Delete card"
                    message={`“${cardSummary(activeCard).text}” will be removed from this deck. The markdown file is saved after the change.`}
                    confirmLabel="Delete card"
                    destructive
                    onConfirm={() => onDelete(activeCard.id)}
                    onClose={() => setConfirmDelete(false)}
                />
            ) : null}
        </section>
    );
}
