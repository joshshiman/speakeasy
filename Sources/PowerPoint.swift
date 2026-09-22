// Pull speaker notes out of a .pptx.
//
// A .pptx is a zip of XML. Rather than take on a zip dependency, this shells
// out to /usr/bin/unzip, which ships with macOS, and parses the XML with
// Foundation's XMLDocument.
//
// The parts that matter:
//   ppt/slides/slide<N>.xml        the slide, including its title placeholder
//   ppt/notesSlides/notesSlide<N>.xml   the speaker notes for slide N
//
// XPath uses local-name() throughout so there is no namespace registration to
// get wrong: these files use the a: and p: prefixes bound to long DrawingML and
// PresentationML namespace URIs.

import Foundation

enum PowerPointImport {
    struct Slide {
        var number: Int
        var title: String
        var notes: String
    }

    enum Failure: LocalizedError {
        case notAZip(String)
        case noSlides

        var errorDescription: String? {
            switch self {
            case .notAZip(let detail):
                return "That file could not be opened as a PowerPoint document. \(detail)"
            case .noSlides:
                return "No slides were found inside that file."
            }
        }
    }

    // MARK: Entry point

    static func read(_ url: URL) throws -> [Slide] {
        let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("SpeakEasy-pptx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch,
                                               withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        try unzip(url, into: scratch)

        let slidesDir = scratch.appendingPathComponent("ppt/slides")
        let notesDir = scratch.appendingPathComponent("ppt/notesSlides")

        let numbers = slideNumbers(in: slidesDir)
        guard !numbers.isEmpty else { throw Failure.noSlides }

        return numbers.map { n in
            let slide = slidesDir.appendingPathComponent("slide\(n).xml")
            let notes = notesDir.appendingPathComponent("notesSlide\(n).xml")
            return Slide(number: n,
                         title: title(in: slide),
                         notes: notesText(in: notes))
        }
    }

    // MARK: Unzipping

    private static func unzip(_ archive: URL, into directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        // -o overwrite, -q quiet, -d destination.
        process.arguments = ["-o", "-q", archive.path, "-d", directory.path]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = Pipe()

        try process.run()
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        // unzip returns 1 for warnings, which is fine for our purposes.
        guard process.terminationStatus <= 1 else {
            let detail = String(data: errorData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw Failure.notAZip(detail)
        }
    }

    private static func slideNumbers(in directory: URL) -> [Int] {
        let names = (try? FileManager.default
            .contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name -> Int? in
            guard name.hasPrefix("slide"), name.hasSuffix(".xml") else { return nil }
            let digits = name.dropFirst("slide".count).dropLast(".xml".count)
            return Int(digits)
        }.sorted()
    }

    // MARK: XML

    private static func document(at url: URL) -> XMLDocument? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? XMLDocument(data: data, options: [])
    }

    /// The slide's title placeholder, if it has one.
    private static func title(in url: URL) -> String {
        guard let doc = document(at: url) else { return "" }
        let xpath = "//*[local-name()='sp']"
            + "[.//*[local-name()='ph'][@type='title' or @type='ctrTitle']]"
            + "//*[local-name()='t']"
        guard let nodes = try? doc.nodes(forXPath: xpath) else { return "" }
        let text = nodes.compactMap { $0.stringValue }.joined()
        return normalise(text)
    }

    /// The notes body. Skips the slide-number placeholder that PowerPoint puts
    /// in every notes page, which would otherwise show up as a stray digit.
    private static func notesText(in url: URL) -> String {
        guard let doc = document(at: url) else { return "" }

        let bodyPath = "//*[local-name()='sp']"
            + "[.//*[local-name()='ph'][@type='body']]"
            + "//*[local-name()='p']"
        var paragraphs = (try? doc.nodes(forXPath: bodyPath)) ?? []

        if paragraphs.isEmpty {
            // Some decks omit the placeholder type. Fall back to every
            // paragraph outside a slide-number placeholder.
            let anyPath = "//*[local-name()='sp']"
                + "[not(.//*[local-name()='ph'][@type='sldNum'])]"
                + "//*[local-name()='p']"
            paragraphs = (try? doc.nodes(forXPath: anyPath)) ?? []
        }

        let lines: [String] = paragraphs.map { paragraph in
            let runs = (try? paragraph.nodes(forXPath: ".//*[local-name()='t']")) ?? []
            return normalise(runs.compactMap { $0.stringValue }.joined())
        }

        // Collapse runs of blank lines to a single one.
        var out: [String] = []
        for line in lines {
            if line.isEmpty, out.last?.isEmpty ?? true { continue }
            out.append(line)
        }
        while out.last?.isEmpty == true { out.removeLast() }
        return out.joined(separator: "\n")
    }

    private static func normalise(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    // MARK: Conversion

    /// Slides become pages in order, so page numbers line up with slide
    /// numbers. Slides with no notes still get a page: losing that alignment
    /// mid-demo is worse than a few sparse pages.
    static func pages(from slides: [Slide]) -> [NotesStore.Page] {
        slides.map { slide in
            let title = slide.title.isEmpty ? "Slide \(slide.number)" : slide.title
            return NotesStore.Page(title: title, body: slide.notes)
        }
    }
}
