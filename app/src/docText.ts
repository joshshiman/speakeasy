// What the document *looks* like while you type in it, without becoming a
// rich-text editor.
//
// The editor is a `<textarea>`, and it must stay one: the caret offset is the
// card offset (`document.ts`), and the pane follows the caret. A contenteditable
// would rewrite that contract.
//
// So the textarea's own text is painted transparent, and this module's output is
// drawn underneath it in the same font at the same size. Every segment carries
// the *exact same characters* in the same order — only the colour differs — so
// wrapping cannot diverge and the caret always sits on the glyph it belongs to.
// That is the whole trick, and the reason nothing here may change font weight,
// size or style: a bold `**` would move every following glyph.
//
// What it buys: the syntax recedes. `#`, `-`, `**` and `---` are still there,
// still editable, still the file — but they read as faint scaffolding around the
// words instead of as source code.

export type Segment = {
    text: string;
    /**
     * `mark` is syntax scaffolding: markers, fences, link targets.
     * `head` is the text of a heading line, which the pane draws larger.
     */
    kind: "text" | "mark" | "head";
};

const BLOCK_PREFIX = /^(#{1,6}[ \t]+|>[ \t]?|[-*+][ \t]+|\d+[.)][ \t]+)/;
const RULE = /^[ \t]*(-{3,}|\*{3,}|_{3,})[ \t]*$/;

function push(out: Segment[], text: string, kind: Segment["kind"]): void {
    if (!text) return;
    const last = out[out.length - 1];
    if (last && last.kind === kind) last.text += text;
    else out.push({ text, kind });
}

/** Marker runs, code fences, emphasis, and `[label](target)`. */
function inline(line: string, out: Segment[], kind: Segment["kind"]): void {
    let literal = "";
    let index = 0;

    const flush = () => {
        if (literal) {
            push(out, literal, kind);
            literal = "";
        }
    };

    while (index < line.length) {
        const char = line[index];

        if (char === "*" || char === "`" || char === "~") {
            let end = index;
            while (line[end] === char) end += 1;
            flush();
            push(out, line.slice(index, end), "mark");
            index = end;
            continue;
        }

        if (char === "[") {
            const close = line.indexOf("](", index);
            const end = close < 0 ? -1 : line.indexOf(")", close + 2);
            if (close > 0 && end > 0) {
                flush();
                push(out, "[", "mark");
                push(out, line.slice(index + 1, close), kind);
                push(out, "](", "mark");
                push(out, line.slice(close + 2, end), "mark");
                push(out, ")", "mark");
                index = end + 1;
                continue;
            }
        }

        literal += char;
        index += 1;
    }

    flush();
}

/**
 * The document as coloured spans. `segments(t).map(s => s.text).join("")` is
 * always `t` — the invariant the alignment depends on, and one the checks pin.
 */
export function segments(text: string): Segment[] {
    const out: Segment[] = [];
    const lines = text.split("\n");

    lines.forEach((line, index) => {
        if (index > 0) push(out, "\n", "text");

        if (RULE.test(line)) {
            push(out, line, "mark");
            return;
        }

        const prefix = BLOCK_PREFIX.exec(line);
        if (prefix) {
            const heading = prefix[0].startsWith("#");
            push(out, prefix[0], "mark");
            inline(line.slice(prefix[0].length), out, heading ? "head" : "text");
            return;
        }

        inline(line, out, "text");
    });

    return out;
}
