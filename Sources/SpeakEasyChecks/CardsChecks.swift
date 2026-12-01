import Foundation
import SpeakEasyModel

/// Checks for the card markdown layer.
///
/// Three jobs. First, the round-trip property from FORMAT.md — what goes to disk
/// comes back unchanged — over a table of the cases that used to break. Second,
/// the five v1 failures, each asserted fixed and named after its symptom. Third,
/// every decision the format does not spell out (and every one it does) pinned
/// so that a later edit that changes a card's meaning fails here rather than
/// before a talk — including where each card sits in the document, in the UTF-16
/// units the textarea counts.
///
/// Names are written as bug reports: when one fails, the label says what broke
/// and for whom, not which function returned something unexpected.
enum CardsChecks {
    static func run() {
        roundTrip()
        v1Bugs()
        splitRules()
        emptyCardDecisions()
        formatEdges()
        spans()
    }

    // MARK: - Helpers

    /// Title and body, in order. `Card` equality includes the runtime `UUID`,
    /// which is regenerated on every parse by design (FORMAT.md), so checks
    /// compare what the file actually carries.
    private static func shapes(_ cards: [Card]) -> [[String]] {
        cards.map { [$0.title, $0.body] }
    }

    private static func roundTripped(_ cards: [Card]) -> [Card] {
        CardMarkdown.parse(CardMarkdown.serialise(cards))
    }

    // MARK: - 1. The round-trip property

    /// Every deck here is already in canonical form, so the property is an
    /// equality and not a "close enough". The third check per case asserts that
    /// the table itself is canonical — without it a case could pass the round
    /// trip while testing nothing, because the writer had quietly normalised it.
    private static func roundTrip() {
        checks.suite("cards · round trip") {
            for (name, cards) in hostileDecks {
                let back = roundTripped(cards)
                checks.equal("\(name): the card count survives the file", back.count, cards.count)
                checks.equal("\(name): title and body come back unchanged", shapes(back), shapes(cards))
                checks.equal("\(name): the case is canonical to begin with",
                             shapes(cards.map(CardMarkdown.normalised)), shapes(cards))
            }

            let generated = generatedDeck(40)
            let back = roundTripped(generated)
            checks.equal("a generated 40-card deck: all 40 cards survive", back.count, 40)
            checks.equal("a generated 40-card deck: every title and body comes back unchanged",
                         shapes(back), shapes(generated))
            checks.equal("a generated 40-card deck: the second write is identical to the first",
                         CardMarkdown.serialise(back), CardMarkdown.serialise(generated))

            // The file is a fixed point after one write: writing twice never
            // drifts, which is what "greppable, editable in any editor" needs.
            let messy = "# T\n\nbody   \n\n\n---\n\n\n\n# U\n\n## sub\n\n---"
            let once = CardMarkdown.serialise(CardMarkdown.parse(messy))
            checks.equal("a messy file is a fixed point after one write",
                         CardMarkdown.serialise(CardMarkdown.parse(once)), once)
        }
    }

    /// Decks that between them hit every hostile shape named in FORMAT.md.
    private static let hostileDecks: [(String, [Card])] = [
        ("an empty card", [Card()]),
        ("an empty first card", [Card(), Card(title: "Second", body: "body")]),
        ("an empty card in the middle", [Card(title: "A"), Card(), Card(title: "B")]),
        ("an empty last card", [Card(title: "A", body: "x"), Card()]),
        ("a body whose first line is a subhead",
         [Card(title: "Titled", body: "# not a title\n## also not one")]),
        ("a body with *** and ___ on their own lines",
         [Card(title: "Emphasis", body: "***\n___\n**bold** _italic_")]),
        ("a body containing a separator line",
         [Card(title: "Dashes", body: "above\n---\nbelow")]),
        ("a body containing an indented separator line",
         [Card(title: "Indented", body: "  ---  ")]),
        ("a body that is only whitespace", [Card(title: "Blank", body: "   ")]),
        ("an untitled card whose body is only whitespace", [Card(body: "  ")]),
        ("a body that already looks escaped", [Card(title: "Backslash", body: "\\---\n\\--- literal")]),
        ("a title full of markup", [Card(title: "# hash * star `tick` ## more", body: "x")]),
        ("a title that is only a hash", [Card(title: "#", body: "hash only")]),
        ("unicode and emoji", [Card(title: "Café — naïve 👍", body: "🎤 日本語\ne\u{301}")]),
        ("trailing spaces that are markdown line breaks",
         [Card(title: "Breaks", body: "line one  \nline two")]),
        ("internal blank lines", [Card(title: "Gaps", body: "a\n\n\nb")]),
    ]

    /// Deterministic, and mixed on purpose: untitled cards, whitespace bodies,
    /// separator lines, subheads, emoji, trailing spaces.
    private static func generatedDeck(_ count: Int) -> [Card] {
        let bodies = [
            "",
            "line",
            "a\n\n---\n\nb",
            "# sub\nmore",
            "***\n___",
            "   ",
            "emoji 🎉",
            "`code` # hash",
            "line  \nnext",
            "Lunch & learn — naïve",
        ]
        return (0..<count).map { index in
            let title = index % 5 == 0 ? "" : "Card \(index)"
            var body = bodies[index % bodies.count]
            // An untitled card cannot start its body with a `#` line; the
            // format reads that line as the title. Keep the generator honest.
            if title.isEmpty, body.hasPrefix("#") { body = "body \(index)" }
            return Card(title: title, body: body)
        }
    }

    // MARK: - 2. The five v1 bugs, each asserted fixed and named after the symptom

    private static func v1Bugs() {
        checks.suite("cards · v1 bugs") {
            // Model.swift:1071 — empty cards were filtered out on load, so a
            // blank beat vanished between two full ones and every later card
            // moved up a page.
            let threeChunks = CardMarkdown.parse("# a\n\n---\n\n---\n\n# b")
            checks.equal("empty cards used to vanish on load — three chunks, one empty, load as three cards",
                         threeChunks.count, 3)
            checks.check("empty cards used to vanish on load — the blank middle card is still a card",
                         threeChunks.count == 3 && threeChunks[1].isEmpty)
            checks.equal("empty cards used to vanish on load — the card after the blank one is still `b`",
                         threeChunks.last?.title ?? "<none>", "b")

            // Model.swift:1073-1083 — every `#` line was a title, so a subhead
            // in the body was promoted on the next parse and the card grew a
            // title it never had.
            let subhead = CardMarkdown.parse("# T\n\n## sub\nbody under the subhead")
            checks.equal("a `#` line in the body used to be promoted to a title — the card keeps its own title",
                         subhead.map(\.title), ["T"])
            checks.equal("a `#` line in the body used to be promoted to a title — the subhead stays in the body",
                         subhead.map(\.body), ["## sub\nbody under the subhead"])
            checks.equal("a `#` line in the body used to be promoted to a title — a second parse changes nothing",
                         shapes(CardMarkdown.parse(CardMarkdown.serialise(subhead))), shapes(subhead))

            // Model.swift:1054 — `***` and `___` were treated as card
            // boundaries, cutting a bold-italic paragraph in half.
            let emphasis = CardMarkdown.parse("# T\n\n***\n\n___\n\nafter")
            checks.equal("`***` used to split a card in half — a bold-italic paragraph is one card",
                         emphasis.count, 1)
            checks.equal("`***` used to split a card in half — both lines are still in the body",
                         emphasis.map(\.body), ["***\n\n___\n\nafter"])

            // Rule 5 — a `---` line in a body used to be indistinguishable from
            // a boundary, so a horizontal rule ended the card.
            let dashes = Card(title: "D", body: "above\n---\nbelow")
            checks.equal("a `---` line in a body used to cut the card in half — it comes back as body text",
                         shapes(roundTripped([dashes])), shapes([dashes]))
            checks.check("a `---` line in a body is escaped on write, not emitted bare",
                         CardMarkdown.serialise([dashes]).contains("\\---\n"))

            // Model.swift:958-1004 — an unreadable file was replaced with the
            // demo deck. The layer's half of that contract: never invent a card.
            let nothing = CardMarkdown.parse("")
            checks.equal("an unreadable file came back as demo text — an empty file is one empty card, not demo copy",
                         nothing.count, 1)
            checks.check("an unreadable file came back as demo text — that card has no title and no body",
                         nothing.count == 1 && nothing[0].title.isEmpty && nothing[0].body.isEmpty)
            checks.equal("an unreadable file came back as demo text — writing it back writes nothing but a terminator",
                         CardMarkdown.serialise(nothing), "\n")
            checks.equal("an undecodable byte is kept as text rather than swapped for a deck",
                         CardMarkdown.parse("\u{FFFD} broken\nsecond line").map(\.body), ["\u{FFFD} broken\nsecond line"])

            // Not a v1 bug, a limit of the format worth failing loudly if it
            // ever changes: nothing marks "this first line is only a line".
            checks.equal("documented limit: an untitled card cannot begin its body with a `#` line",
                         shapes(CardMarkdown.parse("# not a title")),
                         [["not a title", ""]])
        }
    }

    // MARK: - 3. The four split rules, on one input

    private static func splitRules() {
        checks.suite("cards · split rules") {
            let pasted = "Intro line.\n\n# One\nbody one\n\n# Two\nbody two\n\n---\n\n# Three\nbody three"

            checks.equal("bySeparator: text with one separator line is two cards",
                         shapes(CardMarkdown.split(pasted, rule: .bySeparator)),
                         [["", "Intro line.\n\n# One\nbody one\n\n# Two\nbody two"],
                          ["Three", "body three"]])

            checks.equal("byHeading: every heading starts a card and becomes its title",
                         shapes(CardMarkdown.split(pasted, rule: .byHeading)),
                         [["", "Intro line."],
                          ["One", "body one"],
                          ["Two", "body two\n\n---"],
                          ["Three", "body three"]])

            checks.equal("byParagraph: every blank line is a boundary, and headings stay in the body",
                         shapes(CardMarkdown.split(pasted, rule: .byParagraph)),
                         [["", "Intro line."],
                          ["", "# One\nbody one"],
                          ["", "# Two\nbody two"],
                          ["", "---"],
                          ["", "# Three\nbody three"]])

            checks.equal("single: the whole text is one card, first line as body",
                         shapes(CardMarkdown.split(pasted, rule: .single)),
                         [["", pasted]])

            // bySeparator with nothing to separate is `single`, by definition.
            let unseparated = "just some notes\nand a second line\n\n# a later heading"
            checks.equal("bySeparator on text with no separator behaves as single",
                         shapes(CardMarkdown.split(unseparated, rule: .bySeparator)),
                         shapes(CardMarkdown.split(unseparated, rule: .single)))
            checks.equal("bySeparator on text with no separator is one card",
                         CardMarkdown.split(unseparated, rule: .bySeparator).count, 1)

            // A pasted `# ` heading is consumed by byHeading and by single, and
            // left alone by everything else (FORMAT.md: headings are the only
            // thing a rule consumes, and only byHeading consumes them).
            checks.check("byHeading strips the heading out of the body",
                         CardMarkdown.split(pasted, rule: .byHeading).allSatisfy { !$0.body.hasPrefix("#") })
            checks.check("single takes a leading heading as the title",
                         CardMarkdown.split("# Title\nbody text", rule: .single).first?.title == "Title")
            checks.check("single keeps a later heading in the body",
                         CardMarkdown.split("# Title\nbody\n\n# later", rule: .single).first?.body.contains("# later") == true)
            checks.check("byHeading keeps a later `##` heading as a title, not a subhead",
                         CardMarkdown.split("# a\nx\n## b\ny", rule: .byHeading).map(\.title) == ["a", "## b"])

            // byParagraph's promise.
            let gappy = "\n\n\nFirst.\n\n\n\nSecond line\nstill.\n\nThird.\n\n\n"
            let paragraphs = CardMarkdown.split(gappy, rule: .byParagraph)
            checks.equal("byParagraph collapses runs of blank lines into three paragraphs", paragraphs.count, 3)
            checks.check("byParagraph never produces an empty card",
                         !paragraphs.isEmpty && paragraphs.allSatisfy { !$0.isEmpty })
            checks.equal("byParagraph keeps multi-line paragraphs together",
                         paragraphs.map(\.body), ["First.", "Second line\nstill.", "Third."])
            checks.check("byParagraph on blank input still gives the pane one card",
                         CardMarkdown.split("\n\n   \n\n", rule: .byParagraph).count == 1)

            checks.check("every rule returns at least one card, even for empty input",
                         CardMarkdown.SplitRule.allCases.allSatisfy {
                             CardMarkdown.split("", rule: $0).count == 1
                         })

            // The labels the chooser shows, and the raw values prefs would store.
            checks.equal("the chooser offers four rules",
                         CardMarkdown.SplitRule.allCases.count, 4)
            checks.equal("the chooser labels are the ones in the spec",
                         CardMarkdown.SplitRule.allCases.map(\.label),
                         ["By separator", "By heading", "By paragraph", "One card"])
            checks.equal("the raw values are stable enough to persist",
                         CardMarkdown.SplitRule.allCases.map(\.rawValue),
                         ["bySeparator", "byHeading", "byParagraph", "single"])
        }
    }

    // MARK: - 4. The two empty-card decisions

    private static func emptyCardDecisions() {
        checks.suite("cards · empty cards") {
            // Decision: a trailing separator is not a card.
            checks.equal("a trailing separator does not create a phantom card",
                         CardMarkdown.parse("# a\n\n---\n").count, 1)
            checks.equal("a trailing separator leaves the card before it untouched",
                         shapes(CardMarkdown.parse("# a\n\n---\n")), [["a", ""]])

            // Decision: an interior empty chunk is a card.
            let interior = CardMarkdown.parse("# a\n\n---\n\n---\n\n# b")
            checks.equal("an interior empty chunk is a real empty card", interior.count, 3)
            checks.equal("the interior empty card sits between the two titled ones",
                         shapes(interior), [["a", ""], ["", ""], ["b", ""]])
            checks.equal("two separators in a row are two cards, not one",
                         CardMarkdown.parse("---\n---").count, 2)

            // Decision: an empty file is one empty card.
            let empty = CardMarkdown.parse("")
            checks.equal("an empty file is one empty card, not zero", empty.count, 1)
            checks.check("that empty card is genuinely empty", empty[0].isEmpty)
            checks.equal("a file of only a separator is also one empty card",
                         CardMarkdown.parse("---").count, 1)
            checks.equal("a file of only whitespace is one card that keeps the whitespace",
                         shapes(CardMarkdown.parse("   \n\n  ")), [["", "   \n\n  "]])

            // Decision: zero cards is not representable, on purpose.
            checks.equal("an empty deck writes an empty file", CardMarkdown.serialise([]), "")
            checks.equal("an empty deck, written and read, is the one empty card",
                         shapes(CardMarkdown.parse(CardMarkdown.serialise([]))), [["", ""]])

            // Decision: a blank line after the final separator is a real card.
            // This is what keeps a deck that ends on an empty card from losing it.
            checks.equal("a blank line after the final separator is a real empty card",
                         CardMarkdown.parse("# a\n\n---\n\n").count, 2)
            checks.equal("a deck that ends on an empty card keeps it",
                         shapes(roundTripped([Card(title: "T", body: "b"), Card()])),
                         [["T", "b"], ["", ""]])
            checks.equal("a deck that is only empty cards keeps all of them",
                         shapes(roundTripped([Card(), Card(), Card()])),
                         [["", ""], ["", ""], ["", ""]])
        }
    }

    // MARK: - 5. Format edges: BOM, CRLF, escaping, exact file text

    private static func formatEdges() {
        checks.suite("cards · format") {
            // Rule 8 — BOM in, no BOM out.
            checks.equal("a BOM at the start of the file is stripped",
                         shapes(CardMarkdown.parse("\u{FEFF}# T\n\nbody")), [["T", "body"]])
            checks.check("nothing written carries a BOM",
                         !CardMarkdown.serialise([Card(title: "T", body: "\u{FEFF}b")]).contains("\u{FEFF}"))

            // Rule 7 — CRLF in, LF out.
            checks.equal("a CRLF file reads the same as an LF one",
                         shapes(CardMarkdown.parse("# T\r\n\r\nbody\r\n")), [["T", "body"]])
            checks.equal("CRLF separators still separate cards",
                         shapes(CardMarkdown.parse("# a\r\n\r\n---\r\n\r\n# b\r\n")), [["a", ""], ["b", ""]])
            checks.check("nothing written contains a CR",
                         !CardMarkdown.serialise([Card(title: "T", body: "a\r\nb")]).contains("\r"))
            checks.equal("a body handed in with CRLF is written as LF",
                         CardMarkdown.serialise([Card(title: "T", body: "a\r\nb")]), "# T\n\na\nb\n")

            // Canonical serialisation, character for character.
            checks.equal("a titled card with a body is a heading, a blank line, the body",
                         CardMarkdown.serialise([Card(title: "T", body: "b")]), "# T\n\nb\n")
            checks.equal("a titled card with no body is a bare heading and no blank tail",
                         CardMarkdown.serialise([Card(title: "T")]), "# T\n")
            checks.equal("an untitled card is its body alone",
                         CardMarkdown.serialise([Card(body: "just the body")]), "just the body\n")
            checks.equal("two cards are joined by a blank line, three dashes, a blank line",
                         CardMarkdown.serialise([Card(title: "A"), Card(title: "B")]), "# A\n\n---\n\n# B\n")
            checks.check("the file ends with exactly one newline when the deck ends with content",
                         CardMarkdown.serialise([Card(title: "A", body: "b")]).hasSuffix("b\n"))
            checks.check("a card is never written with a trailing blank line",
                         CardMarkdown.serialise([Card(title: "A", body: "b\n\n\n")]) == "# A\n\nb\n")

            // Rule 5 — escaping, in both directions, including the awkward
            // shapes the rule's literal wording does not survive.
            let rule = Card(title: "D", body: "above\n---\nbelow")
            checks.equal("a body line of exactly --- is written escaped",
                         CardMarkdown.serialise([rule]), "# D\n\nabove\n\\---\nbelow\n")
            checks.equal("an escaped separator line is unescaped on read",
                         shapes(CardMarkdown.parse("# D\n\nabove\n\\---\nbelow\n")),
                         [["D", "above\n---\nbelow"]])
            let padded = Card(title: "D", body: "  ---  ")
            checks.equal("a padded separator line keeps its padding through the escape",
                         CardMarkdown.serialise([padded]), "# D\n\n  \\---  \n")
            checks.equal("a padded separator line comes back with its padding",
                         shapes(roundTripped([padded])), shapes([padded]))
            let escapedAlready = Card(title: "D", body: "\\---")
            checks.equal("a body line that already looks escaped gains a backslash",
                         CardMarkdown.serialise([escapedAlready]), "# D\n\n\\\\---\n")
            checks.equal("and reading takes exactly one backslash off again",
                         shapes(roundTripped([escapedAlready])), shapes([escapedAlready]))
            checks.equal("escaping is stable over ten writes",
                         shapes((0..<10).reduce([escapedAlready]) { carry, _ in roundTripped(carry) }),
                         shapes([escapedAlready]))

            // Rule 2 — titles, and titles that cannot exist.
            checks.equal("serialise flattens a title's newlines instead of breaking the card",
                         CardMarkdown.serialise([Card(title: "two\nlines")]), "# two lines\n")
            checks.equal("a title of ## Foo is a title, not a subhead",
                         shapes(CardMarkdown.parse("## Foo")), [["## Foo", ""]])
            checks.equal("a first line of #Foo keeps its hash",
                         shapes(CardMarkdown.parse("#Foo")), [["#Foo", ""]])
            checks.equal("a first line of # alone keeps its hash",
                         shapes(CardMarkdown.parse("#\nbody")), [["#", "body"]])
            checks.equal("a `#` line that is not first stays in the body (rule 3)",
                         shapes(CardMarkdown.parse("# T\n\n# body line")), [["T", "# body line"]])

            // normalise: the canonical form, identity kept.
            let card = Card(title: "line one\nline two", body: "a\r\nb\n\n")
            let normalised = CardMarkdown.normalised(card)
            checks.equal("normalise flattens the title", normalised.title, "line one line two")
            checks.equal("normalise folds CRLF and trims trailing blank lines",
                         normalised.body, "a\nb")
            checks.check("normalise keeps the card's identity", normalised.id == card.id)
            checks.equal("normalise leaves inner whitespace alone",
                         CardMarkdown.normalised(Card(body: "  x  \n\n  y  ")).body, "  x  \n\n  y  ")

            // The total property: an un-normalised card comes back normalised.
            let loose = [
                Card(title: "line one\nline two", body: "a\r\nb"),
                Card(body: "\n\nloose\n\n"),
                Card(title: "  spaced  ", body: "x\n\n"),
            ]
            for (index, card) in loose.enumerated() {
                checks.equal("un-normalised card \(index + 1) comes back as its normalised form",
                             shapes(roundTripped([card])), shapes([CardMarkdown.normalised(card)]))
            }
        }
    }

    // MARK: - 6. Spans

    private static func spans() {
        checks.suite("cards · spans") {
            // A span must slice the source to the card's own fragment, and that
            // fragment must read back as the same card.
            for (name, cards) in hostileDecks {
                spanCase(name, source: CardMarkdown.serialise(cards), cards: cards)
            }

            let generated = generatedDeck(40)
            spanCase("a generated 40-card deck", source: CardMarkdown.serialise(generated), cards: generated)

            // parse() and parseWithSpans() are the same reader.
            let file = "# A\n\nbody\n\n---\n\n# B\n\nmore\n\n---\n"
            checks.equal("parse and parseWithSpans return the same cards",
                         shapes(CardMarkdown.parseWithSpans(file).0), shapes(CardMarkdown.parse(file)))

            // Offsets are UTF-16 code units, which is what the textarea counts.
            // "# A\n\n🎤é ok\n\n---\n\n# B…": the emoji is two units and the é
            // (e + combining acute) is two, so a Character count would put the
            // next card's offset three units early. A flag is four units.
            let unicode = "# A\n\n🎤é ok\n\n---\n\n# B\n\n🇨🇦 flag\n\n---\n\n# C"
            let (unicodeCards, unicodeSpans) = CardMarkdown.parseWithSpans(unicode)
            checks.equal("the unicode file is three cards", unicodeCards.count, 3)
            checks.equal("the unicode file has three spans", unicodeSpans.count, 3)
            let unitSlice = Array(unicode.utf16)
            checks.equal("a span indexes the text by UTF-16 code units, exactly",
                         String(decoding: unitSlice[unicodeSpans[1].start..<unicodeSpans[1].end], as: UTF16.self),
                         "# B\n\n🇨🇦 flag")
            checks.equal("the card after an emoji and a combining accent starts where the textarea says it does",
                         unicodeSpans[1].start, (unicode as NSString).range(of: "# B").location)
            checks.equal("the card after a flag starts where the textarea says it does",
                         unicodeSpans[2].start, (unicode as NSString).range(of: "# C").location)
            checks.equal("a span's length is its UTF-16 length, not its Character count",
                         unicodeSpans[1].length, "# B\n\n🇨🇦 flag".utf16.count)
            checks.check("the flag really is more than one code unit in that span",
                         unicodeSpans[1].length > "# B\n\n🇨🇦 flag".count)

            // A CRLF file: the source keeps its two-unit terminators, and the
            // spans still land on card fragments.
            let crlf = "# A\r\n\r\nbody\r\n\r\n---\r\n\r\n# B\r\n"
            let (crlfCards, crlfSpans) = CardMarkdown.parseWithSpans(crlf)
            checks.equal("a CRLF file reads as two cards", crlfCards.count, 2)
            checks.equal("a CRLF file has two spans", crlfSpans.count, 2)
            checks.check("a CRLF span slices to the card's own fragment, CRLF and all",
                         fragment(crlf, crlfSpans[0]) == "# A\r\n\r\nbody")
            checks.equal("a CRLF span re-parses to the same card",
                         shapes(CardMarkdown.parse(fragment(crlf, crlfSpans[0]))), shapes([crlfCards[0]]))
            checks.equal("a CRLF terminator still counts as two code units",
                         crlfSpans[1].start, Array("# A\r\n\r\nbody\r\n\r\n---\r\n\r\n".utf16).count)

            // An escaped separator line inside a body: the span includes the
            // backslash, because it indexes the source, not the card.
            let escaped = "# D\n\nabove\n\\---\nbelow\n"
            let (escapedCards, escapedSpans) = CardMarkdown.parseWithSpans(escaped)
            checks.equal("an escaped separator line is one card", escapedCards.count, 1)
            checks.equal("the span of that card runs to the end of its body",
                         fragment(escaped, escapedSpans[0]), "# D\n\nabove\n\\---\nbelow")
            checks.equal("re-parsing the span gives the unescaped body",
                         shapes(CardMarkdown.parse(fragment(escaped, escapedSpans[0]))), [["D", "above\n---\nbelow"]])

            // Empty cards: zero-length or whitespace-only, never a phantom.
            let interiorEmpty = "# a\n\n---\n\n---\n\n# b"
            let emptySpans = CardMarkdown.parseWithSpans(interiorEmpty).1
            checks.equal("a phantom trailing separator adds no span",
                         CardMarkdown.parseWithSpans("# a\n\n---\n").1.count, 1)
            checks.check("an empty card may have a zero-length span",
                         emptySpans[1].start == emptySpans[1].end
                            || fragment(interiorEmpty, emptySpans[1]).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            checks.equal("slicing an empty card's span gives back an empty card",
                         shapes(CardMarkdown.parse(fragment(interiorEmpty, emptySpans[1]))), [["", ""]])
            checks.equal("an empty file has one zero-length span at the start",
                         CardMarkdown.parseWithSpans("").1, [CardMarkdown.CardSpan(start: 0, end: 0)])

            // The FORMAT.md example's spans are exact, as is the awkward one: a
            // document with no file terminator, and a document whose first card
            // starts one unit in because of a BOM.
            let example = "# Cash application\n\nbullet\n\n---\n\n"
            checks.equal("the FORMAT.md example's spans are exact",
                         CardMarkdown.parseWithSpans(example).1,
                         [CardMarkdown.CardSpan(start: 0, end: 26),
                          CardMarkdown.CardSpan(start: 32, end: 32)])
            checks.equal("the first card's span is its heading, blank line and body",
                         fragment(example, CardMarkdown.CardSpan(start: 0, end: 26)),
                         "# Cash application\n\nbullet")

            // A live document is not a saved file: no terminator, or a BOM the
            // store has not stripped yet.
            let untidy = "# a\n\nline\n\n---\n\n# b\n\nlast"
            checks.equal("a document with no file terminator still has correct spans",
                         CardMarkdown.parseWithSpans(untidy).1,
                         [CardMarkdown.CardSpan(start: 0, end: 9),
                          CardMarkdown.CardSpan(start: 16, end: 25)])
            let bommed = "\u{FEFF}# A\n\nbody"
            checks.equal("a BOM pushes the first span one unit in, because spans index the text given",
                         CardMarkdown.parseWithSpans(bommed).1, [CardMarkdown.CardSpan(start: 1, end: 10)])
            checks.equal("a BOM'd first span still slices to the card",
                         fragment(bommed, CardMarkdown.CardSpan(start: 1, end: 10)), "# A\n\nbody")
            let loneCR = "a\rb\r\r---\r\r# c"
            checks.equal("a lone CR is a line break, and one unit",
                         shapes(CardMarkdown.parseWithSpans(loneCR).0), [["", "a\nb"], ["c", ""]])
        }
    }

    private static func spanCase(_ name: String, source: String, cards: [Card]) {
        let (parsed, spans) = CardMarkdown.parseWithSpans(source)
        checks.equal("\(name): one span per card", spans.count, parsed.count)
        checks.equal("\(name): the cards are the ones parse() finds", shapes(parsed), shapes(cards))

        let inBounds = spans.allSatisfy { $0.start >= 0 && $0.start <= $0.end && $0.end <= source.utf16.count }
        checks.check("\(name): every span is inside the text", inBounds)

        var sameCards = true
        var nonOverlapping = true
        var previous = -1
        var faithful = true
        let units = Array(source.utf16)
        for (index, span) in spans.enumerated() {
            let slice = fragment(source, span)
            sameCards = sameCards && shapes(CardMarkdown.parse(slice)) == shapes([parsed[index]])
            let sliceUnits = Array(slice.utf16)
            if span.start >= 0, span.end <= units.count, span.start <= span.end {
                faithful = faithful && Array(units[span.start..<span.end]) == sliceUnits
            } else {
                faithful = false
            }
            nonOverlapping = nonOverlapping && span.start >= previous
            previous = span.end
        }
        checks.check("\(name): slicing each span re-parses to that same card", sameCards)
        checks.check("\(name): each span slices the UTF-16 of the source exactly", faithful)
        checks.check("\(name): spans are in order and do not overlap", nonOverlapping)
    }

    /// The source fragment a span points at, via UTF-16 offsets.
    private static func fragment(_ text: String, _ span: CardMarkdown.CardSpan) -> String {
        let units = Array(text.utf16)
        guard span.start >= 0, span.end <= units.count, span.start <= span.end else { return "" }
        return String(decoding: units[span.start..<span.end], as: UTF16.self)
    }
}
