// Card previews are PNGs drawn by the Swift helper (PROTOCOL.md,
// renderPreview). The canvas and the focused editor both ask here, so a card
// is rendered once per (content, width, scale, style) and shared.

import { useEffect, useState } from "react";
import { bridge, type Card, type JSONValue } from "./bridge";
import { previewKey } from "./text";

const cache = new Map<string, string>();
const MAX_CACHE = 160;

function remember(key: string, url: string): void {
    cache.set(key, url);
    if (cache.size > MAX_CACHE) {
        const oldest = cache.keys().next();
        if (!oldest.done) cache.delete(oldest.value);
    }
}

/** The preferences that change the rendering itself. */
export function styleKey(preferences: { [key: string]: JSONValue }): string {
    const fontSize = preferences["fontSize"];
    const tintAlpha = preferences["tintAlpha"];
    const autoFit = preferences["autoFit"];
    return `${String(fontSize ?? "")}:${String(tintAlpha ?? "")}:${String(autoFit ?? "")}`;
}

export type PreviewState = {
    url: string | null;
    pending: boolean;
};

export function useCardPreview(
    card: Card,
    width: number,
    scale: number,
    style: string,
    enabled = true,
): PreviewState {
    const key = previewKey(card, width, scale, style);
    const [url, setURL] = useState<string | null>(() => cache.get(key) ?? null);
    const [pending, setPending] = useState(() => !cache.has(key));

    useEffect(() => {
        if (!enabled) return;
        const cached = cache.get(key);
        if (cached) {
            setURL(cached);
            setPending(false);
            return;
        }

        let live = true;
        setPending(true);
        bridge
            .request("renderPreview", {
                cardId: card.id,
                width,
                scale,
            })
            .then((result) => {
                const source = bridge.imageUrl(result.path);
                remember(key, source);
                if (live) {
                    setURL(source);
                    setPending(false);
                }
            })
            .catch(() => {
                if (live) setPending(false);
            });

        return () => {
            live = false;
        };
    }, [key, card.id, width, scale, enabled]);

    return { url, pending };
}
