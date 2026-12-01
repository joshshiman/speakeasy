import Foundation
import SpeakEasyLayout
import SpeakEasyModel
import SpeakEasyProtocol

/// Locks the wire format. The Rust and TypeScript sides mirror these shapes by
/// hand, so the moment this suite goes red, they are wrong too.
enum ProtocolChecks {
    static func run() {
        checks.suite("protocol") {
            roundTripsRequest()
            encodesResponseShapes()
            decodesSnapshotEvent()
            rejectsMalformedRequest()
        }
    }

    private static func roundTripsRequest() {
        let request = BridgeRequest(
            id: 12,
            command: .updateCard,
            args: .object([
                "id": .string("11111111-1111-1111-1111-111111111111"),
                "title": .string("Cash application"),
                "body": .string("- Invoice arrives as PDF"),
            ])
        )

        let decoding = JSONDecoder()
        guard let data = try? encoder.encode(request),
              let back = try? decoding.decode(BridgeRequest.self, from: data) else {
            checks.check("request survives a round-trip", false)
            return
        }

        checks.check("request survives a round-trip", true)
        checks.equal("request id is preserved", back.id, 12)
        checks.equal("command name is flat on the wire", back.command, .updateCard)
        checks.equal("string argument is preserved",
                     back.args.objectValue?["title"]?.stringValue, "Cash application")

        let wire = String(data: data, encoding: .utf8) ?? ""
        checks.check("wire uses a flat command name, not a nested enum",
                     wire.contains("\"command\":\"updateCard\""))
    }

    private static func encodesResponseShapes() {
        let success = BridgeResponse.success(id: 7, revision: 13)
        let failure = BridgeResponse.failure(id: 8, BridgeError(.cardNotFound, "No card with that id"))

        guard let successData = try? encoder.encode(success),
              let failureData = try? encoder.encode(failure),
              let successJSON = try? JSONSerialization.jsonObject(with: successData) as? [String: Any],
              let failureJSON = try? JSONSerialization.jsonObject(with: failureData) as? [String: Any]
        else {
            checks.check("responses encode", false)
            return
        }

        checks.equal("success carries the applied revision", successJSON["revision"] as? Int, 13)
        checks.equal("success says ok", successJSON["ok"] as? Bool, true)
        checks.check("success omits the error key", successJSON["error"] == nil)
        checks.equal("failure says not ok", failureJSON["ok"] as? Bool, false)
        checks.check("failure omits the revision, so it can never look applied",
                     failureJSON["revision"] == nil)
        checks.equal("failure carries a code",
                     (failureJSON["error"] as? [String: Any])?["code"] as? String,
                     "cardNotFound")

        let withResult = BridgeResponse.success(
            id: 9, revision: 4,
            result: .object(["path": .string("/tmp/card-1.png")])
        )
        if let data = try? encoder.encode(withResult),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            checks.equal("result payload rides along on success",
                         (json["result"] as? [String: Any])?["path"] as? String,
                         "/tmp/card-1.png")
        } else {
            checks.check("result payload encodes", false)
        }
    }

    private static func decodesSnapshotEvent() {
        let json = """
        {"event":"snapshot","snapshot":{"revision":4,"deck":{"name":"Q3 demo","cards":[
        {"id":"11111111-1111-1111-1111-111111111111","title":"Cash application","body":"bullet"},
        {"id":"22222222-2222-2222-2222-222222222222","title":"","body":""}]},
        "deckPath":"/tmp/Notes.md","activeCardID":"11111111-1111-1111-1111-111111111111",
        "text":"# Cash application\\n\\nbullet\\n\\n---\\n\\n",
        "spans":[{"start":0,"end":26},{"start":32,"end":33}],
        "pane":{"visible":true,"position":0,"canScroll":false,"autoScrolling":false,
        "adjusting":false,"hasNotch":true},"preferences":{"fontSize":17}}}
        """

        guard let event = try? decoder().decode(BridgeEvent.self, from: Data(json.utf8)) else {
            checks.check("snapshot event decodes", false)
            return
        }

        checks.equal("event kind", event.event, .snapshot)
        checks.equal("revision", event.snapshot?.revision, 4)
        checks.equal("deck name", event.snapshot?.deck.name, "Q3 demo")
        checks.equal("cards survive, empty one included", event.snapshot?.deck.cards.count, 2)
        checks.equal("active card resolves", event.snapshot?.activeCard?.title, "Cash application")
        checks.equal("pane position maps to the v1 raw value",
                     event.snapshot?.pane.position, SnapPosition.underCamera)
        checks.equal("preference round-trips as a number",
                     event.snapshot?.preferences["fontSize"]?.doubleValue, 17)
        checks.equal("the document text is carried whole", event.snapshot?.text,
                     "# Cash application\n\nbullet\n\n---\n\n")
        checks.equal("one span per card, aligned by index", event.snapshot?.spans.count, 2)
        checks.equal("first span starts at the top", event.snapshot?.spans.first?.start, 0)
        checks.equal("second span closes at the end of the document",
                     event.snapshot?.spans.last?.end, 33)

        if let text = event.snapshot?.text, let span = event.snapshot?.spans.first {
            let utf16 = Array(text.utf16)
            let slice = String(decoding: utf16[span.start..<span.end], as: UTF16.self)
            checks.equal("slicing by UTF-16 offsets recovers the first card's source",
                         slice, "# Cash application\n\nbullet")
        }
    }

    private static func rejectsMalformedRequest() {
        let unknown = Data(#"{"id":1,"command":"teleport","args":{}}"#.utf8)
        checks.check("an unknown command fails to decode rather than being ignored",
                     (try? decoder().decode(BridgeRequest.self, from: unknown)) == nil)

        let missingId = Data(#"{"command":"snapshot","args":{}}"#.utf8)
        checks.check("a request without an id fails to decode",
                     (try? decoder().decode(BridgeRequest.self, from: missingId)) == nil)
    }

    private static func decoder() -> JSONDecoder { JSONDecoder() }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}
