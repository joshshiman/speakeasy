import type { BridgeMode, SnapPosition } from "./bridge";
import { Modal, Segmented } from "./ui";

type SettingsProps = {
    mode: BridgeMode;
    deckName: string;
    deckPath: string | null;
    position: SnapPosition;
    onPlace: (position: SnapPosition) => void;
    onRename: () => void;
    onClose: () => void;
};

export function Settings({
    mode,
    deckName,
    deckPath,
    position,
    onPlace,
    onRename,
    onClose,
}: SettingsProps) {
    return (
        <Modal title="Settings" onClose={onClose} width={560} className="settings-modal">
            <section className="settings-section" aria-labelledby="settings-pane">
                <div className="settings-section-title">
                    <h3 id="settings-pane">Pane</h3>
                </div>
                <div className="settings-row">
                    <div className="settings-row-label">
                        <span>Position</span>
                        <small>
                            Where the presenter notes sit over the screen. Custom keeps the
                            last dragged position.
                        </small>
                    </div>
                    <div className="settings-row-control">
                        <Segmented<SnapPosition>
                            label="Pane position"
                            value={position}
                            onChange={onPlace}
                            options={[
                                { value: 0, label: "Under camera" },
                                { value: 1, label: "Bottom" },
                                { value: 2, label: "Custom", disabled: true },
                            ]}
                        />
                    </div>
                </div>
                <p className="settings-note">
                    The pane is content-protected, so it does not appear in screen shares
                    or recordings.
                </p>
            </section>

            <section className="settings-section" aria-labelledby="settings-deck">
                <div className="settings-section-title">
                    <h3 id="settings-deck">Deck</h3>
                    <button type="button" className="link-button" onClick={onRename}>
                        Rename…
                    </button>
                </div>
                <div className="settings-row">
                    <div className="settings-row-label">
                        <span>{deckName}</span>
                        <small>One markdown file. Cards separated by ---.</small>
                    </div>
                </div>
                <div className="path-field" title={deckPath ?? "Not saved yet"}>
                    <span>{deckPath ?? "Not saved yet"}</span>
                </div>
            </section>

            <section className="settings-section" aria-labelledby="settings-appearance">
                <div className="settings-section-title">
                    <h3 id="settings-appearance">Appearance</h3>
                </div>
                <p className="settings-note">
                    Type scale, glass and tint live with the pane, where you can see the
                    result. They return in the settings pass rather than as controls that
                    pretend to work here.
                </p>
            </section>

            <section className="settings-section" aria-labelledby="settings-about">
                <div className="settings-section-title">
                    <h3 id="settings-about">About this build</h3>
                </div>
                <div className="settings-row">
                    <div className="settings-row-label">
                        <span>Card renderer</span>
                        <small>
                            {mode === "tauri"
                                ? "Swift helper. The canvas shows its PNGs."
                                : "Browser preview. A stand-in renderer is drawing the cards."}
                        </small>
                    </div>
                </div>
            </section>
        </Modal>
    );
}
