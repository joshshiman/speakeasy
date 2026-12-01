import Foundation
import SpeakEasyModel

/// Checks for the PowerPoint importer.
///
/// Each deck here is built in the check itself: real parts on disk, a real Zip
/// made with `/usr/bin/zip`, thrown away afterwards. Nothing depends on a
/// fixture checked into the repository, so the checks run on any machine with
/// Command Line Tools and a sample deck cannot drift away from the code.
///
/// The cases are named after the promise they protect: every slide becomes a
/// card, notes do not leak onto titles, and a broken slide still lands as a
/// card with a warning naming it.
enum PowerPointChecks {
    static func run() {
        let temp = TempSpace()
        mainDeck(temp)
        noNotesDeck(temp)
        formatting(temp)
        orderAndNotesLinks(temp)
        titlePlaceholders(temp)
        failures(temp)
        malformedSlide(temp)
        malformedNotes(temp)
    }

    // MARK: - 1. Four slides, four cards

    private static func mainDeck(_ temp: TempSpace) {
        checks.suite("pptx · one slide, one card") {
            guard let url = try? temp.makeDeck(mainParts(), named: "Quarterly Review.pptx"),
                  let result = try? PowerPointImport.import(url: url) else {
                checks.check("the fixture deck imports", false)
                return
            }

            let cards = result.deck.cards
            checks.equal("the deck's name is the file's basename", result.deck.name, "Quarterly Review")
            checks.equal("four slides become four cards", cards.count, 4)
            checks.equal("the slide count is reported", result.slides, 4)
            checks.equal("cards stay in slide order", cards.map(\.title), ["Welcome", "", "", ""])

            checks.equal("the title placeholder becomes the card title",
                         cards[0].title, "Welcome")
            checks.equal("the notes body becomes the card body, verbatim",
                         cards[0].body,
                         "Open with the invoice story\n- Point about the audit trail\n- **12% faster to close**")
            checks.equal("a slide with notes and no title still gets the notes",
                         cards[1].body,
                         "Second slide, no title\nA second paragraph.")
            checks.equal("a picture with no notes becomes a named placeholder",
                         cards[2].body, "![Slide 3](slide:3)")
            checks.equal("a slide with nothing at all is still a card", cards[3].body, "")
            checks.equal("the empty card has no invented title", cards[3].title, "")

            checks.equal("two slides produced real notes", result.withNotes, 2)
            checks.equal("one slide was picture-only", result.imageOnly, 1)
            checks.equal("one slide was empty", result.empty, 1)
            checks.check("a clean deck produces no warnings", result.warnings.isEmpty)

            let bodies = cards.map(\.body).joined(separator: "\n")
            for paragraph in ["Open with the invoice story",
                              "Point about the audit trail",
                              "12% faster to close",
                              "Second slide, no title",
                              "A second paragraph."] {
                checks.equal("each note paragraph appears exactly once — \(paragraph)",
                             occurrences(of: paragraph, in: bodies), 1)
            }

            checks.check("the notes slide number is not imported as a note",
                         !bodies.contains("SLIDENUM-42"))
            checks.check("the notes page header is not imported as a note",
                         !bodies.contains("HEADER-42"))
        }
    }

    // MARK: - 2. A deck with no notes

    private static func noNotesDeck(_ temp: TempSpace) {
        checks.suite("pptx · no notes anywhere") {
            guard let url = try? temp.makeDeck(noNotesParts(), named: "Silent.pptx"),
                  let result = try? PowerPointImport.import(url: url) else {
                checks.check("a deck with zero notes imports instead of throwing", false)
                return
            }

            checks.equal("zero notes still yields every card", result.deck.cards.count, 4)
            checks.equal("the slide count survives", result.slides, 4)
            checks.equal("no slide claims to have notes", result.withNotes, 0)
            checks.equal("the picture slide is counted", result.imageOnly, 1)
            checks.equal("the three wordless slides are counted", result.empty, 3)
            checks.equal("the title-only slide keeps its title",
                         result.deck.cards[0].title, "Welcome")
            checks.equal("the title-only slide has no invented body",
                         result.deck.cards[0].body, "")
            checks.check("nothing was skipped, so there is nothing to warn about",
                         result.warnings.isEmpty)
        }
    }

    // MARK: - 3. Run formatting

    private static func formatting(_ temp: TempSpace) {
        checks.suite("pptx · run formatting") {
            let paragraphs: [NoteParagraph] = [
                .bold("like this"),
                .mixed(bold: "loud", plain: " quiet"),
                .italic("softly"),
                .lineBreak("first", "second"),
                .bulletBold("bold bullet"),
                .plain("Ampersand & less-than < here"),
                .cdata("CDATA <kept> & decoded"),
            ]
            let parts = singleSlideParts(notes: paragraphs)
            guard let url = try? temp.makeDeck(parts, named: "Formatting.pptx"),
                  let result = try? PowerPointImport.import(url: url),
                  let body = result.deck.cards.first?.body else {
                checks.check("the formatting fixture imports", false)
                return
            }

            checks.equal("uniform bold becomes ** text **, italic becomes * text *",
                         body,
                         "**like this**\nloud quiet\n*softly*\nfirst\nsecond\n- **bold bullet**\nAmpersand & less-than < here\nCDATA <kept> & decoded")

            let lines = body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            checks.equal("a bold run is wrapped exactly once", lines[0], "**like this**")
            checks.equal("a paragraph with mixed runs stays plain", lines[1], "loud quiet")
            checks.check("mixed runs leave no stray asterisks", !lines[1].contains("*"))
            checks.equal("an italic run is wrapped exactly once", lines[2], "*softly*")
            checks.equal("a hard break stays a hard break", lines[3] + "|" + lines[4], "first|second")
            checks.equal("a bullet keeps its marker outside the emphasis",
                         lines[5], "- **bold bullet**")
            checks.equal("entities in the XML are decoded", lines[6], "Ampersand & less-than < here")
            checks.equal("CDATA is read as text", lines[7], "CDATA <kept> & decoded")
        }
    }

    // MARK: - 4. Order and notes links

    /// Slide order is the presentation's `p:sldIdLst`, and notes belong to a
    /// slide through that slide's own rels. Both are deliberately made to
    /// disagree with filename numbers here; filename order would fail.
    private static func orderAndNotesLinks(_ temp: TempSpace) {
        checks.suite("pptx · presentation order and notes links") {
            let parts: [String: String] = [
                "[Content_Types].xml": contentTypes,
                "ppt/presentation.xml": presentationXML(ids: ["rId2", "rId3"]),
                "ppt/_rels/presentation.xml.rels": presentationRelsXML([
                    (id: "rId2", target: "slides/slide2.xml"),
                    (id: "rId3", target: "slides/slide1.xml"),
                ]),
                "ppt/slides/slide1.xml": slideXML(title: "Second in show"),
                "ppt/slides/slide2.xml": slideXML(title: "First in show"),
                "ppt/notesSlides/notesSlide1.xml": notesXML(paragraphs: [.plain("notes for the first card")]),
                "ppt/notesSlides/notesSlide2.xml": notesXML(paragraphs: [.plain("notes for the second card")]),
                "ppt/slides/_rels/slide1.xml.rels": slideRelsXML(notesTarget: "../notesSlides/notesSlide2.xml"),
                "ppt/slides/_rels/slide2.xml.rels": slideRelsXML(notesTarget: "../notesSlides/notesSlide1.xml"),
            ]

            guard let url = try? temp.makeDeck(parts, named: "Order.pptx"),
                  let result = try? PowerPointImport.import(url: url) else {
                checks.check("the ordering fixture imports", false)
                return
            }

            checks.equal("cards follow the presentation's slide list, not the part numbers",
                         result.deck.cards.map(\.title), ["First in show", "Second in show"])
            checks.equal("notes follow the slide's own relationship",
                         result.deck.cards[0].body, "notes for the first card")
            checks.equal("the other slide's notes do not migrate",
                         result.deck.cards[1].body, "notes for the second card")
            checks.equal("both slides count as having notes", result.withNotes, 2)
        }
    }

    // MARK: - 5. Which shape is the title

    private static func titlePlaceholders(_ temp: TempSpace) {
        checks.suite("pptx · title placeholders") {
            let subtitle = """
            <p:sp><p:nvSpPr><p:cNvPr id="9" name="Subtitle 1"/><p:cNvSpPr/><p:nvPr><p:ph type="subTitle" idx="1"/></p:nvPr></p:nvSpPr><p:txBody><a:bodyPr/><a:p><a:r><a:t>Subtitle only, not a title</a:t></a:r></a:p></p:txBody></p:sp>
            """
            let bodyText = """
            <p:sp><p:nvSpPr><p:cNvPr id="8" name="Body 1"/><p:cNvSpPr/><p:nvPr><p:ph type="body" idx="2"/></p:nvPr></p:nvSpPr><p:txBody><a:bodyPr/><a:p><a:r><a:t>Body text, not a title</a:t></a:r></a:p></p:txBody></p:sp>
            """

            var parts = singleSlideParts(notes: [])
            parts["ppt/slides/slide1.xml"] = slideXML(title: "Plain title", extraShapes: bodyText)
            parts["ppt/slides/slide2.xml"] = slideXML(title: "Centered", titlePlaceholder: "ctrTitle")
            parts["ppt/slides/slide3.xml"] = slideXML(extraShapes: subtitle)
            parts["ppt/presentation.xml"] = presentationXML(ids: ["rId1", "rId2", "rId3"])
            parts["ppt/_rels/presentation.xml.rels"] = presentationRelsXML([
                (id: "rId1", target: "slides/slide1.xml"),
                (id: "rId2", target: "slides/slide2.xml"),
                (id: "rId3", target: "slides/slide3.xml"),
            ])

            guard let url = try? temp.makeDeck(parts, named: "Titles.pptx"),
                  let result = try? PowerPointImport.import(url: url) else {
                checks.check("the title fixture imports", false)
                return
            }

            checks.equal("a title placeholder is the title",
                         result.deck.cards[0].title, "Plain title")
            checks.check("a body placeholder is not the title",
                         result.deck.cards[0].title != "Body text, not a title")
            checks.equal("a centered title placeholder is a title",
                         result.deck.cards[1].title, "Centered")
            checks.equal("a subtitle is not a title", result.deck.cards[2].title, "")
            checks.equal("the three slides still produce three cards", result.deck.cards.count, 3)
        }
    }

    // MARK: - 6. Whole-file failures

    private static func failures(_ temp: TempSpace) {
        checks.suite("pptx · not a presentation") {
            let text = temp.root.appendingPathComponent("Notes.pptx")
            try? "This is plain text, not a Zip archive at all.".write(to: text, atomically: true, encoding: .utf8)

            do {
                _ = try PowerPointImport.import(url: text)
                checks.check("a non-Zip file throws .notAZip", false)
            } catch PowerPointImport.ImportError.notAZip {
                checks.check("a non-Zip file throws .notAZip", true)
            } catch {
                checks.check("a non-Zip file throws .notAZip (got \(error))", false)
            }

            guard let zip = try? temp.makeDeck(["readme.txt": "A Zip, but not a presentation."],
                                               named: "Archive.pptx") else {
                checks.check("a Zip without ppt/presentation.xml throws .notAPresentation", false)
                return
            }
            do {
                _ = try PowerPointImport.import(url: zip)
                checks.check("a Zip without ppt/presentation.xml throws .notAPresentation", false)
            } catch PowerPointImport.ImportError.notAPresentation {
                checks.check("a Zip without ppt/presentation.xml throws .notAPresentation", true)
            } catch {
                checks.check("a Zip without ppt/presentation.xml throws .notAPresentation (got \(error))", false)
            }
        }
    }

    // MARK: - 7. A malformed slide

    private static func malformedSlide(_ temp: TempSpace) {
        checks.suite("pptx · malformed slide XML") {
            let parts: [String: String] = [
                "[Content_Types].xml": contentTypes,
                "ppt/presentation.xml": presentationXML(ids: ["rId1", "rId2"]),
                "ppt/_rels/presentation.xml.rels": presentationRelsXML([
                    (id: "rId1", target: "slides/slide1.xml"),
                    (id: "rId2", target: "slides/slide2.xml"),
                ]),
                "ppt/slides/slide1.xml": """
                <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                <p:sld \(namespaces)><p:cSld><p:spTree><p:nvGrpSpPr/>
                """,
                "ppt/slides/slide2.xml": slideXML(title: "Good slide"),
                "ppt/notesSlides/notesSlide2.xml": notesXML(paragraphs: [.plain("notes on the good slide")]),
                "ppt/slides/_rels/slide2.xml.rels": slideRelsXML(notesTarget: "../notesSlides/notesSlide2.xml"),
            ]

            guard let url = try? temp.makeDeck(parts, named: "Broken.pptx") else {
                checks.check("the malformed-slide fixture is built", false)
                return
            }

            do {
                let result = try PowerPointImport.import(url: url)
                checks.equal("a bad slide does not throw away the deck",
                             result.deck.cards.count, 2)
                checks.equal("the bad slide keeps its place as an empty card",
                             result.deck.cards[0].title, "")
                checks.equal("the bad slide's card is empty", result.deck.cards[0].body, "")
                checks.equal("the slide after it is unaffected",
                             result.deck.cards[1].title, "Good slide")
                checks.equal("the good slide's notes still import",
                             result.deck.cards[1].body, "notes on the good slide")
                checks.equal("the total slide count is unchanged", result.slides, 2)
                checks.equal("exactly one warning", result.warnings.count, 1)
                checks.check("the warning names the slide that failed",
                             result.warnings.first?.contains("Slide 1") == true)
                checks.check("the warning says what happened",
                             result.warnings.first?.contains("could not be read") == true)
            } catch {
                checks.check("a malformed slide never throws (\(error))", false)
            }
        }
    }

    // MARK: - 8. Malformed notes

    private static func malformedNotes(_ temp: TempSpace) {
        checks.suite("pptx · malformed notes XML") {
            var parts = singleSlideParts(notes: [])
            parts["ppt/notesSlides/notesSlide1.xml"] = "<p:notes><p:cSld>"
            parts["ppt/slides/_rels/slide1.xml.rels"] = slideRelsXML(notesTarget: "../notesSlides/notesSlide1.xml")

            guard let url = try? temp.makeDeck(parts, named: "BadNotes.pptx"),
                  let result = try? PowerPointImport.import(url: url) else {
                checks.check("bad notes do not throw", false)
                return
            }

            checks.equal("the card survives with its title",
                         result.deck.cards.first?.title, "Slide one")
            checks.equal("the card has no notes text", result.deck.cards.first?.body, "")
            checks.equal("the card is counted as empty", result.empty, 1)
            checks.equal("exactly one warning", result.warnings.count, 1)
            checks.check("the warning names the slide whose notes failed",
                         result.warnings.first?.contains("Slide 1") == true)
            checks.check("the warning mentions the notes",
                         result.warnings.first?.lowercased().contains("notes") == true)
        }
    }

    // MARK: - Fixtures

    private static func mainParts() -> [String: String] {
        [
            "[Content_Types].xml": contentTypes,
            "ppt/presentation.xml": presentationXML(ids: ["rId2", "rId3", "rId4", "rId5"]),
            "ppt/_rels/presentation.xml.rels": presentationRelsXML([
                (id: "rId2", target: "slides/slide1.xml"),
                (id: "rId3", target: "slides/slide2.xml"),
                (id: "rId4", target: "slides/slide3.xml"),
                (id: "rId5", target: "slides/slide4.xml"),
            ]),
            "ppt/slides/slide1.xml": slideXML(title: "Welcome"),
            "ppt/slides/slide2.xml": slideXML(),
            "ppt/slides/slide3.xml": slideXML(picture: true),
            "ppt/slides/slide4.xml": slideXML(),
            "ppt/notesSlides/notesSlide1.xml": notesXML(paragraphs: [
                .plain("Open with the invoice story"),
                .bullet("Point about the audit trail"),
                .bulletBold("12% faster to close"),
            ]),
            "ppt/notesSlides/notesSlide2.xml": notesXML(paragraphs: [
                .plain("Second slide, no title"),
                .plain("A second paragraph."),
            ]),
            "ppt/slides/_rels/slide1.xml.rels": slideRelsXML(notesTarget: "../notesSlides/notesSlide1.xml"),
            "ppt/slides/_rels/slide2.xml.rels": slideRelsXML(notesTarget: "../notesSlides/notesSlide2.xml"),
        ]
    }

    /// The same four slides with every notes part and rels file removed.
    private static func noNotesParts() -> [String: String] {
        [
            "[Content_Types].xml": contentTypes,
            "ppt/presentation.xml": presentationXML(ids: ["rId2", "rId3", "rId4", "rId5"]),
            "ppt/_rels/presentation.xml.rels": presentationRelsXML([
                (id: "rId2", target: "slides/slide1.xml"),
                (id: "rId3", target: "slides/slide2.xml"),
                (id: "rId4", target: "slides/slide3.xml"),
                (id: "rId5", target: "slides/slide4.xml"),
            ]),
            "ppt/slides/slide1.xml": slideXML(title: "Welcome"),
            "ppt/slides/slide2.xml": slideXML(),
            "ppt/slides/slide3.xml": slideXML(picture: true),
            "ppt/slides/slide4.xml": slideXML(),
        ]
    }

    private static func singleSlideParts(notes: [NoteParagraph]) -> [String: String] {
        [
            "[Content_Types].xml": contentTypes,
            "ppt/presentation.xml": presentationXML(ids: ["rId1"]),
            "ppt/_rels/presentation.xml.rels": presentationRelsXML([
                (id: "rId1", target: "slides/slide1.xml"),
            ]),
            "ppt/slides/slide1.xml": slideXML(title: "Slide one"),
            "ppt/notesSlides/notesSlide1.xml": notesXML(paragraphs: notes),
            "ppt/slides/_rels/slide1.xml.rels": slideRelsXML(notesTarget: "../notesSlides/notesSlide1.xml"),
        ]
    }

    // MARK: - Part builders

    private static let namespaces =
        #"xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" "#
        + #"xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" "#
        + #"xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main""#

    private static let contentTypes = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="xml" ContentType="application/xml"/><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/></Types>
    """

    private static func presentationXML(ids: [String]) -> String {
        let list = ids.enumerated().map { index, relationship in
            #"<p:sldId id="\#(256 + index)" r:id="\#(relationship)"/>"#
        }.joined()
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:presentation \(namespaces)><p:sldIdLst>\(list)</p:sldIdLst></p:presentation>
        """
    }

    private static func presentationRelsXML(_ targets: [(id: String, target: String)]) -> String {
        let relationships = targets.map { entry in
            #"<Relationship Id="\#(entry.id)" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="\#(entry.target)"/>"#
        }.joined()
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(relationships)</Relationships>
        """
    }

    private static func slideRelsXML(notesTarget: String?) -> String {
        var relationships = ""
        if let notesTarget {
            relationships = #"<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesSlide" Target="\#(notesTarget)"/>"#
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(relationships)</Relationships>
        """
    }

    private static func slideXML(title: String? = nil,
                                 titlePlaceholder: String = "title",
                                 picture: Bool = false,
                                 extraShapes: String = "") -> String {
        var shapes = ""
        if let title {
            shapes += """
            <p:sp><p:nvSpPr><p:cNvPr id="2" name="Title 1"/><p:cNvSpPr/><p:nvPr><p:ph type="\(titlePlaceholder)"/></p:nvPr></p:nvSpPr><p:txBody><a:bodyPr/><a:p><a:r><a:rPr lang="en-US"/><a:t>\(xmlEscaped(title))</a:t></a:r></a:p></p:txBody></p:sp>
            """
        }
        if picture {
            shapes += """
            <p:pic><p:nvPicPr><p:cNvPr id="3" name="Picture 2"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed="rId2"/><a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr/></p:pic>
            """
        }
        shapes += extraShapes
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:sld \(namespaces)><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>\(shapes)</p:spTree></p:cSld></p:sld>
        """
    }

    private enum NoteParagraph {
        case plain(String)
        case bold(String)
        case italic(String)
        case mixed(bold: String, plain: String)
        case bullet(String)
        case bulletBold(String)
        case lineBreak(String, String)
        case cdata(String)
    }

    private static let bulletProperties = #"<a:pPr marL="228600" indent="-228600"><a:buFont typeface="Arial"/><a:buChar char="•"/></a:pPr>"#

    private static func runXML(_ text: String,
                               bold: Bool = false,
                               italic: Bool = false) -> String {
        var properties = #"<a:rPr lang="en-US""#
        if bold { properties += #" b="1""# }
        if italic { properties += #" i="1""# }
        properties += "/>"
        return "<a:r>\(properties)<a:t>\(xmlEscaped(text))</a:t></a:r>"
    }

    private static func paragraphXML(_ paragraph: NoteParagraph) -> String {
        switch paragraph {
        case .plain(let text):
            return "<a:p><a:pPr/>\(runXML(text))</a:p>"
        case .bold(let text):
            return "<a:p><a:pPr/>\(runXML(text, bold: true))</a:p>"
        case .italic(let text):
            return "<a:p><a:pPr/>\(runXML(text, italic: true))</a:p>"
        case .mixed(let bold, let plain):
            return "<a:p><a:pPr/>\(runXML(bold, bold: true))\(runXML(plain))</a:p>"
        case .bullet(let text):
            return "<a:p>\(bulletProperties)\(runXML(text))</a:p>"
        case .bulletBold(let text):
            return "<a:p>\(bulletProperties)\(runXML(text, bold: true))</a:p>"
        case .lineBreak(let first, let second):
            return "<a:p><a:pPr/>\(runXML(first))<a:br/>\(runXML(second))</a:p>"
        case .cdata(let text):
            return "<a:p><a:pPr/><a:r><a:rPr lang=\"en-US\"/><a:t><![CDATA[\(text)]]></a:t></a:r></a:p>"
        }
    }

    private static func notesXML(paragraphs: [NoteParagraph],
                                 slideNumber: String = "SLIDENUM-42",
                                 header: String = "HEADER-42") -> String {
        let body = paragraphs.map(paragraphXML).joined()
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:notes \(namespaces)><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>
        <p:sp><p:nvSpPr><p:cNvPr id="2" name="Slide Image Placeholder 1"/><p:cNvSpPr/><p:nvPr><p:ph type="sldImg"/></p:nvPr></p:nvSpPr><p:spPr/></p:sp>
        <p:sp><p:nvSpPr><p:cNvPr id="3" name="Notes Placeholder 2"/><p:cNvSpPr/><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr><p:txBody><a:bodyPr/><a:p><a:endParaRPr lang="en-US"/></a:p>\(body)</p:txBody></p:sp>
        <p:sp><p:nvSpPr><p:cNvPr id="4" name="Slide Number Placeholder 3"/><p:cNvSpPr/><p:nvPr><p:ph type="sldNum" sz="quarter" idx="10"/></p:nvPr></p:nvSpPr><p:txBody><a:bodyPr/><a:p><a:fld id="{00000000-0000-0000-0000-000000000000}" type="slidenum"><a:t>\(slideNumber)</a:t></a:fld></a:p></p:txBody></p:sp>
        <p:sp><p:nvSpPr><p:cNvPr id="5" name="Header Placeholder 4"/><p:cNvSpPr/><p:nvPr><p:ph type="hdr" sz="quarter" idx="11"/></p:nvPr></p:nvSpPr><p:txBody><a:bodyPr/><a:p><a:r><a:t>\(header)</a:t></a:r></a:p></p:txBody></p:sp>
        </p:spTree></p:cSld></p:notes>
        """
    }

    private static func xmlEscaped(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func occurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var range = haystack.startIndex..<haystack.endIndex
        while let found = haystack.range(of: needle, range: range) {
            count += 1
            range = found.upperBound..<haystack.endIndex
        }
        return count
    }
}

// MARK: - A scratch directory that cleans itself up

/// Builds real `.pptx` archives with `/usr/bin/zip`. The files are written
/// first, so the importer sees exactly what PowerPoint would put in the
/// container (a deflated Zip with normal part paths), not a hand-made stream.
private final class TempSpace {
    let root: URL

    init() {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("speakeasy-pptx-checks-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func makeDeck(_ parts: [String: String], named name: String) throws -> URL {
        let payload = root.appendingPathComponent("payload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        for (path, text) in parts {
            let file = payload.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        let archive = root.appendingPathComponent(name)
        try zip(payload, to: archive)
        return archive
    }

    private func zip(_ directory: URL, to archive: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = directory
        process.arguments = ["-q", "-r", "-X", archive.path, "."]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        _ = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ZipFailure.failed }
    }

    private enum ZipFailure: Error {
        case failed
    }
}
