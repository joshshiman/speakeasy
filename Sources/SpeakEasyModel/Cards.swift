import Foundation

/// The card markdown layer. `FORMAT.md` is the specification; this file is the
/// only code that knows the on-disk shape of a card.
///
/// Everything here is pure and total: no file I/O, no encoding policy, no error
/// paths. Reading bytes off disk, deciding that invalid UTF-8 is a read error,
/// and turning a filename into a deck name all belong to the store. This layer
/// answers two questions — "what cards are in this text?" and "what text
/// represents these cards?" — and answers them so that a trip through disk and
/// back changes nothing.
///
/// ## Decisions this file pins (each one has a check in `CardsChecks`)
///
/// **A trailing separator is not a card; an interior one is.** A file that ends
/// on `---` (with nothing but the file terminator after it) has a phantom final
/// chunk, and that chunk is dropped: `"# a\n\n---\n"` is one card. A separator
/// with a real empty chunk between two others is an empty card and survives:
/// `"# a\n\n---\n\n---\n\n# b"` is three cards.
///
/// **A blank line after the last separator means there *is* a card there.** This
/// is what makes a deck whose last card is empty representable: the canonical
/// writer joins with `"\n\n---\n\n"` and appends `"\n"`, so a trailing empty card
/// leaves `"---\n\n\n"` at the end of the file. The reader can tell that apart
/// from a bare trailing separator (`"---\n"`), which has no blank line in it.
/// Without this, round-tripping a deck that ends on an empty card would silently
/// lose the card — the exact v1 failure, in a new place.
///
/// **An empty file is one empty card.** Zero cards is not representable, and a
/// deck with no cards gives the pane nothing to show. `serialise([])` is `""`,
/// which reads back as that one empty card; a deck of one empty card writes a
/// lone `"\n"`, which reads back the same way.
///
/// **A span is where a card sits, in UTF-16 code units.** `parseWithSpans` gives
/// the same cards as `parse` plus a `CardSpan` per card, indexing the text
/// exactly as it was handed in: a leading BOM skipped, and a CRLF terminator
/// still counting two units. The unit is the UTF-16 code unit, not the Swift
/// `Character` and not the UTF-8 byte, because the editor is a web textarea
/// whose `selectionStart`, `selectionEnd` and `slice` all count those. A flag
/// costs four of them; a `🙂` costs two; `é` written as `e` plus a combining
/// accent costs two. Each span's slice re-parses to that same card.
///
/// **BOM is stripped once, at the start of the text; CRLF becomes LF**, on read
/// and on write (rule 7, rule 8). A BOM anywhere else is ordinary text.
///
/// **Escaping is closed, not one-way.** Rule 5 says a body line matching
/// `^\s*---\s*$` is written as `\---` and a body line starting with `\---`
/// unescapes. Taken literally, that pair is not round-trip safe: a padded
/// separator line would lose its padding, and a body line that already began
/// with `\---` would lose a backslash on every save. So the escape is applied to
/// the dash run and the padding is kept: `"  ---  "` is written `"  \---  "`, and
/// a line that begins with backslashes followed by `---` gets one more backslash
/// (`"\---"` is written `"\\---"`). Reading removes exactly one. The canonical
/// case from FORMAT.md — a body line of `---` — is written exactly `\---`.
///
/// **The first line of a card is its title when it starts with `#`.** Per rule 2
/// one `#` and one space are consumed, so `# Foo` is the title `Foo` and `## Foo`
/// is the title `## Foo` (there is no space after the first `#`, so nothing is
/// consumed). `#Foo` is the title `#Foo`. The consequence, documented and pinned
/// below, is that an *untitled* card cannot have a body whose first line begins
/// with `#`: the format has nowhere to say "this first line is just a line".
/// A `#` line that is not first always stays in the body (rule 3).
///
/// **Edges are normalised, interiors are not** (rule 6). `serialise` trims blank
/// lines at the start and end of a body and flattens a title's newlines to
/// spaces; `parse` does the same, so the round trip is stable for every card the
/// app can produce. `normalised(_:)` is the canonical form, which is why the
/// total property is `parse(serialise(c)) == normalised(c)`.
public enum CardMarkdown {

    // MARK: - Split rules

    /// How "from my notes" turns pasted text into cards.
    public enum SplitRule: String, CaseIterable, Sendable {
        /// A line whose trimmed content is exactly `---` (rules 1–5 apply).
        case bySeparator
        /// A line starting with `#` starts a new card; the heading is its title.
        case byHeading
        /// A blank line followed by a non-blank line starts a new card.
        case byParagraph
        /// One card, the whole text as body.
        case single

        /// For the chooser in the paste sheet.
        public var label: String {
            switch self {
            case .bySeparator: return "By separator"
            case .byHeading: return "By heading"
            case .byParagraph: return "By paragraph"
            case .single: return "One card"
            }
        }
    }

    // MARK: - Reading

    /// Text to cards. Total: any string yields at least one card.
    public static func parse(_ text: String) -> [Card] {
        scanned(text).cards
    }

    /// Text to cards *and* the source range each card occupies, aligned by
    /// index. Slicing the source with a span gives the card's own fragment —
    /// its `# ` title line, its body, its internal blank lines, and nothing of
    /// the separators — so re-parsing that slice yields the same title and body.
    ///
    /// This is what the unified editor needs: text edits arrive as offsets, and
    /// the pane needs to know which card a caret is in without re-deriving it.
    ///
    /// For an empty card the span is zero-length (or exactly its whitespace), so
    /// `start == end` is a legitimate answer and the fragment re-parses to the
    /// same empty card.
    public static func parseWithSpans(_ text: String) -> ([Card], [CardSpan]) {
        let parsed = scanned(text)
        return (parsed.cards, parsed.spans)
    }

    /// Where one card sits in the text it was read from.
    ///
    /// Offsets are **UTF-16 code-unit offsets**, matching JavaScript string
    /// indexing and `textarea.selectionStart`: a flag or an emoji outside the
    /// BMP counts as two, a letter plus a combining accent as two. `end` is
    /// exclusive. They index the text exactly as it was passed in, bytes and
    /// all — a BOM is skipped, and a CRLF terminator still occupies two units in
    /// the offsets even though the card it belongs to is read with LF.
    public struct CardSpan: Codable, Equatable, Sendable {
        public var start: Int
        public var end: Int

        public init(start: Int, end: Int) {
            self.start = start
            self.end = end
        }

        /// Length in UTF-16 code units, like `String.prototype.length` in JS.
        public var length: Int { end - start }
    }

    // MARK: - Writing

    /// Cards to the canonical file text.
    ///
    /// `"# " + title + "\n\n" + body` for a titled card with a body, `body`
    /// alone when there is no title, cards joined with `"\n\n---\n\n"`, and one
    /// trailing newline.
    ///
    /// Two deliberate clarifications of that formula, both pinned by checks:
    /// a titled card whose body is empty writes a bare heading (`"# T\n"`, not
    /// `"# T\n\n\n"`) so that the file still ends on a single newline; and an
    /// empty deck writes `""` rather than a separator.
    public static func serialise(_ cards: [Card]) -> String {
        let chunks = cards.map { card -> String in
            let title = flattened(card.title)
            let body = escapedBody(card.body)
            guard !title.isEmpty else { return body }
            return body.isEmpty ? "# " + title : "# " + title + "\n\n" + body
        }
        guard !chunks.isEmpty else { return "" }
        return chunks.joined(separator: separatorBlock) + "\n"
    }

    /// The card as it will come back from disk: single-line title, BOM and CRLF
    /// gone, blank lines trimmed from the edges of the body, nothing else moved.
    /// The identity is preserved.
    public static func normalised(_ card: Card) -> Card {
        Card(id: card.id, title: flattened(card.title), body: canonicalBody(card.body))
    }

    // MARK: - Splitting pasted text

    /// "From my notes": the four rules from FORMAT.md.
    public static func split(_ text: String, rule: SplitRule) -> [Card] {
        switch rule {
        case .bySeparator:
            // Rules 1–5, i.e. exactly what a file would read as. Text with no
            // separator is a single chunk, so this already behaves as `single`.
            return parse(text)
        case .byHeading:
            return splittingByHeading(text)
        case .byParagraph:
            return splittingByParagraph(text)
        case .single:
            return [card(from: lines(of: text))]
        }
    }

    /// A heading line starts a new card and becomes its title. Text before the
    /// first heading is an untitled card of its own. Headings are the only thing
    /// consumed, so `#` characters below a heading stay in the body.
    private static func splittingByHeading(_ text: String) -> [Card] {
        var drafts: [(title: String, body: [String])] = []
        var title = ""
        var body: [String] = []

        func hasContent(_ title: String, _ body: [String]) -> Bool {
            !title.isEmpty || body.contains { !isBlank($0) }
        }

        for line in lines(of: text) {
            if let heading = titleText(of: line) {
                if hasContent(title, body) { drafts.append((title, body)) }
                title = heading
                body = []
            } else {
                body.append(line)
            }
        }
        if hasContent(title, body) { drafts.append((title, body)) }

        let cards = drafts.map { Card(title: $0.title, body: joined($0.body)) }
        return cards.isEmpty ? [Card()] : cards
    }

    /// A blank line followed by a non-blank line starts a new card. Blank lines
    /// are separators and are not part of any body, so this never yields an
    /// empty card; text with nothing in it at all still yields the one empty
    /// card, because a deck always has a card.
    private static func splittingByParagraph(_ text: String) -> [Card] {
        var paragraphs: [[String]] = []
        var current: [String] = []

        for line in lines(of: text) {
            if isBlank(line) {
                if !current.isEmpty {
                    paragraphs.append(current)
                    current = []
                }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty { paragraphs.append(current) }

        let cards = paragraphs.map { Card(title: "", body: joined($0)) }
        return cards.isEmpty ? [Card()] : cards
    }

    // MARK: - Lines

    private static let marker = "---"
    private static let separatorBlock = "\n\n---\n\n"

    /// One line of the source, with where it sits in the source.
    ///
    /// `start` and `end` are UTF-16 code-unit offsets into the text as passed
    /// in; `end` is exclusive of the line terminator. `nextStart` is where the
    /// following line begins, which is not always `end + 1`: a CRLF terminator
    /// is two units.
    private struct SourceLine {
        var text: String
        var start: Int
        var end: Int
        var nextStart: Int
    }

    private struct Scanned {
        var cards: [Card]
        var spans: [CardSpan]
    }

    /// The one place lines are produced, so reading and offsetting can never
    /// disagree.
    ///
    /// A leading BOM is skipped (and counted, so offsets still index the text
    /// that was passed in). The file terminator is removed before the scan so
    /// that "nothing after the separator" (no line at all) and "a blank line
    /// after the separator" can be told apart — see the phantom-chunk note on
    /// this type. Line terminators are `\r\n`, `\r` and `\n`, all accepted
    /// (rule 7) and counted correctly in UTF-16 units, which is why the scan
    /// cannot run on the LF-normalised string.
    private static func scanning(_ text: String) -> [SourceLine] {
        var scalars = Array(text.unicodeScalars)
        var units = 0
        if let first = scalars.first, first.value == 0xFEFF {
            scalars.removeFirst()
            units = 1
        }
        // One file terminator, so that "nothing after the separator" and "a
        // blank line after the separator" stay distinguishable.
        if scalars.count >= 2, scalars[scalars.count - 2].value == 0x0D, scalars[scalars.count - 1].value == 0x0A {
            scalars.removeLast(2)
        } else if let last = scalars.last, last.value == 0x0A || last.value == 0x0D {
            scalars.removeLast()
        }
        guard !scalars.isEmpty else { return [] }

        // Scanned over scalars, not Characters: a CRLF pair is a single
        // Character, so a Character-wise scan never sees a line break in a file
        // that came from Windows, and a flag is two scalars but four UTF-16
        // units, which is the count the editor needs.
        var lines: [SourceLine] = []
        var lineStart = units
        var buffer = ""
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar.value == 0x0A || scalar.value == 0x0D {
                var advance = 1
                if scalar.value == 0x0D, index + 1 < scalars.count, scalars[index + 1].value == 0x0A {
                    advance = 2
                }
                lines.append(SourceLine(text: buffer, start: lineStart, end: units, nextStart: units + advance))
                units += advance
                lineStart = units
                buffer = ""
                index += advance
            } else {
                buffer.unicodeScalars.append(scalar)
                units += scalar.utf16.count
                index += 1
            }
        }
        lines.append(SourceLine(text: buffer, start: lineStart, end: units, nextStart: units))
        return lines
    }

    private static func lines(of text: String) -> [String] {
        scanning(text).map(\.text)
    }

    /// BOM stripped from the front, CRLF and lone CR folded to LF. Nothing else.
    ///
    /// The replacement is unconditional on purpose: in Swift a CRLF pair is a
    /// single `Character`, so a "does this contain a CR?" guard written with
    /// Character equality silently misses every CRLF file.
    private static func normalisedText(_ text: String) -> String {
        var text = text
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func isBlank(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Rule 1: a boundary is a line whose trimmed content is exactly `---`.
    /// Nothing else — not `***`, not `___`, not `----`.
    private static func isBoundary(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces) == marker
    }

    /// Chunks the source into cards, keeping each card's own range.
    private static func scanned(_ text: String) -> Scanned {
        var groups: [[SourceLine]] = []
        var groupStarts: [Int] = []
        var current: [SourceLine] = []
        var currentStart = text.hasPrefix("\u{FEFF}") ? 1 : 0

        for line in scanning(text) {
            if isBoundary(line.text) {
                groups.append(current)
                groupStarts.append(currentStart)
                current = []
                currentStart = line.nextStart
            } else {
                current.append(SourceLine(text: unescaped(line.text),
                                         start: line.start,
                                         end: line.end,
                                         nextStart: line.nextStart))
            }
        }
        groups.append(current)
        groupStarts.append(currentStart)

        // A separator at the end of the file leaves a chunk with no lines in
        // it. That is a phantom, not a card. A chunk with a blank line in it is
        // a real (empty) card and is kept — see the trailing-empty-card note on
        // this type.
        if groups.count > 1, groups[groups.count - 1].isEmpty {
            groups.removeLast()
            groupStarts.removeLast()
        }

        var cards: [Card] = []
        var spans: [CardSpan] = []
        for (index, group) in groups.enumerated() {
            let kept = trimmingBlankEdges(group)
            cards.append(card(from: kept.map(\.text)))
            let start = kept.first?.start ?? groupStarts[index]
            let end = kept.last?.end ?? start
            spans.append(CardSpan(start: start, end: end))
        }
        return Scanned(cards: cards, spans: spans)
    }

    private static func splitLead(_ line: String) -> (lead: Substring, rest: Substring) {
        guard let index = line.firstIndex(where: { $0 != " " && $0 != "\t" }) else {
            return (line[...], line[line.endIndex...])
        }
        return (line[..<index], line[index...])
    }

    /// Rule 5, read side: one backslash before the dash run is the escape.
    private static func unescaped(_ line: String) -> String {
        let (lead, rest) = splitLead(line)
        var index = rest.startIndex
        var backslashes = 0
        while index < rest.endIndex, rest[index] == "\\" {
            backslashes += 1
            index = rest.index(after: index)
        }
        guard backslashes > 0, rest[index...].hasPrefix(marker) else { return line }
        return String(lead) + rest.dropFirst()
    }

    /// Rule 5, write side: escape a boundary, and escape a line that already
    /// looks escaped so that reading it back cannot eat a backslash.
    private static func escaped(_ line: String) -> String {
        let (lead, rest) = splitLead(line)
        var index = rest.startIndex
        var backslashes = 0
        while index < rest.endIndex, rest[index] == "\\" {
            backslashes += 1
            index = rest.index(after: index)
        }
        let looksEscaped = backslashes > 0 && rest[index...].hasPrefix(marker)
        guard isBoundary(line) || looksEscaped else { return line }
        return String(lead) + "\\" + rest
    }

    // MARK: - Cards

    private static func card(from lines: [String]) -> Card {
        let lines = trimmingBlankEdges(lines)
        guard let first = lines.first else { return Card() }
        if let title = titleText(of: first) {
            return Card(title: title, body: joined(Array(lines.dropFirst())))
        }
        return Card(title: "", body: joined(lines))
    }

    /// Rule 2: the first line is the title when it starts with `#`. Exactly one
    /// `#` and one space are consumed when they are both there; `## Foo` keeps
    /// its hashes and reads as the title `## Foo`.
    private static func titleText(of line: String) -> String? {
        guard line.hasPrefix("#") else { return nil }
        return line.hasPrefix("# ") ? String(line.dropFirst(2)) : line
    }

    /// Rule 6: blank lines are trimmed from the edges of a body, and trailing
    /// spaces are left alone because they are markdown line breaks.
    private static func joined(_ lines: [String]) -> String {
        trimmingBlankEdges(lines).joined(separator: "\n")
    }

    private static func trimmingBlankEdges(_ lines: [String]) -> [String] {
        var lines = lines
        while let first = lines.first, first.isEmpty { lines.removeFirst() }
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        return lines
    }

    private static func trimmingBlankEdges(_ lines: [SourceLine]) -> [SourceLine] {
        var lines = lines
        while let first = lines.first, first.text.isEmpty { lines.removeFirst() }
        while let last = lines.last, last.text.isEmpty { lines.removeLast() }
        return lines
    }

    private static func canonicalBody(_ body: String) -> String {
        let text = normalisedText(body)
        guard !text.isEmpty else { return "" }
        return joined(text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
    }

    private static func escapedBody(_ body: String) -> String {
        let canonical = canonicalBody(body)
        guard !canonical.isEmpty else { return "" }
        return canonical
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { escaped(String($0)) }
            .joined(separator: "\n")
    }

    /// Titles never contain newlines. If one does, it becomes one line rather
    /// than corrupting the structure below it.
    private static func flattened(_ title: String) -> String {
        normalisedText(title).replacingOccurrences(of: "\n", with: " ")
    }
}
