import { useMemo, useRef, useState, type DragEvent, type KeyboardEvent } from "react";
import type { Card } from "./bridge";
import { cardSummary } from "./text";
import { useCardPreview } from "./preview";
import { ConfirmDialog } from "./ui";

const CARD_WIDTH = 220;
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

type NavigatorProps = {
    cards: Card[];
    activeID: string | null;
    filter: string;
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

/**
 * One small thumbnail per card, in order. This is the whole canvas: a strip of
 * beats you can scan, drag and step through, not a second copy of the document.
 *
 * No captions, no per-card toolbars. A card's identity in a deck is its
 * position and its picture; the words are in the document, and the full-size
 * view is the pane itself.
 */
function Thumbnail({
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

    return (
        <div
            ref={(node) => register(card.id, node)}
            role="option"
            aria-selected={active}
            aria-current={active ? "true" : undefined}
            aria-label={`Card ${index + 1}${summary.untitled ? "" : `: ${summary.text}`}`}
            tabIndex={tabbable ? 0 : -1}
            data-card-id={card.id}
            className={[
                "nav-card",
                active ? "active" : "",
                dragging ? "dragging" : "",
                drop === "before" ? "drop-before" : "",
                drop === "after" ? "drop-after" : "",
            ]
                .filter(Boolean)
                .join(" ")}
            draggable
            onClick={() => onGoTo(card.id)}
            onFocus={() => onSelect(card.id)}
            onDragStart={(event) => onDragStart(event, card.id)}
            onDragEnd={onDragEnd}
            onDragOver={(event) => onDragOver(event, card.id)}
            onDrop={(event) => onDrop(event, card.id)}
            title={`Card ${index + 1}`}
        >
            <div className="nav-frame">
                {preview.url ? (
                    <img src={preview.url} alt="" draggable={false} aria-hidden="true" />
                ) : (
                    <span className="nav-blank" aria-hidden="true" />
                )}
            </div>
        </div>
    );
}

export function Canvas({
    cards,
    activeID,
    filter,
    onFilterChange,
    renderStyle,
    onSelect,
    onGoTo,
    onMove,
    onInsertAfter,
    onAddCard,
    onDelete,
}: NavigatorProps) {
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
        node?.scrollIntoView({ block: "nearest" });
    };

    const selectVisible = (id: string) => {
        onSelect(id);
        focusCard(id);
    };

    const step = (delta: number) => {
        if (!visible.length) return;
        const current = visible.findIndex((card) => card.id === activeID);
        const next =
            current < 0
                ? delta > 0
                    ? 0
                    : visible.length - 1
                : Math.max(0, Math.min(current + delta, visible.length - 1));
        selectVisible(visible[next].id);
    };

    const reorder = (delta: number) => {
        if (!activeCard) return;
        const to = activeIndex + delta;
        if (to < 0 || to >= cards.length) return;
        onMove(activeCard.id, to);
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
            case "Backspace":
            case "Delete":
                if (event.metaKey && cards.length > 1) {
                    event.preventDefault();
                    setConfirmDelete(true);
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
            const rect = event.currentTarget.getBoundingClientRect();
            const after =
                drop && drop.id === id ? drop.after : event.clientY > rect.top + rect.height / 2;
            const to = moveDestination(cards, moving, id, after);
            if (to !== null) {
                onMove(moving, to);
                focusCard(moving);
            }
        }
        setDragID(null);
        setDrop(null);
    };

    return (
        <nav className="navigator" aria-label="Cards">
            <div
                className={`nav-list ${dragID ? "dragging" : ""}`.trim()}
                role="listbox"
                aria-label="Deck cards. Arrow keys move, Enter edits, ⌘← / ⌘→ reorder."
                onKeyDown={onKeyDown}
            >
                {cards.length === 0 ? (
                    <button type="button" className="nav-add" onClick={onAddCard}>
                        Add a card
                    </button>
                ) : (
                    visible.map((card) => {
                        const index = cards.findIndex((entry) => entry.id === card.id);
                        return (
                            <Thumbnail
                                key={card.id}
                                card={card}
                                index={index}
                                active={card.id === activeID}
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
                    })
                )}
            </div>

            <div className="nav-foot">
                <button
                    type="button"
                    className="nav-add"
                    onClick={() => (activeCard ? onInsertAfter(activeCard.id) : onAddCard())}
                    title="New card after this one"
                    aria-label="New card after this one"
                >
                    +
                </button>
                {filter ? (
                    <button
                        type="button"
                        className="nav-clear"
                        onClick={() => onFilterChange("")}
                        title="Clear search"
                    >
                        {visible.length} of {cards.length}
                    </button>
                ) : null}
            </div>

            {confirmDelete && activeCard ? (
                <ConfirmDialog
                    title="Delete card"
                    message={`Card ${activeIndex + 1} will be removed from this deck.`}
                    confirmLabel="Delete card"
                    destructive
                    onConfirm={() => onDelete(activeCard.id)}
                    onClose={() => setConfirmDelete(false)}
                />
            ) : null}
        </nav>
    );
}
