//! The typed mirror of `PROTOCOL.md`.
//!
//! The Swift side (`Sources/SpeakEasyProtocol/Protocol.swift`) is the reference
//! and `swift run SpeakEasyChecks protocol` fails the moment it drifts, so this
//! file is a transcription, not a design. Three rules it encodes:
//!
//!  1. every request carries an `id` and gets exactly one response with that id,
//!  2. `revision` appears only when a mutation applied, so a rejected edit can
//!     never be mistaken for a success,
//!  3. snapshots are events, never the reply to a command.
//!
//! Parsing is deliberately tolerant where the helper could grow a field
//! (`Snapshot`, `PaneState`, `Event`) and strict where a mistake is ours
//! (`Request`, `Card`, `BridgeError`). Dropping a whole snapshot because the
//! helper added a key would leave the canvas showing state that no longer
//! exists — the same class of silent staleness v1 kept losing typed text to.

use std::fmt;
use std::str::FromStr;

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

/// Webview event channel carrying `Event` objects.
pub const EVENT_CHANNEL: &str = "bridge://event";

/// Webview event channel carrying `HelperExit`, so a dead helper has a reason
/// the frontend can show instead of a window that stops responding.
pub const EXIT_CHANNEL: &str = "bridge://exit";

// MARK: - Commands

/// The eighteen verbs. Wire names are camelCase and are the contract.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Command {
    /// Force a `snapshot` event. No args.
    Snapshot,
    /// `id` — the card the pane shows and the editor focuses.
    SetActiveCard,
    /// `id`, `title`, `body` — replaces both fields atomically.
    UpdateCard,
    /// `index`, `title`, `body` — new card at `index`.
    InsertCard,
    /// `id` — removes it.
    DeleteCard,
    /// `id`, `to` — `to` is the destination index *after* removal.
    MoveCard,
    /// `delta` — `+1` / `-1`, moves the active card.
    Advance,
    /// `visible` — show/hide the pane window.
    ShowPane,
    /// `position` — snap to a position (`0` under camera, `1` bottom, `2` custom).
    PlacePane,
    /// `direction`, `lines` — scroll inside a long card.
    Scroll,
    /// `key`, `value` — appearance/behaviour preference.
    SetPreference,
    /// `name` — renames the file on disk.
    RenameDeck,
    /// `name` — creates and focuses a new deck.
    NewDeck,
    /// `path` — opens an existing markdown file.
    OpenDeck,
    /// `path` — `.pptx` becomes one card per slide.
    ImportPowerPoint,
    /// `text` — replaces the whole document. The unified editor's save; cards
    /// are re-derived from the text.
    SetDeckText,
    /// `cardId`, `width`, `scale` — writes a PNG of the card as the pane draws
    /// it; the reply's `result.path` points at it.
    RenderPreview,
    /// Save, then exit 0.
    Quit,
}

impl Command {
    /// All eighteen, in the order the protocol table lists them.
    pub const ALL: [Command; 18] = [
        Command::Snapshot,
        Command::SetActiveCard,
        Command::UpdateCard,
        Command::InsertCard,
        Command::DeleteCard,
        Command::MoveCard,
        Command::Advance,
        Command::ShowPane,
        Command::PlacePane,
        Command::Scroll,
        Command::SetPreference,
        Command::RenameDeck,
        Command::NewDeck,
        Command::OpenDeck,
        Command::ImportPowerPoint,
        Command::SetDeckText,
        Command::RenderPreview,
        Command::Quit,
    ];

    /// The name on the wire. Kept in step with the serde rename by a test.
    pub fn as_str(self) -> &'static str {
        match self {
            Command::Snapshot => "snapshot",
            Command::SetActiveCard => "setActiveCard",
            Command::UpdateCard => "updateCard",
            Command::InsertCard => "insertCard",
            Command::DeleteCard => "deleteCard",
            Command::MoveCard => "moveCard",
            Command::Advance => "advance",
            Command::ShowPane => "showPane",
            Command::PlacePane => "placePane",
            Command::Scroll => "scroll",
            Command::SetPreference => "setPreference",
            Command::RenameDeck => "renameDeck",
            Command::NewDeck => "newDeck",
            Command::OpenDeck => "openDeck",
            Command::ImportPowerPoint => "importPowerPoint",
            Command::SetDeckText => "setDeckText",
            Command::RenderPreview => "renderPreview",
            Command::Quit => "quit",
        }
    }

    pub fn from_wire(name: &str) -> Option<Command> {
        Command::ALL.iter().copied().find(|command| command.as_str() == name)
    }
}

impl fmt::Display for Command {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.as_str())
    }
}

/// A command name the frontend sent that is not in the protocol. Rejecting it
/// here means a typo surfaces as a fast, specific error instead of a five
/// second timeout on a request the helper quietly ignored.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UnknownCommand(pub String);

impl fmt::Display for UnknownCommand {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        let names = Command::ALL
            .iter()
            .map(|command| command.as_str())
            .collect::<Vec<_>>()
            .join(", ");
        write!(
            formatter,
            "unknown command {:?}; the protocol has {names}",
            self.0
        )
    }
}

impl std::error::Error for UnknownCommand {}

impl FromStr for Command {
    type Err = UnknownCommand;

    fn from_str(name: &str) -> Result<Self, Self::Err> {
        Command::from_wire(name).ok_or_else(|| UnknownCommand(name.to_string()))
    }
}

// MARK: - Request

/// One line on the helper's stdin.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request {
    pub id: u64,
    pub command: Command,
    #[serde(default = "empty_args")]
    pub args: Value,
}

impl Request {
    pub fn new(id: u64, command: Command, args: Value) -> Self {
        Self { id, command, args: normalize_args(args) }
    }

    pub fn to_line(&self) -> Result<String, serde_json::Error> {
        serde_json::to_string(self)
    }
}

fn empty_args() -> Value {
    Value::Object(Map::new())
}

/// Arguments are always a JSON object. A frontend that passes `null` (or
/// nothing) means "no arguments", not a malformed request.
pub fn normalize_args(args: Value) -> Value {
    match args {
        Value::Null => empty_args(),
        other => other,
    }
}

// MARK: - Response

/// Error codes, exactly the seven in the protocol. `Other` catches a code from
/// a newer helper without throwing away the response it came with.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ErrorCode {
    UnknownCommand,
    MissingArgument,
    CardNotFound,
    StaleRevision,
    FileUnreadable,
    ImportFailed,
    InternalError,
    #[serde(other)]
    Other,
}

impl fmt::Display for ErrorCode {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        let name = match self {
            ErrorCode::UnknownCommand => "unknownCommand",
            ErrorCode::MissingArgument => "missingArgument",
            ErrorCode::CardNotFound => "cardNotFound",
            ErrorCode::StaleRevision => "staleRevision",
            ErrorCode::FileUnreadable => "fileUnreadable",
            ErrorCode::ImportFailed => "importFailed",
            ErrorCode::InternalError => "internalError",
            ErrorCode::Other => "other",
        };
        formatter.write_str(name)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct BridgeError {
    pub code: ErrorCode,
    pub message: String,
}

impl fmt::Display for BridgeError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(formatter, "{}: {}", self.code, self.message)
    }
}

/// The reply to exactly one request. `revision` and `result` are optional on
/// the wire, and a failure never carries a revision.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Response {
    pub id: u64,
    pub ok: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub revision: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub result: Option<Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<BridgeError>,
}

impl Response {
    /// A success reply. `result` is only sent by `renderPreview` today.
    pub fn success(id: u64, revision: Option<i64>, result: Option<Value>) -> Self {
        Self { id, ok: true, revision, result, error: None }
    }

    pub fn failure(id: u64, code: ErrorCode, message: impl Into<String>) -> Self {
        Self {
            id,
            ok: false,
            revision: None,
            result: None,
            error: Some(BridgeError { code, message: message.into() }),
        }
    }

    /// One line for a log, never for the user.
    pub fn summary(&self) -> String {
        match (&self.error, self.revision) {
            (Some(error), _) => format!("failed ({error})"),
            (None, Some(revision)) => format!("ok at revision {revision}"),
            (None, None) => "ok".to_string(),
        }
    }
}

// MARK: - Events

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum EventKind {
    Snapshot,
    /// A one-shot human-readable line, e.g. "12 slides, 9 with notes".
    Notice,
    /// The menu bar item asked for the editor window.
    OpenEditor,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Event {
    pub event: EventKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub snapshot: Option<Snapshot>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

impl Event {
    pub fn snapshot(snapshot: Snapshot) -> Self {
        Self { event: EventKind::Snapshot, snapshot: Some(snapshot), message: None }
    }
}

// MARK: - Snapshot

/// One beat. The `id` is a UUID string; it lives in memory only, never on disk.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Card {
    pub id: String,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub body: String,
}

/// An ordered set of cards. Order *is* the presentation order.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(deny_unknown_fields)]
pub struct Deck {
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub cards: Vec<Card>,
}

/// Read-only pane facts. `position` is the v1 raw value: `0` under camera,
/// `1` bottom, `2` custom.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct PaneState {
    pub visible: bool,
    pub position: i32,
    pub can_scroll: bool,
    pub auto_scrolling: bool,
    pub adjusting: bool,
    pub has_notch: bool,
}

/// A card's slice of the document source. Offsets are UTF-16 code units,
/// matching JavaScript string indexing and `textarea.selectionStart` — not
/// `Character` counts, which drift at the first flag emoji.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CardSpan {
    pub start: u32,
    pub end: u32,
}

/// The whole of what the editor renders from.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Snapshot {
    /// Increments only when a mutation applied.
    pub revision: i64,
    pub deck: Deck,
    pub deck_path: Option<String>,
    /// Swift spells this key `activeCardID`, so the rename is explicit rather
    /// than derived.
    #[serde(rename = "activeCardID")]
    pub active_card_id: Option<String>,
    pub pane: PaneState,
    /// Open-ended by design: the helper owns which preferences exist.
    pub preferences: Map<String, Value>,
    /// The deck as markdown source — exactly what is on disk and what the
    /// unified editor edits. Cards are derived from this, not the other way
    /// round.
    pub text: String,
    /// Each card's slice of `text`, aligned by index with `deck.cards`.
    pub spans: Vec<CardSpan>,
}

impl Default for Snapshot {
    fn default() -> Self {
        Self {
            revision: 0,
            deck: Deck::default(),
            deck_path: None,
            active_card_id: None,
            pane: PaneState::default(),
            preferences: Map::new(),
            text: String::new(),
            spans: Vec::new(),
        }
    }
}

impl Snapshot {
    pub fn index_of(&self, card_id: &str) -> Option<usize> {
        self.deck.cards.iter().position(|card| card.id == card_id)
    }
}

// MARK: - Tests

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn there_are_exactly_eighteen_commands() {
        assert_eq!(Command::ALL.len(), 18);
        let mut names: Vec<&str> = Command::ALL.iter().map(|c| c.as_str()).collect();
        names.sort_unstable();
        names.dedup();
        assert_eq!(names.len(), 18, "command names must be unique");
    }

    #[test]
    fn every_command_name_matches_its_wire_name() {
        for command in Command::ALL {
            let encoded = serde_json::to_string(&command).expect("command serializes");
            assert_eq!(encoded, format!("\"{}\"", command.as_str()), "serde and as_str drifted");
            let decoded: Command = serde_json::from_str(&encoded).expect("command parses");
            assert_eq!(decoded, command);
            assert_eq!(command.to_string(), command.as_str());
        }
    }

    #[test]
    fn from_str_accepts_every_protocol_name_and_rejects_the_rest() {
        for command in Command::ALL {
            assert_eq!(command.as_str().parse::<Command>(), Ok(command));
        }
        for name in ["", "Snapshot", "updateCard ", "shortcut", "kill"] {
            let error = name.parse::<Command>().expect_err("must reject");
            assert_eq!(error.0, name);
            assert!(error.to_string().contains("unknown command"));
            assert!(error.to_string().contains("updateCard"));
        }
    }

    #[test]
    fn request_serializes_to_the_documented_shape() {
        let request = Request::new(
            12,
            Command::UpdateCard,
            json!({"id": "abc", "title": "t", "body": "b"}),
        );
        let line = request.to_line().expect("serializes");
        assert_eq!(
            line,
            r#"{"id":12,"command":"updateCard","args":{"body":"b","id":"abc","title":"t"}}"#
        );
        let decoded: Request = serde_json::from_str(&line).expect("parses");
        assert_eq!(decoded, request);
    }

    #[test]
    fn missing_args_become_an_empty_object_not_a_missing_field() {
        let decoded: Request = serde_json::from_str(r#"{"id":1,"command":"snapshot"}"#).unwrap();
        assert_eq!(decoded.args, json!({}));
        assert_eq!(Request::new(1, Command::Snapshot, Value::Null).args, json!({}));
    }

    #[test]
    fn request_rejects_unknown_fields() {
        let error = serde_json::from_str::<Request>(
            r#"{"id":1,"command":"quit","args":{},"text":"old-style"}"#,
        )
        .expect_err("must reject");
        assert!(error.to_string().contains("unknown field"));
    }

    #[test]
    fn responses_parse_with_and_without_revision_and_result() {
        let bare: Response = serde_json::from_str(r#"{"id":12,"ok":true,"revision":13}"#).unwrap();
        assert_eq!(bare, Response::success(12, Some(13), None));

        let with_result: Response = serde_json::from_str(
            r#"{"id":9,"ok":true,"revision":13,"result":{"path":"/tmp/card-1.png"}}"#,
        )
        .unwrap();
        assert_eq!(with_result.result.unwrap()["path"], "/tmp/card-1.png");

        let failure: Response = serde_json::from_str(
            r#"{"id":12,"ok":false,"error":{"code":"cardNotFound","message":"no such card"}}"#,
        )
        .unwrap();
        assert!(!failure.ok);
        assert_eq!(failure.revision, None, "a rejected edit must not carry a revision");
        assert_eq!(failure.error.as_ref().unwrap().code, ErrorCode::CardNotFound);
        assert_eq!(failure.summary(), "failed (cardNotFound: no such card)");
    }

    #[test]
    fn an_unrecognised_error_code_does_not_discard_the_response() {
        let response: Response = serde_json::from_str(
            r#"{"id":3,"ok":false,"error":{"code":"somethingNew","message":"m"}}"#,
        )
        .unwrap();
        assert_eq!(response.error.unwrap().code, ErrorCode::Other);
    }

    #[test]
    fn all_three_events_parse() {
        let snapshot: Event = serde_json::from_str(
            r#"{"event":"snapshot","snapshot":{"revision":1,"deck":{"name":"d","cards":[]}}}"#,
        )
        .unwrap();
        assert_eq!(snapshot.event, EventKind::Snapshot);
        assert!(snapshot.snapshot.is_some());

        let notice: Event =
            serde_json::from_str(r#"{"event":"notice","message":"12 slides, 9 with notes"}"#)
                .unwrap();
        assert_eq!(notice.event, EventKind::Notice);
        assert_eq!(notice.message.as_deref(), Some("12 slides, 9 with notes"));
        assert_eq!(notice.snapshot, None);

        let open: Event = serde_json::from_str(r#"{"event":"openEditor"}"#).unwrap();
        assert_eq!(open.event, EventKind::OpenEditor);
    }

    #[test]
    fn a_full_snapshot_parses() {
        let wire = r##"{
            "revision": 13,
            "deck": {
                "name": "Q3 demo",
                "cards": [
                    {"id": "11111111-1111-1111-1111-111111111111", "title": "Cash application", "body": "- Invoice arrives as PDF"}
                ]
            },
            "deckPath": "/Users/joshua/Documents/SpeakEasy Notes/Notes.md",
            "activeCardID": "11111111-1111-1111-1111-111111111111",
            "text": "# Cash application\n\n- Invoice arrives as PDF\n",
            "spans": [{"start": 0, "end": 38}],
            "pane": {"visible": true, "position": 1, "canScroll": false, "autoScrolling": false, "adjusting": false, "hasNotch": true},
            "preferences": {"fontSize": 17, "tintAlpha": 0.78, "autoFit": true}
        }"##;
        let snapshot: Snapshot = serde_json::from_str(wire).unwrap();
        assert_eq!(snapshot.revision, 13);
        assert_eq!(snapshot.deck.cards.len(), 1);
        assert_eq!(snapshot.deck.cards[0].title, "Cash application");
        assert_eq!(snapshot.pane.position, 1);
        assert!(snapshot.pane.has_notch);
        assert_eq!(snapshot.preferences["tintAlpha"], json!(0.78));
        assert_eq!(snapshot.text, "# Cash application\n\n- Invoice arrives as PDF\n");
        assert_eq!(snapshot.spans, vec![CardSpan { start: 0, end: 38 }]);
        assert_eq!(
            snapshot.index_of("11111111-1111-1111-1111-111111111111"),
            Some(0)
        );
    }

    #[test]
    fn spans_slice_the_document_text_and_stay_aligned_with_the_cards() {
        let wire = r##"{
            "revision": 1,
            "deck": {"name": "d", "cards": [
                {"id": "A", "title": "One", "body": ""},
                {"id": "B", "title": "", "body": "two ✓"}
            ]},
            "text": "# One\n\n---\n\ntwo ✓",
            "spans": [{"start": 0, "end": 5}, {"start": 12, "end": 17}]
        }"##;
        let snapshot: Snapshot = serde_json::from_str(wire).unwrap();
        assert_eq!(snapshot.spans.len(), snapshot.deck.cards.len());

        let utf16: Vec<u16> = snapshot.text.encode_utf16().collect();
        for (index, span) in snapshot.spans.iter().enumerate() {
            let slice = String::from_utf16(&utf16[span.start as usize..span.end as usize]).unwrap();
            let card = &snapshot.deck.cards[index];
            // The fragment re-parses to the same title and body once the
            // `# ` prefix and surrounding edges are accounted for.
            let expected = if card.title.is_empty() {
                card.body.clone()
            } else if card.body.is_empty() {
                format!("# {}", card.title)
            } else {
                format!("# {}\n\n{}", card.title, card.body)
            };
            assert_eq!(slice, expected, "span {index} does not cover its card");
        }
    }

    #[test]
    fn a_partial_snapshot_falls_back_to_defaults_instead_of_failing() {
        let snapshot: Snapshot = serde_json::from_str(r#"{"revision":4}"#).unwrap();
        assert_eq!(snapshot.revision, 4);
        assert!(snapshot.deck.cards.is_empty());
        assert_eq!(snapshot.pane, PaneState::default());
        assert_eq!(snapshot.active_card_id, None);
    }

    #[test]
    fn snapshot_round_trips_through_rust_and_keeps_the_swift_key_spelling() {
        let snapshot = Snapshot {
            revision: 2,
            active_card_id: Some("A".into()),
            pane: PaneState { visible: true, position: 2, ..PaneState::default() },
            ..Snapshot::default()
        };
        let encoded = serde_json::to_value(&snapshot).unwrap();
        assert_eq!(encoded["activeCardID"], json!("A"));
        assert_eq!(encoded["pane"]["canScroll"], json!(false));
        let decoded: Snapshot = serde_json::from_value(encoded).unwrap();
        assert_eq!(decoded, snapshot);
    }

    #[test]
    fn cards_reject_unknown_fields_and_default_empty_strings() {
        let card: Card = serde_json::from_str(r#"{"id":"A"}"#).unwrap();
        assert_eq!((card.title.as_str(), card.body.as_str()), ("", ""));
        assert!(serde_json::from_str::<Card>(r#"{"id":"A","extra":1}"#).is_err());
    }
}
