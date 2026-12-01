// MOCK ONLY. This file is not a second renderer for the app.
//
// In the desktop app a card is drawn by the Swift helper and `renderPreview`
// (PROTOCOL.md) answers with a PNG; the UI only ever shows that image. A
// browser has no helper, so the mock transport needs something to put in the
// <img>. This is that something: a stand-in that reads the documented subset
// (FORMAT.md, Sources/SpeakEasyRender/InlineMarkdown.swift) so a browser
// review shows roughly what the pane will show instead of raw markdown.
//
// It is deliberately approximate: no auto-fit, no real text measurement, no
// notch handling. When it disagrees with the pane, the pane is right. Only
// `bridge.ts` may import it, and only from the mock transport.

import type { Card } from "./bridge";

/** The pane's preview proportions, the same ones the canvas asks the helper for. */
const VIEW_W = 340;
const VIEW_H = 211;

const PAD_X = 32;
const PAD_TOP = 27;
const BOTTOM_BAND = 30;

type Traits = { bold: boolean; italic: boolean; code: boolean; link: boolean };

type Run = { text: string } & Traits;
type Word = { text: string; traits: Traits; spaceBefore: boolean };

function run(text: string, traits: Partial<Traits> = {}): Run {
    return {
        text,
        bold: traits.bold ?? false,
        italic: traits.italic ?? false,
        code: traits.code ?? false,
        link: traits.link ?? false,
    };
}

// MARK: Inline subset

/**
 * `code`, `**bold**`, `*italic*`, `***both***`, `[label](where)`.
 * Unbalanced markers stay literal, exactly as InlineMarkdown.swift promises —
 * notes are full of snake_case and stray asterisks.
 */
function parseInline(line: string): Run[] {
    const runs: Run[] = [];
    let literal = "";
    let index = 0;

    const flush = () => {
        if (literal) {
            runs.push(run(literal));
            literal = "";
        }
    };

    while (index < line.length) {
        const char = line[index];

        if (char === "`") {
            const close = line.indexOf("`", index + 1);
            if (close > index + 1) {
                flush();
                runs.push(run(line.slice(index + 1, close), { code: true }));
                index = close + 1;
                continue;
            }
        }

        if (char === "[") {
            const link = /^\[([^\]]+)\]\([^)\s]*\)/.exec(line.slice(index));
            if (link) {
                flush();
                for (const inner of parseInline(link[1])) {
                    runs.push({ ...inner, link: true });
                }
                index += link[0].length;
                continue;
            }
        }

        if (char === "*") {
            const emphasis = /^(\*{1,3})(\S(?:[\s\S]*?\S)?)\1/.exec(
                line.slice(index),
            );
            if (emphasis) {
                flush();
                const marks = emphasis[1].length;
                for (const inner of parseInline(emphasis[2])) {
                    runs.push({
                        ...inner,
                        bold: inner.bold || marks >= 2,
                        italic: inner.italic || marks !== 2,
                    });
                }
                index += emphasis[0].length;
                continue;
            }
        }

        literal += char;
        index += 1;
    }

    flush();
    return runs;
}

// MARK: Approximate metrics

const NARROW = " .,:;'’!|ijltrfI[]()";
const WIDE = "mwMW@%";

function charWidth(char: string, size: number, traits: Traits): number {
    if (traits.code) return size * 0.6;
    let factor = 0.5;
    if (NARROW.includes(char)) factor = 0.28;
    else if (WIDE.includes(char)) factor = 0.84;
    else if (char >= "A" && char <= "Z") factor = 0.62;
    else if (char >= "0" && char <= "9") factor = 0.56;
    if (traits.bold) factor *= 1.06;
    return factor * size;
}

function textWidth(text: string, size: number, traits: Traits): number {
    let width = 0;
    for (const char of text) width += charWidth(char, size, traits);
    return width;
}

function toWords(runs: Run[], size: number): Word[] {
    const words: Word[] = [];
    for (const piece of runs) {
        let space = false;
        for (const part of piece.text.split(/( +)/)) {
            if (!part) continue;
            if (/^ +$/.test(part)) {
                space = true;
                continue;
            }
            words.push({ text: part, traits: piece, spaceBefore: space });
            space = false;
        }
    }
    // A line never starts with a space.
    if (words.length) words[0].spaceBefore = false;
    void size;
    return words;
}

function wordWidth(word: Word, size: number): number {
    const lead = word.spaceBefore ? 0.28 * size : 0;
    return textWidth(word.text, size, word.traits) + lead;
}

function wrap(words: Word[], size: number, max: number): Word[][] {
    const lines: Word[][] = [];
    let line: Word[] = [];
    let width = 0;

    for (const word of words) {
        const next = wordWidth(word, size);
        if (line.length && width + next > max) {
            lines.push(line);
            line = [];
            width = 0;
            const trimmed = { ...word, spaceBefore: false };
            line.push(trimmed);
            width += wordWidth(trimmed, size);
            continue;
        }
        line.push(word);
        width += next;
    }

    if (line.length) lines.push(line);
    return lines;
}

// MARK: Blocks

type Block = {
    kind: "title" | "heading" | "paragraph" | "quote" | "bullet" | "number";
    level: number;
    size: number;
    weight: number;
    color: string;
    indent: number;
    marker: string | null;
    markerWidth: number;
    gapBefore: number;
    lineHeight: number;
    spaceAfter: number;
    words: Word[];
};

const BODY = 17;
const LINE = 22;

function escapeXML(value: string): string {
    return value
        .replace(/&/g, "&amp;")
        .replace(/</g, "&lt;")
        .replace(/>/g, "&gt;")
        .replace(/"/g, "&quot;")
        .replace(/'/g, "&apos;");
}

function trimTrailing(line: string): string {
    return line.replace(/[ \t]+$/, "");
}

function blockFor(line: string, blanks: number): Block | null {
    if (!line.trim()) return null;

    const indentText = line.slice(0, line.length - line.trimStart().length);
    let rest = line.trimStart().replace(/\t/g, "    ");
    const depth = Math.min(Math.floor(indentText.replace(/\t/g, "    ").length / 2), 6);
    const gap = blanks > 0 ? 9 : 0;

    if (rest.startsWith(">")) {
        const content = rest.replace(/^>\s?/, "");
        return {
            kind: "quote",
            level: 0,
            size: BODY,
            weight: 500,
            color: "rgba(243,241,234,0.72)",
            indent: BODY * 0.9,
            marker: null,
            markerWidth: 0,
            gapBefore: gap,
            lineHeight: LINE,
            spaceAfter: 9,
            words: toWords(parseInline(content), BODY),
        };
    }

    const hashes = /^(#{1,3})\s+/.exec(rest);
    if (hashes) {
        const level = hashes[1].length;
        const size = BODY * (level === 1 ? 0.94 : level === 2 ? 0.86 : 0.76);
        rest = rest.slice(hashes[0].length);
        return {
            kind: "heading",
            level,
            size,
            weight: 600,
            color: "#f3f1ea",
            indent: 0,
            marker: null,
            markerWidth: 0,
            gapBefore: blanks > 0 ? BODY * 0.42 : BODY * 0.3,
            lineHeight: size * 1.35,
            spaceAfter: size * 0.44,
            words: toWords(parseInline(rest), size),
        };
    }

    const bullet = /^[-*]\s+(.*)$/.exec(rest);
    if (bullet) {
        return {
            kind: "bullet",
            level: depth,
            size: BODY,
            weight: 500,
            color: "#e6e3da",
            indent: depth * BODY * 1.45,
            marker: "•",
            markerWidth: BODY * 0.9,
            gapBefore: gap,
            lineHeight: LINE,
            spaceAfter: 3,
            words: toWords(parseInline(bullet[1]), BODY),
        };
    }

    const numbered = /^(\d{1,3})\.\s+(.*)$/.exec(rest);
    if (numbered) {
        return {
            kind: "number",
            level: depth,
            size: BODY,
            weight: 500,
            color: "#e6e3da",
            indent: depth * BODY * 1.45,
            marker: `${numbered[1]}.`,
            markerWidth: BODY * 1.6,
            gapBefore: gap,
            lineHeight: LINE,
            spaceAfter: 3,
            words: toWords(parseInline(numbered[2]), BODY),
        };
    }

    return {
        kind: "paragraph",
        level: 0,
        size: BODY,
        weight: 500,
        color: "#e6e3da",
        indent: 0,
        marker: null,
        markerWidth: 0,
        gapBefore: gap,
        lineHeight: LINE,
        spaceAfter: 9,
        words: toWords(parseInline(rest), BODY),
    };
}

// MARK: Drawing

function tspan(word: Word, traits: Traits, color: string): string {
    const style: string[] = [];
    if (traits.bold) style.push('font-weight="700"');
    if (traits.italic) style.push('font-style="italic"');
    if (traits.code)
        style.push('font-family="ui-monospace, SFMono-Regular, Menlo, monospace"');
    if (traits.link) style.push('text-decoration="underline"');
    const fill = traits.code ? "#cfd8bf" : traits.link ? "#a8c47f" : color;
    return `<tspan ${style.join(" ")} fill="${fill}">${escapeXML(word.text)}</tspan>`;
}

function lineMarkup(line: Word[], color: string): string {
    let markup = "";
    for (const word of line) {
        if (word.spaceBefore) markup += " ";
        markup += tspan(word, word.traits, color);
    }
    return markup;
}

export type MockPreviewContext = { index: number; total: number };

/**
 * One card as a data-URL SVG at the pane's proportions. Mock only.
 */
export function mockPreview(
    card: Card,
    width: number,
    context: MockPreviewContext,
): string {
    const scale = Math.max(0.35, width / VIEW_W);
    const title = card.title.trim();
    const blocks: Block[] = [];

    if (title) {
        blocks.push({
            kind: "title",
            level: 0,
            size: BODY,
            weight: 600,
            color: "#f3f1ea",
            indent: 0,
            marker: null,
            markerWidth: 0,
            gapBefore: 0,
            lineHeight: BODY * 1.3,
            spaceAfter: 9,
            words: toWords(parseInline(title), BODY),
        });
    }

    let blanks = 0;
    for (const raw of card.body.split("\n")) {
        const line = trimTrailing(raw);
        if (!line.trim()) {
            blanks += 1;
            continue;
        }
        const block = blockFor(line, blocks.length ? blanks : 0);
        if (block) blocks.push(block);
        blanks = 0;
    }

    const bodyBottom = VIEW_H - BOTTOM_BAND;
    const text: string[] = [];
    const rules: string[] = [];
    let cursor = PAD_TOP;
    let overflow = false;

    for (const block of blocks) {
        if (overflow) break;
        cursor += block.gapBefore;
        const max =
            VIEW_W -
            PAD_X * 2 -
            block.indent -
            (block.marker ? block.markerWidth + BODY * 0.45 : 0);
        const lines = wrap(block.words, block.size, Math.max(40, max));
        const quoteTop = cursor;

        for (const line of lines) {
            if (cursor + block.lineHeight > bodyBottom) {
                overflow = true;
                break;
            }
            const baseline = cursor + block.size * 0.78;
            const x =
                PAD_X +
                block.indent +
                (block.marker ? block.markerWidth + BODY * 0.45 : 0);

            if (block.kind === "bullet" || block.kind === "number") {
                const markerX = PAD_X + block.indent;
                const align =
                    block.kind === "number"
                        ? markerX + block.markerWidth - BODY * 0.1
                        : markerX + BODY * 0.3;
                text.push(
                    `<text x="${align.toFixed(1)}" y="${baseline.toFixed(1)}" fill="#b9b5a9" font-family="-apple-system, BlinkMacSystemFont, system-ui, sans-serif" font-size="${block.size}" font-weight="500">${escapeXML(block.marker ?? "")}</text>`,
                );
            }

            text.push(
                `<text x="${x.toFixed(1)}" y="${baseline.toFixed(1)}" font-family="-apple-system, BlinkMacSystemFont, system-ui, sans-serif" font-size="${block.size.toFixed(1)}" font-weight="${block.weight}" fill="${block.color}">${lineMarkup(line, block.color)}</text>`,
            );
            cursor += block.lineHeight;
        }

        if (block.kind === "quote" && cursor > quoteTop) {
            rules.push(
                `<rect x="${(PAD_X + 2).toFixed(1)}" y="${(quoteTop + 3).toFixed(1)}" width="2" height="${(cursor - quoteTop - 6).toFixed(1)}" rx="1" fill="rgba(243,241,234,0.38)"/>`,
            );
        }

        cursor += block.spaceAfter;
    }

    // Page dots, like the pane's. Not enough room for them is not a problem a
    // preview should invent an answer to: they just go away.
    const dots: string[] = [];
    const total = Math.max(1, context.total);
    if (total <= 12) {
        const y = VIEW_H - 16;
        for (let index = 0; index < total; index += 1) {
            const active = index === Math.min(Math.max(context.index, 0), total - 1);
            dots.push(
                `<circle cx="${PAD_X + index * 10 + 2.5}" cy="${y}" r="2.5" fill="rgba(243,241,234,${active ? 0.95 : 0.32})"/>`,
            );
        }
    }

    const empty =
        !title && !card.body.trim()
            ? `<text x="${PAD_X}" y="${(PAD_TOP + 14).toFixed(1)}" fill="rgba(243,241,234,0.45)" font-family="-apple-system, system-ui, sans-serif" font-size="15" font-style="italic">Empty card</text>`
            : "";

    const fade = overflow
        ? `<rect x="0" y="${bodyBottom - 34}" width="${VIEW_W}" height="34" fill="url(#fade)"/>` +
          `<text x="${VIEW_W - PAD_X}" y="${bodyBottom - 8}" text-anchor="end" fill="rgba(243,241,234,0.62)" font-family="-apple-system, system-ui, sans-serif" font-size="10">more below</text>`
        : "";

    const parts = [
        `<svg xmlns="http://www.w3.org/2000/svg" width="${(VIEW_W * scale * 2).toFixed(0)}" height="${(VIEW_H * scale * 2).toFixed(0)}" viewBox="0 0 ${VIEW_W} ${VIEW_H}">`,
        `<defs>`,
        `<linearGradient id="glass" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#232833"/><stop offset="1" stop-color="#1a1e25"/></linearGradient>`,
        `<linearGradient id="fade" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#1a1e25" stop-opacity="0"/><stop offset="1" stop-color="#1a1e25" stop-opacity="0.96"/></linearGradient>`,
        `<clipPath id="body"><rect x="0" y="0" width="${VIEW_W}" height="${bodyBottom}"/></clipPath>`,
        `</defs>`,
        `<rect width="${VIEW_W}" height="${VIEW_H}" rx="12" fill="url(#glass)"/>`,
        `<rect x="0.5" y="0.5" width="${VIEW_W - 1}" height="${VIEW_H - 1}" rx="11.5" fill="none" stroke="#ffffff" stroke-opacity="0.10"/>`,
        `<rect x="${PAD_X}" y="${PAD_TOP - 15}" width="20" height="2" rx="1" fill="#8fae63"/>`,
        `<g clip-path="url(#body)">`,
        rules.join(""),
        text.join(""),
        empty,
        fade,
        `</g>`,
        dots.join(""),
        `</svg>`,
    ];

    return `data:image/svg+xml;charset=utf-8,${encodeURIComponent(parts.join(""))}`;
}
