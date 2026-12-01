# On-disk format

One deck, one markdown file. Cards separated by `---`. Plain text, greppable, editable in any editor. No IDs, no front-matter, no database.

The point of writing this down is that v1's round-trip was lossy in five specific ways, and each one is a bug a user can hit before a talk.

## The file

```markdown
# Cash application, part 1

- Invoice arrives as PDF
- Agent extracts line items
- **Leaves an audit trail** in watsonx

---

# Exceptions

> If extraction confidence is under 0.8, route to a human.

---
```

## Rules

1. **A card boundary is a line whose trimmed content is exactly `---`.** Nothing else. v1 also split on `***` and `___` (`Model.swift:1054`), which silently cut a bold-italic paragraph in half — and `***` is legitimate markdown.
2. **The card's first line, if it starts with `# `, is the title.** Exactly one `#` and one space are consumed; any further `#` characters belong to the title text (`## Foo` as a first line is a title reading `## Foo`, not a subhead).
3. **Every other line is body, verbatim.** A `#` line that is not first is a subhead and stays in the body — v1 promoted it to a title on the next parse (`Model.swift:1073-1083`), which is why an untitled card silently grew a title.
4. **Empty cards are preserved.** A card with no title and no body is a beat you are about to fill. It serialises as an empty chunk and must survive a load (v1 dropped these, `Model.swift:1071`).
5. **A body line that would be read as a boundary is escaped.** On write, a body line matching `^\s*---\s*$` becomes `\---`. On read, a body line starting with `\---` unescapes to `---`. Titles are never escaped (they cannot contain newlines).
6. **Whitespace is normalised at the edges only.** Leading and trailing blank lines in a body are trimmed on write; internal blank lines are significant and preserved. Trailing spaces are preserved (they are markdown line breaks).
7. **CRLF is accepted and written back as LF.**
8. **Encoding is UTF-8**, no BOM. A file that isn't valid UTF-8 is a read error, not a silent replacement with demo text (v1 had exactly that failure: delete the file, type, and the demo deck came back — `Model.swift:958-1004`).

## Canonical serialisation

For each card:

```
"# " + title + "\n\n" + body      when the title is non-empty
body                              when the title is empty
```

Cards are joined with `"\n\n---\n\n"`, and the file ends with a single `"\n"`.

## Round-trip guarantee

For every `[Card]` produced by the app:

```
parse(serialise(cards)) == cards      # comparing title and body, ids are regenerated
```

Including: empty cards, an empty first card, a body starting with `#`, a body containing `***`, `___`, `---` (escaped), CRLF input, trailing blank lines, unicode, and a title containing `#`, `*` or backticks.

## Split rules

"From my notes" paste offers four rules. All operate on the pasted text and produce `[Card]`:

| Rule | Boundary |
| --- | --- |
| `bySeparator` | exactly `---` (rules 1–5 apply) |
| `byHeading` | a line starting with `#` or `##` starts a new card; the heading becomes that card's title |
| `byParagraph` | a blank line followed by a non-blank line starts a new card; never produces an empty card |
| `single` | one card, whole text as body (first `# ` line becomes the title) |

`bySeparator` on text with no `---` behaves as `single`. All rules drop nothing: concatenating every produced card's body recovers the input text modulo the consumed headings and trimmed edges.

## What a deck knows about itself

`Deck` carries a `name` (from the file's basename) and its cards. The file path is not part of the format; it is the store's business. A card's `id` is a runtime UUID assigned at parse and never written.

## Migrating from v1

Files already on disk follow the same rules except for escaping (rule 5) and the `***`/`___` splitting. A v1 file with no literal `---`-only body lines and no `***` line that sits alone in a paragraph loads identically. Anything else is a genuine ambiguity in the old format; on load, prefer the v1 reading and report a notice rather than silently re-splitting.
