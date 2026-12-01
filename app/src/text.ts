// Text-side rules: how pasted notes become cards (FORMAT.md), how the
// formatting toolbar edits a selection, and the counts the chrome shows.
// No markdown rendering happens here. The Swift pane draws, and the canvas
// shows its PNG.

import type { Card } from "./bridge";

export type SplitRule = "separator" | "heading" | "paragraph" | "single";

export const SPLIT_RULES: {
    value: SplitRule;
    label: string;
    detail: string;
}[] = [
    {
        value: "separator",
        label: "By separator",
        detail: "Already separated",
    },
    {
        value: "heading",
        label: "By heading",
        detail: "# or ## starts a card",
    },
    {
        value: "paragraph",
        label: "By paragraph",
        detail: "One card per paragraph group",
    },
    {
        value: "single",
        label: "One card",
        detail: "Don't split",
    },
];

export type DraftCard = { title: string; body: string };

function trimBlankEdges(lines: string[]): string[] {
    let start = 0;
    let end = lines.length;
    while (start < end && lines[start].trim() === "") start += 1;
    while (end > start && lines[end - 1].trim() === "") end -= 1;
    return lines.slice(start, end);
}

/** A card from file text: the first `# ` line is the title, everything else is body. */
function cardFromLines(lines: string[]): DraftCard {
    const trimmed = trimBlankEdges(lines);
    if (trimmed.length && trimmed[0].startsWith("# ")) {
        return {
            title: trimmed[0].slice(2).trim(),
            body: trimmed.slice(1).join("\n").replace(/^\n+|\n+$/g, ""),
        };
    }
    return { title: "", body: trimmed.join("\n") };
}

function isBlank(card: DraftCard): boolean {
    return !card.title.trim() && !card.body.trim();
}

function normalize(text: string): string {
    return text.replace(/\r\n?/g, "\n");
}

export function splitNotes(
    text: string,
    rule: SplitRule,
    options: { keepEmpty?: boolean } = {},
): DraftCard[] {
    const input = normalize(text);
    const keepEmpty = options.keepEmpty ?? false;
    if (!input.trim()) return [];
    const lines = input.split("\n");

    if (rule === "separator") {
        const hasBoundary = lines.some((line) => line.trim() === "---");
        if (!hasBoundary) {
            const card = cardFromLines(lines);
            return keepEmpty || !isBlank(card) ? [card] : [];
        }
        const chunks: string[][] = [[]];
        for (const line of lines) {
            if (line.trim() === "---") {
                chunks.push([]);
            } else {
                chunks[chunks.length - 1].push(line);
            }
        }
        const cards = chunks.map(cardFromLines);
        return keepEmpty ? cards : cards.filter((card) => !isBlank(card));
    }

    if (rule === "heading") {
        const cards: DraftCard[] = [];
        let title = "";
        let body: string[] = [];
        let open = false;

        const flush = () => {
            if (!open) return;
            const trimmed = trimBlankEdges(body);
            const card = { title: title.trim(), body: trimmed.join("\n") };
            if (!isBlank(card)) cards.push(card);
            body = [];
        };

        for (const line of lines) {
            const heading = /^(#{1,2})\s+(.*)$/.exec(line);
            if (heading) {
                flush();
                title = heading[2];
                open = true;
            } else {
                if (!open) {
                    title = "";
                    open = true;
                }
                body.push(line);
            }
        }
        flush();
        return cards;
    }

    if (rule === "paragraph") {
        const blocks: string[][] = [];
        let block: string[] = [];
        for (const line of lines) {
            if (line.trim() === "") {
                if (block.length) {
                    blocks.push(block);
                    block = [];
                }
            } else {
                block.push(line);
            }
        }
        if (block.length) blocks.push(block);
        return blocks.map(cardFromLines).filter((card) => !isBlank(card));
    }

    return [cardFromLines(lines)].filter((card) => !isBlank(card));
}

// MARK: Summaries and counts

export function firstLine(text: string): string {
    return (
        text
            .split("\n")
            .map((line) => line.trim())
            .find(Boolean) ?? ""
    );
}

export function stripMarkdown(line: string): string {
    return line
        .replace(/^#{1,6}\s+/, "")
        .replace(/^>\s?/, "")
        .replace(/^[-*+]\s+/, "")
        .replace(/^\d+\.\s+/, "")
        .replace(/\*\*(.+?)\*\*/g, "$1")
        .replace(/\*(.+?)\*/g, "$1")
        .replace(/`([^`]+)`/g, "$1")
        .replace(/\[([^\]]+)\]\([^)]*\)/g, "$1");
}

export function cardSummary(card: Card): { text: string; untitled: boolean } {
    const title = card.title.trim();
    if (title) return { text: title, untitled: false };
    const line = stripMarkdown(firstLine(card.body));
    if (line) return { text: line.slice(0, 80), untitled: false };
    return { text: "Empty card", untitled: true };
}

export function countWords(text: string): number {
    const tokens = text.trim().split(/\s+/);
    if (tokens.length === 1 && tokens[0] === "") return 0;
    return tokens.filter((token) => /[\p{L}\p{N}]/u.test(token)).length;
}

export function cardWords(card: Card): number {
    return countWords(`${card.title}\n${card.body}`);
}

export function deckWords(cards: Card[]): number {
    return cards.reduce((total, card) => total + cardWords(card), 0);
}

/** A comfortable presenting pace. */
export function speakingTime(words: number): string {
    if (words === 0) return "nothing to say yet";
    const seconds = (words / 150) * 60;
    if (seconds < 50) {
        return `about ${Math.max(5, Math.round(seconds / 5) * 5)} sec to say`;
    }
    const minutes = Math.round((seconds / 60) * 2) / 2;
    return `about ${minutes} min to say`;
}

/**
 * A rough chip, not a measurement. The helper knows the real answer for the
 * active card (`pane.canScroll`); this keeps every card honest enough to scan.
 */
export function estimateScrolls(card: Card): boolean {
    const charsPerLine = 38;
    let lines = 0;
    if (card.title.trim()) {
        lines += Math.max(1, Math.ceil(card.title.trim().length / (charsPerLine - 6)));
    }
    const bodyLines = card.body.split("\n");
    for (const line of bodyLines) {
        if (!line.trim()) {
            lines += 0.5;
            continue;
        }
        lines += Math.max(1, Math.ceil(line.trim().length / charsPerLine));
    }
    return lines > 9;
}

export function hashString(value: string): string {
    let hash = 0x811c9dc5;
    for (let index = 0; index < value.length; index += 1) {
        hash ^= value.charCodeAt(index);
        hash = Math.imul(hash, 0x01000193);
    }
    return (hash >>> 0).toString(16);
}

export function previewKey(
    card: Card,
    width: number,
    scale: number,
    styleKey: string,
): string {
    return [card.id, width, scale, styleKey, hashString(`${card.title}\u0000${card.body}`)].join(
        "|",
    );
}

// MARK: Formatting toolbar

export type FormatAction =
    | "heading"
    | "bold"
    | "italic"
    | "bullets"
    | "numbered"
    | "quote"
    | "code";

export type TextEdit = {
    text: string;
    selectionStart: number;
    selectionEnd: number;
};

function wrapInline(
    text: string,
    start: number,
    end: number,
    marker: string,
): TextEdit {
    const selected = text.slice(start, end);
    const before = text.slice(0, start);
    const after = text.slice(end);

    if (selected && before.endsWith(marker) && after.startsWith(marker)) {
        const newBefore = before.slice(0, -marker.length);
        const newAfter = after.slice(marker.length);
        return {
            text: newBefore + selected + newAfter,
            selectionStart: newBefore.length,
            selectionEnd: newBefore.length + selected.length,
        };
    }

    return {
        text: before + marker + selected + marker + after,
        selectionStart: start + marker.length,
        selectionEnd: end + marker.length,
    };
}

type LineStyle = {
    prefix: string;
    matches: (line: string) => boolean;
    strip: (line: string) => string;
};

function lineStyle(action: FormatAction): LineStyle {
    switch (action) {
        case "heading":
            return {
                prefix: "## ",
                matches: (line) => /^#{2}\s/.test(line),
                strip: (line) => line.replace(/^#{2}\s/, ""),
            };
        case "bullets":
            return {
                prefix: "- ",
                matches: (line) => /^[-*+]\s/.test(line),
                strip: (line) => line.replace(/^[-*+]\s/, ""),
            };
        case "numbered":
            return {
                prefix: "1. ",
                matches: (line) => /^\d+\.\s/.test(line),
                strip: (line) => line.replace(/^\d+\.\s/, ""),
            };
        case "quote":
            return {
                prefix: "> ",
                matches: (line) => /^>\s?/.test(line),
                strip: (line) => line.replace(/^>\s?/, ""),
            };
        default:
            return {
                prefix: "",
                matches: () => false,
                strip: (line) => line,
            };
    }
}

function prefixLines(
    text: string,
    start: number,
    end: number,
    style: LineStyle,
): TextEdit {
    const lineStart = start === 0 ? 0 : text.lastIndexOf("\n", start - 1) + 1;
    const newlineAfter = text.indexOf("\n", end);
    const lineEnd = newlineAfter === -1 ? text.length : newlineAfter;
    const block = text.slice(lineStart, lineEnd);
    const contentLines = block.split("\n").filter((line) => line.trim() !== "");
    if (!contentLines.length) return { text, selectionStart: start, selectionEnd: end };

    const allStyled = contentLines.every((line) => style.matches(line));
    const nextBlock = block
        .split("\n")
        .map((line) => {
            if (!line.trim()) return line;
            if (allStyled) return style.strip(line);
            return style.prefix + style.strip(line);
        })
        .join("\n");

    const nextText =
        text.slice(0, lineStart) + nextBlock + text.slice(lineEnd);
    return {
        text: nextText,
        selectionStart: lineStart,
        selectionEnd: lineStart + nextBlock.length,
    };
}

export function applyFormat(
    text: string,
    start: number,
    end: number,
    action: FormatAction,
): TextEdit {
    const selected = text.slice(start, end);

    if (action === "bold") return wrapInline(text, start, end, "**");
    if (action === "italic") return wrapInline(text, start, end, "*");
    if (action === "code") {
        if (selected.includes("\n")) {
            const before = text.slice(0, start);
            const after = text.slice(end);
            const fence = "```\n";
            return {
                text: `${before}${fence}${selected}\n\`\`\`${after}`,
                selectionStart: start + fence.length,
                selectionEnd: start + fence.length + selected.length,
            };
        }
        return wrapInline(text, start, end, "`");
    }
    return prefixLines(text, start, end, lineStyle(action));
}
