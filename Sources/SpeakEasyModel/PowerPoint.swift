import Foundation

/// Turn a `.pptx` into cards: **one slide, one card**, in slide order.
///
/// A PowerPoint deck is the one import where the source already has a shape the
/// product agrees with — a presenter moves through slides one at a time, which
/// is exactly what a card is. So this importer never merges slides and never
/// invents extra cards: the card count is the slide count, and card *n* is
/// slide *n*. A slide with no notes is still a beat in the talk and keeps its
/// place (v1 dropped those without saying so, and a deck whose cards silently
/// disagree with its slides is worse than a few sparse cards).
///
/// Three things arrive from a slide:
///
/// - the **title** placeholder (`p:ph type="title"` or `type="ctrTitle"`),
/// - the **speaker notes** body (`p:ph type="body"` on the notes page, minus
///   the slide-number, header, footer and date placeholders PowerPoint adds),
/// - and whether the slide carries a **picture**, which decides what an
///   otherwise wordless card says.
///
/// ## What becomes what
///
/// | Slide | Card |
/// | --- | --- |
/// | title + notes | title, notes body |
/// | notes only | empty title, notes body |
/// | picture, no notes | title (if any), `![Slide 3](slide:3)` placeholder |
/// | nothing | empty title, empty body (a beat about to be filled) |
///
/// `ImportResult` counts which case each slide fell into, so the UI can say
/// "imported 24 slides, 3 had no notes" rather than pretending the deck was
/// uniform.
///
/// ## Zip
///
/// A `.pptx` is a Zip archive of XML parts. Foundation has no archive reader,
/// and `Compression` only exposes a raw deflate stream — using it would mean
/// implementing the central directory, local headers, data descriptors and
/// Zip64 by hand, which is the part of an unzipper that actually breaks on files
/// PowerPoint writes. So this shells out to `/usr/bin/unzip`, which ships with
/// macOS, the same choice v1 made. The call is synchronous inside a pure
/// function: no concurrency is added here, but a caller on the main thread
/// should move the import to a background task itself.
///
/// ## Deliberately unlike v1
///
/// - Every slide produces a card, including the ones with no notes.
/// - The title is the title placeholder, not "Slide N", and notes are never
///   concatenated onto it.
/// - Slide order comes from `p:sldIdLst` in `ppt/presentation.xml` (through the
///   relationship ids), not from sorting `slideN.xml` filenames. PowerPoint
///   numbers parts independently of presentation order once slides are moved.
/// - Notes are found through the slide's own `.rels` (`.../notesSlide`), not by
///   assuming `notesSlideN.xml` belongs to `slideN.xml`; the filename is only a
///   fallback for decks whose relationships are missing.
/// - A slide whose XML is malformed yields a warning and a card, not a silent
///   empty page and not a thrown error.
public enum PowerPointImport {

    // MARK: - Result

    /// What one import produced.
    ///
    /// The three counts partition `slides` — `withNotes + imageOnly + empty ==
    /// slides` — because every slide becomes a card, including a slide with
    /// neither notes nor a picture.
    ///
    /// `warnings` is parallel to the deck, not to the file system: each entry
    /// names the slide in presentation order (the number a presenter sees in
    /// PowerPoint), because "the import skipped something" is useless without
    /// "slide 7".
    public struct ImportResult: Sendable {
        public var deck: Deck
        /// Total slides in the presentation (and therefore cards in the deck).
        public var slides: Int
        /// Slides whose notes body had real text.
        public var withNotes: Int
        /// Slides with a picture but no notes.
        public var imageOnly: Int
        /// Slides with neither notes nor a picture. May still have a title.
        public var empty: Int
        /// Human-readable, one per skipped or failed slide.
        public var warnings: [String]

        public init(deck: Deck,
                    slides: Int,
                    withNotes: Int,
                    imageOnly: Int,
                    empty: Int,
                    warnings: [String]) {
            self.deck = deck
            self.slides = slides
            self.withNotes = withNotes
            self.imageOnly = imageOnly
            self.empty = empty
            self.warnings = warnings
        }
    }

    /// Errors an import can raise. Only the first two fail the whole import; a
    /// single bad *slide* is a warning, never one of these.
    public enum ImportError: Error, CustomStringConvertible {
        /// The file is not a Zip archive at all.
        case notAZip
        /// It is a Zip, but it has no `ppt/presentation.xml`.
        case notAPresentation
        /// A part could not be read. Thrown internally and converted to a
        /// warning by `import(url:)`; public so callers can pattern-match it.
        case unreadable(slide: Int, reason: String)

        public var description: String {
            switch self {
            case .notAZip:
                return "That file is not a PowerPoint presentation (it is not a Zip archive)."
            case .notAPresentation:
                return "That archive does not contain a PowerPoint presentation."
            case .unreadable(let slide, let reason):
                return "Slide \(slide) could not be read: \(reason)."
            }
        }
    }

    // MARK: - Entry point

    /// Import `url`. Deterministic and offline: the same bytes and basename
    /// produce the same deck, cards, counts and warnings every time.
    public static func `import`(url: URL) throws -> ImportResult {
        guard isZip(url) else { throw ImportError.notAZip }

        let root = try extract(url)
        defer { try? FileManager.default.removeItem(at: root) }

        let presentation = root.appendingPathComponent("ppt/presentation.xml")
        guard FileManager.default.fileExists(atPath: presentation.path) else {
            throw ImportError.notAPresentation
        }

        var warnings: [String] = []
        let entries = slideEntries(in: root, warnings: &warnings)

        var cards: [Card] = []
        cards.reserveCapacity(entries.count)
        var withNotes = 0
        var imageOnly = 0
        var empty = 0

        for entry in entries {
            var title = ""
            var hasPicture = false
            var slideFailure: String?

            if let slideURL = entry.url {
                do {
                    let parsed = try parseSlide(at: slideURL, ordinal: entry.ordinal)
                    title = parsed.title
                    hasPicture = parsed.hasPicture
                } catch ImportError.unreadable(_, let reason) {
                    slideFailure = reason
                } catch {
                    slideFailure = "the slide could not be read"
                }
            }

            var notes = ""
            if let slideURL = entry.url,
               let notesURL = notesURL(for: slideURL, ordinal: entry.ordinal, root: root, warnings: &warnings) {
                do {
                    let document = try readXML(notesURL, slide: entry.ordinal)
                    notes = notesText(in: document)
                } catch ImportError.unreadable(_, let reason) {
                    warnings.append("Slide \(entry.ordinal): the speaker notes could not be read (\(reason)); imported without notes.")
                } catch {
                    warnings.append("Slide \(entry.ordinal): the speaker notes could not be read; imported without notes.")
                }
            }

            let body: String
            if !notes.isEmpty {
                body = notes
                withNotes += 1
            } else if hasPicture {
                // A picture is content. Never leave the card blank in that case;
                // the marker names the slide so the deck stays traceable.
                body = "![Slide \(entry.ordinal)](slide:\(entry.ordinal))"
                imageOnly += 1
            } else {
                body = ""
                empty += 1
            }

            // The slide's notes are worth keeping even when its own XML failed:
            // they are the part a presenter actually reads. Say which it was.
            if let slideFailure {
                let kept = body.isEmpty
                    ? "imported as an empty card"
                    : "imported with its speaker notes only"
                warnings.append("Slide \(entry.ordinal): the slide could not be read (\(slideFailure)); \(kept).")
            }

            cards.append(Card(title: title, body: body))
        }

        let basename = url.deletingPathExtension().lastPathComponent
        return ImportResult(
            deck: Deck(name: basename.isEmpty ? "Untitled" : basename, cards: cards),
            slides: entries.count,
            withNotes: withNotes,
            imageOnly: imageOnly,
            empty: empty,
            warnings: warnings
        )
    }

    // MARK: - Archive

    /// A cheap magic-number test so a text file named `.pptx` fails with
    /// `.notAZip` before a process is spawned. Accepts a normal archive
    /// (`PK\x03\x04`) and an empty one (`PK\x05\x06`); `unzip` decides the rest.
    private static func isZip(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4), data.count == 4 else { return false }
        let bytes = [UInt8](data)
        guard bytes[0] == 0x50, bytes[1] == 0x4B else { return false }
        return (bytes[2] == 0x03 && bytes[3] == 0x04)
            || (bytes[2] == 0x05 && bytes[3] == 0x06)
    }

    /// Unpack into a unique temporary directory. `/usr/bin/unzip` handles the
    /// container; we only have to map the resulting part names.
    private static func extract(_ archive: URL) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpeakEasy-pptx-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw ImportError.notAZip
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        // -qq: quiet, -o: overwrite, -d: where.
        process.arguments = ["-qq", "-o", archive.path, "-d", directory.path]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = FileHandle.nullDevice
        // No stdin: an encrypted archive must fail instead of stopping to ask
        // for a password that nobody will ever see.
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw ImportError.notAZip
        }

        // Drain before waiting so a chatty archive cannot fill the pipe.
        _ = errorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        // 1 means "warnings"; the parts we need are usually still there, and the
        // presentation check below is the real gate.
        guard process.terminationStatus == 0 || process.terminationStatus == 1 else {
            try? FileManager.default.removeItem(at: directory)
            throw ImportError.notAZip
        }
        return directory
    }

    // MARK: - Which slides, in which order

    private struct SlideEntry {
        var ordinal: Int
        var url: URL?
    }

    /// Presentation order, not filename order.
    ///
    /// `p:sldIdLst` lists one `p:sldId` per slide in show order; its `r:id`
    /// points into `ppt/_rels/presentation.xml.rels`, whose `Target` is the
    /// slide part. If the list is missing or unreadable, fall back to the
    /// numeric `slideN.xml` order and say so — a deck is too valuable to reject
    /// because one rels file is odd.
    private static func slideEntries(in root: URL, warnings: inout [String]) -> [SlideEntry] {
        let presentation = root.appendingPathComponent("ppt/presentation.xml")
        guard let document = try? readXML(presentation, slide: 0) else {
            warnings.append("The slide list could not be read; slides were imported in file order.")
            return discoveredSlides(in: root)
        }

        let rels = relationships(at: root.appendingPathComponent("ppt/_rels/presentation.xml.rels"))
        let slideIDs = document.descendants("sldIdLst").first?.children("sldId") ?? []

        guard !slideIDs.isEmpty else {
            let discovered = discoveredSlides(in: root)
            if discovered.isEmpty {
                warnings.append("The presentation contains no slides.")
            }
            return discovered
        }

        let base = root.appendingPathComponent("ppt")
        return slideIDs.enumerated().map { index, node in
            let ordinal = index + 1
            guard let relationID = node.attributes["r:id"] ?? node.attributes["id"],
                  let relationship = rels[relationID] else {
                warnings.append("Slide \(ordinal): the slide list entry does not point at a slide; imported as an empty card.")
                return SlideEntry(ordinal: ordinal, url: nil)
            }
            guard let url = resolve(relationship.target, relativeTo: base, root: root) else {
                warnings.append("Slide \(ordinal): the slide link points outside the presentation; imported as an empty card.")
                return SlideEntry(ordinal: ordinal, url: nil)
            }
            return SlideEntry(ordinal: ordinal, url: url)
        }
    }

    /// The fallback: every `ppt/slides/slideN.xml`, numerically sorted.
    private static func discoveredSlides(in root: URL) -> [SlideEntry] {
        let directory = root.appendingPathComponent("ppt/slides")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let numbered = names.compactMap { name -> (number: Int, name: String)? in
            guard name.hasPrefix("slide"), name.hasSuffix(".xml") else { return nil }
            let digits = name.dropFirst("slide".count).dropLast(".xml".count)
            guard !digits.isEmpty, digits.allSatisfy({ $0.isNumber }), let number = Int(digits) else { return nil }
            return (number, name)
        }.sorted { $0.number < $1.number }

        return numbered.enumerated().map { index, item in
            SlideEntry(ordinal: index + 1,
                       url: directory.appendingPathComponent(item.name))
        }
    }

    // MARK: - Relationships and paths

    private struct Relationship {
        var id: String
        var type: String
        var target: String
    }

    /// `.rels` files are a flat list of `<Relationship Id Type Target>`.
    private static func relationships(at url: URL) -> [String: Relationship] {
        guard let document = try? readXML(url, slide: 0) else { return [:] }
        var result: [String: Relationship] = [:]
        for node in document.descendants("Relationship") {
            guard let id = node.attribute("Id"), let target = node.attribute("Target") else { continue }
            result[id] = Relationship(id: id, type: node.attribute("Type") ?? "", target: target)
        }
        return result
    }

    /// Resolve a relationship target, which is relative to the part that owns
    /// the rels file (`../notesSlides/notesSlide2.xml`), and refuse anything
    /// that escapes the extracted archive.
    private static func resolve(_ target: String, relativeTo directory: URL, root: URL) -> URL? {
        let absolute = target.hasPrefix("/")
        let path = absolute ? String(target.dropFirst()) : target
        let base = absolute ? root : directory
        let resolved = base.appendingPathComponent(path).standardizedFileURL
        let rootPath = root.standardizedFileURL.path
        guard resolved.path == rootPath || resolved.path.hasPrefix(rootPath + "/") else { return nil }
        return resolved
    }

    /// Notes belong to a slide through that slide's rels, not through a shared
    /// filename number. Filename matching is only the fallback for decks with
    /// no rels at all.
    private static func notesURL(for slideURL: URL,
                                 ordinal: Int,
                                 root: URL,
                                 warnings: inout [String]) -> URL? {
        let slideDirectory = slideURL.deletingLastPathComponent()
        let relsURL = slideDirectory
            .appendingPathComponent("_rels")
            .appendingPathComponent(slideURL.lastPathComponent + ".rels")
        let rels = relationships(at: relsURL)
        // Sorted by id so a malformed file with several notes links still
        // produces the same import every time.
        if let relationship = rels.values
            .filter({ $0.type.hasSuffix("/notesSlide") })
            .sorted(by: { $0.id < $1.id })
            .first {
            guard let target = resolve(relationship.target, relativeTo: slideDirectory, root: root) else {
                warnings.append("Slide \(ordinal): the speaker notes link points outside the presentation; imported without notes.")
                return nil
            }
            guard FileManager.default.fileExists(atPath: target.path) else {
                warnings.append("Slide \(ordinal): the speaker notes file is missing; imported without notes.")
                return nil
            }
            return target
        }

        guard let number = partNumber(slideURL, prefix: "slide") else { return nil }
        let candidate = root.appendingPathComponent("ppt/notesSlides/notesSlide\(number).xml")
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    private static func partNumber(_ url: URL, prefix: String) -> Int? {
        let name = url.lastPathComponent
        guard name.hasPrefix(prefix), name.hasSuffix(".xml") else { return nil }
        let digits = name.dropFirst(prefix.count).dropLast(".xml".count)
        return Int(digits)
    }

    // MARK: - Slide XML

    private struct ParsedSlide {
        var title: String
        var hasPicture: Bool
    }

    private static func parseSlide(at url: URL, ordinal: Int) throws -> ParsedSlide {
        let document = try readXML(url, slide: ordinal)
        return ParsedSlide(title: title(in: document), hasPicture: hasPicture(in: document))
    }

    /// The title placeholder. Scoped to the shape's own `p:txBody`, so a body
    /// placeholder that happens to mention the word "title" cannot leak in.
    private static func title(in root: XMLNode) -> String {
        for shape in root.descendants("sp") {
            guard let placeholder = shape.child("nvSpPr")?.descendants("ph").first,
                  let type = placeholder.attribute("type"),
                  type == "title" || type == "ctrTitle" else { continue }
            return collapsed(plainText(in: shape.child("txBody")))
        }
        return ""
    }

    /// A title is one line: paragraphs in the placeholder are joined with a
    /// space and whitespace runs collapsed. (CardMarkdown would flatten a
    /// newline in a title to a space anyway; doing it here keeps the card
    /// canonical before it reaches the format layer.)
    private static func collapsed(_ text: String) -> String {
        let cleaned = text
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{200B}", with: "")
        return cleaned
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" })
            .joined(separator: " ")
    }

    /// Plain text of a text body, used for titles. Runs and fields contribute
    /// their `a:t`; a line break becomes a space because a title is one line.
    private static func plainText(in textBody: XMLNode?) -> String {
        guard let textBody else { return "" }
        var paragraphs: [String] = []
        for paragraph in textBody.children("p") {
            var text = ""
            for child in paragraph.children {
                switch child.localName {
                case "r", "fld":
                    text += child.child("t")?.text ?? ""
                case "br":
                    text += " "
                default:
                    break
                }
            }
            paragraphs.append(text)
        }
        return paragraphs.joined(separator: " ")
    }

    /// `p:pic` is a picture shape; `a:blip` covers a picture used as a shape or
    /// slide fill. Either is content.
    private static func hasPicture(in root: XMLNode) -> Bool {
        !root.descendants("pic").isEmpty || !root.descendants("blip").isEmpty
    }

    // MARK: - Notes XML

    /// The notes body, with the page furniture removed.
    ///
    /// PowerPoint writes furniture placeholders onto every notes page: the
    /// slide image (`sldImg`), the slide number (`sldNum`) and the header,
    /// footer and date shapes. "3" or a client name appearing in every card is
    /// exactly the kind of noise that makes imported notes unusable, so only
    /// `type="body"` is read. If a producer omitted the type, take every text
    /// shape that is not one of those placeholders.
    private static func notesText(in root: XMLNode) -> String {
        let shapes = root.descendants("sp")
        let bodyShapes = shapes.filter {
            placeholderType(of: $0) == "body" && $0.child("txBody") != nil
        }

        let chosen: [XMLNode]
        if !bodyShapes.isEmpty {
            chosen = bodyShapes
        } else {
            let furniture: Set<String> = ["sldNum", "hdr", "ftr", "dt", "sldImg", "title", "ctrTitle"]
            chosen = shapes.filter { shape in
                guard shape.child("txBody") != nil else { return false }
                guard let type = placeholderType(of: shape) else { return true }
                return !furniture.contains(type)
            }
        }

        var lines: [String] = []
        for shape in chosen {
            guard let textBody = shape.child("txBody") else { continue }
            for paragraph in textBody.children("p") {
                lines.append(paragraphMarkdown(paragraph))
            }
        }
        return canonicalBody(lines.joined(separator: "\n"))
    }

    private static func placeholderType(of shape: XMLNode) -> String? {
        shape.child("nvSpPr")?.descendants("ph").first?.attribute("type")
    }

    private enum ParagraphPiece {
        case text(String, bold: Bool, italic: Bool)
        case lineBreak
    }

    /// One `a:p` as one markdown line (or several, if it contains `a:br`).
    ///
    /// Emphasis is applied only when every non-empty text run in the paragraph
    /// shares the same bold/italic state and the paragraph has no hard break.
    /// That is deliberately conservative: `**a** b` is worse than `a b` if the
    /// speaker expected a plain sentence, and partially-wrapped text can leave
    /// unbalanced markers. Mixed runs stay plain.
    private static func paragraphMarkdown(_ paragraph: XMLNode) -> String {
        var pieces: [ParagraphPiece] = []
        for child in paragraph.children {
            switch child.localName {
            case "r", "fld":
                let properties = child.child("rPr")
                pieces.append(.text(child.child("t")?.text ?? "",
                                    bold: isOn(properties?.attribute("b")),
                                    italic: isOn(properties?.attribute("i"))))
            case "br":
                pieces.append(.lineBreak)
            default:
                break
            }
        }

        var raw = ""
        var signatures: [(bold: Bool, italic: Bool)] = []
        for piece in pieces {
            switch piece {
            case .text(let value, let bold, let italic):
                raw += value
                if value.contains(where: { !$0.isWhitespace }) {
                    signatures.append((bold, italic))
                }
            case .lineBreak:
                raw += "\n"
            }
        }

        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        var formatted = text
        if !text.contains("\n"),
           let first = signatures.first,
           signatures.allSatisfy({ $0.bold == first.bold && $0.italic == first.italic }) {
            formatted = emphasised(text, bold: first.bold, italic: first.italic)
        }

        return isBullet(paragraph) ? "- " + formatted : formatted
    }

    /// Markdown emphasis around the non-whitespace core, so surrounding spaces
    /// can never produce `** text **` (which is not emphasis).
    private static func emphasised(_ text: String, bold: Bool, italic: Bool) -> String {
        let marker = bold && italic ? "***" : bold ? "**" : italic ? "*" : ""
        guard !marker.isEmpty else { return text }
        guard let first = text.firstIndex(where: { !$0.isWhitespace }),
              let last = text.lastIndex(where: { !$0.isWhitespace }) else { return text }
        let lead = String(text[..<first])
        let core = String(text[first...last])
        let trail = String(text[text.index(after: last)...])
        return lead + marker + core + marker + trail
    }

    /// A bullet is a paragraph whose `a:pPr` carries `buChar` or `buAutoNum`.
    /// `buNone` means the author removed the bullet, so it is not one.
    private static func isBullet(_ paragraph: XMLNode) -> Bool {
        guard let properties = paragraph.child("pPr") else { return false }
        return properties.children.contains {
            $0.localName == "buChar" || $0.localName == "buAutoNum"
        }
    }

    private static func isOn(_ value: String?) -> Bool {
        guard let value else { return false }
        return value == "1" || value.lowercased() == "true" || value.lowercased() == "on"
    }

    /// Trim blank lines at the edges (FORMAT.md rule 6), fold CR, and drop the
    /// non-breaking/zero-width characters PowerPoint likes to insert. Internal
    /// blank lines are meaningful and stay.
    private static func canonicalBody(_ text: String) -> String {
        let normalised = text
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalised
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - XML

    /// Read one part. A read failure is reported as `.unreadable` with a fixed
    /// reason string: pulling the parser's localized message in here would make
    /// warnings depend on the user's locale, and only the slide number is
    /// useful to the person importing.
    private static func readXML(_ url: URL, slide: Int) throws -> XMLNode {
        guard let data = try? Data(contentsOf: url) else {
            throw ImportError.unreadable(slide: slide, reason: "the file could not be read")
        }
        do {
            return try XMLTree.parse(data)
        } catch {
            throw ImportError.unreadable(slide: slide, reason: "the XML is not well formed")
        }
    }
}

// MARK: - A tiny read-only XML tree

/// `XMLParser` is a streaming parser, which is the right tool but the wrong
/// shape for "find the title placeholder": every question here is a query over
/// a part that is only a few kilobytes. This delegate builds the smallest tree
/// that can answer those queries and does nothing else.
private final class XMLNode {
    let name: String
    let attributes: [String: String]
    var children: [XMLNode] = []
    var textParts: [String] = []

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    /// Namespace processing is off, so names keep their prefix (`p:sp`,
    /// `a:t`). Everything here compares the local half.
    var localName: String {
        guard let colon = name.lastIndex(of: ":") else { return name }
        return String(name[name.index(after: colon)...])
    }

    /// Decoded character data, including CDATA sections.
    var text: String { textParts.joined() }

    func child(_ localName: String) -> XMLNode? {
        children.first { $0.localName == localName }
    }

    func children(_ localName: String) -> [XMLNode] {
        children.filter { $0.localName == localName }
    }

    /// Depth-first, document order.
    func descendants(_ localName: String) -> [XMLNode] {
        var found: [XMLNode] = []
        for child in children {
            if child.localName == localName { found.append(child) }
            found.append(contentsOf: child.descendants(localName))
        }
        return found
    }

    /// Exact qualified name first (`r:id`, `Id`, `type`), then any attribute
    /// whose local name matches. XMLParser hands attributes back exactly as
    /// written when namespace processing is off, so both forms are needed.
    func attribute(_ name: String) -> String? {
        if let exact = attributes[name] { return exact }
        return attributes.first { localPart(of: $0.key) == name }?.value
    }

    private func localPart(of key: String) -> String {
        guard let colon = key.lastIndex(of: ":") else { return key }
        return String(key[key.index(after: colon)...])
    }
}

private final class XMLTreeBuilder: NSObject, XMLParserDelegate {
    var root: XMLNode?
    var failure: Error?
    private var stack: [XMLNode] = []

    func parser(_ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let node = XMLNode(name: elementName, attributes: attributeDict)
        if let parent = stack.last {
            parent.children.append(node)
        } else {
            root = node
        }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.textParts.append(string)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        stack.last?.textParts.append(String(decoding: CDATABlock, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        if !stack.isEmpty { stack.removeLast() }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        if failure == nil { failure = parseError }
    }
}

private enum XMLTree {
    static func parse(_ data: Data) throws -> XMLNode {
        let builder = XMLTreeBuilder()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        guard parser.parse(), builder.failure == nil, let root = builder.root else {
            throw XMLTreeError.malformed
        }
        return root
    }
}

private enum XMLTreeError: Error {
    case malformed
}
