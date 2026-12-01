import {
    useCallback,
    useEffect,
    useLayoutEffect,
    useMemo,
    useRef,
    useState,
    type KeyboardEvent,
} from "react";
import type { Card, CardSpan } from "./bridge";
import {
    boundaryOffsets,
    cardIndexAt,
    chunkBounds,
    indexAtOffset,
    offsetForCard,
} from "./document";
import {
    applyFormat,
    countWords,
    speakingTime,
    type FormatAction,
} from "./text";
import { Icon } from "./ui";
import { segments } from "./docText";

const PLACEHOLDER =
    "# Card one\n\nThe next thing you want to say.\n\n---\n\n# Card two\n\n- one idea per line\n- **bold** what matters";

const TOOLBAR: {
    action: FormatAction;
    label: string;
    glyph: string;
    title: string;
    className?: string;
}[] = [
    { action: "heading", label: "Heading", glyph: "H", title: "Subhead (## )" },
    { action: "bold", label: "Bold", glyph: "B", title: "Bold (⌘B)", className: "strong" },
    { action: "italic", label: "Italic", glyph: "I", title: "Italic (⌘I)", className: "italic" },
    { action: "bullets", label: "Bulleted list", glyph: "•", title: "Bulleted list" },
    { action: "numbered", label: "Numbered list", glyph: "1.", title: "Numbered list" },
    { action: "quote", label: "Quote", glyph: "❝", title: "Quote" },
    { action: "code", label: "Code", glyph: "</>", title: "Code", className: "mono" },
];

export type SaveState = "saved" | "saving" | "dirty";

/** A request to put the caret in a card, with a token so repeats re-fire. */
export type RevealRequest = { id: string; token: number; focus: boolean };

type DeckEditorProps = {
    text: string;
    spans: CardSpan[];
    cards: Card[];
    activeID: string | null;
    reveal: RevealRequest | null;
    onChangeText: (text: string) => void;
    onCaretCard: (id: string) => void;
    onGoToCard: (id: string) => void;
    onFlush: () => void;
};

/**
 * Measure where a set of character offsets sits inside a wrapping textarea.
 * A textarea cannot report caret geometry, so this lays the same text out in a
 * hidden mirror with the same font, padding and width and reads the marker
 * positions. Used for the gutter and for scroll-to-card.
 */
function measureTops(area: HTMLTextAreaElement, offsets: number[]): number[] {
    if (!offsets.length) return [];
    const style = window.getComputedStyle(area);
    const mirror = document.createElement("div");
    const paint = mirror.style;
    paint.position = "absolute";
    paint.top = "0";
    paint.left = "-10000px";
    paint.width = `${area.clientWidth}px`;
    paint.height = "auto";
    paint.overflow = "hidden";
    paint.whiteSpace = "pre-wrap";
    paint.overflowWrap = "break-word";
    paint.wordBreak = "break-word";
    paint.fontFamily = style.fontFamily;
    paint.fontSize = style.fontSize;
    paint.fontWeight = style.fontWeight;
    paint.fontStyle = style.fontStyle;
    paint.lineHeight = style.lineHeight;
    paint.letterSpacing = style.letterSpacing;
    paint.textTransform = style.textTransform;
    paint.tabSize = style.tabSize;
    paint.paddingTop = style.paddingTop;
    paint.paddingRight = style.paddingRight;
    paint.paddingBottom = style.paddingBottom;
    paint.paddingLeft = style.paddingLeft;
    paint.border = "0";
    paint.boxSizing = "border-box";

    const markers: HTMLElement[] = [];
    const pieces: (string | HTMLElement)[] = [];
    let cursor = 0;
    for (const offset of offsets) {
        const at = Math.max(cursor, Math.min(offset, area.value.length));
        pieces.push(area.value.slice(cursor, at));
        const marker = document.createElement("span");
        marker.textContent = "\u200b";
        pieces.push(marker);
        markers.push(marker);
        cursor = at;
    }
    pieces.push(area.value.slice(cursor));

    for (const piece of pieces) {
        mirror.appendChild(
            typeof piece === "string"
                ? document.createTextNode(piece)
                : piece,
        );
    }

    document.body.appendChild(mirror);
    const top = mirror.getBoundingClientRect().top;
    const tops = markers.map(
        (marker) => marker.getBoundingClientRect().top - top,
    );
    document.body.removeChild(mirror);
    return tops;
}

export function DeckEditor({
    text,
    spans,
    cards,
    activeID,
    reveal,
    onChangeText,
    onCaretCard,
    onGoToCard,
    onFlush,
}: DeckEditorProps) {
    const element = useRef<HTMLTextAreaElement>(null);
    const track = useRef<HTMLDivElement>(null);
    const mirror = useRef<HTMLDivElement>(null);
    const pendingSelection = useRef<{ start: number; end: number } | null>(null);
    const revealed = useRef(0);
    const [tops, setTops] = useState<number[]>([]);
    const [selection, setSelection] = useState({ start: 0, end: 0 });

    const bounds = useMemo(() => chunkBounds(text), [text]);
    const words = useMemo(() => countWords(text), [text]);

    /** Where each card starts, as the source currently reads. */
    const railTargets = useMemo(() => {
        const separators = boundaryOffsets(text);
        return cards.map((_, index) =>
            index === 0 ? bounds[0]?.start ?? 0 : separators[index - 1] ?? bounds[index]?.start ?? 0,
        );
    }, [bounds, cards, text]);

    const measure = useCallback(() => {
        const area = element.current;
        if (!area) return;
        setTops(measureTops(area, railTargets));
        if (track.current) {
            track.current.style.transform = `translateY(${-area.scrollTop}px)`;
        }
    }, [railTargets]);

    useEffect(() => {
        const handle = window.setTimeout(measure, 120);
        return () => window.clearTimeout(handle);
    }, [measure]);

    useEffect(() => {
        const area = element.current;
        if (!area || typeof ResizeObserver === "undefined") return;
        const observer = new ResizeObserver(() => measure());
        observer.observe(area);
        return () => observer.disconnect();
    }, [measure]);

    /**
     * The colouring layer is pinned to the textarea's scroll, so it must be
     * driven from every path that scrolls: the wheel, and the two places below
     * that set `scrollTop` themselves.
     */
    const syncScroll = useCallback(() => {
        const area = element.current;
        const layer = mirror.current;
        if (!area || !layer) return;
        layer.style.transform = `translateY(${-area.scrollTop}px)`;
        if (track.current) {
            track.current.style.transform = `translateY(${-area.scrollTop}px)`;
        }
    }, []);

    // Put the caret back where the formatting edit left it, before paint.
    useLayoutEffect(() => {
        const selection = pendingSelection.current;
        const area = element.current;
        if (!selection || !area) return;
        pendingSelection.current = null;
        area.focus();
        area.setSelectionRange(selection.start, selection.end);
    });

    // The helper can replace the document under us: a card was inserted, a
    // deck was imported, a save normalised the file. Assigning a textarea's
    // value sends its caret to the end, so put it back where it was, measured
    // from the card it was in rather than a raw offset that may have shifted.
    const lastText = useRef(text);
    const lastCaret = useRef(0);
    const typing = useRef(false);

    useLayoutEffect(() => {
        const area = element.current;
        if (!area) return;
        const before = lastText.current;
        if (before === text) return;
        lastText.current = text;
        if (typing.current) {
            // Our own keystroke. The caret is already where the user put it.
            typing.current = false;
            return;
        }

        const previous = chunkBounds(before);
        const index = indexAtOffset(previous, lastCaret.current);
        const anchor = previous[index];
        const relative = anchor
            ? Math.max(0, lastCaret.current - anchor.start)
            : 0;
        const next = chunkBounds(text);
        const target = next[Math.min(Math.max(index, 0), next.length - 1)];
        if (!target) return;

        const offset = Math.min(
            target.start + relative,
            Math.max(target.start, target.end),
        );
        area.setSelectionRange(offset, offset);
        lastCaret.current = offset;

        // Keep the card in view when the document grew around it.
        const [top] = measureTops(area, [offset]);
        if (typeof top === "number") {
            const margin = 24;
            if (top < area.scrollTop + margin) {
                area.scrollTop = Math.max(0, top - margin);
            } else if (top > area.scrollTop + area.clientHeight - margin) {
                area.scrollTop = top - area.clientHeight + margin;
            }
        }
        syncScroll();
    }, [text, syncScroll]);

    // `onSelect` alone misses selections made with the keyboard or a drag that
    // starts outside the field, and the toolbar is the only affordance for
    // formatting, so follow the document's own selectionchange too.
    useEffect(() => {
        const onSelectionChange = () => {
            const area = element.current;
            if (!area || document.activeElement !== area) return;
            setSelection({
                start: area.selectionStart ?? 0,
                end: area.selectionEnd ?? 0,
            });
        };
        document.addEventListener("selectionchange", onSelectionChange);
        return () =>
            document.removeEventListener("selectionchange", onSelectionChange);
    }, []);

    const reportCaret = useCallback(() => {
        const area = element.current;
        if (!area || !cards.length) return;
        if (!area.value.trim()) return;
        lastCaret.current = area.selectionStart ?? 0;
        setSelection({
            start: area.selectionStart ?? 0,
            end: area.selectionEnd ?? 0,
        });
        const index = cardIndexAt(area.value, spans, area.selectionStart ?? 0);
        const card = cards[index];
        if (card) onCaretCard(card.id);
    }, [cards, spans, onCaretCard]);

    // Canvas clicks land here: scroll the section into view, caret inside it.
    // Only a new request token moves the caret. Snapshots arrive constantly
    // and must never pull the user's caret back to a card they left.
    // Declared before the catch-up report below so that a reveal in the same
    // render is what gets reported, not the caret it replaced.
    useEffect(() => {
        if (!reveal || reveal.token === revealed.current) return;
        const area = element.current;
        if (!area) return;
        const index = cards.findIndex((card) => card.id === reveal.id);
        if (index < 0) return;
        revealed.current = reveal.token;
        const offset = offsetForCard(area.value, spans, index);
        if (reveal.focus) area.focus();
        area.setSelectionRange(offset, offset);
        const [top] = measureTops(area, [offset]);
        if (typeof top === "number") {
            area.scrollTop = Math.max(0, top - area.clientHeight / 3);
        }
        syncScroll();
        // The caret just moved to a card the pane may not know about yet.
        // Report it now so a stale debounced report cannot win.
        reportCaret();
    }, [reveal, cards, spans, reportCaret, syncScroll]);

    // When the helper re-derives the cards from a save, the caret is now in a
    // card that did not exist a moment ago (you typed `---`). Catch up once.
    const signature = `${cards.length}:${spans.length}`;
    const lastSignature = useRef("");
    useEffect(() => {
        if (lastSignature.current === signature) return;
        lastSignature.current = signature;
        reportCaret();
    }, [signature, reportCaret]);

    const apply = (action: FormatAction) => {
        const area = element.current;
        const start = area ? area.selectionStart : text.length;
        const end = area ? area.selectionEnd : text.length;
        const edit = applyFormat(text, start, end, action);
        if (edit.text === text) return;
        pendingSelection.current = {
            start: edit.selectionStart,
            end: edit.selectionEnd,
        };
        typing.current = true;
        onChangeText(edit.text);
    };

    const onKeyDown = (event: KeyboardEvent<HTMLTextAreaElement>) => {
        if (!(event.metaKey || event.ctrlKey)) return;
        const key = event.key.toLowerCase();
        if (key === "b") {
            event.preventDefault();
            apply("bold");
        } else if (key === "i") {
            event.preventDefault();
            apply("italic");
        } else if (key === "s") {
            event.preventDefault();
            onFlush();
        }
    };

    const selected = selection.end > selection.start;

    return (
        <section className="editor" aria-label="Deck">
            <div className="doc">
                <textarea
                    ref={element}
                    className="deck-source"
                    value={text}
                    aria-label="The deck, as markdown"
                    aria-describedby="deck-source-hint"
                    spellCheck
                    placeholder={PLACEHOLDER}
                    onChange={(event) => {
                        typing.current = true;
                        onChangeText(event.target.value);
                        reportCaret();
                    }}
                    onSelect={reportCaret}
                    onKeyUp={reportCaret}
                    onClick={reportCaret}
                    onKeyDown={onKeyDown}
                    onScroll={syncScroll}
                />

                {/* The same characters, coloured. See docText.ts: it is not a
                    renderer, it is a paint layer under the real textarea, and
                    it may never change a glyph's metrics. */}
                <div className="doc-view" aria-hidden="true">
                    <div className="doc-view-inner" ref={mirror}>
                        {segments(text || PLACEHOLDER).map((part, index) => (
                            <span
                                key={index}
                                className={
                                    part.kind === "text" ? undefined : part.kind
                                }
                            >
                                {part.text}
                            </span>
                        ))}
                    </div>
                </div>

                <div className="deck-rail" aria-hidden="true">
                    <div className="rail-track" ref={track}>
                        {tops.length === cards.length
                            ? cards.map((card, index) => (
                                  <button
                                      key={`rail-${card.id}`}
                                      type="button"
                                      tabIndex={-1}
                                      className={`rail-chip ${card.id === activeID ? "active" : ""}`.trim()}
                                      style={{ top: tops[index] }}
                                      aria-label={`Go to card ${index + 1}`}
                                      title={`Card ${index + 1}`}
                                      onClick={() => onGoToCard(card.id)}
                                  >
                                      {index + 1}
                                  </button>
                              ))
                            : null}
                    </div>
                </div>
            </div>

            <p className="doc-meta" id="deck-source-hint">
                {cards.length} card{cards.length === 1 ? "" : "s"} · {words} word
                {words === 1 ? "" : "s"} · {speakingTime(words)}
            </p>

            {selected ? (
                <div className="selection-tools" role="toolbar" aria-label="Formatting">
                    {TOOLBAR.map((tool) => (
                        <button
                            key={tool.action}
                            type="button"
                            className={`format-button ${tool.className ?? ""}`.trim()}
                            aria-label={tool.label}
                            title={tool.title}
                            onMouseDown={(event) => event.preventDefault()}
                            onClick={() => apply(tool.action)}
                        >
                            {tool.glyph}
                        </button>
                    ))}
                </div>
            ) : null}
        </section>
    );
}
