// The typed edge of the Swift helper protocol (PROTOCOL.md).
//
// One request in, exactly one response with the same id out. State arrives as
// `snapshot` events, never as a command's reply. A revision moves only when a
// mutation applied, so a rejected edit can never look like a save.
//
// The UI must open in a browser as well as inside Tauri. If Tauri is not
// present (or `?mock` is in the URL) this file swaps in a small in-memory
// helper with a fake deck and fake previews. Nothing here touches Tauri at
// import time.

import { parseDeck, serializeDeck } from "./document";

// MARK: Wire values

/** Mirrors Swift's JSONValue: flat, untyped on the wire, typed at the edges. */
export type JSONValue =
    | null
    | boolean
    | number
    | string
    | JSONValue[]
    | { [key: string]: JSONValue };

export type Card = {
    id: string;
    title: string;
    body: string;
};

/** A card's character range inside the deck's markdown source. */
export type CardSpan = {
    start: number;
    end: number;
};

export type Deck = {
    name: string;
    cards: Card[];
};

/** v1 raw values: 0 under camera, 1 bottom, 2 custom. */
export type SnapPosition = 0 | 1 | 2;

export type PaneState = {
    visible: boolean;
    position: SnapPosition;
    canScroll: boolean;
    autoScrolling: boolean;
    adjusting: boolean;
    hasNotch: boolean;
};

export type Snapshot = {
    revision: number;
    deck: Deck;
    deckPath: string | null;
    activeCardID: string | null;
    /** The whole deck as markdown source. Cards are derived from this. */
    text: string;
    /** Aligned with `deck.cards`: each card's UTF-16 range in `text`. */
    spans: CardSpan[];
    pane: PaneState;
    preferences: { [key: string]: JSONValue };
};

export type BridgeErrorCode =
    | "unknownCommand"
    | "missingArgument"
    | "cardNotFound"
    | "staleRevision"
    | "fileUnreadable"
    | "importFailed"
    | "internalError";

export type BridgeError = {
    code: BridgeErrorCode;
    message: string;
};

export type BridgeRequest = {
    id: number;
    command: CommandName;
    args: JSONValue;
};

export type BridgeResponse = {
    id: number;
    ok: boolean;
    revision?: number;
    result?: JSONValue;
    error?: BridgeError;
};

export type BridgeEvent =
    | { event: "snapshot"; snapshot: Snapshot }
    | { event: "notice"; message: string }
    | { event: "openEditor" }
    /** The helper died or was killed. Carries why, so the UI can say it. */
    | { event: "exit"; reason: string; code: number | null };

// MARK: Commands

export type EmptyArgs = Record<string, never>;

export type CommandArgs = {
    snapshot: EmptyArgs;
    setActiveCard: { id: string };
    updateCard: { id: string; title: string; body: string };
    insertCard: { index: number; title: string; body: string };
    deleteCard: { id: string };
    /** `to` is the destination index after removal. */
    moveCard: { id: string; to: number };
    advance: { delta: number };
    showPane: { visible: boolean };
    placePane: { position: SnapPosition };
    scroll: { direction: number; lines: number };
    setPreference: { key: string; value: JSONValue };
    renameDeck: { name: string };
    newDeck: { name: string };
    openDeck: { path: string };
    importPowerPoint: { path: string };
    /** Replaces the whole document. The helper re-derives the cards. */
    setDeckText: { text: string };
    renderPreview: { cardId: string; width: number; scale: number };
    quit: EmptyArgs;
};

export type CommandName = keyof CommandArgs;

export type RenderPreviewResult = { path: string };

/** Every other command reports the revision that applied, when it has one. */
export type MutationResult = { revision: number | null };

export type CommandResult<K extends CommandName> = K extends "renderPreview"
    ? RenderPreviewResult
    : MutationResult;

export type BridgeMode = "tauri" | "mock";

export interface Bridge {
    readonly mode: BridgeMode;
    /** Attach the event stream. Safe to call more than once. */
    start(): Promise<void>;
    request<K extends CommandName>(
        command: K,
        args: CommandArgs[K],
    ): Promise<CommandResult<K>>;
    onEvent(handler: (event: BridgeEvent) => void): () => void;
    /** Turn a helper path into something an <img> can load. */
    imageUrl(path: string): string;
}

export class BridgeRequestError extends Error {
    readonly code: BridgeErrorCode;

    constructor(code: BridgeErrorCode, message: string) {
        super(message);
        this.name = "BridgeRequestError";
        this.code = code;
    }
}

/** The Rust command and event names. Change both sides together. */
export const BRIDGE_COMMAND = "bridge_request";
/** Rust emits these; see `EVENT_CHANNEL` / `EXIT_CHANNEL` in protocol.rs. */
export const BRIDGE_EVENT = "bridge://event";
export const BRIDGE_EXIT = "bridge://exit";

// MARK: Client

type Unsubscribe = () => void;

interface Transport {
    send(request: BridgeRequest): Promise<BridgeResponse>;
    subscribe(emit: (event: BridgeEvent) => void): Promise<Unsubscribe>;
    imageUrl(path: string): string;
}

class BridgeClient implements Bridge {
    readonly mode: BridgeMode;
    private readonly transport: Transport;
    private nextID = 1;
    private handlers = new Set<(event: BridgeEvent) => void>();
    private started: Promise<Unsubscribe> | null = null;

    constructor(transport: Transport, mode: BridgeMode) {
        this.transport = transport;
        this.mode = mode;
    }

    start(): Promise<void> {
        if (!this.started) {
            this.started = this.transport.subscribe((event) => {
                for (const handler of this.handlers) handler(event);
            });
        }
        return this.started.then(() => undefined);
    }

    async request<K extends CommandName>(
        command: K,
        args: CommandArgs[K],
    ): Promise<CommandResult<K>> {
        await this.start();
        const request: BridgeRequest = {
            id: this.nextID++,
            command,
            args: args as unknown as JSONValue,
        };
        const response = await this.transport.send(request);

        if (response.id !== request.id) {
            throw new BridgeRequestError(
                "internalError",
                `Response ${response.id} did not match request ${request.id}.`,
            );
        }
        if (!response.ok) {
            throw new BridgeRequestError(
                response.error?.code ?? "internalError",
                response.error?.message ?? "The pane rejected the command.",
            );
        }
        if (command === "renderPreview") {
            const result = response.result;
            if (
                result === null ||
                typeof result !== "object" ||
                Array.isArray(result) ||
                typeof result["path"] !== "string"
            ) {
                throw new BridgeRequestError(
                    "internalError",
                    "renderPreview did not return a path.",
                );
            }
            return { path: result["path"] } as CommandResult<K>;
        }
        return {
            revision:
                typeof response.revision === "number"
                    ? response.revision
                    : null,
        } as CommandResult<K>;
    }

    onEvent(handler: (event: BridgeEvent) => void): () => void {
        this.handlers.add(handler);
        return () => {
            this.handlers.delete(handler);
        };
    }

    imageUrl(path: string): string {
        return this.transport.imageUrl(path);
    }
}

function isInlineURL(path: string): boolean {
    return /^(data:|blob:|https?:|file:)/i.test(path);
}

function detectTauri(): boolean {
    if (typeof window === "undefined") return false;
    try {
        if (new URLSearchParams(window.location.search).has("mock")) return false;
    } catch {
        // No URL search in an unexpected environment; fall through.
    }
    const candidate = window as unknown as {
        __TAURI__?: unknown;
        __TAURI_INTERNALS__?: unknown;
    };
    return "__TAURI__" in candidate || "__TAURI_INTERNALS__" in candidate;
}

// MARK: Tauri transport

type InvokeFn = (
    command: string,
    args?: Record<string, unknown>,
) => Promise<unknown>;
type ConvertFileSrcFn = (filePath: string, protocol?: string) => string;
type ListenFn = <T>(
    event: string,
    handler: (event: { payload: T }) => void,
) => Promise<Unsubscribe>;

class TauriTransport implements Transport {
    private invoke: InvokeFn | null = null;
    private convert: ConvertFileSrcFn | null = null;
    private loading: Promise<void> | null = null;

    private async load(): Promise<void> {
        if (this.invoke && this.convert) return;
        if (!this.loading) {
            this.loading = import("@tauri-apps/api/core").then((core) => {
                this.invoke = core.invoke as unknown as InvokeFn;
                this.convert = core.convertFileSrc as unknown as ConvertFileSrcFn;
            });
        }
        await this.loading;
    }

    async subscribe(emit: (event: BridgeEvent) => void): Promise<Unsubscribe> {
        await this.load();
        const { listen } = await import("@tauri-apps/api/event");
        const subscribe = listen as unknown as ListenFn;
        const offEvent = await subscribe<BridgeEvent>(BRIDGE_EVENT, (event) => {
            emit(event.payload);
        });
        const offExit = await subscribe<{ reason?: string; code?: number | null }>(
            BRIDGE_EXIT,
            (event) => {
                emit({
                    event: "exit",
                    reason: event.payload?.reason ?? "The helper process stopped.",
                    code: event.payload?.code ?? null,
                });
            },
        );
        return () => {
            offEvent();
            offExit();
        };
    }

    async send(request: BridgeRequest): Promise<BridgeResponse> {
        await this.load();
        if (!this.invoke) {
            throw new BridgeRequestError(
                "internalError",
                "The desktop bridge is unavailable.",
            );
        }
        // Rust takes the command and args as separate arguments and owns the
        // request id on the helper side, so the client's id is echoed back here
        // rather than sent. The correlation check in `BridgeClient.request`
        // then still means something for the mock transport.
        const response = (await this.invoke(BRIDGE_COMMAND, {
            command: request.command,
            args: request.args ?? {},
        })) as Omit<BridgeResponse, "id">;
        return { ...response, id: request.id };
    }

    imageUrl(path: string): string {
        if (isInlineURL(path)) return path;
        return this.convert ? this.convert(path) : path;
    }
}

// MARK: Mock transport

const MOCK_CARD_IDS = [
    "11111111-1111-1111-1111-111111111111",
    "22222222-2222-2222-2222-222222222222",
    "33333333-3333-3333-3333-333333333333",
    "44444444-4444-4444-4444-444444444444",
];

const MOCK_CARDS: Card[] = [
    {
        id: MOCK_CARD_IDS[0],
        title: "Cash application, part 1",
        body: [
            "- Invoice arrives as a PDF",
            "- The agent extracts line items",
            "- **Leaves an audit trail** in watsonx",
            "",
            "Every step is visible to the client, not just the result.",
        ].join("\n"),
    },
    {
        id: MOCK_CARD_IDS[1],
        title: "Exceptions",
        body: [
            "> If extraction confidence is under 0.8, route to a human.",
            "",
            "The threshold is a **policy**, not a model setting. Change it in `governance.yaml`.",
            "",
            "## What the reviewer sees",
            "",
            "1. The original page",
            "2. The extracted fields",
            "3. The confidence for each one",
        ].join("\n"),
    },
    {
        id: MOCK_CARD_IDS[2],
        title: "Why this matters for the pilot",
        body: [
            "Most teams start with a demo that only shows the happy path. The demo looks great and teaches the room nothing about the work.",
            "",
            "The pilot should show the handoff. What happens when the agent is unsure? Who sees it? How long does it take? What does the audit trail look like a week later?",
            "",
            "That is the story this deck tells, one beat at a time. It is deliberately longer than the pane, so the presenter can keep reading while the audience looks at the slide.",
            "",
            "The point of a note like this is not to read it aloud. It is to hold the details you did not put on the slide, in the order you want to say them.",
            "",
            "Keep going. The pane scrolls when the card is longer than the glass.",
        ].join("\n"),
    },
    {
        id: MOCK_CARD_IDS[3],
        title: "",
        body: "",
    },
];

function cloneSnapshot(snapshot: Snapshot): Snapshot {
    return {
        ...snapshot,
        deck: {
            name: snapshot.deck.name,
            cards: snapshot.deck.cards.map((card) => ({ ...card })),
        },
        spans: snapshot.spans.map((span) => ({ ...span })),
        pane: { ...snapshot.pane },
        preferences: { ...snapshot.preferences },
    };
}

function readString(args: JSONValue, key: string): string | null {
    if (args === null || typeof args !== "object" || Array.isArray(args)) {
        return null;
    }
    const value = args[key];
    return typeof value === "string" ? value : null;
}

function readNumber(args: JSONValue, key: string): number | null {
    if (args === null || typeof args !== "object" || Array.isArray(args)) {
        return null;
    }
    const value = args[key];
    return typeof value === "number" && Number.isFinite(value) ? value : null;
}

function readBoolean(args: JSONValue, key: string): boolean | null {
    if (args === null || typeof args !== "object" || Array.isArray(args)) {
        return null;
    }
    const value = args[key];
    return typeof value === "boolean" ? value : null;
}

function escapeXML(value: string): string {
    return value
        .replace(/&/g, "&amp;")
        .replace(/</g, "&lt;")
        .replace(/>/g, "&gt;")
        .replace(/"/g, "&quot;")
        .replace(/'/g, "&apos;");
}

function wrapText(text: string, width: number): string[] {
    const words = text.split(/\s+/).filter(Boolean);
    const lines: string[] = [];
    let line = "";
    for (const word of words) {
        const next = line ? `${line} ${word}` : word;
        if (next.length > width && line) {
            lines.push(line);
            line = word;
        } else {
            line = next;
        }
    }
    if (line) lines.push(line);
    return lines;
}

/**
 * A believable stand-in for the Swift renderer. Same dark pane, same type
 * scale, so browser review looks like the product without pretending to be
 * the real renderer. Only the mock uses this.
 */
function mockPreview(card: Card, width: number): string {
    const height = Math.round(width * 0.62);
    const title = card.title.trim();
    const bodyLines = card.body
        .split("\n")
        .flatMap((line) => {
            const clean = line
                .replace(/^#{1,3}\s+/, "")
                .replace(/^>\s?/, "")
                .replace(/^[-*]\s+/, "• ")
                .replace(/^(\d+)\.\s+/, "$1. ")
                .replace(/\*\*(.+?)\*\*/g, "$1")
                .replace(/\*(.+?)\*/g, "$1")
                .replace(/`([^`]+)`/g, "$1")
                .replace(/\[([^\]]+)\]\([^)]*\)/g, "$1");
            if (!clean.trim()) return [""];
            return wrapText(clean, Math.round(width / 10.2));
        })
        .slice(0, 9);

    const titleLines = title ? wrapText(title, Math.round(width / 6.4)) : [];
    const parts: string[] = [];
    parts.push(
        `<svg xmlns="http://www.w3.org/2000/svg" width="${width * 2}" height="${height * 2}" viewBox="0 0 ${width} ${height}">`,
        `<defs><linearGradient id="glass" x1="0" y1="0" x2="0" y2="1">`,
        `<stop offset="0" stop-color="#232833"/><stop offset="1" stop-color="#1a1e25"/>`,
        `</linearGradient></defs>`,
        `<rect width="${width}" height="${height}" rx="12" fill="url(#glass)"/>`,
        `<rect x="0.5" y="0.5" width="${width - 1}" height="${height - 1}" rx="11.5" fill="none" stroke="#ffffff" stroke-opacity="0.10"/>`,
        `<rect x="${width * 0.1}" y="${height * 0.1}" width="20" height="2" rx="1" fill="#8fae63"/>`,
    );

    let y = height * 0.1 + 12;
    if (titleLines.length) {
        y += 10;
        for (const line of titleLines.slice(0, 2)) {
            parts.push(
                `<text x="${width * 0.1}" y="${y}" fill="#f3f1ea" font-family="IBM Plex Serif, Georgia, serif" font-size="${Math.max(14, width * 0.055)}" font-weight="600">${escapeXML(line)}</text>`,
            );
            y += Math.max(18, width * 0.072);
        }
        y += 5;
    }

    if (!title && bodyLines.every((line) => !line)) {
        parts.push(
            `<text x="${width * 0.1}" y="${Math.max(y + 6, height * 0.52)}" fill="#767d86" font-family="-apple-system, system-ui, sans-serif" font-size="${Math.max(10, width * 0.036)}" font-style="italic">Empty card</text>`,
        );
    } else {
        for (const line of bodyLines) {
            if (y > height - 18) {
                parts.push(
                    `<text x="${width * 0.1}" y="${height - 12}" fill="#767d86" font-family="-apple-system, system-ui, sans-serif" font-size="8">scrolls on the pane</text>`,
                );
                break;
            }
            if (line) {
                parts.push(
                    `<text x="${width * 0.1}" y="${y}" fill="#e6e3da" font-family="-apple-system, system-ui, sans-serif" font-size="${Math.max(8, width * 0.032)}">${escapeXML(line)}</text>`,
                );
            }
            y += Math.max(11, width * 0.04);
        }
    }

    parts.push("</svg>");
    return `data:image/svg+xml;charset=utf-8,${encodeURIComponent(parts.join(""))}`;
}

class MockTransport implements Transport {
    private snapshot: Snapshot = {
        revision: 7,
        deck: {
            name: "Q3 pilot walkthrough",
            cards: MOCK_CARDS.map((card) => ({ ...card })),
        },
        deckPath: "~/Documents/SpeakEasy Notes/Q3 pilot walkthrough.md",
        activeCardID: MOCK_CARD_IDS[0],
        text: "",
        spans: [],
        pane: {
            visible: false,
            position: 1,
            canScroll: false,
            autoScrolling: false,
            adjusting: false,
            hasNotch: true,
        },
        preferences: { fontSize: 17, tintAlpha: 0.78, autoFit: true },
    };

    private emit: ((event: BridgeEvent) => void) | null = null;

    async subscribe(emit: (event: BridgeEvent) => void): Promise<Unsubscribe> {
        this.emit = emit;
        queueMicrotask(() => {
            emit({ event: "snapshot", snapshot: this.current() });
        });
        return () => {
            this.emit = null;
        };
    }

    async send(request: BridgeRequest): Promise<BridgeResponse> {
        return Promise.resolve(this.apply(request));
    }

    imageUrl(path: string): string {
        return path;
    }

    private current(): Snapshot {
        // `text` is the file. The mock keeps cards and re-derives it, which is
        // exactly what the real helper does on every write.
        const document = serializeDeck(this.snapshot.deck.cards);
        this.snapshot.text = document.text;
        this.snapshot.spans = document.spans;
        return cloneSnapshot(this.snapshot);
    }

    private pushSnapshot(): void {
        this.emit?.({ event: "snapshot", snapshot: this.current() });
    }

    private notice(message: string): void {
        this.emit?.({ event: "notice", message });
    }

    private bump(): void {
        this.snapshot.revision += 1;
        this.pushSnapshot();
    }

    private success(request: BridgeRequest, result?: JSONValue): BridgeResponse {
        return {
            id: request.id,
            ok: true,
            revision: this.snapshot.revision,
            ...(result === undefined ? {} : { result }),
        };
    }

    private failure(
        request: BridgeRequest,
        code: BridgeErrorCode,
        message: string,
    ): BridgeResponse {
        return {
            id: request.id,
            ok: false,
            error: { code, message },
        };
    }

    private find(id: string | null): Card | undefined {
        if (!id) return undefined;
        return this.snapshot.deck.cards.find((card) => card.id === id);
    }

    private activateNeighbour(removedIndex: number): void {
        const cards = this.snapshot.deck.cards;
        const next = cards[Math.min(removedIndex, cards.length - 1)];
        this.snapshot.activeCardID = next ? next.id : null;
    }

    private apply(request: BridgeRequest): BridgeResponse {
        const args = request.args;
        switch (request.command) {
            case "snapshot": {
                this.pushSnapshot();
                return this.success(request);
            }

            case "setActiveCard": {
                const id = readString(args, "id");
                if (!id) {
                    return this.failure(
                        request,
                        "missingArgument",
                        "setActiveCard needs a card id.",
                    );
                }
                if (!this.find(id)) {
                    return this.failure(
                        request,
                        "cardNotFound",
                        `No card with id ${id}.`,
                    );
                }
                this.snapshot.activeCardID = id;
                this.bump();
                return this.success(request);
            }

            case "updateCard": {
                const id = readString(args, "id");
                const title = readString(args, "title");
                const body = readString(args, "body");
                if (!id || title === null || body === null) {
                    return this.failure(
                        request,
                        "missingArgument",
                        "updateCard needs id, title and body.",
                    );
                }
                const card = this.find(id);
                if (!card) {
                    return this.failure(
                        request,
                        "cardNotFound",
                        `No card with id ${id}.`,
                    );
                }
                card.title = title;
                card.body = body;
                this.bump();
                return this.success(request);
            }

            case "insertCard": {
                const index = readNumber(args, "index");
                const title = readString(args, "title");
                const body = readString(args, "body");
                if (index === null || title === null || body === null) {
                    return this.failure(
                        request,
                        "missingArgument",
                        "insertCard needs index, title and body.",
                    );
                }
                const cards = this.snapshot.deck.cards;
                const at = Math.max(0, Math.min(Math.round(index), cards.length));
                const card: Card = {
                    id: mockID(),
                    title,
                    body,
                };
                cards.splice(at, 0, card);
                // A new card is the one you want to fill in.
                this.snapshot.activeCardID = card.id;
                this.bump();
                return this.success(request);
            }

            case "deleteCard": {
                const id = readString(args, "id");
                const index = this.snapshot.deck.cards.findIndex(
                    (card) => card.id === id,
                );
                if (index < 0) {
                    return this.failure(
                        request,
                        "cardNotFound",
                        "That card is no longer in the deck.",
                    );
                }
                this.snapshot.deck.cards.splice(index, 1);
                if (this.snapshot.activeCardID === id) {
                    this.activateNeighbour(index);
                }
                this.bump();
                return this.success(request);
            }

            case "moveCard": {
                const id = readString(args, "id");
                const to = readNumber(args, "to");
                const cards = this.snapshot.deck.cards;
                const from = cards.findIndex((card) => card.id === id);
                if (from < 0) {
                    return this.failure(
                        request,
                        "cardNotFound",
                        "That card is no longer in the deck.",
                    );
                }
                if (to === null) {
                    return this.failure(
                        request,
                        "missingArgument",
                        "moveCard needs a destination.",
                    );
                }
                const [card] = cards.splice(from, 1);
                const destination = Math.max(
                    0,
                    Math.min(Math.round(to), cards.length),
                );
                cards.splice(destination, 0, card);
                this.bump();
                return this.success(request);
            }

            case "advance": {
                const delta = readNumber(args, "delta");
                if (delta === null) {
                    return this.failure(
                        request,
                        "missingArgument",
                        "advance needs a delta.",
                    );
                }
                const cards = this.snapshot.deck.cards;
                const current = cards.findIndex(
                    (card) => card.id === this.snapshot.activeCardID,
                );
                const next = Math.max(
                    0,
                    Math.min(current + Math.round(delta), cards.length - 1),
                );
                this.snapshot.activeCardID = cards[next]?.id ?? null;
                this.bump();
                return this.success(request);
            }

            case "showPane": {
                const visible = readBoolean(args, "visible");
                if (visible === null) {
                    return this.failure(
                        request,
                        "missingArgument",
                        "showPane needs visible.",
                    );
                }
                this.snapshot.pane.visible = visible;
                this.bump();
                return this.success(request);
            }

            case "placePane": {
                const position = readNumber(args, "position");
                if (position !== 0 && position !== 1 && position !== 2) {
                    return this.failure(
                        request,
                        "missingArgument",
                        "placePane needs a position of 0, 1 or 2.",
                    );
                }
                this.snapshot.pane.position = position;
                this.bump();
                return this.success(request);
            }

            case "scroll": {
                const lines = readNumber(args, "lines");
                if (lines === null) {
                    return this.failure(
                        request,
                        "missingArgument",
                        "scroll needs a line count.",
                    );
                }
                this.snapshot.pane.canScroll = true;
                this.bump();
                return this.success(request);
            }

            case "setPreference": {
                const key = readString(args, "key");
                if (!key) {
                    return this.failure(
                        request,
                        "missingArgument",
                        "setPreference needs a key.",
                    );
                }
                if (args === null || typeof args !== "object" || Array.isArray(args)) {
                    return this.failure(
                        request,
                        "missingArgument",
                        "setPreference needs a value.",
                    );
                }
                this.snapshot.preferences[key] = args["value"];
                this.bump();
                return this.success(request);
            }

            case "renameDeck": {
                const name = readString(args, "name");
                if (!name || !name.trim()) {
                    return this.failure(
                        request,
                        "missingArgument",
                        "A deck needs a name.",
                    );
                }
                this.snapshot.deck.name = name.trim();
                this.snapshot.deckPath = `~/Documents/SpeakEasy Notes/${name.trim()}.md`;
                this.bump();
                return this.success(request);
            }

            case "newDeck": {
                const name = readString(args, "name");
                if (!name || !name.trim()) {
                    return this.failure(
                        request,
                        "missingArgument",
                        "A new deck needs a name.",
                    );
                }
                this.snapshot.deck = { name: name.trim(), cards: [] };
                this.snapshot.deckPath = `~/Documents/SpeakEasy Notes/${name.trim()}.md`;
                this.snapshot.activeCardID = null;
                this.snapshot.pane.visible = false;
                this.bump();
                return this.success(request);
            }

            case "openDeck": {
                const path = readString(args, "path");
                if (!path) {
                    return this.failure(
                        request,
                        "missingArgument",
                        "openDeck needs a path.",
                    );
                }
                const name = path.split("/").pop()?.replace(/\.md$/i, "") ?? "Notes";
                this.snapshot.deck = {
                    name,
                    cards: [
                        {
                            id: mockID(),
                            title: "Imported deck",
                            body: "This deck came from disk.\n\nThe mock bridge has no file system, so the cards are a stand-in.",
                        },
                        {
                            id: mockID(),
                            title: "Second beat",
                            body: "- One idea\n- One line\n- One breath",
                        },
                    ],
                };
                this.snapshot.deckPath = path;
                this.snapshot.activeCardID = this.snapshot.deck.cards[0]?.id ?? null;
                this.bump();
                return this.success(request);
            }

            case "setDeckText": {
                const text = readString(args, "text");
                if (text === null) {
                    return this.failure(
                        request,
                        "missingArgument",
                        "setDeckText needs the document text.",
                    );
                }
                const previous = this.snapshot.deck.cards;
                // Ids are runtime-only and never written, so a re-parse may
                // hand them out again by position. Content is what identifies
                // a card, and content is what the preview cache hashes.
                this.snapshot.deck.cards = parseDeck(text).map(
                    (card, index) => ({
                        id: previous[index]?.id ?? mockID(),
                        title: card.title,
                        body: card.body,
                    }),
                );
                if (
                    !this.snapshot.deck.cards.some(
                        (card) => card.id === this.snapshot.activeCardID,
                    )
                ) {
                    this.snapshot.activeCardID =
                        this.snapshot.deck.cards[0]?.id ?? null;
                }
                this.bump();
                return this.success(request);
            }

            case "importPowerPoint": {
                const path = readString(args, "path");
                if (!path) {
                    return this.failure(
                        request,
                        "missingArgument",
                        "importPowerPoint needs a path.",
                    );
                }
                const file = path.split("/").pop() ?? path;
                const name = file.replace(/\.pptx$/i, "") || "Imported deck";
                const cards: Card[] = Array.from({ length: 8 }, (_, index) => ({
                    id: mockID(),
                    title: `Slide ${index + 1}`,
                    body:
                        index === 7
                            ? ""
                            : index === 3
                              ? "> These are speaker notes from the imported deck."
                              : `Notes for slide ${index + 1}.\n\n- A point from the slide\n- What to say next`,
                }));
                this.snapshot.deck = { name, cards };
                this.snapshot.deckPath = `~/Documents/SpeakEasy Notes/${name}.md`;
                this.snapshot.activeCardID = cards[0]?.id ?? null;
                this.bump();
                this.notice(`${file} · 8 slides · 6 with notes · 2 empty`);
                return this.success(request);
            }

            case "renderPreview": {
                const cardId = readString(args, "cardId");
                const width = readNumber(args, "width") ?? 340;
                const card = this.find(cardId);
                if (!card) {
                    return this.failure(
                        request,
                        "cardNotFound",
                        "That card is no longer in the deck.",
                    );
                }
                return this.success(request, {
                    path: mockPreview(card, Math.max(160, width)),
                });
            }

            case "quit": {
                return this.success(request);
            }

            default: {
                const exhaustive: never = request.command;
                return this.failure(
                    request,
                    "unknownCommand",
                    `Unknown command: ${String(exhaustive)}`,
                );
            }
        }
    }
}

let mockCounter = 0;

function mockID(): string {
    mockCounter += 1;
    const hex = mockCounter.toString(16).padStart(12, "0");
    return `99999999-9999-9999-9999-${hex}`;
}

// MARK: Singleton

const useTauri = detectTauri();

export const bridge: Bridge = useTauri
    ? new BridgeClient(new TauriTransport(), "tauri")
    : new BridgeClient(new MockTransport(), "mock");

/**
 * Ask for a fresh snapshot and resolve with the first one that arrives.
 * Used after a batch of inserts when the UI needs the ids the helper assigned.
 */
export function nextSnapshot(): Promise<Snapshot> {
    return new Promise<Snapshot>((resolve, reject) => {
        const off = bridge.onEvent((event) => {
            if (event.event === "snapshot") {
                off();
                resolve(event.snapshot);
            }
        });
        bridge.request("snapshot", {}).catch((error: unknown) => {
            off();
            reject(error);
        });
    });
}

export function isBridgeError(error: unknown): error is BridgeRequestError {
    return error instanceof BridgeRequestError;
}

export function bridgeErrorMessage(error: unknown): string {
    if (isBridgeError(error)) return error.message;
    if (error instanceof Error && error.message) return error.message;
    return "Something went wrong talking to the pane.";
}
