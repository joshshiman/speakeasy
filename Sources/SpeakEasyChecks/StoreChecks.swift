import Foundation
import SpeakEasyModel
import SpeakEasyStore

/// Checks for the document layer.
///
/// The name of each check is the bug it would let through. Every one of them is
/// a v1 failure that cost somebody typed text before a talk, or a decision the
/// brief left open that would otherwise be settled by whoever edits this next:
///
/// - a revision that moves when nothing applied (v1's `editSeq` acknowledged
///   discarded edits, so a rejected keystroke looked saved);
/// - a save that truncates the file before the new bytes are durable;
/// - a missing file answered with demo content (`Model.swift:958-1004`);
/// - an external edit reloaded or clobbered without asking;
/// - a card that comes back from disk different from the one written;
/// - spans that do not line up with cards after an emoji, a flag or a CRLF;
/// - a second untitled deck that overwrites the first.
///
/// Every check runs in its own temp directory, removed afterwards, so a failure
/// leaves nothing behind for the next run to trip over.
enum StoreChecks {
    static func run() {
        revision()
        identity()
        atomicSave()
        cancelledSaveLeavesNoTrace()
        deletedFile()
        externalChanges()
        roundTrip()
        spans()
        untitled()
        crashSafety()
        bigDeck()
    }

    // MARK: - Revision

    /// Rule: the revision moves by exactly one when a mutation applied, and not
    /// at all otherwise. The file's inode is the witness — an applied save
    /// renames a new file into place, so a no-op that wrote would change it.
    private static func revision() {
        checks.suite("store · revision") {
            let sandbox = Sandbox()
            let url = (try? sandbox.write("# A\n\nfirst\n\n---\n\n# B\n\nsecond\n", to: "deck.md"))!
            let document = Document(stateDirectory: sandbox.stateDirectory)
            do {
                try document.load(url: url)
            } catch {
                checks.check("a readable deck loads", false)
                return
            }
            let start = document.snapshot.revision
            let original = document.snapshot.text
            let firstID = document.snapshot.cards[0].id
            checks.equal("the loaded deck has two cards", document.snapshot.cards.count, 2)
            checks.equal("the loaded text is the file's text", original, "# A\n\nfirst\n\n---\n\n# B\n\nsecond\n")

            // Identical text: the editor re-sends the whole document every 400ms,
            // so the common case must be free.
            let stampAfterLoad = inode(url)
            do { try document.replaceText(original) } catch {
                checks.check("re-sending identical text does not throw", false)
            }
            checks.equal("identical replaceText does not bump the revision",
                         document.snapshot.revision, start)
            checks.equal("identical replaceText does not touch the file", inode(url), stampAfterLoad)

            // Same cards, different spelling: CRLF and an extra trailing line.
            // FORMAT.md normalises both away, so this is not a change either.
            do { try document.replaceText(original.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n") }
            catch { checks.check("a CRLF re-send does not throw", false) }
            checks.equal("a re-send that only differs in CRLF does not bump the revision",
                         document.snapshot.revision, start)
            checks.equal("a re-send that only differs in CRLF does not touch the file",
                         inode(url), stampAfterLoad)

            // A real edit.
            do { try document.replaceText("# A\n\nchanged\n\n---\n\n# B\n\nsecond\n") }
            catch { checks.check("a real replaceText does not throw", false) }
            checks.equal("a real replaceText bumps the revision by exactly one",
                         document.snapshot.revision, start + 1)
            checks.equal("a real replaceText writes the new text",
                         fileText(url), "# A\n\nchanged\n\n---\n\n# B\n\nsecond\n")
            checks.equal("editing one card keeps the other card's identity",
                         document.snapshot.cards[0].id, firstID)
            checks.equal("editing the document keeps the active card", document.snapshot.activeCardID, firstID)

            let afterEdit = document.snapshot.revision
            let afterEditInode = inode(url)

            // A throw is not an edit.
            let missing = describe(failure { try document.updateCard(id: UUID(), title: "x", body: "y") })
            checks.equal("editing a card that is not there is cardNotFound", missing, "cardNotFound")
            checks.equal("a rejected updateCard does not bump the revision",
                         document.snapshot.revision, afterEdit)

            let range = describe(failure { _ = try document.insertCard(at: 99, title: "x", body: "y") })
            checks.equal("inserting past the end is indexOutOfRange", range, "indexOutOfRange")
            checks.equal("a rejected insertCard does not bump the revision",
                         document.snapshot.revision, afterEdit)
            checks.equal("a rejected insertCard does not touch the file", inode(url), afterEditInode)

            // No-op navigation and reordering.
            let firstCard = document.snapshot.cards[0]
            do { try document.moveCard(id: firstCard.id, to: 0) } catch {
                checks.check("moving a card onto its own index does not throw", false)
            }
            checks.equal("a no-op moveCard does not bump the revision",
                         document.snapshot.revision, afterEdit)
            checks.equal("a no-op moveCard does not touch the file", inode(url), afterEditInode)

            let active = document.snapshot.activeCardID!
            do { try document.setActiveCard(id: active) } catch {
                checks.check("re-selecting the active card does not throw", false)
            }
            checks.equal("re-selecting the active card does not bump the revision",
                         document.snapshot.revision, afterEdit)
            checks.equal("re-selecting the active card does not touch the file",
                         inode(url), afterEditInode)

            // Real navigation is view state: a revision, no write.
            let other = document.snapshot.cards[1].id
            do { try document.setActiveCard(id: other) } catch {
                checks.check("selecting another card does not throw", false)
            }
            checks.equal("selecting another card bumps the revision",
                         document.snapshot.revision, afterEdit + 1)
            checks.equal("selecting another card does not write the file", inode(url), afterEditInode)
            checks.equal("selecting another card moves the active card",
                         document.snapshot.activeCardID, other)

            // A real mutation bumps once and only once, whatever it touched.
            var inserted: UUID?
            do { inserted = try document.insertCard(at: 1, title: "Middle", body: "inserted") } catch {
                checks.check("inserting a card does not throw", false)
            }
            checks.equal("inserting a card bumps the revision by exactly one",
                         document.snapshot.revision, afterEdit + 2)
            checks.check("the inserted card is in the document",
                         inserted.map { id in document.snapshot.cards.contains { $0.id == id } } ?? false)
            checks.equal("the inserted card is in the file exactly once",
                         fileText(url)?.components(separatedBy: "inserted").count ?? 0, 2)

            // Appending at `count` is a valid insert, not an out-of-range one.
            let tail = describe(failure { _ = try document.insertCard(at: document.snapshot.cards.count, title: "Tail", body: "end") })
            checks.equal("inserting at the card count appends", tail, "no error")
            checks.equal("the appended card is last", document.snapshot.cards.last?.title, "Tail")

            // A real reorder: content identical, order different, one revision.
            let beforeMove = document.snapshot.revision
            let moving = document.snapshot.cards[0].id
            do { try document.moveCard(id: moving, to: 2) } catch {
                checks.check("moving a card within the deck does not throw", false)
            }
            checks.equal("a real moveCard bumps the revision", document.snapshot.revision, beforeMove + 1)
            checks.equal("a real moveCard moves the card in the document",
                         document.snapshot.cards[2].id, moving)
            let moved = fileText(url) ?? ""
            let middleAt = (moved as NSString).range(of: "Middle").location
            let secondAt = (moved as NSString).range(of: "second").location
            let changedAt = (moved as NSString).range(of: "changed").location
            let tailAt = (moved as NSString).range(of: "Tail").location
            checks.check("a real moveCard writes the new order to disk",
                         middleAt < secondAt && secondAt < changedAt && changedAt < tailAt)
            checks.equal("moving to the card count is out of range",
                         describe(failure {
                             try document.moveCard(id: moving, to: document.snapshot.cards.count)
                         }), "indexOutOfRange")
            checks.equal("moving a card that is not there is cardNotFound",
                         describe(failure { try document.moveCard(id: UUID(), to: 0) }), "cardNotFound")

            // Deleting the only card cannot leave zero cards, and the new empty
            // card is a different beat, so the revision moves even though the
            // text is still a lone newline.
            let single = Document(stateDirectory: sandbox.stateDirectory)
            do { try single.newUntitled(name: "One") } catch { checks.check("a one-card deck starts", false) }
            let only = single.snapshot.cards[0].id
            let singleRevision = single.snapshot.revision
            do { try single.deleteCard(id: only) } catch {
                checks.check("deleting the only card does not throw", false)
            }
            checks.equal("deleting the only card leaves exactly one card", single.snapshot.cards.count, 1)
            checks.check("the surviving card is a fresh empty card", single.snapshot.cards[0].isEmpty)
            checks.check("the surviving card is not the deleted one", single.snapshot.cards[0].id != only)
            checks.equal("deleting the only card bumps the revision", single.snapshot.revision, singleRevision + 1)
            checks.equal("the only-card deck still has one span", single.snapshot.spans.count, 1)
            checks.equal("the only-card deck's file is still a single empty card",
                         fileText(single.snapshot.path), "\n")
        }
    }

    // MARK: - Identity

    /// The editor re-sends the whole document every few hundred milliseconds.
    /// If each re-send minted new card ids, the selection, the canvas and the
    /// pane would be rebuilt on every keystroke. So an id follows the beat it
    /// names: typing in a card keeps its id, moving it keeps its id, and only a
    /// card that is actually gone loses one.
    private static func identity() {
        checks.suite("store · identity") {
            let sandbox = Sandbox()
            let url = (try? sandbox.write("# A\n\none\n\n---\n\n# B\n\ntwo\n\n---\n\n# C\n\nthree\n", to: "deck.md"))!
            let document = Document(stateDirectory: sandbox.stateDirectory)
            do { try document.load(url: url) } catch { checks.check("the deck loads", false) }
            let ids = document.snapshot.cards.map(\.id)
            do { try document.setActiveCard(id: ids[1]) } catch { checks.check("B is selected", false) }

            // Typing inside the active card.
            do { try document.replaceText("# A\n\none\n\n---\n\n# B\n\ntwo, edited\n\n---\n\n# C\n\nthree\n") }
            catch { checks.check("typing works", false) }
            checks.equal("typing in a card keeps every card's identity",
                         document.snapshot.cards.map(\.id), ids)
            checks.equal("typing in a card keeps the active card",
                         document.snapshot.activeCardID, ids[1])

            // Deleting a card through the document, not through deleteCard.
            do { try document.replaceText("# A\n\none\n\n---\n\n# C\n\nthree\n") } catch {
                checks.check("deleting through the document works", false)
            }
            checks.equal("the survivors keep their identities",
                         document.snapshot.cards.map(\.id), [ids[0], ids[2]])
            checks.equal("the active card falls to the card that took its place",
                         document.snapshot.activeCardID, ids[2])

            // Reordering through the document.
            do { try document.replaceText("# C\n\nthree\n\n---\n\n# A\n\none\n") } catch {
                checks.check("reordering through the document works", false)
            }
            checks.equal("a reordered card takes its identity with it",
                         document.snapshot.cards.map(\.id), [ids[2], ids[0]])

            // Replacing the whole deck keeps the count, so the ids by position —
            // they name beats on the canvas, not text.
            do { try document.replaceText("# X\n\nx\n\n---\n\n# Y\n\ny\n") } catch {
                checks.check("replacing the deck works", false)
            }
            checks.equal("a wholesale replacement of the same length keeps the ids",
                         document.snapshot.cards.map(\.id), [ids[2], ids[0]])
            checks.equal("the text on disk matches the replacement",
                         fileText(url), "# X\n\nx\n\n---\n\n# Y\n\ny\n")
        }
    }

    // MARK: - Atomic save

    /// A save that cannot be completed must leave the old bytes and the old
    /// file, and must throw. Two ways to make it impossible: a read-only file
    /// (which `rename` would happily replace, which is why the writer refuses)
    /// and a read-only folder (where the temp file cannot be created at all).
    private static func atomicSave() {
        checks.suite("store · atomic save") {
            let sandbox = Sandbox()
            let original = "# Original\n\nkeep me\n"
            let url = (try? sandbox.write(original, to: "deck.md"))!

            // Read-only file.
            try? FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
            let inodeBefore = inode(url)
            let document = Document(stateDirectory: sandbox.stateDirectory)
            do { try document.load(url: url) } catch { checks.check("the deck still loads read-only", false) }
            let revisionBefore = document.snapshot.revision
            let card = document.snapshot.cards[0]

            let refused = describe(failure { try document.updateCard(id: card.id, title: "Changed", body: "x") })
            checks.equal("saving over a read-only file throws notWritable", refused, "notWritable")
            checks.equal("a refused save leaves the old bytes untouched", fileText(url), original)
            checks.equal("a refused save does not replace the file", inode(url), inodeBefore)
            checks.equal("a refused save does not bump the revision",
                         document.snapshot.revision, revisionBefore)
            checks.equal("a refused save leaves no temp file behind", sandbox.contents(), ["deck.md"])

            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)

            // Permissions survive a successful save that changes the mode.
            try? FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
            do { try document.updateCard(id: card.id, title: "Changed", body: "x") } catch {
                checks.check("a writable file saves", false)
            }
            checks.equal("a save preserves the file's permissions", permissions(url), 0o640)
            checks.equal("a save writes the new text", fileText(url), "# Changed\n\nx\n")

            // Read-only folder: the temp file cannot be created.
            let folder = sandbox.root.appendingPathComponent("locked", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let locked = (try? sandbox.write("# Locked\n\nbody\n", to: "deck.md", in: folder))!
            let lockedDocument = Document(stateDirectory: sandbox.stateDirectory)
            do { try lockedDocument.load(url: locked) } catch { checks.check("a deck in a folder loads", false) }
            let lockedRevision = lockedDocument.snapshot.revision
            let lockedCard = lockedDocument.snapshot.cards[0]

            try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            let inReadOnlyFolder = describe(failure {
                try lockedDocument.updateCard(id: lockedCard.id, title: "Nope", body: "x")
            })
            checks.equal("saving into a read-only folder throws notWritable", inReadOnlyFolder, "notWritable")
            checks.equal("a failed save in a read-only folder leaves the old bytes", fileText(locked), "# Locked\n\nbody\n")
            checks.equal("a failed save in a read-only folder does not bump the revision",
                         lockedDocument.snapshot.revision, lockedRevision)
            checks.equal("a failed save in a read-only folder leaves no temp file",
                         sandbox.contents(of: folder), ["deck.md"])
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)

            // save() on a file that another app wrote with CRLF: the words do not
            // change, only the spelling, so the file becomes canonical and the
            // revision stays put. A save is not a mutation.
            let crlfURL = (try? sandbox.write("# CRLF\r\n\r\nbody\r\n", to: "crlf.md"))!
            let crlf = Document(stateDirectory: sandbox.stateDirectory)
            do { try crlf.load(url: crlfURL) } catch { checks.check("the CRLF deck loads", false) }
            let crlfRevision = crlf.snapshot.revision
            do { try crlf.save() } catch { checks.check("save canonicalises without throwing", false) }
            checks.equal("save writes the canonical text", fileText(crlfURL), "# CRLF\n\nbody\n")
            checks.equal("save updates the snapshot text to match the file",
                         crlf.snapshot.text, "# CRLF\n\nbody\n")
            checks.equal("save does not bump the revision", crlf.snapshot.revision, crlfRevision)
            checks.check("save does not leave the file looking externally changed", !crlf.externalChange())
            let unchanged = crlf.snapshot.revision
            let unchangedInode = inode(crlfURL)
            do { try crlf.save() } catch { checks.check("a second save works", false) }
            checks.equal("a save with nothing to write does not touch the file",
                         inode(crlfURL), unchangedInode)
            checks.equal("a save with nothing to write does not bump the revision",
                         crlf.snapshot.revision, unchanged)
        }
    }

    /// The temp file is the only thing that ever holds a half-written document.
    /// If a save throws, there must be no temp file left in the folder — the
    /// next save sweeps stale ones, but a folder full of them is still a bug.
    private static func cancelledSaveLeavesNoTrace() {
        checks.suite("store · failed save") {
            let sandbox = Sandbox()
            let url = (try? sandbox.write("# Deck\n\nbody\n", to: "deck.md"))!
            let document = Document(stateDirectory: sandbox.stateDirectory)
            do { try document.load(url: url) } catch { checks.check("the deck loads", false) }

            // A card that cannot be represented is rejected before any I/O.
            let asText = describe(failure {
                _ = try document.insertCard(at: 1, title: "", body: "# would become a title")
            })
            checks.equal("a card the format cannot hold is refused, not silently changed",
                         asText, "cardNotRepresentable")
            checks.equal("the refusal writes nothing", fileText(url), "# Deck\n\nbody\n")
            checks.equal("the refusal leaves no temp file", sandbox.contents(), ["deck.md"])
        }
    }

    // MARK: - The deleted file

    /// Requirement 2. v1's `ensureFileExists` put the demo deck back. Typing
    /// after a delete must produce the user's text, and a `save()` with nothing
    /// to write must produce the in-memory document.
    private static func deletedFile() {
        checks.suite("store · deleted file") {
            let sandbox = Sandbox()
            let demo = [
                "Thanks for the time",       // v1 starter deck, Model.swift:1196
                "Walkthrough",
                "Ask for the pilot",
            ]

            // Typing after the open file is deleted.
            let url = (try? sandbox.write("# Mine\n\nmy notes\n", to: "deck.md"))!
            let document = Document(stateDirectory: sandbox.stateDirectory)
            do { try document.load(url: url) } catch { checks.check("the deck loads", false) }
            try? FileManager.default.removeItem(at: url)
            checks.check("the file really is gone before typing", !FileManager.default.fileExists(atPath: url.path))

            do { try document.replaceText("# Mine\n\ntyped after the file vanished\n") } catch {
                checks.check("typing after an external delete does not throw", false)
            }
            let afterTyping = fileText(url) ?? ""
            checks.equal("typing after an external delete recreates the file with the typed text",
                         afterTyping, "# Mine\n\ntyped after the file vanished\n")
            for phrase in demo {
                checks.check("typing after a delete never brings back the starter deck (\(phrase))",
                             !afterTyping.contains(phrase))
            }
            checks.equal("the recreated file is what the snapshot says is on disk",
                         document.snapshot.text, afterTyping)

            // A plain save with nothing to type.
            try? FileManager.default.removeItem(at: url)
            do { try document.save() } catch {
                checks.check("save after an external delete does not throw", false)
            }
            checks.equal("save after an external delete recreates the file from memory",
                         fileText(url), "# Mine\n\ntyped after the file vanished\n")
            checks.check("save after a delete writes none of the demo deck",
                         !(fileText(url) ?? "").contains("Thanks for the time"))

            // load on a missing path is a read error, and creates nothing.
            let missing = sandbox.path("absent.md")
            let fresh = Document(stateDirectory: sandbox.stateDirectory)
            checks.equal("load on a missing path is unreadable",
                         describe(failure { try fresh.load(url: missing) }), "unreadable")
            checks.check("load on a missing path does not create it",
                         !FileManager.default.fileExists(atPath: missing.path))
            checks.equal("a failed load leaves the revision alone", fresh.snapshot.revision, 0)
            checks.equal("a failed load leaves the document empty and unpathed", fresh.snapshot.path, nil)
            checks.equal("a document with no file refuses to write rather than guessing one",
                         describe(failure { try fresh.replaceText("# nowhere") }), "notWritable")
            checks.equal("the refused write leaves the revision alone", fresh.snapshot.revision, 0)
            checks.equal("the refused write leaves the state directory empty",
                         sandbox.contents(of: sandbox.stateDirectory), [])

            // Not UTF-8 is a read error, not a replacement.
            let invalid = sandbox.path("invalid.md")
            let bytes = Data([0x23, 0x20, 0xFF, 0xFE, 0x0A])
            try? bytes.write(to: invalid)
            let other = Document(stateDirectory: sandbox.stateDirectory)
            checks.equal("a file that is not UTF-8 is unreadable",
                         describe(failure { try other.load(url: invalid) }), "unreadable")
            checks.equal("a file that is not UTF-8 is not overwritten",
                         try? Data(contentsOf: invalid), Optional(bytes))

            // A directory where a deck should be.
            let directory = sandbox.root.appendingPathComponent("folder.md", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            checks.equal("a directory is not a deck",
                         describe(failure { try other.load(url: directory) }), "unreadable")
        }
    }

    // MARK: - External changes

    private static func externalChanges() {
        checks.suite("store · external change") {
            let sandbox = Sandbox()
            let url = (try? sandbox.write("# A\n\none\n", to: "deck.md"))!
            let document = Document(stateDirectory: sandbox.stateDirectory)
            do { try document.load(url: url) } catch { checks.check("the deck loads", false) }
            checks.check("a freshly loaded deck is not externally changed",
                         !document.externalChange())
            let revision = document.snapshot.revision

            // Another app saves. `.atomic` is what an editor does, and it is the
            // hard case to miss because the size can be identical.
            try? "# A\n\ntwo\n".write(to: url, atomically: true, encoding: .utf8)
            checks.check("an external write is detected even when the size repeats",
                         document.externalChange())
            checks.equal("detecting an external change does not adopt it", document.snapshot.text,
                         "# A\n\none\n")
            checks.equal("detecting an external change does not bump the revision",
                         document.snapshot.revision, revision)

            do { try document.reload() } catch {
                checks.check("reload adopts the file", false)
            }
            checks.equal("reload adopts the new text", document.snapshot.text, "# A\n\ntwo\n")
            checks.equal("reload bumps the revision by exactly one",
                         document.snapshot.revision, revision + 1)
            checks.check("after a reload the file is not externally changed",
                         !document.externalChange())
            checks.equal("reload keeps the cards in step with the text",
                         document.snapshot.cards.first?.body, "two")

            // Same size, same inode, older mtime: an editor that writes in
            // place. Size alone cannot catch this one.
            try? "# A\n\none\n".write(to: url, atomically: false, encoding: .utf8)
            try? FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -100)],
                ofItemAtPath: url.path
            )
            checks.check("an in-place edit that keeps the size is detected",
                         document.externalChange())
            checks.equal("that edit is not adopted without a reload", document.snapshot.text, "# A\n\ntwo\n")

            // Deleting the file is a change too, and reload reports it rather
            // than resurrecting anything.
            try? FileManager.default.removeItem(at: url)
            checks.check("an external delete is an external change", document.externalChange())
            let deletedRevision = document.snapshot.revision
            checks.equal("reload after an external delete is unreadable",
                         describe(failure { try document.reload() }), "unreadable")
            checks.equal("a failed reload does not bump the revision",
                         document.snapshot.revision, deletedRevision)
            checks.equal("a failed reload keeps the text in memory",
                         document.snapshot.text, "# A\n\ntwo\n")
            checks.check("a failed reload does not recreate the file",
                         !FileManager.default.fileExists(atPath: url.path))

            // Our own save is not an external change.
            _ = try? sandbox.write("# A\n\nthree\n", to: "deck.md")
            checks.check("a file restored externally is detected", document.externalChange())
            do { try document.reload() } catch { checks.check("reload works again", false) }
            let card = document.snapshot.cards[0]
            do { try document.updateCard(id: card.id, title: "A", body: "three more") } catch {
                checks.check("the deck saves after a reload", false)
            }
            checks.check("our own save is not mistaken for an external change",
                         !document.externalChange())
        }
    }

    // MARK: - Round trip

    /// Requirement 5. A title with a `#`, a body opening with `# `, a body
    /// holding a `---` line, and an empty card: each is written, and a *fresh*
    /// Document reading the file must end up with exactly the card asked for.
    private static func roundTrip() {
        checks.suite("store · round trip") {
            let sandbox = Sandbox()
            let url = (try? sandbox.write("# A\n\na\n\n---\n\n# B\n\nb\n\n---\n\n# C\n\nc\n", to: "deck.md"))!
            let document = Document(stateDirectory: sandbox.stateDirectory)
            do { try document.load(url: url) } catch { checks.check("the deck loads", false) }
            let cards = document.snapshot.cards

            let titled = "# hashes"          // a title containing `#`
            let body = "# subhead\n\n---\n\n***\n\n___\n\n`code`"
            do { try document.updateCard(id: cards[0].id, title: titled, body: body) } catch {
                checks.check("a card with a hash, a separator and rule-like lines saves", false)
            }
            do { try document.updateCard(id: cards[1].id, title: "Second", body: "") } catch {
                checks.check("a titled card with an empty body saves", false)
            }
            do { try document.deleteCard(id: cards[2].id) } catch {
                checks.check("the third card deletes", false)
            }

            let text = fileText(url) ?? ""
            checks.check("a separator-looking body line is escaped on disk", text.contains("\\---"))
            checks.equal("the file holds the canonical serialisation of the cards",
                         text, CardMarkdown.serialise(document.snapshot.cards))

            // The real test: a new document, reading only the file.
            let reloaded = Document(stateDirectory: sandbox.stateDirectory)
            do { try reloaded.load(url: url) } catch { checks.check("the saved deck loads", false) }
            checks.equal("the reloaded deck has the same cards", shapes(reloaded.snapshot.cards), shapes(document.snapshot.cards))
            checks.equal("a title containing a hash comes back whole",
                         reloaded.snapshot.cards[0].title, titled)
            checks.equal("a body opening with a heading line comes back whole",
                         reloaded.snapshot.cards[0].body, body)
            checks.equal("the escaped separator reads back as a separator",
                         reloaded.snapshot.cards[0].body.contains("\n---\n"), true)
            checks.equal("an empty card's body comes back empty", reloaded.snapshot.cards[1].body, "")
            checks.equal("the reloaded text is the file's text", reloaded.snapshot.text, text)
            checks.equal("the reloaded spans line up with the cards",
                         reloaded.snapshot.spans.count, reloaded.snapshot.cards.count)

            // An untitled card cannot carry a first line that reads as a title.
            // The store refuses instead of handing back a different card, and
            // says so; the way to write that shape is the document.
            let untitledCard = reloaded.snapshot.cards[1]
            let refused = describe(failure {
                try reloaded.updateCard(id: reloaded.snapshot.cards[1].id, title: "", body: "# not a title")
            })
            checks.equal("an untitled card whose body starts with a heading is refused",
                         refused, "cardNotRepresentable")
            checks.equal("the refusal leaves the card as it was", reloaded.snapshot.cards[1].title, "Second")
            checks.check("the untitled card is still there", untitledCard.id == reloaded.snapshot.cards[1].id)

            // But the same body under a title is fine, and a document edit may
            // legitimately turn a first body line into a title.
            do { try reloaded.updateCard(id: reloaded.snapshot.cards[1].id, title: "Second", body: "# subhead") }
            catch { checks.check("a body starting with a heading under a title is fine", false) }
            checks.equal("that body comes back verbatim", reloaded.snapshot.cards[1].body, "# subhead")

            // The same values again is not a change.
            let revision = reloaded.snapshot.revision
            do { try reloaded.updateCard(id: reloaded.snapshot.cards[1].id, title: "Second", body: "# subhead") }
            catch { checks.check("re-sending the same card does not throw", false) }
            checks.equal("re-sending the same card does not bump the revision",
                         reloaded.snapshot.revision, revision)
        }
    }

    // MARK: - Spans

    /// Spans index the text in UTF-16 code units, exactly as a `textarea` does,
    /// and stay aligned with the cards after the document is rewritten. Emoji,
    /// flags and CRLF are the three ways a naive implementation drifts.
    private static func spans() {
        checks.suite("store · spans") {
            let sandbox = Sandbox()
            let crlf = "# A\r\n\r\n🎉 party\r\n\r\n---\r\n\r\n# B\r\n\r\n🇨🇦 flag\r\n\r\n---\r\n\r\n# C\r\n"
            let url = (try? sandbox.write(crlf, to: "deck.md"))!
            let document = Document(stateDirectory: sandbox.stateDirectory)
            do { try document.load(url: url) } catch { checks.check("the CRLF deck loads", false) }

            checks.equal("the CRLF deck is three cards", document.snapshot.cards.count, 3)
            checks.equal("a loaded deck's spans are aligned with its cards",
                         document.snapshot.spans.count, document.snapshot.cards.count)
            checks.equal("loading keeps the CRLF text as it is on disk",
                         document.snapshot.text, crlf)
            for (index, span) in document.snapshot.spans.enumerated() {
                let slice = fragment(document.snapshot.text, span)
                checks.equal("the CRLF span for card \(index + 1) re-parses to that card",
                             shapes(CardMarkdown.parse(slice)), shapes([document.snapshot.cards[index]]))
            }
            checks.equal("a flag costs four UTF-16 units in a span",
                         document.snapshot.spans[1].start,
                         (crlf as NSString).range(of: "# B").location)

            // Rewrite the document: the text becomes canonical (LF), and the
            // spans must still be the textarea's idea of where each card is.
            let edited = "# A\n\n🎉 party, edited\n\n---\n\n# B\n\n🇨🇦 flag\n\n---\n\n# C\n\nnew last card\n"
            do { try document.replaceText(edited) } catch {
                checks.check("the emoji document rewrites", false)
            }
            let snapshot = document.snapshot
            checks.equal("a rewrite has one span per card", snapshot.spans.count, snapshot.cards.count)
            checks.check("a rewrite writes LF, not CRLF", !snapshot.text.contains("\r"))
            checks.equal("a rewrite puts the canonical serialisation on disk",
                         snapshot.text, CardMarkdown.serialise(snapshot.cards))
            checks.equal("a rewrite puts the snapshot text on disk", fileText(url), snapshot.text)
            for (index, span) in snapshot.spans.enumerated() {
                let slice = fragment(snapshot.text, span)
                checks.equal("the rewritten span for card \(index + 1) re-parses to that card",
                             shapes(CardMarkdown.parse(slice)), shapes([snapshot.cards[index]]))
            }
            // A `Character`-based offset would be early by the emoji's extra
            // unit; the textarea's own range is the reference.
            checks.equal("the span after an emoji starts where the textarea says",
                         snapshot.spans[1].start, (snapshot.text as NSString).range(of: "# B").location)
            checks.equal("the span after a flag starts where the textarea says",
                         snapshot.spans[2].start, (snapshot.text as NSString).range(of: "# C").location)
            checks.equal("a span's length is its UTF-16 length",
                         snapshot.spans[1].length, "# B\n\n🇨🇦 flag".utf16.count)
            checks.check("the flag really occupies more code units than characters",
                         snapshot.spans[1].length > "# B\n\n🇨🇦 flag".count)
        }
    }

    // MARK: - Untitled decks

    /// Requirement 6: names are transformed into safe filenames, and a second
    /// deck with the same name gets a suffix instead of overwriting the first.
    private static func untitled() {
        checks.suite("store · untitled") {
            let sandbox = Sandbox()

            let first = Document(stateDirectory: sandbox.stateDirectory)
            do { try first.newUntitled(name: "Notes") } catch {
                checks.check("a first untitled deck is created", false)
            }
            let second = Document(stateDirectory: sandbox.stateDirectory)
            do { try second.newUntitled(name: "Notes") } catch {
                checks.check("a second untitled deck is created", false)
            }

            checks.equal("the first deck is Notes.md", first.snapshot.path?.lastPathComponent, "Notes.md")
            checks.equal("the second deck does not overwrite the first",
                         second.snapshot.path?.lastPathComponent, "Notes 2.md")
            checks.check("both untitled decks exist",
                         [first, second].allSatisfy { document in
                             document.snapshot.path.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
                         })
            checks.equal("a new deck is named after its file", second.snapshot.name, "Notes 2")
            checks.equal("a new deck starts with exactly one card", first.snapshot.cards.count, 1)
            checks.check("a new deck's card is empty, with no invented prose",
                         first.snapshot.cards[0].isEmpty)
            checks.equal("a new deck's text is the empty card, nothing else",
                         first.snapshot.text, "\n")
            checks.equal("a new deck's spans line up with its card",
                         first.snapshot.spans.count, 1)

            // Hostile names. None may throw, and none may produce a path the
            // user cannot find again.
            let names = [
                "a/b:c 🎉",          // separators and emoji
                ".hidden",           // would be a dotfile
                "Notes.md",          // would become Notes.md.md
                String(repeating: "long ", count: 60),  // over the byte budget
                "  ",                // nothing left
                "trailing dots...",
                "tab\there",
            ]
            for name in names {
                let document = Document(stateDirectory: sandbox.stateDirectory)
                let thrown = failure { try document.newUntitled(name: name) }
                checks.check("the name \(debugName(name)) is accepted", thrown == nil)
                guard let path = document.snapshot.path else { continue }
                let file = path.lastPathComponent
                checks.check("the name \(debugName(name)) produces a single path component",
                             !file.contains("/") && !file.contains(":"))
                checks.check("the name \(debugName(name)) is not a dotfile", !file.hasPrefix("."))
                checks.check("the name \(debugName(name)) fits the filesystem's byte limit",
                             file.utf8.count <= 255)
                checks.check("the name \(debugName(name)) exists on disk",
                             FileManager.default.fileExists(atPath: path.path))
                checks.equal("the deck's name is its file's basename",
                             document.snapshot.name, path.deletingPathExtension().lastPathComponent)
            }

            // Two names that sanitise the same way must not collide either.
            let dash = Document(stateDirectory: sandbox.stateDirectory)
            let colon = Document(stateDirectory: sandbox.stateDirectory)
            do { try dash.newUntitled(name: "a/b") } catch { checks.check("a/b is created", false) }
            do { try colon.newUntitled(name: "a:b") } catch { checks.check("a:b is created", false) }
            checks.equal("two names that sanitise alike get different files",
                         [dash.snapshot.path?.lastPathComponent, colon.snapshot.path?.lastPathComponent],
                         ["a-b.md", "a-b 2.md"])

            // Renaming does not move the deck, does not rewrite it, and does not
            // collide with itself.
            let url = (try? sandbox.write("# Keep\n\nbody\n", to: "Original.md"))!
            let renamed = Document(stateDirectory: sandbox.stateDirectory)
            do { try renamed.load(url: url) } catch { checks.check("the deck loads", false) }
            let before = renamed.snapshot.revision
            do { try renamed.setName("Second name") } catch { checks.check("renaming works", false) }
            checks.equal("renaming renames the file in place",
                         renamed.snapshot.path?.lastPathComponent, "Second name.md")
            checks.check("renaming removes the old name",
                         !FileManager.default.fileExists(atPath: url.path))
            checks.equal("renaming keeps the document's bytes", fileText(renamed.snapshot.path), "# Keep\n\nbody\n")
            checks.equal("renaming bumps the revision", renamed.snapshot.revision, before + 1)
            checks.equal("renaming updates the name", renamed.snapshot.name, "Second name")

            let renamedAgain = renamed.snapshot.revision
            do { try renamed.setName("Second name") } catch { checks.check("renaming to itself works", false) }
            checks.equal("renaming to the same name is a no-op",
                         renamed.snapshot.revision, renamedAgain)

            do { try renamed.setName("second NAME") } catch { checks.check("a case-only rename works", false) }
            checks.equal("a case-only rename does not become ' 2'",
                         renamed.snapshot.path?.lastPathComponent, "second NAME.md")
            checks.check("a case-only rename does not leave a second file",
                         !sandbox.contents().contains("second NAME 2.md"))

            do { try renamed.setName("Q3/Q4: demo") } catch { checks.check("a rename with separators works", false) }
            checks.equal("a rename sanitises separators",
                         renamed.snapshot.path?.lastPathComponent, "Q3-Q4- demo.md")
            checks.equal("a rename keeps the bytes", fileText(renamed.snapshot.path), "# Keep\n\nbody\n")
        }
    }

    // MARK: - Crash leftovers

    /// Requirement 7. A temp file from a save that crashed is not the document,
    /// and the next save in that folder clears it away.
    private static func crashSafety() {
        checks.suite("store · crash safety") {
            let sandbox = Sandbox()
            let url = (try? sandbox.write("# Real\n\nreal body\n", to: "deck.md"))!
            let leftover = sandbox.path(".speakeasy-tmp-crashed")
            try? "# Real\n\nsome other half-written text\n".write(to: leftover, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -600)],
                ofItemAtPath: leftover.path
            )
            checks.check("the leftover temp file exists before the test",
                         FileManager.default.fileExists(atPath: leftover.path))

            let document = Document(stateDirectory: sandbox.stateDirectory)
            do { try document.load(url: url) } catch { checks.check("the deck loads", false) }
            checks.equal("a leftover temp file is not treated as the document",
                         document.snapshot.text, "# Real\n\nreal body\n")

            let card = document.snapshot.cards[0]
            do { try document.updateCard(id: card.id, title: "Real", body: "edited") } catch {
                checks.check("the next save works", false)
            }
            checks.check("the next save clears the crashed temp file",
                         !FileManager.default.fileExists(atPath: leftover.path))
            checks.equal("the next save leaves only the deck", sandbox.contents(), ["deck.md"])

            // A temp file younger than the grace period is left alone: it might
            // be another process mid-save.
            let fresh = sandbox.path(".speakeasy-tmp-inflight")
            try? "half".write(to: fresh, atomically: true, encoding: .utf8)
            do { try document.updateCard(id: card.id, title: "Real", body: "edited twice") } catch {
                checks.check("a save alongside an in-flight temp works", false)
            }
            checks.check("a fresh temp file is not deleted out from under another save",
                         FileManager.default.fileExists(atPath: fresh.path))
            try? FileManager.default.removeItem(at: fresh)
        }
    }

    // MARK: - A big deck

    /// 200 cards: save, reload, and the text and spans must be identical, not
    /// merely equivalent. This is the size a real talk's notes can reach, and
    /// the size at which an accumulation bug shows up as a drift of one.
    private static func bigDeck() {
        checks.suite("store · big deck") {
            let sandbox = Sandbox()
            let document = Document(stateDirectory: sandbox.stateDirectory)
            do { try document.newUntitled(name: "Big") } catch {
                checks.check("a big deck starts", false)
            }
            guard let url = document.snapshot.path else { return }

            var cards: [Card] = []
            for index in 0..<200 {
                switch index % 8 {
                case 0: cards.append(Card(title: "Slide \(index)", body: "- point one\n- point two"))
                case 1: cards.append(Card(title: "C# and \(index)", body: "hash in the title"))
                case 2: cards.append(Card(title: "", body: "untitled card \(index)"))
                case 3: cards.append(Card())
                case 4: cards.append(Card(title: "Separator \(index)", body: "above\n---\nbelow"))
                case 5: cards.append(Card(title: "Emoji 🎉 \(index)", body: "🇨🇦 flag, 🎤 mic"))
                case 6: cards.append(Card(title: "Subhead \(index)", body: "# subhead\n\n> quote"))
                default: cards.append(Card(title: "Last \(index)", body: "text with  trailing spaces  "))
                }
            }
            let expectedText = CardMarkdown.serialise(cards)
            let revision = document.snapshot.revision
            do { try document.replaceText(expectedText) } catch {
                checks.check("200 cards save", false)
            }
            checks.equal("200 cards save in one revision", document.snapshot.revision, revision + 1)
            checks.equal("200 cards are all in the document", document.snapshot.cards.count, 200)
            checks.equal("200 cards' spans line up", document.snapshot.spans.count, 200)
            checks.equal("the 200-card file is the canonical serialisation", fileText(url), expectedText)
            checks.equal("the 200-card document's text is its file", document.snapshot.text, expectedText)

            let reloaded = Document(stateDirectory: sandbox.stateDirectory)
            do { try reloaded.load(url: url) } catch { checks.check("the 200-card deck reloads", false) }
            checks.equal("200 cards reload with identical text", reloaded.snapshot.text, expectedText)
            checks.equal("200 cards reload with identical shapes", shapes(reloaded.snapshot.cards), shapes(cards))
            checks.equal("200 cards reload with identical spans", reloaded.snapshot.spans, document.snapshot.spans)

            let allAligned = reloaded.snapshot.cards.indices.allSatisfy { index in
                let slice = fragment(reloaded.snapshot.text, reloaded.snapshot.spans[index])
                return shapes(CardMarkdown.parse(slice)) == shapes([reloaded.snapshot.cards[index]])
            }
            checks.check("every one of the 200 spans slices to its own card", allAligned)

            // A second save with no change must not add a revision (the editor
            // re-sends the whole document, and 200 cards is a lot of writes).
            let afterLoad = reloaded.snapshot.revision
            do { try reloaded.replaceText(expectedText) } catch {}
            checks.equal("re-sending a 200-card document does not bump the revision",
                         reloaded.snapshot.revision, afterLoad)
        }
    }

    // MARK: - Helpers

    /// A temp directory per check, removed when the check returns.
    private final class Sandbox {
        let root: URL

        init() {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("speakeasy-store-checks-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        deinit {
            try? FileManager.default.removeItem(at: root)
        }

        var stateDirectory: URL { root.appendingPathComponent("state", isDirectory: true) }

        func path(_ name: String, in directory: URL? = nil) -> URL {
            (directory ?? root).appendingPathComponent(name)
        }

        @discardableResult
        func write(_ text: String, to name: String, in directory: URL? = nil) throws -> URL {
            let url = path(name, in: directory)
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        }

        func contents(of directory: URL? = nil) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: (directory ?? root).path)) ?? []).sorted()
        }
    }

    private static func shapes(_ cards: [Card]) -> [[String]] {
        cards.map { [$0.title, $0.body] }
    }

    /// The UTF-16 slice a span points at, the way the editor reads it.
    private static func fragment(_ text: String, _ span: CardMarkdown.CardSpan) -> String {
        let units = Array(text.utf16)
        guard span.start >= 0, span.end <= units.count, span.start <= span.end else { return "" }
        return String(decoding: units[span.start..<span.end], as: UTF16.self)
    }

    private static func failure(_ body: () throws -> Void) -> Error? {
        do {
            try body()
            return nil
        } catch {
            return error
        }
    }

    /// The name of the DocumentError case, so a check reads as an expectation.
    private static func describe(_ error: Error?) -> String {
        guard let error else { return "no error" }
        guard let error = error as? DocumentError else { return "other: \(error)" }
        switch error {
        case .unreadable: return "unreadable"
        case .notWritable: return "notWritable"
        case .cardNotFound: return "cardNotFound"
        case .indexOutOfRange: return "indexOutOfRange"
        case .cardNotRepresentable: return "cardNotRepresentable"
        }
    }

    private static func debugName(_ name: String) -> String {
        name.count > 24 ? "\"" + String(name.prefix(20)) + "…\"" : "\"\(name)\""
    }

    private static func fileText(_ url: URL?) -> String? {
        guard let url else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// The file's inode. An atomic save renames a *new* file into place, so this
    /// is how a check proves a mutation did (or did not) write.
    private static func inode(_ url: URL?) -> Int? {
        guard let url else { return nil }
        return ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? NSNumber)?.intValue
    }

    private static func permissions(_ url: URL?) -> Int? {
        guard let url else { return nil }
        return ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue
    }
}
