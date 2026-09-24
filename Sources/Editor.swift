// The main window: pages on the left, one page's text in the middle, pane
// appearance on the right.
//
// The window edits one page at a time. The "---" separators in the file are a
// storage detail and never appear in the interface.

import AppKit
import UniformTypeIdentifiers

// MARK: - Small shared builders

enum UI {
    static func symbol(_ name: String, _ description: String = "") -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: description)
            ?? NSImage(size: NSSize(width: 15, height: 15))
    }

    static func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = JaraStyle.Font.body
        field.textColor = JaraStyle.Color.ink
        return field
    }

    static func sectionHeader(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = JaraStyle.Font.micro
        field.textColor = JaraStyle.Color.green
        return field
    }

    static func caption(_ text: String, width: CGFloat) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = NSFont.systemFont(ofSize: 11)
        field.textColor = JaraStyle.Color.mutedInk
        field.isSelectable = false
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        return field
    }

    static func form(_ rows: [[NSView]]) -> NSGridView {
        let g = NSGridView(views: rows)
        g.rowSpacing = 8
        g.columnSpacing = 10
        g.column(at: 0).xPlacement = .trailing
        g.translatesAutoresizingMaskIntoConstraints = false
        return g
    }

    static func spacerRow(_ view: NSView) -> [NSView] {
        [NSGridCell.emptyContentView, view]
    }

    static func fixedWidth(_ view: NSView, _ w: CGFloat) -> NSView {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: w).isActive = true
        return view
    }

    /// Vertical scroller around a stack, for the inspector.
    static func verticalScroller(_ stack: NSStackView) -> NSScrollView {
        stack.translatesAutoresizingMaskIntoConstraints = false

        let doc = NSView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = doc
        scroll.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            doc.bottomAnchor.constraint(equalTo: stack.bottomAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        return scroll
    }
}

final class ClosureSlider: NSSlider {
    var onChange: ((Double) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        target = self
        action = #selector(fire)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func fire() { onChange?(doubleValue) }
}

// MARK: - Live preview of the pane

final class PanePreviewView: NSView {
    var theme = Theme()
    var title = ""
    var bodyText = ""

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        // A stand-in desktop, so translucency actually reads in the preview.
        let wallpaper = NSGradient(colors: [
            NSColor(srgbRed: 0.15, green: 0.21, blue: 0.36, alpha: 1),
            NSColor(srgbRed: 0.38, green: 0.27, blue: 0.44, alpha: 1),
        ])
        wallpaper?.draw(in: bounds, angle: 55)

        let pane = bounds.insetBy(dx: 12, dy: 12)
        let radius = min(theme.corner * 0.7, 16)
        let path = NSBezierPath(roundedRect: pane, xRadius: radius, yRadius: radius)

        switch theme.background.effective {
        case .glass, .blur:
            // Approximate the material: a light scrim plus the tint.
            NSColor.white.withAlphaComponent(0.12).setFill()
            path.fill()
        case .tint:
            break
        }
        theme.tint.setFill()
        path.fill()

        if theme.hairline {
            let light = Contrast.luminance(theme.tint) > 0.35
            (light ? NSColor.black.withAlphaComponent(0.14)
                   : NSColor.white.withAlphaComponent(0.16)).setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        NSGraphicsContext.saveGraphicsState()
        path.addClip()

        let pad = max(6, theme.padding * 0.5)
        let size = max(7, theme.fontSize * 0.55)
        var y = pane.maxY - pad

        if !title.isEmpty {
            let head = Renderer.line(title,
                                     font: theme.headingFont(size: size + 1),
                                     color: theme.heading,
                                     shadow: theme.useShadow)
            let h = ceil(head.size().height)
            head.draw(in: NSRect(x: pane.minX + pad, y: y - h,
                                 width: pane.width - pad * 2, height: h))
            y -= h + 3
        }

        let body = Renderer.body(bodyText, size: size, theme: theme)
        let available = max(4, y - pane.minY - pad)
        let measured = body.boundingRect(
            with: NSSize(width: pane.width - pad * 2, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        let h = min(ceil(measured.height), available)
        body.draw(in: NSRect(x: pane.minX + pad, y: y - h,
                             width: pane.width - pad * 2, height: h))

        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - Toolbar identifiers

private enum ToolbarID {
    static let deck = NSToolbarItem.Identifier("speakeasy.deck")
    static let nav = NSToolbarItem.Identifier("speakeasy.nav")
    static let pane = NSToolbarItem.Identifier("speakeasy.pane")
    static let inspector = NSToolbarItem.Identifier("speakeasy.inspector")
}

/// Menu item tags for the deck popup. Negative values are commands; zero and
/// above are indexes into the deck list.
private enum DeckCommand: Int {
    case newDeck = -1
    case rename = -2
    case duplicate = -3
    case reveal = -4
    case chooseFolder = -5
    case openFile = -6
    case importPptx = -7
}

// MARK: - Main window

final class MainWindowController: NSWindowController,
                                  NSToolbarDelegate,
                                  NSTableViewDataSource,
                                  NSTableViewDelegate,
                                  NSTextViewDelegate,
                                  NSTextFieldDelegate {

    private let store: NotesStore
    private let pane: PaneController

    private let splitVC = NSSplitViewController()
    private let sidebarVC = NSViewController()
    private let editorVC = NSViewController()
    private let inspectorVC = NSViewController()
    private var inspectorItem: NSSplitViewItem?

    // Sidebar
    private let tableView = NSTableView()
    private let addButton = NSButton()
    private let removeButton = NSButton()

    // Editor
    private let titleField = NSTextField()
    private let bodyView: NSTextView
    private let bodyScroll: NSScrollView
    private let hintLabel = NSTextField(labelWithString: "")

    // Toolbar
    private let deckPopUp = NSPopUpButton()
    private var deckPaths: [String] = []
    private let navSegment = NSSegmentedControl()
    private let paneButton = NSButton()
    private let inspectorButton = NSButton()

    // Inspector
    private let preview = PanePreviewView()
    private let positionSegment = NSSegmentedControl()
    private let positionNote = NSTextField(labelWithString: "")
    private let backgroundSegment = NSSegmentedControl()
    private let tintWell = NSColorWell()
    private let textWell = NSColorWell()
    private let headingWell = NSColorWell()
    private let designPopUp = NSPopUpButton()
    private let weightPopUp = NSPopUpButton()
    private let autoFitCheck = NSButton()
    private let shadowCheck = NSButton()
    private let hairlineCheck = NSButton()
    private let textContrastBadge = NSTextField(labelWithString: "")
    private let headingContrastBadge = NSTextField(labelWithString: "")
    private let fixContrastButton = NSButton()
    private let backgroundNote = NSTextField(wrappingLabelWithString: "")
    private let advancedToggle = NSButton()
    private let advancedStack = NSStackView()
    private var themeSliders: [String: (slider: ClosureSlider, readout: NSTextField,
                                        format: (Double) -> String)] = [:]
    private var layoutSliders: [String: (slider: ClosureSlider, readout: NSTextField)] = [:]
    private var isDrivingLayout = false

    // Editor sync bookkeeping
    private var loadedIndex = -1
    private var loadedExternalRevision = -1
    private var cachedTitles: [String] = []
    private var isSyncingSelection = false

    init(store: NotesStore, pane: PaneController) {
        self.store = store
        self.pane = pane
        // Via locals: reading self before super.init is not allowed.
        let scroll = NSTextView.scrollableTextView()
        self.bodyScroll = scroll
        self.bodyView = scroll.documentView as! NSTextView

        let w = NSWindow(contentRect: NSRect(origin: .zero,
                                            size: MainWindowController.defaultContentSize()),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered,
                         defer: false)
        w.title = "SpeakEasy"
        w.titleVisibility = .visible
        w.toolbarStyle = .unified
        w.backgroundColor = JaraStyle.Color.canvas
        w.tabbingMode = .disallowed
        // This window shows your notes too, so keep it out of capture.
        w.sharingType = .none
        _ = w.setFrameAutosaveName("SpeakEasyMainWindow")
        super.init(window: w)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: First-run geometry

    /// Sized from the screen rather than hardcoded, and clamped so it always
    /// fits: a fixed 1060x640 was wrong on anything but a mid-size display.
    static func defaultContentSize() -> NSSize {
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = min(max(visible.width * 0.72, 880), 1340)
        let height = min(max(visible.height * 0.78, 540), 900)
        return NSSize(width: min(width, visible.width - 40),
                      height: min(height, visible.height - 40))
    }

    /// Only on the very first launch. After that the autosaved frame wins, so
    /// whatever size you drag it to is what you get next time.
    private func placeWindowIfFirstRun() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: PrefKey.didPlaceMainWindow), let window else { return }
        d.set(true, forKey: PrefKey.didPlaceMainWindow)

        let size = MainWindowController.defaultContentSize()
        window.setContentSize(size)
        window.center()

        // Three panes need room. On a narrow screen start with the inspector
        // tucked away rather than squeezing the editor.
        if size.width < 1000, let inspector = inspectorItem, !inspector.isCollapsed {
            inspector.isCollapsed = true
            d.set(true, forKey: PrefKey.inspectorCollapsed)
        }
    }

    // MARK: Build

    private func buildUI() {
        guard let window else { return }

        buildToolbarControls()
        buildSidebar()
        buildEditor()
        buildInspector()

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebarItem.minimumThickness = 190
        sidebarItem.maximumThickness = 340
        sidebarItem.canCollapse = true
        splitVC.addSplitViewItem(sidebarItem)

        let editorItem = NSSplitViewItem(viewController: editorVC)
        editorItem.minimumThickness = 380
        splitVC.addSplitViewItem(editorItem)

        let inspector = NSSplitViewItem(viewController: inspectorVC)
        inspector.minimumThickness = 280
        inspector.maximumThickness = 340
        inspector.canCollapse = true
        inspector.isCollapsed = UserDefaults.standard.bool(forKey: PrefKey.inspectorCollapsed)
        splitVC.addSplitViewItem(inspector)
        inspectorItem = inspector

        splitVC.splitView.dividerStyle = .thin
        window.contentViewController = splitVC
        window.contentView?.wantsLayer = true
        window.contentView?.layer?.backgroundColor = JaraStyle.Color.canvas.cgColor
        JaraStyle.panel(sidebarVC.view, fill: JaraStyle.Color.sidebar)
        JaraStyle.panel(editorVC.view)
        JaraStyle.panel(inspectorVC.view)
        window.minSize = NSSize(width: 700, height: 420)
        placeWindowIfFirstRun()

        // Toolbar last: the delegate is asked for items as soon as it is set.
        let toolbar = NSToolbar(identifier: "SpeakEasyMainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
    }

    private func buildToolbarControls() {
        deckPopUp.target = self
        deckPopUp.action = #selector(deckPopUpChanged)
        deckPopUp.translatesAutoresizingMaskIntoConstraints = false
        deckPopUp.widthAnchor.constraint(equalToConstant: 210).isActive = true
        deckPopUp.toolTip = "Switch or manage notes files"
        deckPopUp.font = JaraStyle.Font.bodyMedium
        deckPopUp.controlSize = .small
        rebuildDeckMenu()

        navSegment.segmentCount = 2
        navSegment.segmentStyle = .separated
        navSegment.trackingMode = .momentary
        navSegment.setImage(UI.symbol("chevron.left", "Previous page"), forSegment: 0)
        navSegment.setImage(UI.symbol("chevron.right", "Next page"), forSegment: 1)
        navSegment.target = self
        navSegment.action = #selector(navSegmentChanged(_:))

        paneButton.image = UI.symbol("eye", "Show or hide the pane")
        paneButton.bezelStyle = .rounded
        paneButton.setButtonType(.pushOnPushOff)
        JaraStyle.button(paneButton, role: .secondary)
        paneButton.target = self
        paneButton.action = #selector(togglePane)

        inspectorButton.image = UI.symbol("sidebar.trailing", "Show or hide the inspector")
        inspectorButton.bezelStyle = .rounded
        inspectorButton.setButtonType(.pushOnPushOff)
        JaraStyle.button(inspectorButton, role: .secondary)
        inspectorButton.target = self
        inspectorButton.action = #selector(toggleInspector)
    }

    // MARK: Deck picker

    private func rebuildDeckMenu() {
        deckPaths = store.availableDecks()
        let menu = NSMenu()

        for (i, path) in deckPaths.enumerated() {
            let name = ((path as NSString).lastPathComponent as NSString)
                .deletingPathExtension
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.tag = i
            item.image = UI.symbol("doc.text", name)
            item.state = (path == store.path) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())
        for (title, command, symbolName) in [
            ("New Deck\u{2026}", DeckCommand.newDeck, "plus"),
            ("Rename\u{2026}", .rename, "pencil"),
            ("Duplicate", .duplicate, "plus.square.on.square"),
            ("Reveal in Finder", .reveal, "folder"),
        ] as [(String, DeckCommand, String)] {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.tag = command.rawValue
            item.image = UI.symbol(symbolName, title)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for (title, command, symbolName) in [
            ("Import from PowerPoint\u{2026}", DeckCommand.importPptx, "square.and.arrow.down"),
            ("Choose Folder\u{2026}", .chooseFolder, "folder.badge.gearshape"),
            ("Open Other File\u{2026}", .openFile, "doc.badge.plus"),
        ] as [(String, DeckCommand, String)] {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.tag = command.rawValue
            item.image = UI.symbol(symbolName, title)
            menu.addItem(item)
        }

        deckPopUp.menu = menu
        if let row = deckPaths.firstIndex(of: store.path) {
            deckPopUp.selectItem(at: row)
        }
    }

    @objc private func deckPopUpChanged() {
        guard let item = deckPopUp.selectedItem else { return }
        let tag = item.tag

        if tag >= 0, deckPaths.indices.contains(tag) {
            store.switchToDeck(deckPaths[tag])
            resetEditorBinding()
            rebuildDeckMenu()
            return
        }

        switch DeckCommand(rawValue: tag) {
        case .newDeck:
            if let name = askForName(title: "New Deck",
                                     message: "Name for the new notes file.",
                                     initial: "") {
                store.createDeck(named: name)
                resetEditorBinding()
            }
        case .rename:
            if let name = askForName(title: "Rename Deck",
                                     message: "New name for this notes file.",
                                     initial: store.currentDeckName) {
                store.renameCurrentDeck(to: name)
            }
        case .duplicate:
            store.duplicateCurrentDeck()
            resetEditorBinding()
        case .reveal:
            store.saveNow()
            store.ensureFileExists()
            NSWorkspace.shared.selectFile(store.path, inFileViewerRootedAtPath: "")
        case .importPptx:
            importPowerPoint()
        case .chooseFolder:
            chooseDeckFolder()
        case .openFile:
            openOtherFile()
        case nil:
            break
        }
        rebuildDeckMenu()
    }

    /// The deck changed underneath the editor, so its cached page is stale.
    private func resetEditorBinding() {
        loadedIndex = -1
        loadedExternalRevision = -1
        cachedTitles = []
        refresh()
    }

    private func askForName(title: String, message: String, initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private func chooseDeckFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.message = "Choose the folder that holds your notes files."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.saveNow()
        store.deckFolder = url.path
        // Move to a deck inside the new folder if the current file is elsewhere.
        let decks = store.availableDecks().filter {
            ($0 as NSString).deletingLastPathComponent == url.path
        }
        if let first = decks.first {
            store.switchToDeck(first)
        } else {
            store.createDeck(named: "Notes")
        }
        resetEditorBinding()
    }

    func importPowerPoint() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a PowerPoint file to take the speaker notes from."
        if let type = UTType(filenameExtension: "pptx") {
            panel.allowedContentTypes = [type]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let slides = try PowerPointImport.read(url)
            let pages = PowerPointImport.pages(from: slides)
            let withNotes = slides.filter { !$0.notes.isEmpty }.count
            let name = url.deletingPathExtension().lastPathComponent

            guard store.importDeck(named: name, pages: pages) else {
                throw PowerPointImport.Failure.noSlides
            }
            resetEditorBinding()
            rebuildDeckMenu()

            let alert = NSAlert()
            alert.messageText = "Imported \(pages.count) slide\(pages.count == 1 ? "" : "s")"
            alert.informativeText = withNotes == pages.count
                ? "Every slide had speaker notes. Pages are in slide order, so page "
                    + "numbers match slide numbers."
                : "\(withNotes) of \(pages.count) slides had speaker notes. Empty ones "
                    + "were kept as pages so page numbers still match slide numbers."
            alert.alertStyle = .informational
            alert.runModal()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not import that file"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.runModal()
        }
    }

    private func openOtherFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a markdown file to use as your notes."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.saveNow()
        store.deckFolder = url.deletingLastPathComponent().path
        store.switchToDeck(url.path)
        resetEditorBinding()
    }

    private func buildSidebar() {
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("page"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.selectionHighlightStyle = .regular
        tableView.rowSizeStyle = .default
        tableView.backgroundColor = .clear
        tableView.allowsEmptySelection = false
        tableView.allowsMultipleSelection = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.registerForDraggedTypes([.string])
        tableView.setDraggingSourceOperationMask(.move, forLocal: true)
        tableView.doubleAction = #selector(focusBody)
        tableView.target = self

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        for (button, symbolName, tip, action) in [
            (addButton, "plus", "Add a page", #selector(addPage)),
            (removeButton, "minus", "Delete this page", #selector(removePage)),
        ] as [(NSButton, String, String, Selector)] {
            button.image = UI.symbol(symbolName, tip)
            button.bezelStyle = .rounded
            button.isBordered = false
            JaraStyle.button(button, role: .ghost)
            button.toolTip = tip
            button.target = self
            button.action = action
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 28).isActive = true
            button.heightAnchor.constraint(equalToConstant: 22).isActive = true
        }

        let bottomBar = NSStackView(views: [addButton, removeButton])
        bottomBar.spacing = 2
        bottomBar.alignment = .centerY
        bottomBar.edgeInsets = NSEdgeInsets(top: 2, left: 6, bottom: 4, right: 6)
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        let mark = NSImageView(image: NSImage(named: "MenuBarIcon")
            ?? UI.symbol("hand.point.up", "SpeakEasy"))
        mark.contentTintColor = JaraStyle.Color.green
        mark.imageScaling = .scaleProportionallyDown
        mark.translatesAutoresizingMaskIntoConstraints = false

        let wordmark = NSTextField(labelWithString: "SpeakEasy")
        wordmark.font = JaraStyle.Font.wordmark
        wordmark.textColor = JaraStyle.Color.ink

        let caption = NSTextField(labelWithString: "PRIVATE NOTES")
        caption.font = JaraStyle.Font.micro
        caption.textColor = JaraStyle.Color.mutedInk

        let words = NSStackView(views: [wordmark, caption])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 1

        let header = NSStackView(views: [mark, words])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 9
        header.edgeInsets = NSEdgeInsets(top: 4, left: 14, bottom: 4, right: 12)
        header.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            mark.widthAnchor.constraint(equalToConstant: 24),
            mark.heightAnchor.constraint(equalToConstant: 24),
        ])

        let effect = NSView()
        JaraStyle.panel(effect, fill: JaraStyle.Color.sidebar)
        effect.addSubview(header)
        effect.addSubview(scroll)
        effect.addSubview(bottomBar)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            header.topAnchor.constraint(equalTo: effect.topAnchor),
            header.heightAnchor.constraint(equalToConstant: 58),

            scroll.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -6),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            scroll.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])

        sidebarVC.view = effect
    }

    private func buildEditor() {
        titleField.placeholderString = "Page title"
        titleField.font = JaraStyle.Font.title
        titleField.textColor = JaraStyle.Color.ink
        titleField.isBordered = false
        titleField.drawsBackground = false
        titleField.focusRingType = .none
        titleField.delegate = self
        titleField.translatesAutoresizingMaskIntoConstraints = false

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        bodyView.isRichText = false
        bodyView.allowsUndo = true
        bodyView.font = JaraStyle.Font.editor
        bodyView.textColor = JaraStyle.Color.ink
        bodyView.isAutomaticQuoteSubstitutionEnabled = false
        bodyView.isAutomaticDashSubstitutionEnabled = false
        bodyView.isAutomaticTextReplacementEnabled = false
        bodyView.isAutomaticSpellingCorrectionEnabled = false
        bodyView.textContainerInset = NSSize(width: 4, height: 10)
        bodyView.delegate = self

        bodyScroll.hasVerticalScroller = true
        bodyScroll.hasHorizontalScroller = false
        bodyScroll.drawsBackground = false
        bodyScroll.borderType = .noBorder
        bodyScroll.translatesAutoresizingMaskIntoConstraints = false
        bodyScroll.setContentHuggingPriority(NSLayoutConstraint.Priority(rawValue: 1),
                                             for: .vertical)

        hintLabel.stringValue = "**bold**   - bullet   \u{2022}   each page is one screen of notes"
        hintLabel.font = NSFont.systemFont(ofSize: 11)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        JaraStyle.panel(root)
        root.addSubview(titleField)
        root.addSubview(divider)
        root.addSubview(bodyScroll)
        root.addSubview(hintLabel)

        NSLayoutConstraint.activate([
            titleField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            titleField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            titleField.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),

            divider.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            divider.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            divider.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 10),

            bodyScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            bodyScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            bodyScroll.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 6),

            hintLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            hintLabel.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor,
                                                constant: -20),
            hintLabel.topAnchor.constraint(equalTo: bodyScroll.bottomAnchor, constant: 6),
            hintLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ])

        editorVC.view = root
    }

    // MARK: Inspector

    private func buildInspector() {
        let t = Theme.load()
        NSColorPanel.shared.showsAlpha = true

        preview.translatesAutoresizingMaskIntoConstraints = false
        JaraStyle.panel(preview, fill: JaraStyle.Color.surfaceMuted)
        preview.widthAnchor.constraint(equalToConstant: 268).isActive = true
        preview.heightAnchor.constraint(equalToConstant: 120).isActive = true

        // Presets
        var presetButtons: [NSView] = []
        for (i, preset) in Theme.presets.enumerated() {
            let b = NSButton(title: preset.name, target: self, action: #selector(applyPreset(_:)))
            b.bezelStyle = .rounded
            b.controlSize = .small
            JaraStyle.button(b, role: .secondary)
            b.tag = i
            presetButtons.append(b)
        }
        // Two per row, however many presets there happen to be.
        var presetRows: [[NSView]] = []
        var i = 0
        while i < presetButtons.count {
            if i + 1 < presetButtons.count {
                presetRows.append([presetButtons[i], presetButtons[i + 1]])
            } else {
                presetRows.append([presetButtons[i], NSGridCell.emptyContentView])
            }
            i += 2
        }
        let presetGrid = NSGridView(views: presetRows)
        presetGrid.rowSpacing = 6
        presetGrid.columnSpacing = 6
        presetGrid.translatesAutoresizingMaskIntoConstraints = false

        // Position
        positionSegment.segmentCount = PanePosition.allCases.count
        positionSegment.segmentStyle = .rounded
        positionSegment.trackingMode = .selectOne
        for p in PanePosition.allCases {
            positionSegment.setLabel(p == .underCamera ? "Camera" : p.title,
                                     forSegment: p.rawValue)
        }
        positionSegment.selectedSegment = pane.position.rawValue
        positionSegment.target = self
        positionSegment.action = #selector(positionChanged)
        positionSegment.translatesAutoresizingMaskIntoConstraints = false
        positionSegment.widthAnchor.constraint(equalToConstant: 268).isActive = true

        positionNote.font = NSFont.systemFont(ofSize: 11)
        positionNote.textColor = .tertiaryLabelColor
        positionNote.isSelectable = false
        positionNote.translatesAutoresizingMaskIntoConstraints = false
        positionNote.widthAnchor.constraint(equalToConstant: 268).isActive = true
        positionNote.maximumNumberOfLines = 3
        positionNote.lineBreakMode = .byWordWrapping

        // Background mode
        backgroundSegment.segmentCount = PaneBackground.allCases.count
        backgroundSegment.segmentStyle = .rounded
        backgroundSegment.trackingMode = .selectOne
        for mode in PaneBackground.allCases {
            backgroundSegment.setLabel(mode == .glass ? "Glass" : mode.title,
                                       forSegment: mode.rawValue)
        }
        backgroundSegment.setEnabled(PaneBackground.glassAvailable,
                                     forSegment: PaneBackground.glass.rawValue)
        backgroundSegment.selectedSegment = t.background.rawValue
        backgroundSegment.target = self
        backgroundSegment.action = #selector(backgroundChanged)
        backgroundSegment.translatesAutoresizingMaskIntoConstraints = false
        backgroundSegment.widthAnchor.constraint(equalToConstant: 268).isActive = true

        backgroundNote.font = NSFont.systemFont(ofSize: 11)
        backgroundNote.textColor = .tertiaryLabelColor
        backgroundNote.isSelectable = false
        backgroundNote.translatesAutoresizingMaskIntoConstraints = false
        backgroundNote.widthAnchor.constraint(equalToConstant: 268).isActive = true

        // Common controls
        let common = UI.form([
            themeRow("Text size", PrefKey.fontSize, 10, 40, Double(t.fontSize), 118) { String(format: "%.0f", $0) },
            themeRow("Opacity", PrefKey.opacity, 0.2, 1.0, Double(t.opacity), 118) { String(format: "%.0f%%", $0 * 100) },
            themeRow("Corner", PrefKey.cornerRadius, 0, 40, Double(t.corner), 118) { String(format: "%.0f", $0) },
        ])

        // Advanced
        for (well, color) in [(tintWell, t.tint), (textWell, t.text), (headingWell, t.heading)] {
            well.color = color
            well.target = self
            well.action = #selector(colorsChanged)
            well.translatesAutoresizingMaskIntoConstraints = false
            well.widthAnchor.constraint(equalToConstant: 46).isActive = true
            well.heightAnchor.constraint(equalToConstant: 22).isActive = true
        }

        designPopUp.removeAllItems()
        designPopUp.addItems(withTitles: FontDesign.allCases.map { $0.title })
        designPopUp.selectItem(at: t.design.rawValue)
        designPopUp.target = self
        designPopUp.action = #selector(fontChanged)

        weightPopUp.removeAllItems()
        weightPopUp.addItems(withTitles: FontWeightOption.allCases.map { $0.title })
        weightPopUp.selectItem(at: t.weight.rawValue)
        weightPopUp.target = self
        weightPopUp.action = #selector(fontChanged)

        configureCheck(autoFitCheck, "Shrink text to fit", #selector(togglesChanged))
        autoFitCheck.state = t.autoFit ? .on : .off
        configureCheck(shadowCheck, "Text shadow", #selector(togglesChanged))
        shadowCheck.state = t.useShadow ? .on : .off
        configureCheck(hairlineCheck, "Hairline edge", #selector(togglesChanged))
        hairlineCheck.state = t.hairline ? .on : .off

        for badge in [textContrastBadge, headingContrastBadge] {
            badge.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.widthAnchor.constraint(equalToConstant: 58).isActive = true
        }

        fixContrastButton.title = "Fix Contrast"
        fixContrastButton.bezelStyle = .rounded
        JaraStyle.button(fixContrastButton, role: .secondary)
        fixContrastButton.controlSize = .small
        fixContrastButton.target = self
        fixContrastButton.action = #selector(fixContrast)

        let paneFrame = pane.loadFrame()
        let screen = PaneController.screenFrame

        let advancedForm = UI.form([
            [UI.label("Tint"), tintWell],
            [UI.label("Text"), colorRow(textWell, textContrastBadge)],
            [UI.label("Heading"), colorRow(headingWell, headingContrastBadge)],
            UI.spacerRow(fixContrastButton),
            UI.spacerRow(UI.caption("Contrast is measured against the worst case: the "
                                    + "fill over both a white and a black backdrop.",
                                    width: 210)),
            [UI.label("Font"), designPopUp],
            [UI.label("Weight"), weightPopUp],
            themeRow("Padding", PrefKey.padding, 4, 48, Double(t.padding), 100) { String(format: "%.0f", $0) },
            themeRow("Line space", PrefKey.lineSpacing, 0, 1.0, Double(t.lineSpacing), 100) { String(format: "%.2f", $0) },
            themeRow("Para space", PrefKey.paraSpacing, 0, 1.5, Double(t.paraSpacing), 100) { String(format: "%.2f", $0) },
            themeRow("Min size", PrefKey.minFontSize, 8, 30, Double(t.minFontSize), 100) { String(format: "%.0f", $0) },
            themeRow("Scroll step", PrefKey.scrollLines, 1, 12,
                     UserDefaults.standard.double(forKey: PrefKey.scrollLines), 100) { String(format: "%.0f", $0) },
            themeRow("Auto-scroll", PrefKey.autoScrollSpeed, 6, 90,
                     UserDefaults.standard.double(forKey: PrefKey.autoScrollSpeed), 100) { String(format: "%.0f/s", $0) },
            UI.spacerRow(autoFitCheck),
            UI.spacerRow(shadowCheck),
            UI.spacerRow(hairlineCheck),
            layoutRow("Width", key: "w", min: 240, max: Double(screen.width),
                      value: Double(paneFrame.width)),
            layoutRow("Height", key: "h", min: 80, max: Double(screen.height * 0.9),
                      value: Double(paneFrame.height)),
            layoutRow("From bottom", key: "y", min: 0, max: Double(screen.height * 0.8),
                      value: Double(paneFrame.minY - screen.minY)),
            UI.spacerRow(smallButton("Reset Position", #selector(resetPanePosition))),
        ])

        advancedStack.orientation = .vertical
        advancedStack.alignment = .leading
        advancedStack.spacing = 8
        advancedStack.addView(advancedForm, in: .top)
        advancedStack.isHidden = true

        advancedToggle.setButtonType(.pushOnPushOff)
        advancedToggle.bezelStyle = .disclosure
        advancedToggle.title = ""
        advancedToggle.target = self
        advancedToggle.action = #selector(toggleAdvanced)

        let advancedHeader = NSStackView(views: [advancedToggle,
                                                UI.sectionHeader("Advanced")])
        advancedHeader.spacing = 4
        advancedHeader.alignment = .centerY

        let stack = NSStackView(views: [
            UI.sectionHeader("Preview"), preview,
            UI.sectionHeader("Preset"), presetGrid,
            UI.sectionHeader("Position"), positionSegment, positionNote,
            UI.sectionHeader("Background"), backgroundSegment, backgroundNote,
            UI.sectionHeader("Pane"), common,
            advancedHeader, advancedStack,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)

        let scroller = UI.verticalScroller(stack)
        let root = NSView()
        root.addSubview(scroller)
        NSLayoutConstraint.activate([
            scroller.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroller.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroller.topAnchor.constraint(equalTo: root.topAnchor),
            scroller.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        inspectorVC.view = root
    }

    private func colorRow(_ well: NSColorWell, _ badge: NSTextField) -> NSView {
        let s = NSStackView(views: [well, badge])
        s.spacing = 6
        s.alignment = .centerY
        return s
    }

    private func configureCheck(_ check: NSButton, _ title: String, _ action: Selector) {
        check.setButtonType(.switch)
        check.title = title
        check.target = self
        check.action = action
    }

    private func smallButton(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        JaraStyle.button(button, role: .secondary)
        button.controlSize = .small
        return button
    }

    private func sliderPair(_ slider: ClosureSlider, _ readout: NSTextField,
                            _ width: CGFloat) -> NSView {
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: width).isActive = true
        let s = NSStackView(views: [slider, readout])
        s.spacing = 6
        s.alignment = .centerY
        return s
    }

    private func readoutField(_ text: String) -> NSTextField {
        let f = NSTextField(labelWithString: text)
        f.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        f.textColor = .secondaryLabelColor
        f.translatesAutoresizingMaskIntoConstraints = false
        f.widthAnchor.constraint(equalToConstant: 42).isActive = true
        return f
    }

    private func themeRow(_ title: String, _ key: String,
                          _ minV: Double, _ maxV: Double, _ value: Double,
                          _ width: CGFloat,
                          _ format: @escaping (Double) -> String) -> [NSView] {
        let readout = readoutField(format(value))
        // Explicit frame: ClosureSlider overrides init(frame:), so a bare
        // ClosureSlider() is not guaranteed to be inherited.
        let slider = ClosureSlider(frame: .zero)
        slider.minValue = minV
        slider.maxValue = maxV
        slider.doubleValue = value
        slider.isContinuous = true
        slider.controlSize = .small
        slider.onChange = { [weak self] v in
            UserDefaults.standard.set(v, forKey: key)
            readout.stringValue = format(v)
            self?.pane.layoutAndRender()
            self?.refreshPreview()
        }
        themeSliders[key] = (slider, readout, format)
        return [UI.label(title), sliderPair(slider, readout, width)]
    }

    private func layoutRow(_ title: String, key: String,
                           min minV: Double, max maxV: Double,
                           value: Double) -> [NSView] {
        let format: (Double) -> String = { String(format: "%.0f", $0) }
        let readout = readoutField(format(value))
        let slider = ClosureSlider(frame: .zero)
        slider.minValue = minV
        slider.maxValue = max(maxV, minV + 1)
        slider.doubleValue = value
        slider.isContinuous = true
        slider.controlSize = .small
        slider.onChange = { [weak self] v in
            guard let self else { return }
            self.isDrivingLayout = true
            defer { self.isDrivingLayout = false }
            readout.stringValue = format(v)
            var f = self.pane.window.frame
            let s = PaneController.screenFrame
            switch key {
            case "w":
                let centerX = f.midX
                f.size.width = CGFloat(v)
                f.origin.x = centerX - f.width / 2
            case "h":
                f.size.height = CGFloat(v)
            default:
                f.origin.y = s.minY + CGFloat(v)
            }
            self.pane.setFrameAndSave(f)
        }
        layoutSliders[key] = (slider, readout)
        return [UI.label(title), sliderPair(slider, readout, 100)]
    }

    // MARK: NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, ToolbarID.deck, ToolbarID.nav,
         .flexibleSpace, ToolbarID.pane, ToolbarID.inspector]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar,
                 itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        func make(_ label: String, _ tip: String, _ view: NSView) -> NSToolbarItem {
            let i = NSToolbarItem(itemIdentifier: identifier)
            i.label = label
            i.paletteLabel = label
            i.toolTip = tip
            i.view = view
            return i
        }
        switch identifier {
        case ToolbarID.deck:
            return make("Deck", "Switch or manage notes files", deckPopUp)
        case ToolbarID.nav:
            return make("Page", "Previous or next page", navSegment)
        case ToolbarID.pane:
            return make("Pane", "Show or hide the notes pane", paneButton)
        case ToolbarID.inspector:
            return make("Inspector", "Show or hide the inspector", inspectorButton)
        default:
            return nil
        }
    }

    // MARK: Presenting and refreshing

    func present() {
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        guard let w = window else { return }
        // Rescue the window if a display change left it off screen.
        if let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame,
           !visible.intersects(w.frame) {
            w.center()
        }
        w.makeKeyAndOrderFront(nil)
    }

    func refresh() {
        let pages = store.pages
        let titles = pages.map { $0.displayTitle }

        // Reload only what changed, so typing does not make the list flicker.
        if titles.count != cachedTitles.count {
            isSyncingSelection = true
            tableView.reloadData()
            isSyncingSelection = false
        } else {
            for (i, title) in titles.enumerated() where i < cachedTitles.count
                && cachedTitles[i] != title {
                tableView.reloadData(forRowIndexes: IndexSet(integer: i),
                                     columnIndexes: IndexSet(integer: 0))
            }
        }
        cachedTitles = titles

        if tableView.selectedRow != store.index, pages.indices.contains(store.index) {
            isSyncingSelection = true
            tableView.selectRowIndexes(IndexSet(integer: store.index),
                                       byExtendingSelection: false)
            tableView.scrollRowToVisible(store.index)
            isSyncingSelection = false
        }

        if deckPaths.firstIndex(of: store.path) == nil
            || deckPopUp.selectedItem?.tag != deckPaths.firstIndex(of: store.path) {
            rebuildDeckMenu()
        }
        window?.title = store.currentDeckName
        window?.subtitle = "Page \(store.index + 1) of \(pages.count)"
        navSegment.setEnabled(store.index > 0, forSegment: 0)
        navSegment.setEnabled(store.index < pages.count - 1, forSegment: 1)
        removeButton.isEnabled = pages.count > 1

        paneButton.state = pane.isVisible ? .on : .off
        paneButton.image = UI.symbol(pane.isVisible ? "eye" : "eye.slash")
        inspectorButton.state = (inspectorItem?.isCollapsed == false) ? .on : .off

        // Only reload the fields when the page actually changed underneath us.
        if store.index != loadedIndex || store.externalRevision != loadedExternalRevision {
            loadPageIntoEditor()
        }
        refreshPreview()
    }

    private func loadPageIntoEditor() {
        loadedIndex = store.index
        loadedExternalRevision = store.externalRevision
        let page = store.current ?? NotesStore.Page(title: "", body: "")
        titleField.stringValue = page.title
        if bodyView.string != page.body {
            bodyView.string = page.body
        }
    }

    private func refreshPreview() {
        let t = Theme.load()
        preview.theme = t
        let page = store.current
        preview.title = page?.title ?? ""
        preview.bodyText = page?.body ?? ""
        preview.needsDisplay = true

        backgroundNote.stringValue = t.background == .glass
            && !PaneBackground.glassAvailable
            ? "Liquid Glass needs macOS 26. Using Blur instead."
            : t.background.detail

        refreshContrast(t)
    }

    private func refreshContrast(_ t: Theme) {
        let pairs: [(NSTextField, NSColor)] = [(textContrastBadge, t.text),
                                               (headingContrastBadge, t.heading)]
        var worst = CGFloat.greatestFiniteMagnitude
        for (badge, color) in pairs {
            let r = Contrast.worstCase(text: color, fill: t.tint)
            worst = min(worst, r)
            let ok = Contrast.passes(r)
            badge.stringValue = (ok ? "\u{2713} " : "\u{26A0} ") + Contrast.describe(r)
            badge.textColor = ok ? .secondaryLabelColor : .systemOrange
            badge.toolTip = ok
                ? "Readable on any backdrop (WCAG AA is 4.5:1)."
                : "May be hard to read over some backdrops. WCAG AA is 4.5:1."
        }
        fixContrastButton.isEnabled = worst < Contrast.target
    }

    @objc private func fixContrast() {
        var t = Theme.load()
        // A more opaque fill is the lever that helps both colours at once;
        // only reach for it if adjusting the text alone is not enough.
        t.text = Contrast.improved(text: t.text, fill: t.tint)
        t.heading = Contrast.improved(text: t.heading, fill: t.tint)

        if min(Contrast.worstCase(text: t.text, fill: t.tint),
               Contrast.worstCase(text: t.heading, fill: t.tint)) < Contrast.target,
           let fill = t.tint.usingColorSpace(.sRGB) {
            let raised = min(1.0, fill.alphaComponent + 0.35)
            t.tint = NSColor(srgbRed: fill.redComponent, green: fill.greenComponent,
                             blue: fill.blueComponent, alpha: raised)
            t.text = Contrast.improved(text: t.text, fill: t.tint)
            t.heading = Contrast.improved(text: t.heading, fill: t.tint)
        }

        t.save()
        reloadAppearanceControls()
        pane.layoutAndRender()
    }

    func reloadAppearanceControls() {
        let t = Theme.load()
        backgroundSegment.selectedSegment = t.background.rawValue
        tintWell.color = t.tint
        textWell.color = t.text
        headingWell.color = t.heading
        designPopUp.selectItem(at: t.design.rawValue)
        weightPopUp.selectItem(at: t.weight.rawValue)
        autoFitCheck.state = t.autoFit ? .on : .off
        shadowCheck.state = t.useShadow ? .on : .off
        hairlineCheck.state = t.hairline ? .on : .off

        let values: [String: Double] = [
            PrefKey.fontSize: Double(t.fontSize),
            PrefKey.opacity: Double(t.opacity),
            PrefKey.cornerRadius: Double(t.corner),
            PrefKey.padding: Double(t.padding),
            PrefKey.lineSpacing: Double(t.lineSpacing),
            PrefKey.paraSpacing: Double(t.paraSpacing),
            PrefKey.minFontSize: Double(t.minFontSize),
        ]
        for (key, value) in values {
            guard let e = themeSliders[key] else { continue }
            e.slider.doubleValue = value
            e.readout.stringValue = e.format(value)
        }
        refreshPreview()
    }

    func reloadLayoutControls() {
        guard !isDrivingLayout else { return }
        let f = pane.loadFrame()
        let s = PaneController.screenFrame
        let values: [String: CGFloat] = ["w": f.width, "h": f.height, "y": f.minY - s.minY]
        for (key, value) in values {
            guard let e = layoutSliders[key] else { continue }
            e.slider.doubleValue = Double(value)
            e.readout.stringValue = String(format: "%.0f", value)
        }
        refreshPositionNote()
    }

    // MARK: Actions

    @objc private func navSegmentChanged(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 { store.goToPrevious() } else { store.goToNext() }
    }

    @objc private func togglePane() {
        pane.toggle()
    }

    @objc private func toggleInspector() {
        guard let item = inspectorItem else { return }
        item.animator().isCollapsed = !item.isCollapsed
        UserDefaults.standard.set(!item.isCollapsed, forKey: PrefKey.inspectorCollapsed)
        inspectorButton.state = item.isCollapsed ? .off : .on
    }

    @objc private func toggleAdvanced() {
        advancedStack.isHidden = advancedToggle.state != .on
    }

    @objc private func addPage() {
        store.addPage(after: store.index)
        focusTitle()
    }

    @objc private func removePage() {
        guard store.pages.count > 1 else { return }
        store.deletePage(at: store.index)
    }

    @objc private func focusBody() {
        window?.makeFirstResponder(bodyView)
    }

    private func focusTitle() {
        window?.makeFirstResponder(titleField)
    }

    @objc private func applyPreset(_ sender: NSButton) {
        let presets = Theme.presets
        guard presets.indices.contains(sender.tag) else { return }
        presets[sender.tag].theme.save()
        reloadAppearanceControls()
        pane.layoutAndRender()
    }

    @objc private func positionChanged() {
        let p = PanePosition(rawValue: positionSegment.selectedSegment) ?? .bottom
        pane.setPosition(p)
        reloadLayoutControls()
        refreshPositionNote()
    }

    private func refreshPositionNote() {
        positionSegment.selectedSegment = pane.position.rawValue
        switch pane.position {
        case .underCamera:
            positionNote.stringValue = PaneController.hasNotch
                ? "Hugs the notch, so you read notes while looking at the lens."
                : "No camera housing on this display, so it tucks under the menu bar."
        case .bottom:
            positionNote.stringValue = "Across the bottom, out of the way of app toolbars."
        case .custom:
            positionNote.stringValue = "Wherever you dragged it. Drag the pane to change it."
        }
    }

    @objc private func backgroundChanged() {
        var t = Theme.load()
        t.background = PaneBackground(rawValue: backgroundSegment.selectedSegment) ?? .glass
        t.save()
        pane.layoutAndRender()
        refreshPreview()
    }

    @objc private func colorsChanged() {
        var t = Theme.load()
        t.tint = tintWell.color
        t.text = textWell.color
        t.heading = headingWell.color
        t.save()
        pane.layoutAndRender()
        refreshPreview()
    }

    @objc private func fontChanged() {
        var t = Theme.load()
        t.design = FontDesign(rawValue: designPopUp.indexOfSelectedItem) ?? .system
        t.weight = FontWeightOption(rawValue: weightPopUp.indexOfSelectedItem) ?? .medium
        t.save()
        pane.layoutAndRender()
        refreshPreview()
    }

    @objc private func togglesChanged() {
        var t = Theme.load()
        t.autoFit = autoFitCheck.state == .on
        t.useShadow = shadowCheck.state == .on
        t.hairline = hairlineCheck.state == .on
        t.save()
        pane.layoutAndRender()
        refreshPreview()
    }

    @objc private func resetPanePosition() {
        pane.resetFrame()
        reloadLayoutControls()
    }

    // MARK: NSTableView

    func numberOfRows(in tableView: NSTableView) -> Int { store.pages.count }

    func tableView(_ tableView: NSTableView,
                   viewFor tableColumn: NSTableColumn?,
                   row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("pageCell")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            let c = NSTableCellView()
            c.identifier = id

            let number = NSTextField(labelWithString: "")
            number.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
            number.textColor = JaraStyle.Color.mutedInk
            number.alignment = .right
            number.translatesAutoresizingMaskIntoConstraints = false

            let text = NSTextField(labelWithString: "")
            text.font = JaraStyle.Font.bodyMedium
            text.textColor = JaraStyle.Color.ink
            text.lineBreakMode = .byTruncatingTail
            text.translatesAutoresizingMaskIntoConstraints = false
            c.textField = text

            c.addSubview(number)
            c.addSubview(text)
            number.identifier = NSUserInterfaceItemIdentifier("num")

            NSLayoutConstraint.activate([
                number.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                number.widthAnchor.constraint(equalToConstant: 18),
                number.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                text.leadingAnchor.constraint(equalTo: number.trailingAnchor, constant: 6),
                text.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -4),
                text.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            cell = c
        }

        let pages = store.pages
        guard pages.indices.contains(row) else { return cell }
        cell.wantsLayer = true
        cell.layer?.cornerRadius = 8
        cell.layer?.backgroundColor = tableView.selectedRow == row
            ? JaraStyle.Color.greenWash.cgColor : NSColor.clear.cgColor
        cell.textField?.stringValue = pages[row].displayTitle
        for sub in cell.subviews {
            if sub.identifier?.rawValue == "num", let f = sub as? NSTextField {
                f.stringValue = "\(row + 1)"
            }
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncingSelection else { return }
        let row = tableView.selectedRow
        guard row >= 0 else { return }
        store.select(row)
    }

    func tableView(_ tableView: NSTableView,
                   pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(row), forType: .string)
        return item
    }

    func tableView(_ tableView: NSTableView,
                   validateDrop info: NSDraggingInfo,
                   proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        dropOperation == .above ? .move : []
    }

    func tableView(_ tableView: NSTableView,
                   acceptDrop info: NSDraggingInfo,
                   row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let s = info.draggingPasteboard.string(forType: .string),
              let from = Int(s) else { return false }
        store.movePage(from: from, to: row)
        return true
    }

    // MARK: Editing callbacks

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === titleField else { return }
        store.setTitle(titleField.stringValue, at: store.index)
    }

    func textDidChange(_ notification: Notification) {
        store.setBody(bodyView.string, at: store.index)
    }
}
