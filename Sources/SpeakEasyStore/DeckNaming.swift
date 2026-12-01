import Foundation

/// Turning a deck's *name* into a file's *name*, and finding a free one.
///
/// v1 did this in one line (`Model.swift:797-809`): replace `/` with `-`, then
/// append ` 2`, ` 3` until the path was free. That is enough for `Q3 demo` and
/// not enough for anything a person actually types. A name with `:` (which
/// Finder shows as `/`), a name that is only emoji, a name long enough to
/// exceed the 255-byte filename limit, a name starting with `.` that becomes a
/// hidden file nobody can find, or a pasted name with a newline in it all went
/// straight to `NSFileManager` and failed — after the store had already told the
/// UI the deck existed.
///
/// So a name is *transformed*, deterministically, into a name that is legal on
/// every volume macOS ships: no separators, no control characters, no leading
/// dot, a byte budget rather than a character budget, and a visible fallback
/// when nothing is left. Then uniqueness is applied to the transformed name, so
/// two different names that transform the same way (`a/b` and `a:b`) get
/// `a-b.md` and `a-b 2.md` rather than one silently winning.
enum DeckNaming {

    static let markdownExtension = "md"
    static let fallback = "Untitled"

    /// Filenames may be 255 bytes on APFS and HFS+; leave room for ` 99.md`.
    private static let byteBudget = 120

    /// The deck name as it should be presented: the file's basename.
    static func deckName(of url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
    }

    /// The sanitised stem of a filename, without extension.
    static func stem(for name: String) -> String {
        var text = name

        // A caller who passes "Q3 demo.md" means the deck "Q3 demo", not a file
        // called "Q3 demo.md.md".
        let lowered = text.lowercased()
        if lowered.hasSuffix(".md") {
            text = String(text.dropLast(3))
        } else if lowered.hasSuffix(".markdown") {
            text = String(text.dropLast(9))
        }

        var sanitised = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "/", ":", "\\":
                // `/` and `:` are both path separators in one view or another
                // on macOS (`:` is what Finder shows for a `/` in a name).
                sanitised.unicodeScalars.append("-")
            case "\n", "\r", "\t":
                sanitised.unicodeScalars.append(" ")
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    sanitised.unicodeScalars.append("-")
                } else {
                    sanitised.unicodeScalars.append(scalar)
                }
            }
        }

        sanitised = sanitised.trimmingCharacters(in: .whitespaces)
        // A leading dot hides the file from Finder, so a deck called
        // ".secret" becomes "-secret" instead of disappearing.
        while sanitised.hasPrefix(".") { sanitised.removeFirst() }
        sanitised = sanitised.trimmingCharacters(in: .whitespaces)

        guard !sanitised.isEmpty, sanitised != "." else { return fallback }

        // Cut by UTF-8 bytes at a Character boundary: an emoji is 4 bytes and
        // `prefix(120)` would happily produce a 480-byte name that the
        // filesystem rejects.
        var kept = ""
        var used = 0
        for character in sanitised {
            let width = String(character).utf8.count
            if used + width > byteBudget { break }
            kept.append(character)
            used += width
        }
        kept = kept.trimmingCharacters(in: .whitespaces)
        return kept.isEmpty ? fallback : kept
    }

    /// A path for `name` in `directory` that nothing else has.
    ///
    /// `avoiding` is the file this name is *renaming*: on a case-insensitive
    /// volume `notes.md` → `Notes.md` already "exists", and treating that as a
    /// collision is exactly the v1 bug where changing a deck's capitalisation
    /// silently produced "Notes 2".
    static func uniqueURL(for name: String, in directory: URL, avoiding: URL? = nil) -> URL {
        let stem = stem(for: name)
        var candidate = directory.appendingPathComponent(stem).appendingPathExtension(markdownExtension)
        var suffix = 2
        while taken(candidate, avoiding: avoiding) {
            candidate = directory
                .appendingPathComponent("\(stem) \(suffix)")
                .appendingPathExtension(markdownExtension)
            suffix += 1
        }
        return candidate
    }

    private static func taken(_ url: URL, avoiding avoided: URL?) -> Bool {
        guard DocumentFile.exists(url) else { return false }
        if let avoided, DocumentFile.sameFile(url, avoided) { return false }
        return true
    }
}
