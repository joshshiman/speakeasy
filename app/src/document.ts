// The deck document. Cards are a view of one markdown string (FORMAT.md), so
// serialisation and span arithmetic live here: the mock helper uses it to
// answer `snapshot`, and the editor uses it to map a caret to a card.
//
// Nothing here renders markdown. It only finds boundaries.

import type { Card, CardSpan } from "./bridge";
import { splitNotes, type DraftCard } from "./text";

/** What joins two cards in the file. */
export const CARD_RULE = "\n\n---\n\n";

export function normalizeSource(text: string): string {
    return text.replace(/\r\n?/g, "\n");
}

function trimBodyEdges(body: string): string {
    const lines = normalizeSource(body).split("\n");
    let start = 0;
    let end = lines.length;
    while (start < end && lines[start].trim() === "") start += 1;
    while (end > start && lines[end - 1].trim() === "") end -= 1;
    return lines.slice(start, end).join("\n");
}

/** A body line that would read as a boundary is escaped (FORMAT.md, rule 5). */
function escapeBoundary(line: string): string {
    return /^\s*---\s*$/.test(line) ? line.replace("---", "\\---") : line;
}

function unescapeBoundary(line: string): string {
    return line.replace(/^(\s*)\\---/, "$1---");
}

/** One card as the file would hold it. */
export function cardSource(card: Card): string {
    const title = normalizeSource(card.title).replace(/\n/g, " ").trim();
    const body = trimBodyEdges(card.body)
        .split("\n")
        .map(escapeBoundary)
        .join("\n");
    if (!title) return body;
    return body ? `# ${title}\n\n${body}` : `# ${title}`;
}

/**
 * Canonical serialisation plus each card's UTF-16 range in the result.
 * The trailing newline belongs to the file, not to the last card.
 */
export function serializeDeck(cards: Card[]): {
    text: string;
    spans: CardSpan[];
} {
    const chunks = cards.map(cardSource);
    const spans: CardSpan[] = [];
    let offset = 0;
    for (const chunk of chunks) {
        spans.push({ start: offset, end: offset + chunk.length });
        offset += chunk.length + CARD_RULE.length;
    }
    return {
        text: chunks.length ? `${chunks.join(CARD_RULE)}\n` : "",
        spans,
    };
}

/** Start offset of every `---` line, in order. */
export function boundaryOffsets(text: string): number[] {
    const offsets: number[] = [];
    let offset = 0;
    for (const line of normalizeSource(text).split("\n")) {
        if (line.trim() === "---") offsets.push(offset);
        offset += line.length + 1;
    }
    return offsets;
}

function contentStart(text: string, start: number, end: number): number {
    let index = start;
    while (index < end && /\s/.test(text[index])) index += 1;
    return index;
}

function contentEnd(text: string, start: number, end: number): number {
    let index = end;
    while (index > start && /\s/.test(text[index - 1])) index -= 1;
    return index;
}

/**
 * The character range of every card chunk in `text`, splitting on bare `---`
 * lines. Empty chunks are kept: an empty card is a beat you are about to fill.
 */
export function chunkBounds(text: string): CardSpan[] {
    const source = normalizeSource(text);
    const bounds: CardSpan[] = [];
    let start = 0;
    let offset = 0;
    for (const line of source.split("\n")) {
        if (line.trim() === "---") {
            bounds.push({
                start: contentStart(source, start, offset),
                end: contentEnd(source, start, offset),
            });
            start = offset + line.length + 1;
        }
        offset += line.length + 1;
    }
    bounds.push({
        start: contentStart(source, start, source.length),
        end: contentEnd(source, start, source.length),
    });
    return bounds;
}

/**
 * Which span holds an offset. A caret in the gap around a boundary stays with
 * the card above it: that gap is where an empty card's line lives, and typing
 * there belongs to the empty card, not to the one after the rule.
 */
export function indexAtOffset(spans: CardSpan[], offset: number): number {
    if (!spans.length) return -1;
    let index = 0;
    for (let cursor = 0; cursor < spans.length; cursor += 1) {
        if (spans[cursor].start <= offset) index = cursor;
        else break;
    }
    return index;
}

/** The card whose text the caret is in, preferring a fresh local parse. */
export function cardIndexAt(
    text: string,
    spans: CardSpan[],
    offset: number,
): number {
    const local = chunkBounds(text);
    const index = indexAtOffset(local, offset);
    if (!spans.length) return -1;
    if (local.length === spans.length) return index;
    // The local parse describes the text the caret is actually in; the
    // server's spans are a save behind. Trust the local order and clamp to
    // the cards that exist right now.
    return Math.min(index, spans.length - 1);
}

/** Where to put the caret for a card, tolerating a stale server parse. */
export function offsetForCard(
    text: string,
    spans: CardSpan[],
    index: number,
): number {
    const local = chunkBounds(text);
    const span = local.length === spans.length ? local[index] : spans[index];
    const offset = span?.start ?? 0;
    return Math.max(0, Math.min(offset, text.length));
}

/** Split a document the way the helper does. */
export function parseDeck(text: string): DraftCard[] {
    return splitNotes(text, "separator", { keepEmpty: true }).map((card) => ({
        title: card.title,
        body: card.body
            .split("\n")
            .map(unescapeBoundary)
            .join("\n"),
    }));
}
