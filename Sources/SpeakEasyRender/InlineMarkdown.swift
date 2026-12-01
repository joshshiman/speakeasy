import Foundation

/// The inline half of the render subset, parsed by hand.
///
/// Why not a markdown library: the subset is eight rows and every library gets
/// at least one of them wrong for speaker notes (`_snake_case_` eaten,
/// `***x***` broken, an unclosed `**` swallowing the paragraph). A scanner of
/// about a hundred lines is auditable, has no failure mode where a delimiter
/// eats text it should not, and lets the caller decide the fonts and colours.
///
/// The rules, in order, exactly as far as the subset goes:
///
/// * `` `code` `` — backticks removed, content literal. An unclosed backtick is
///   a literal backtick, not the rest of the line as code.
/// * `**bold**`, `*italic*`, `***bold italic***` — only `*`. `_underscores_`
///   is deliberately **not** emphasis: authors write `snake_case` in notes.
/// * `[label](destination)` — the label is kept (and may itself contain
///   emphasis), the destination is dropped. A malformed link is literal text.
/// * Everything else is literal.
///
/// A delimiter only counts when it is a complete run of one, two or three
/// stars, opens onto a non-space, closes onto a non-space, and has a matching
/// run of the *same* length. Anything else degrades to literal stars and the
/// scan carries on, so no unbalanced punctuation can swallow a paragraph.
struct InlineTrait: OptionSet, Equatable {
    let rawValue: Int

    init(rawValue: Int) { self.rawValue = rawValue }

    static let bold = InlineTrait(rawValue: 1 << 0)
    static let italic = InlineTrait(rawValue: 1 << 1)
    static let code = InlineTrait(rawValue: 1 << 2)
    static let underlined = InlineTrait(rawValue: 1 << 3)
}

struct InlineRun: Equatable {
    var text: String
    var traits: InlineTrait
}

enum InlineMarkdown {

    /// Parses one line of source into styled runs.
    static func runs(in line: String) -> [InlineRun] {
        let chars = Array(line)
        return parse(chars, from: 0, to: chars.count, traits: [], depth: 0)
    }

    // MARK: - Scanner

    private static let maximumDepth = 8

    private static func parse(
        _ chars: [Character],
        from start: Int,
        to end: Int,
        traits: InlineTrait,
        depth: Int
    ) -> [InlineRun] {
        guard start < end else { return [] }
        guard depth <= maximumDepth else {
            return [InlineRun(text: String(chars[start..<end]), traits: traits)]
        }

        var runs: [InlineRun] = []
        var literal = ""
        var index = start

        func flush() {
            guard !literal.isEmpty else { return }
            runs.append(InlineRun(text: literal, traits: traits))
            literal = ""
        }

        while index < end {
            let char = chars[index]

            // `code` — before stars, so `**` inside a code span stays literal.
            if char == "`" {
                if let close = chars[(index + 1)..<end].firstIndex(of: "`") {
                    let content = String(chars[(index + 1)..<close])
                    if !content.isEmpty {
                        flush()
                        runs.append(InlineRun(text: content, traits: traits.union(.code)))
                        index = close + 1
                        continue
                    }
                }
            }

            if char == "*", let emphasis = emphasis(chars, at: index, end: end, traits: traits, depth: depth) {
                flush()
                runs.append(contentsOf: emphasis.runs)
                index = emphasis.next
                continue
            }

            if char == "[", let link = link(chars, at: index, end: end, traits: traits, depth: depth) {
                flush()
                runs.append(contentsOf: link.runs)
                index = link.next
                continue
            }

            literal.append(char)
            index += 1
        }

        flush()
        return runs
    }

    // MARK: - Emphasis

    private static func emphasis(
        _ chars: [Character],
        at start: Int,
        end: Int,
        traits: InlineTrait,
        depth: Int
    ) -> (runs: [InlineRun], next: Int)? {
        let openLength = starRun(chars, at: start, end: end)
        // Runs of four or more are ambiguous; leave them literal.
        guard openLength >= 1, openLength <= 3 else { return nil }
        let contentStart = start + openLength
        guard contentStart < end else { return nil }
        guard !chars[contentStart].isWhitespace else { return nil }

        guard let close = closingStar(chars, from: contentStart, to: end, length: openLength) else {
            return nil
        }

        var inner = traits
        switch openLength {
        case 3: inner.insert([.bold, .italic])
        case 2: inner.insert(.bold)
        default: inner.insert(.italic)
        }

        let runs = parse(chars, from: contentStart, to: close, traits: inner, depth: depth + 1)
        return (runs, close + openLength)
    }

    /// Number of consecutive `*` starting at `index`.
    private static func starRun(_ chars: [Character], at index: Int, end: Int) -> Int {
        var i = index
        while i < end, chars[i] == "*" { i += 1 }
        return i - index
    }

    /// The start of the next complete run of exactly `length` stars that sits
    /// between words (nothing word-forming immediately before it).
    private static func closingStar(
        _ chars: [Character],
        from start: Int,
        to end: Int,
        length: Int
    ) -> Int? {
        var index = start
        while index < end {
            guard chars[index] == "*" else {
                index += 1
                continue
            }
            let run = starRun(chars, at: index, end: end)
            let previous = chars[index - 1]
            if run == length, !previous.isWhitespace, previous != "*" {
                return index
            }
            // Skip the whole run so a `**` is never closed by one star of a
            // `***`, and vice versa.
            index += run
        }
        return nil
    }

    // MARK: - Links

    private static func link(
        _ chars: [Character],
        at start: Int,
        end: Int,
        traits: InlineTrait,
        depth: Int
    ) -> (runs: [InlineRun], next: Int)? {
        var brackets = 0
        var closeBracket: Int?
        var index = start
        while index < end {
            if chars[index] == "[" {
                brackets += 1
            } else if chars[index] == "]" {
                brackets -= 1
                if brackets == 0 { closeBracket = index; break }
            }
            index += 1
        }
        guard let labelEnd = closeBracket, labelEnd > start + 1 else { return nil }
        guard labelEnd + 1 < end, chars[labelEnd + 1] == "(" else { return nil }

        var parentheses = 0
        var destinationEnd: Int?
        var cursor = labelEnd + 1
        while cursor < end {
            if chars[cursor] == "(" {
                parentheses += 1
            } else if chars[cursor] == ")" {
                parentheses -= 1
                if parentheses == 0 { destinationEnd = cursor; break }
            }
            cursor += 1
        }
        guard let close = destinationEnd, close > labelEnd + 2 else { return nil }

        // A destination with a space in it is prose, not a URL. Rendering that
        // as a link would silently delete words, so treat the whole thing as
        // literal text instead.
        let destination = chars[(labelEnd + 2)..<close]
        guard !destination.contains(where: { $0.isWhitespace }) else { return nil }

        let runs = parse(chars, from: start + 1, to: labelEnd,
                         traits: traits.union(.underlined), depth: depth + 1)
        return (runs, close + 1)
    }
}
