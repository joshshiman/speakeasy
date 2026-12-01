import Foundation
import SpeakEasyModel

/// One deck, as a document: its text, the cards derived from it, where it lives
/// and what revision the world has been told about.
///
/// The document is the source of truth (PROTOCOL.md, DESIGN-FLOW.md). `text` is
/// the markdown; `cards` and `spans` are views of it, both produced from the
/// same string by `CardMarkdown`, so they cannot disagree. Every mutation here
/// follows the same four steps and no others:
///
/// 1. work out the new cards;
/// 2. decide whether that is actually a change — if not, return without
///    touching the file or the revision;
/// 3. write the new text to disk atomically;
/// 4. only then adopt it, bumping the revision by exactly one.
///
/// Because step 3 precedes step 4, a save that fails leaves the snapshot exactly
/// as it was, and a broken edit can never look applied. Because step 2 precedes
/// step 3, a rejected or redundant edit produces no write and no revision. Those
/// two orderings are the whole point of this type: v1 acknowledged edits it had
/// discarded (`editSeq`) and re-created deleted files from a starter deck
/// (`Model.swift:958-1004`), and both bugs are structural rather than
/// incidental.
public struct DocumentSnapshot: Equatable, Sendable {
    /// Monotonic. Moves by one for each mutation that applied, and for an
    /// explicit reload; never for a no-op and never for a throw.
    public var revision: Int
    /// The markdown, exactly as it is on disk. Cards are derived from this.
    public var text: String
    public var cards: [Card]
    /// Aligned by index with `cards`. UTF-16 code units (PROTOCOL.md).
    public var spans: [CardMarkdown.CardSpan]
    public var activeCardID: UUID?
    /// Where the document lives. `nil` only before the first `load` or
    /// `newUntitled`.
    public var path: URL?
    /// The deck's name: the file's basename, without extension.
    public var name: String

    public init(
        revision: Int = 0,
        text: String = "",
        cards: [Card] = [],
        spans: [CardMarkdown.CardSpan] = [],
        activeCardID: UUID? = nil,
        path: URL? = nil,
        name: String = "Untitled"
    ) {
        self.revision = revision
        self.text = text
        self.cards = cards
        self.spans = spans
        self.activeCardID = activeCardID ?? cards.first?.id
        self.path = path
        self.name = name
    }
}

public enum DocumentError: Error, CustomStringConvertible {
    /// The file exists (or should) but cannot be read: missing, unreadable,
    /// not a regular file, not valid UTF-8. Never answered with demo content.
    case unreadable(URL, underlying: String)
    /// The file could not be replaced. The old bytes are still there.
    case notWritable(URL, underlying: String)
    case cardNotFound(UUID)
    case indexOutOfRange(Int)
    /// The card cannot be written in the file format without being read back as
    /// something else — in practice an untitled card whose body starts with
    /// `# `. FORMAT.md rule 2 makes that first line a title, so the honest
    /// answer is to refuse rather than to hand back a card that differs from
    /// the one that was asked for. See the note on `updateCard`.
    case cardNotRepresentable(UUID, underlying: String)

    public var description: String {
        switch self {
        case let .unreadable(url, underlying):
            return "cannot read \(url.path): \(underlying)"
        case let .notWritable(url, underlying):
            return "cannot write \(url.path): \(underlying)"
        case let .cardNotFound(id):
            return "no card with id \(id.uuidString)"
        case let .indexOutOfRange(index):
            return "card index \(index) is out of range"
        case let .cardNotRepresentable(id, underlying):
            return "card \(id.uuidString) cannot be written: \(underlying)"
        }
    }
}

public final class Document {

    /// The immutable-in-practice view the shell renders. Replaced wholesale by
    /// each applied mutation, never mutated in place, so a snapshot handed out
    /// can never change under the caller.
    public private(set) var snapshot: DocumentSnapshot

    /// Where a deck with no home yet goes (`newUntitled`).
    private let stateDirectory: URL

    /// The `(size, mtime, inode)` of the file as *this process* last read or
    /// wrote it. `nil` means "nothing to compare against".
    private var stamp: DocumentFile.Stamp?

    // MARK: - Lifecycle

    public init(stateDirectory: URL) {
        self.stateDirectory = stateDirectory.standardizedFileURL
        let card = Card()
        let text = CardMarkdown.serialise([card])
        let (_, spans) = CardMarkdown.parseWithSpans(text)
        self.snapshot = DocumentSnapshot(
            revision: 0,
            text: text,
            cards: [card],
            spans: spans,
            activeCardID: card.id,
            path: nil,
            name: DeckNaming.fallback
        )
    }

    /// Read a deck. Does not create one.
    ///
    /// The text is adopted exactly as the file has it, BOM aside, rather than
    /// re-serialised: opening a file that another app wrote must not reformat
    /// it, and PROTOCOL.md promises the editor `text` is what is on disk. The
    /// first mutation canonicalises it (and writes).
    public func load(url: URL) throws {
        let read = try DocumentFile.read(url)
        let parsed = CardMarkdown.parseWithSpans(read.text)
        let cards = parsed.0.isEmpty ? [Card()] : parsed.0
        let path = url.standardizedFileURL
        snapshot = DocumentSnapshot(
            revision: snapshot.revision + 1,
            text: read.text,
            cards: cards,
            spans: aligned(parsed.1, to: cards.count),
            activeCardID: cards[0].id,
            path: path,
            name: DeckNaming.deckName(of: path)
        )
        stamp = read.stamp
    }

    /// A new, empty deck, on disk before this returns.
    ///
    /// One empty card, no invented prose: DESIGN-FLOW.md's "from scratch" is a
    /// blank card, not a demo. The name lives in the filename, so renaming the
    /// deck does not rewrite the first card.
    public func newUntitled(name: String) throws {
        do {
            try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        } catch {
            throw DocumentError.notWritable(stateDirectory, underlying: error.localizedDescription)
        }
        let path = DeckNaming.uniqueURL(for: name, in: stateDirectory)
        let card = Card()
        let text = CardMarkdown.serialise([card])
        let written = try DocumentFile.write(text, to: path)
        let (_, spans) = CardMarkdown.parseWithSpans(text)
        snapshot = DocumentSnapshot(
            revision: snapshot.revision + 1,
            text: text,
            cards: [card],
            spans: spans,
            activeCardID: card.id,
            path: path,
            name: DeckNaming.deckName(of: path)
        )
        stamp = written
    }

    /// Rename the file, keeping the document.
    ///
    /// The deck stays in whatever folder it is already in — renaming a deck
    /// should not move it — and the content is not rewritten, so the file's
    /// bytes, permissions and stamp are untouched. A name that sanitises to the
    /// current one is a no-op, including a bare change of case.
    public func setName(_ name: String) throws {
        let renamed = try target(forName: name)
        guard renamed != snapshot.path else { return }

        if let current = snapshot.path {
            try DocumentFile.move(current, to: renamed)
        } else {
            // A document that has never been on disk gets its first file here.
            let text = CardMarkdown.serialise(snapshot.cards)
            let written = try DocumentFile.write(text, to: renamed)
            let (_, spans) = CardMarkdown.parseWithSpans(text)
            snapshot.text = text
            snapshot.spans = aligned(spans, to: snapshot.cards.count)
            stamp = written
        }

        snapshot.path = renamed
        snapshot.name = DeckNaming.deckName(of: renamed)
        snapshot.revision += 1
        if stamp == nil { stamp = DocumentFile.stamp(at: renamed) }
    }

    // MARK: - The document

    /// Replace the whole document. The unified editor's `setDeckText`.
    ///
    /// Cards that did not change keep their identity, so typing in one card does
    /// not invalidate the selection or the canvas for every other card. Identical
    /// content — even re-sent in a different whitespace spelling that the format
    /// normalises away — is a no-op: no write, no revision.
    public func replaceText(_ text: String) throws {
        let parsed = CardMarkdown.parse(text)
        guard CardMarkdown.serialise(parsed) != CardMarkdown.serialise(snapshot.cards) else { return }

        let cards = preservingIdentities(parsed, from: snapshot.cards)
        let position = snapshot.cards.firstIndex { $0.id == snapshot.activeCardID } ?? 0
        let active = cards[min(max(position, 0), cards.count - 1)].id
        try apply(cards, active: active)
    }

    // MARK: - Cards

    /// Replace one card's title and body. The programmatic edit — renaming a
    /// card from the canvas rather than typing in it.
    ///
    /// The title and body are compared and stored in their canonical form, the
    /// form they will read back as. A card whose first body line would be read
    /// as a title (an untitled card starting with `# `) is refused with
    /// `cardNotRepresentable` rather than accepted and silently changed —
    /// FORMAT.md rule 2 makes that shape impossible to write, and v1's version
    /// of this bug is what made untitled cards grow titles. The way to write
    /// that shape is `replaceText`, where the document, not the card, decides
    /// what the line is.
    public func updateCard(id: UUID, title: String, body: String) throws {
        guard let index = snapshot.cards.firstIndex(where: { $0.id == id }) else {
            throw DocumentError.cardNotFound(id)
        }
        let card = try representable(Card(id: id, title: title, body: body))
        guard card.title != snapshot.cards[index].title || card.body != snapshot.cards[index].body else {
            return
        }
        var cards = snapshot.cards
        cards[index] = card
        try apply(cards, active: snapshot.activeCardID)
    }

    /// Insert a card at `index` (0…count). Returns its id, because the caller
    /// cannot know the UUID a successful insert assigned.
    public func insertCard(at index: Int, title: String, body: String) throws -> UUID {
        guard (0...snapshot.cards.count).contains(index) else {
            throw DocumentError.indexOutOfRange(index)
        }
        let card = try representable(Card(title: title, body: body))
        var cards = snapshot.cards
        cards.insert(card, at: index)
        try apply(cards, active: snapshot.activeCardID)
        return card.id
    }

    /// Remove a card. Deleting the last one leaves a fresh empty card: a deck
    /// always has at least one beat, so zero cards is not a state the pane can
    /// be handed.
    ///
    /// If the deleted card was active, the card that followed it becomes active
    /// — the presenter's place is kept, not reset to the top.
    public func deleteCard(id: UUID) throws {
        guard let index = snapshot.cards.firstIndex(where: { $0.id == id }) else {
            throw DocumentError.cardNotFound(id)
        }
        var cards = snapshot.cards
        cards.remove(at: index)

        var active = snapshot.activeCardID
        if active == id {
            if cards.isEmpty {
                let replacement = Card()
                cards = [replacement]
                active = replacement.id
            } else {
                active = cards[min(index, cards.count - 1)].id
            }
        }
        try apply(cards, active: active)
    }

    /// Move a card to `index`, where `index` is the destination **after**
    /// removal (PROTOCOL.md). Moving a card onto its own index is a no-op.
    public func moveCard(id: UUID, to index: Int) throws {
        guard let from = snapshot.cards.firstIndex(where: { $0.id == id }) else {
            throw DocumentError.cardNotFound(id)
        }
        guard snapshot.cards.indices.contains(index) else {
            throw DocumentError.indexOutOfRange(index)
        }
        guard from != index else { return }

        var cards = snapshot.cards
        let card = cards.remove(at: from)
        cards.insert(card, at: index)
        try apply(cards, active: snapshot.activeCardID)
    }

    /// Which card the pane shows. View state, not file content: it bumps the
    /// revision (the shell must re-render) but never writes.
    public func setActiveCard(id: UUID) throws {
        guard snapshot.cards.contains(where: { $0.id == id }) else {
            throw DocumentError.cardNotFound(id)
        }
        guard snapshot.activeCardID != id else { return }
        snapshot.activeCardID = id
        snapshot.revision += 1
    }

    // MARK: - Disk

    /// Whether someone else has changed the file since it was last read or
    /// written. `true` includes "it is gone", which is a change the caller may
    /// want to explain before the next keystroke re-creates it.
    ///
    /// This deliberately does not reload. The helper decides — usually by
    /// offering the new text — and calls `reload()` if the user says yes.
    public func externalChange() -> Bool {
        guard let path = snapshot.path else { return false }
        guard let current = DocumentFile.stamp(at: path) else { return true }
        guard let recorded = stamp else { return false }
        return current != recorded
    }

    /// Adopt the file as it is now. Always bumps the revision: the caller asked
    /// for a re-read, and the shell needs a snapshot for it.
    public func reload() throws {
        guard let path = snapshot.path else {
            throw DocumentError.unreadable(stateDirectory, underlying: "no document is open")
        }
        let read = try DocumentFile.read(path)
        let parsed = CardMarkdown.parseWithSpans(read.text)
        let cards = parsed.0.isEmpty ? [Card()] : parsed.0
        let position = snapshot.cards.firstIndex { $0.id == snapshot.activeCardID } ?? 0
        snapshot = DocumentSnapshot(
            revision: snapshot.revision + 1,
            text: read.text,
            cards: cards,
            spans: aligned(parsed.1, to: cards.count),
            activeCardID: cards[min(max(position, 0), cards.count - 1)].id,
            path: path,
            name: DeckNaming.deckName(of: path)
        )
        stamp = read.stamp
    }

    /// Write the in-memory document back to its path.
    ///
    /// Two jobs. It re-creates a file deleted underneath us, from the cards in
    /// memory — never from a starter deck — and it makes the file canonical
    /// after a load that adopted someone else's spelling. It refuses to run when
    /// the file has changed externally, because a blind `save()` is exactly how
    /// an external edit gets clobbered; the caller reloads or discards first.
    ///
    /// A save is not a mutation: unless it rewrote the text (canonicalisation),
    /// the revision does not move.
    public func save() throws {
        guard let path = snapshot.path else {
            throw DocumentError.notWritable(stateDirectory, underlying: "no document is open")
        }
        let text = CardMarkdown.serialise(snapshot.cards)

        if DocumentFile.exists(path) {
            if let read = try? DocumentFile.read(path) {
                if read.text == text {
                    // Already what we would write — including the case where
                    // another app canonicalised it first. Take the stamp, so it
                    // is not reported as an external change, and make the
                    // snapshot's text the file's text again.
                    stamp = read.stamp
                    adoptText(text)
                    return
                }
                if externalChange() {
                    throw DocumentError.notWritable(
                        path,
                        underlying: "the file changed on disk; reload or discard before saving"
                    )
                }
            }
        }

        stamp = try DocumentFile.write(text, to: path)
        adoptText(text)
    }

    /// The text, and spans that line up with it, without a revision. Only for
    /// spelling changes — the document's words are the same.
    private func adoptText(_ text: String) {
        guard snapshot.text != text else { return }
        let (_, spans) = CardMarkdown.parseWithSpans(text)
        snapshot.text = text
        snapshot.spans = aligned(spans, to: snapshot.cards.count)
    }

    // MARK: - Applying

    /// Adopt a set of cards: decide, write, then commit.
    ///
    /// Returns whether anything was applied. The order of the three guards is
    /// the contract — no change means no write and no revision; a throw from the
    /// write happens before the snapshot is touched, so a failed save cannot
    /// look applied.
    @discardableResult
    private func apply(_ newCards: [Card], active: UUID?) throws -> Bool {
        let cards = newCards.isEmpty ? [Card()] : newCards
        let text = CardMarkdown.serialise(cards)

        let contentChanged = text != CardMarkdown.serialise(snapshot.cards)
        let identityChanged = cards.map(\.id) != snapshot.cards.map(\.id)
        let activeID = cards.contains(where: { $0.id == active }) ? active : cards[0].id
        let activeChanged = activeID != snapshot.activeCardID
        guard contentChanged || identityChanged || activeChanged else { return false }

        var written: DocumentFile.Stamp?
        if contentChanged || identityChanged {
            guard let path = snapshot.path else {
                throw DocumentError.notWritable(
                    stateDirectory,
                    underlying: "no document is open; load or create one first"
                )
            }
            written = try DocumentFile.write(text, to: path)
        }

        let (_, spans) = CardMarkdown.parseWithSpans(text)
        snapshot = DocumentSnapshot(
            revision: snapshot.revision + 1,
            text: text,
            cards: cards,
            spans: aligned(spans, to: cards.count),
            activeCardID: activeID,
            path: snapshot.path,
            name: snapshot.name
        )
        if let written { stamp = written }
        return true
    }

    // MARK: - Small decisions

    /// Give each new card the id of the card it is, so a document edit is not a
    /// new deck. The shell keeps its selection, the pane does not remount, and
    /// the canvas does not flash — all of which would happen if `replaceText`
    /// handed back freshly minted UUIDs for the whole deck on every keystroke
    /// (the editor re-sends the document every ~400 ms).
    ///
    /// Content first, so a card that moved keeps its identity; then, when the
    /// card count is unchanged, the old id at the same position, so the card
    /// being *typed in* — the one card whose content necessarily does not
    /// match — keeps its identity too. A card deleted is an id gone; a card
    /// inserted is a new id; nothing else churns.
    private func preservingIdentities(_ cards: [Card], from previous: [Card]) -> [Card] {
        struct Content: Hashable {
            let title: String
            let body: String
        }

        var available: [Content: [Int]] = [:]
        for (index, card) in previous.enumerated() {
            available[Content(title: card.title, body: card.body), default: []].append(index)
        }

        var resolved = [UUID?](repeating: nil, count: cards.count)
        var consumed: Set<UUID> = []
        for (index, card) in cards.enumerated() {
            guard var candidates = available[Content(title: card.title, body: card.body)],
                  let match = candidates.first
            else { continue }
            candidates.removeFirst()
            available[Content(title: card.title, body: card.body)] = candidates
            resolved[index] = previous[match].id
            consumed.insert(previous[match].id)
        }

        if cards.count == previous.count {
            for index in cards.indices where resolved[index] == nil {
                let candidate = previous[index].id
                guard !consumed.contains(candidate) else { continue }
                resolved[index] = candidate
                consumed.insert(candidate)
            }
        }

        return cards.enumerated().map { index, card in
            guard let id = resolved[index] else { return card }
            return Card(id: id, title: card.title, body: card.body)
        }
    }

    /// A card in the form it will read back as, or a refusal.
    private func representable(_ card: Card) throws -> Card {
        let normalised = CardMarkdown.normalised(card)
        let back = CardMarkdown.parse(CardMarkdown.serialise([normalised]))
        guard back.count == 1, back[0].title == normalised.title, back[0].body == normalised.body else {
            throw DocumentError.cardNotRepresentable(
                card.id,
                underlying: "an untitled card cannot have a body whose first line starts with a markdown heading"
            )
        }
        return normalised
    }

    /// Where a rename should land. Same folder as the current file, or the
    /// state directory if there is no file yet.
    private func target(forName name: String) throws -> URL {
        let directory = snapshot.path?.deletingLastPathComponent() ?? stateDirectory
        if DocumentFile.exists(directory) == false {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                throw DocumentError.notWritable(directory, underlying: error.localizedDescription)
            }
        }
        return DeckNaming.uniqueURL(for: name, in: directory, avoiding: snapshot.path)
    }

    /// Spans are produced from the same string the cards are, so in practice
    /// this only trims or pads a bug — but a snapshot whose arrays disagree by
    /// one would make the editor slice the wrong card, so it is not left to
    /// chance.
    private func aligned(_ spans: [CardMarkdown.CardSpan], to count: Int) -> [CardMarkdown.CardSpan] {
        if spans.count == count { return spans }
        if spans.count > count { return Array(spans.prefix(count)) }
        let filler = spans.last ?? CardMarkdown.CardSpan(start: 0, end: 0)
        return spans + Array(repeating: filler, count: count - spans.count)
    }
}
