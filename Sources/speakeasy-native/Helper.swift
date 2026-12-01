import AppKit
import CryptoKit
import Foundation
import SpeakEasyLayout
import SpeakEasyModel
import SpeakEasyPane
import SpeakEasyProtocol
import SpeakEasyRender
import SpeakEasyStore

/// The document, the pane, and the mapping between them.
///
/// Everything here runs on the main thread. The process's only other thread is
/// the stdin reader in `main.swift`, which does nothing but hand whole lines to
/// this class — so AppKit never sees a background call and the output stream
/// never has two writers.
final class Helper {

    /// Snapshots and notices, delivered on the main thread.
    var emit: ((BridgeEvent) -> Void)?

    private let store: Document
    private let pane: PaneController
    private let stateDirectory: URL

    private var preferences: [String: JSONValue]
    private var style = RenderStyle(
        fontSize: 17,
        textColor: NSColor(srgbRed: 0.96, green: 0.95, blue: 0.93, alpha: 1),
        shadow: true,
        design: .serif,
        weight: .medium
    )

    /// What the pane last showed, so a snapshot does not re-display a card the
    /// pane already has (which would reset its scroll on every keystroke).
    private var shownCardID: UUID?
    private var lastPaneState: PaneStatus
    /// The last state actually sent. A command that changed nothing must not
    /// produce a snapshot, or the editor re-renders, reports its caret back,
    /// and the helper answers with another identical snapshot — a loop that
    /// looks like a busy app and burns a core.
    private var lastSent: Snapshot?

    // MARK: - Lifecycle

    init(stateDirectory: URL) {
        self.stateDirectory = stateDirectory.standardizedFileURL
        self.store = Document(stateDirectory: stateDirectory)

        var preferences: [String: JSONValue] = [
            "fontSize": .number(17),
            "tintAlpha": .number(0.24),
            "autoFit": .bool(true),
        ]
        self.preferences = preferences

        self.pane = PaneController(style: style)
        self.pane.appearance.autoFit = true
        // Set before the callback is wired: it captures self.
        self.lastPaneState = self.pane.paneState
        self.pane.onStateChange = { [weak self] in self?.paneStateChanged() }

        // The last deck, if it is still there; otherwise a new one on disk. A
        // helper that booted into an unsaved document would lose the first
        // keystroke of a session to a save error.
        if let url = LastDeck.read(), FileManager.default.fileExists(atPath: url.path),
           (try? store.load(url: url)) != nil {
            // Loaded.
        } else {
            try? store.newUntitled(name: "Notes")
            LastDeck.write(store.snapshot.path)
        }

        preferences["fontSize"] = .number(Double(style.fontSize))
        showActiveCard()
    }

    // MARK: - Snapshot

    var snapshot: Snapshot {
        let document = store.snapshot
        let status = pane.paneState
        return Snapshot(
            revision: document.revision,
            deck: Deck(name: document.name, cards: document.cards),
            deckPath: document.path?.path,
            activeCardID: document.activeCardID,
            pane: PaneState(
                visible: status.visible,
                position: status.position,
                canScroll: status.canScroll,
                autoScrolling: status.autoScrolling,
                adjusting: status.adjusting,
                hasNotch: status.hasNotch
            ),
            preferences: preferences,
            text: document.text,
            spans: document.spans
        )
    }

    /// Send the state, or nothing when it is the state the shell already has.
    func broadcast(force: Bool = false) {
        let current = snapshot
        if !force, current == lastSent { return }
        lastSent = current
        emit?(BridgeEvent(.snapshot, snapshot: current))
    }

    /// Pane-driven changes (a drag starting, a snap, scrolling to the end) are
    /// state the editor draws from, so they are broadcast — but only when they
    /// actually changed, or `display()` would echo itself forever.
    private func paneStateChanged() {
        let now = pane.paneState
        guard now != lastPaneState else { return }
        lastPaneState = now
        broadcast()
    }

    /// Put the active card on the glass. Only when it is not already there.
    private func showActiveCard() {
        guard let id = store.snapshot.activeCardID,
              let card = store.snapshot.cards.first(where: { $0.id == id })
        else { return }
        let index = store.snapshot.cards.firstIndex(where: { $0.id == id }) ?? 0
        pane.display(card: card, style: style)
        pane.setCardPosition(index: index, count: store.snapshot.cards.count)
        shownCardID = id
        lastPaneState = pane.paneState
    }

    // MARK: - Commands

    func handle(_ request: BridgeRequest) -> BridgeResponse {
        do {
            return try apply(request)
        } catch let error as DocumentError {
            return failure(request, code(for: error), error.description)
        } catch let error as BridgeArgumentError {
            return failure(request, error.code, error.message)
        } catch {
            return failure(request, .internalError, "\(error)")
        }
    }

    private func apply(_ request: BridgeRequest) throws -> BridgeResponse {
        let args = request.args.objectValue ?? [:]

        switch request.command {
        case .snapshot:
            broadcast(force: true)

        case .setActiveCard:
            let id = try args.uuid("id")
            try store.setActiveCard(id: id)
            showActiveCard()
            broadcast()

        case .updateCard:
            let id = try args.uuid("id")
            try store.updateCard(
                id: id,
                title: try args.string("title"),
                body: try args.string("body")
            )
            showActiveCard()
            broadcast()

        case .insertCard:
            let index = try args.int("index")
            _ = try store.insertCard(
                at: index,
                title: try args.string("title"),
                body: try args.string("body")
            )
            showActiveCard()
            broadcast()

        case .deleteCard:
            try store.deleteCard(id: try args.uuid("id"))
            showActiveCard()
            broadcast()

        case .moveCard:
            try store.moveCard(id: try args.uuid("id"), to: try args.int("to"))
            showActiveCard()
            broadcast()

        case .advance:
            try advance(by: try args.int("delta"))

        case .showPane:
            if try args.bool("visible") { pane.show() } else { pane.hide() }
            lastPaneState = pane.paneState
            broadcast()

        case .placePane:
            let raw = try args.int("position")
            guard let position = SnapPosition(rawValue: raw) else {
                throw BridgeArgumentError(code: .missingArgument, message: "no snap position \(raw)")
            }
            pane.place(position: position)
            lastPaneState = pane.paneState
            broadcast()

        case .scroll:
            pane.scroll(direction: try args.int("direction"), lines: try args.int("lines"))
            lastPaneState = pane.paneState
            broadcast()

        case .setPreference:
            try setPreference(key: try args.string("key"), to: args["value"] ?? .null)
            broadcast()

        case .renameDeck:
            try store.setName(try args.string("name"))
            LastDeck.write(store.snapshot.path)
            broadcast()

        case .newDeck:
            try store.newUntitled(name: try args.string("name"))
            LastDeck.write(store.snapshot.path)
            shownCardID = nil
            showActiveCard()
            broadcast()

        case .openDeck:
            try store.load(url: URL(fileURLWithPath: try args.string("path")))
            LastDeck.write(store.snapshot.path)
            shownCardID = nil
            showActiveCard()
            broadcast()

        case .importPowerPoint:
            let path = try args.string("path")
            try importPowerPoint(at: URL(fileURLWithPath: path))
            broadcast()

        case .setDeckText:
            try store.replaceText(try args.string("text"))
            showActiveCard()
            broadcast()

        case .renderPreview:
            let id = try args.uuid("cardId")
            let width = CGFloat(try args.int("width"))
            let scale = CGFloat(try args.int("scale"))
            guard let card = store.snapshot.cards.first(where: { $0.id == id }) else {
                throw DocumentError.cardNotFound(id)
            }
            guard let path = Previewer.write(card: card, width: width, scale: scale,
                                             style: style) else {
                return failure(request, .internalError, "could not render the card")
            }
            return BridgeResponse.success(
                id: request.id,
                revision: store.snapshot.revision,
                result: .object(["path": .string(path.path)])
            )

        case .quit:
            try? store.save()
        }

        return BridgeResponse.success(id: request.id, revision: store.snapshot.revision)
    }

    private func advance(by delta: Int) throws {
        let cards = store.snapshot.cards
        guard !cards.isEmpty else { return }
        let current = cards.firstIndex { $0.id == store.snapshot.activeCardID } ?? 0
        let next = min(max(current + delta, 0), cards.count - 1)
        try store.setActiveCard(id: cards[next].id)
        showActiveCard()
        broadcast()
    }

    private func importPowerPoint(at url: URL) throws {
        let result = try PowerPointImport.import(url: url)
        try store.newUntitled(name: result.deck.name)
        for (index, card) in result.deck.cards.enumerated() {
            _ = try store.insertCard(at: index, title: card.title, body: card.body)
        }
        if let first = store.snapshot.cards.first {
            try? store.setActiveCard(id: first.id)
        }

        var summary = "\(result.slides) slides · \(result.withNotes) with notes"
        if result.empty > 0 { summary += " · \(result.empty) empty" }
        emit?(BridgeEvent(.notice, message: summary))
        if let warning = result.warnings.first {
            emit?(BridgeEvent(.notice, message: warning))
        }
    }

    private func failure(_ request: BridgeRequest,
                         _ code: BridgeError.Code,
                         _ message: String) -> BridgeResponse {
        BridgeResponse.failure(id: request.id, BridgeError(code, message))
    }

    // MARK: - Preferences

    /// The keys the appearance panel can move. Unknown keys are stored and
    /// ignored rather than rejected: a newer shell must not break an older
    /// helper, and the wire keeps preferences flat.
    private func setPreference(key: String, to value: JSONValue) throws {
        switch key {
        case "fontSize":
            guard let size = value.doubleValue, size >= 9, size <= 72 else { break }
            style.fontSize = CGFloat(size)
            showActiveCard()
        case "tintAlpha":
            guard let alpha = value.doubleValue, alpha >= 0, alpha <= 1 else { break }
            let tint = pane.appearance.tint.usingColorSpace(.sRGB) ?? pane.appearance.tint
            pane.appearance.tint = tint.withAlphaComponent(CGFloat(alpha))
        case "autoFit":
            guard let flag = value.boolValue else { break }
            pane.appearance.autoFit = flag
        case "autoScroll":
            guard let flag = value.boolValue else { break }
            if flag { pane.startAutoScroll() } else { pane.stopAutoScroll() }
        default:
            break
        }
        preferences[key] = value
    }

    // MARK: - Errors

    private func code(for error: DocumentError) -> BridgeError.Code {
        switch error {
        case .cardNotFound, .cardNotRepresentable: return .cardNotFound
        case .indexOutOfRange, .unreadable, .notWritable: return .fileUnreadable
        }
    }
}

// MARK: - Argument reading

/// A missing or mistyped argument is a caller bug with a name, not a crash.
struct BridgeArgumentError: Error {
    var code: BridgeError.Code
    var message: String
}

extension Dictionary where Key == String, Value == JSONValue {
    func string(_ key: String) throws -> String {
        guard let value = self[key]?.stringValue else {
            throw BridgeArgumentError(code: .missingArgument, message: "expected a string for \(key)")
        }
        return value
    }

    func int(_ key: String) throws -> Int {
        guard let value = self[key]?.intValue else {
            throw BridgeArgumentError(code: .missingArgument, message: "expected a number for \(key)")
        }
        return value
    }

    func bool(_ key: String) throws -> Bool {
        guard let value = self[key]?.boolValue else {
            throw BridgeArgumentError(code: .missingArgument, message: "expected a boolean for \(key)")
        }
        return value
    }

    func uuid(_ key: String) throws -> UUID {
        let text = try string(key)
        guard let value = UUID(uuidString: text) else {
            throw BridgeArgumentError(code: .missingArgument, message: "\(key) is not a UUID: \(text)")
        }
        return value
    }
}

// MARK: - Where the last deck was

/// A one-line breadcrumb, not a database. Losing it costs the user one file
/// chooser, so it can live in Application Support as plain text.
enum LastDeck {
    private static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("SpeakEasy/last-deck.txt")
    }

    static func read() -> URL? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }

    static func write(_ deck: URL?) {
        guard let deck else { return }
        let target = url
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? deck.path.write(to: target, atomically: true, encoding: .utf8)
    }
}

// MARK: - Previews

/// The canvas is never a second markdown renderer: it shows a PNG drawn by the
/// same renderer that draws the pane.
///
/// The proportions are the pane's, taken from the same `PaneLayout.arrangement`
/// the window uses, on a synthetic screen with no housing — a card is a card
/// wherever it is shown, and a preview must not grow a notch.
enum Previewer {
    /// The aspect the canvas lays out at (PaneGeometry's preview shape).
    static let aspect: CGFloat = 211.0 / 340.0

    static func write(card: Card, width: CGFloat, scale: CGFloat, style: RenderStyle) -> URL? {
        let width = max(80, width.rounded())
        let height = max(40, (width * aspect).rounded())
        let scale = min(max(1, scale), 3)
        let key = digest(card: card, width: width, scale: scale, style: style)

        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("speakeasy-previews", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(key).png")

        if FileManager.default.fileExists(atPath: url.path) { return url }

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width * scale),
            pixelsHigh: Int(height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: width, height: height)

        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        // `rep.size` is the point size and the context follows it, so the
        // bitmap is already at `scale` — scaling the context as well would
        // draw the card twice its size and clip it to the corner.
        draw(card: card, size: CGSize(width: width, height: height), style: style,
             context: context.cgContext)

        NSGraphicsContext.restoreGraphicsState()

        guard let data = rep.representation(using: .png, properties: [:]) else { return nil }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            return nil
        }
        return url
    }

    private static func draw(card: Card, size: CGSize, style: RenderStyle, context: CGContext) {
        let bounds = CGRect(origin: .zero, size: size)
        let radius: CGFloat = max(6, size.height * 0.055)

        // What the glass resolves to over a mid desktop. A preview cannot
        // refract anything, so it shows the pane's own surface rather than
        // pretending to be a window.
        let surface = NSColor(srgbRed: 0.13, green: 0.145, blue: 0.17, alpha: 1)
        let path = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius,
                          transform: nil)
        context.saveGState()
        context.addPath(path)
        context.setFillColor(surface.cgColor)
        context.fillPath()
        context.restoreGState()

        let screen = ScreenMetrics(frame: bounds, visibleFrame: bounds)
        let titleHeight = card.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? 0
            : RenderStyle.textHeight(of: style.titleFont())
        let arrangement = PaneLayout.arrangement(
            contentSize: size,
            screen: screen,
            bite: nil,
            padding: max(8, size.width * 0.075),
            titleHeight: titleHeight,
            dotsWidth: 0
        )

        let measured = CardRenderer.measure(
            card: card,
            width: arrangement.bodyRect.width,
            availableHeight: arrangement.bodyRect.height,
            style: style
        )

        context.saveGState()
        context.addPath(path)
        context.clip()
        CardRenderer.draw(
            measured,
            in: arrangement.bodyRect,
            titleRect: titleHeight > 0 ? arrangement.titleRect : nil,
            style: style,
            context: context
        )
        context.restoreGState()
    }

    /// Content-addressed, so typing in one card re-renders one card and a
    /// second session reuses the files the first one drew.
    private static func digest(card: Card, width: CGFloat, scale: CGFloat,
                               style: RenderStyle) -> String {
        let material = [
            card.title, card.body,
            String(format: "%.1fx%.1f", width, scale),
            String(format: "%.2f", style.fontSize),
            style.design.rawValue,
            String(format: "%.2f", style.lineSpacing),
        ].joined(separator: "\u{1F}")
        let hash = SHA256.hash(data: Data(material.utf8))
        return hash.prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
