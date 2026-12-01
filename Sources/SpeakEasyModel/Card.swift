import Foundation

/// One beat. What appears alone on the pane.
///
/// A card exists in memory with a stable identity so that reordering, undo and
/// in-flight edits never have to reason about array indices. The identity is
/// *not* written to disk — the file format stays plain markdown, so an edit in
/// any other app is still just an edit.
public struct Card: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var title: String
    public var body: String

    public init(id: UUID = UUID(), title: String = "", body: String = "") {
        self.id = id
        self.title = title
        self.body = body
    }

    /// True when the card has nothing to say yet. An empty card is legitimate:
    /// it is a beat you are about to fill, and it must survive a round-trip
    /// through disk (v1 dropped these).
    public var isEmpty: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// What the sidebar and canvas show when there is no title.
    public var displayTitle: String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty { return trimmedTitle }
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { return String(text.prefix(60)) }
        }
        return "Empty card"
    }
}

/// An ordered set of cards. Order *is* the presentation order.
public struct Deck: Hashable, Codable, Sendable {
    public var name: String
    public var cards: [Card]

    public init(name: String = "Untitled", cards: [Card] = []) {
        self.name = name
        self.cards = cards
    }

    public func index(of id: UUID) -> Int? {
        cards.firstIndex { $0.id == id }
    }

    public subscript(id: UUID) -> Card? {
        get { index(of: id).map { cards[$0] } }
        set {
            guard let index = index(of: id), let newValue else { return }
            cards[index] = newValue
        }
    }
}
