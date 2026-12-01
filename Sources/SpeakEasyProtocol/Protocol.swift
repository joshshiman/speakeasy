import Foundation
import SpeakEasyLayout
import SpeakEasyModel

// The bridge between the Tauri shell and the helper process.
//
// Design rules, learned from v1's contract-level bugs:
//
//  1. Every request carries an `id` and gets exactly one response with that id.
//     No more correlating errors by message text.
//  2. Every response reports `revision` — the snapshot version *after* the
//     command was applied. A revision only moves when a mutation actually
//     applied, so a rejected edit can never look like a success.
//  3. Snapshots are events, not responses. State is broadcast when it changes,
//     never as the reply to a command.
//  4. Commands are few, named, and flat. Arguments are a JSON object.
//
//   request   {"id":12,"command":"updateCard","args":{"id":"…","title":"…","body":"…"}}
//   response  {"id":12,"ok":true,"revision":13}
//   failure   {"id":12,"ok":false,"error":{"code":"staleRevision","message":"…"}}
//   event     {"event":"snapshot","snapshot":{…}}

/// A JSON value, so command arguments can stay flat and untyped on the wire
/// while the Swift side still has one decoder.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null; return }
        if let value = try? container.decode(Bool.self) { self = .bool(value); return }
        if let value = try? container.decode(Double.self) { self = .number(value); return }
        if let value = try? container.decode(String.self) { self = .string(value); return }
        if let value = try? container.decode([JSONValue].self) { self = .array(value); return }
        if let value = try? container.decode([String: JSONValue].self) { self = .object(value); return }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    public var stringValue: String? { if case .string(let v) = self { return v }; return nil }
    public var doubleValue: Double? { if case .number(let v) = self { return v }; return nil }
    public var boolValue: Bool? { if case .bool(let v) = self { return v }; return nil }
    public var intValue: Int? { doubleValue.map { Int($0) } }
    public var objectValue: [String: JSONValue]? { if case .object(let v) = self { return v }; return nil }
}

/// The complete verb list. Sixteen, all named.
public enum CommandName: String, Codable, Sendable, CaseIterable {
    case snapshot          // {}                                   force a snapshot event
    case setActiveCard     // {"id":"…"}                            pane + editor follow this
    case updateCard        // {"id":"…","title":…,"body":…}
    case insertCard        // {"index":3,"title":…,"body":…}
    case deleteCard        // {"id":"…"}
    case moveCard          // {"id":"…","to":0}                     `to` is the destination index after removal
    case advance           // {"delta":1}                           next/previous, moves activeCard
    case showPane          // {"visible":true}
    case placePane         // {"position":0}                         SnapPosition raw value
    case scroll            // {"direction":1,"lines":3}
    case setPreference     // {"key":"tintAlpha","value":0.5}
    case renameDeck        // {"name":"Q3 demo"}
    case newDeck           // {"name":"Notes"}
    case openDeck          // {"path":"/Users/…/Notes.md"}
    case importPowerPoint  // {"path":"/Users/…/Deck.pptx"}
    case setDeckText       // {"text":"…"}                          the unified editor's save
    case renderPreview     // {"cardId":"…","width":420,"scale":2} → result {"path":"/tmp/…png"}
    case quit              // {}                                   save, then exit 0
}

/// A card's slice of the document source.
///
/// Offsets are **UTF-16 code units**, matching JavaScript string indexing and
/// `textarea.selectionStart` — not `Character` counts, which would drift by one
/// at the first flag emoji.
public struct CardSpan: Codable, Equatable, Sendable {
    public var start: Int
    public var end: Int

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }
}

public struct BridgeRequest: Codable, Equatable, Sendable {
    public var id: Int
    public var command: CommandName
    public var args: JSONValue

    public init(id: Int, command: CommandName, args: JSONValue = .object([:])) {
        self.id = id
        self.command = command
        self.args = args
    }
}

public struct BridgeError: Codable, Equatable, Sendable {
    public enum Code: String, Codable, Sendable {
        case unknownCommand
        case missingArgument
        case cardNotFound
        case staleRevision
        case fileUnreadable
        case importFailed
        case internalError
    }

    public var code: Code
    public var message: String

    public init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }
}

public struct BridgeResponse: Codable, Equatable, Sendable {
    public var id: Int
    public var ok: Bool
    /// Snapshot version after this command was applied. Omitted on failure.
    public var revision: Int?
    /// Command-specific payload. Only `renderPreview` uses it today.
    public var result: JSONValue?
    public var error: BridgeError?

    public init(id: Int, ok: Bool, revision: Int? = nil, result: JSONValue? = nil, error: BridgeError? = nil) {
        self.id = id
        self.ok = ok
        self.revision = revision
        self.result = result
        self.error = error
    }

    public static func success(id: Int, revision: Int) -> BridgeResponse {
        BridgeResponse(id: id, ok: true, revision: revision)
    }

    public static func success(id: Int, revision: Int, result: JSONValue) -> BridgeResponse {
        BridgeResponse(id: id, ok: true, revision: revision, result: result)
    }

    public static func failure(id: Int, _ error: BridgeError) -> BridgeResponse {
        BridgeResponse(id: id, ok: false, error: error)
    }
}

/// Pane facts the editor needs to draw its controls. Everything here is
/// read-only state; commands change it.
public struct PaneState: Codable, Equatable, Sendable {
    public var visible: Bool
    public var position: SnapPosition
    public var canScroll: Bool
    public var autoScrolling: Bool
    public var adjusting: Bool
    public var hasNotch: Bool

    public init(
        visible: Bool = false,
        position: SnapPosition = .underCamera,
        canScroll: Bool = false,
        autoScrolling: Bool = false,
        adjusting: Bool = false,
        hasNotch: Bool = false
    ) {
        self.visible = visible
        self.position = position
        self.canScroll = canScroll
        self.autoScrolling = autoScrolling
        self.adjusting = adjusting
        self.hasNotch = hasNotch
    }
}

/// The whole of what the editor renders from. If it isn't here, the editor
/// shouldn't know about it.
public struct Snapshot: Codable, Equatable, Sendable {
    /// Increments only when a mutation applied.
    public var revision: Int
    public var deck: Deck
    public var deckPath: String?
    public var activeCardID: UUID?
    public var pane: PaneState
    public var preferences: [String: JSONValue]
    /// The whole deck as markdown source — exactly what is on disk, and what the
    /// unified editor edits. Cards are derived from this text, not the other way
    /// round, so there is one document and no second representation of it.
    public var text: String
    /// Each card's slice of `text`, aligned by index with `deck.cards`.
    /// UTF-16 code units, so the editor can compare against `selectionStart`.
    public var spans: [CardSpan]

    public init(
        revision: Int = 0,
        deck: Deck = Deck(),
        deckPath: String? = nil,
        activeCardID: UUID? = nil,
        pane: PaneState = PaneState(),
        preferences: [String: JSONValue] = [:],
        text: String = "",
        spans: [CardSpan] = []
    ) {
        self.revision = revision
        self.deck = deck
        self.deckPath = deckPath
        self.activeCardID = activeCardID
        self.pane = pane
        self.preferences = preferences
        self.text = text
        self.spans = spans
    }

    public var activeCard: Card? { activeCardID.flatMap { deck[$0] } }
}

/// One-shot messages that are not state.
public struct BridgeEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case snapshot
        case notice      // "12 slides, 9 with notes"
        case openEditor  // menu bar item asked for the window
    }

    public var event: Kind
    public var snapshot: Snapshot?
    public var message: String?

    public init(_ kind: Kind, snapshot: Snapshot? = nil, message: String? = nil) {
        self.event = kind
        self.snapshot = snapshot
        self.message = message
    }
}
