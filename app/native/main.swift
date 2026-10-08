// The native half of the desktop app.
//
// The Tauri app runs this as a child process and talks to it over stdin and
// stdout, one JSON object per line. It owns everything AppKit has to do:
// the invisible pane, the notes files, the menu bar item and the pane's
// preferences. The web UI is a view of the state this process emits.
//
// Protocol
//   in:  {"command": "<name>", ...arguments}
//   out: {"type": "state", ...}             after anything changes (coalesced)
//        {"type": "error", "title", "message"}   once per failure
//        {"type": "notice", "message"}      once per success worth mentioning
//        {"type": "openMain"}               the menu bar item asked for the editor
//
// Errors are their own messages rather than a field on the state. As a field
// they were re-sent with every later state update, so one failure produced a
// stream of identical dialogs.
//
// If stdin closes, the desktop app has gone away, and so does this process.
// Otherwise the pane would outlive the app that controls it.

import AppKit
import Foundation
import UniformTypeIdentifiers

// MARK: - Wire types

private struct BridgePage: Encodable {
    let title: String
    let body: String
}

private struct BridgeDeck: Encodable {
    let name: String
    let path: String
}

private struct BridgePalette: Encodable {
    let id: String
    let name: String
    let color: String
}

private struct BridgePrefs: Encodable {
    let background: Int
    let glassAvailable: Bool
    let opacity: Double
    let tintAlpha: Double
    let fontSize: Double
    let minFontSize: Double
    let autoFit: Bool
    let fontDesign: Int
    let fontWeight: Int
    let cornerRadius: Double
    let padding: Double
    let lineSpacing: Double
    let paraSpacing: Double
    let hairline: Bool
    let scrollLines: Double
    let autoScrollSpeed: Double
}

private struct BridgeShortcut: Encodable {
    let action: String
    let label: String
    let accelerator: String
    let defaultAccelerator: String
}

private struct BridgeState: Encodable {
    let type: String
    let deck: String
    let path: String
    let deckFolder: String
    let decks: [BridgeDeck]
    let pages: [BridgePage]
    let index: Int
    let paneVisible: Bool
    let panePosition: Int
    let hasNotch: Bool
    let paneAdjusting: Bool
    let canScroll: Bool
    let autoScrolling: Bool
    let panePalette: String
    let customPalettes: [BridgePalette]
    let prefs: BridgePrefs
    let shortcuts: [BridgeShortcut]
    /// Highest edit sequence number applied. The desktop app only lets an
    /// incoming state overwrite what you are typing once this has caught up
    /// with the edits it has sent, so a stale echo can never eat a keystroke.
    let editSeq: Int
}

// MARK: - Global shortcuts
//
// The Tauri side registers these (it owns the process that is allowed to),
// but they are stored here with every other preference, and the desktop app
// learns them from the state. Accelerators use the format Tauri parses:
// modifiers then a W3C key code, joined by "+", e.g. "Control+Alt+ArrowRight".
// An empty accelerator means the shortcut is switched off.

private enum ShortcutAction: String, CaseIterable {
    case next
    case previous
    case togglePane
    case scrollDown
    case scrollUp
    case toggleAutoScroll

    var label: String {
        switch self {
        case .next:             return "Next page"
        case .previous:         return "Previous page"
        case .togglePane:       return "Show or hide the pane"
        case .scrollDown:       return "Scroll down"
        case .scrollUp:         return "Scroll up"
        case .toggleAutoScroll: return "Start or stop auto-scroll"
        }
    }

    var defaultAccelerator: String {
        switch self {
        case .next:             return "Control+Alt+ArrowRight"
        case .previous:         return "Control+Alt+ArrowLeft"
        case .togglePane:       return "Control+Alt+KeyH"
        case .scrollDown:       return "Control+Alt+ArrowDown"
        case .scrollUp:         return "Control+Alt+ArrowUp"
        case .toggleAutoScroll: return "Control+Alt+Space"
        }
    }

    private var defaultsKey: String { "shortcut.\(rawValue)" }

    var accelerator: String {
        UserDefaults.standard.string(forKey: defaultsKey) ?? defaultAccelerator
    }

    func store(_ accelerator: String?) {
        if let accelerator {
            UserDefaults.standard.set(accelerator, forKey: defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        }
    }
}

/// "Control+Alt+ArrowRight" to "⌃⌥→", for the menu bar item.
private enum AcceleratorText {
    private static let keys: [String: String] = [
        "ArrowLeft": "\u{2190}", "ArrowRight": "\u{2192}",
        "ArrowUp": "\u{2191}", "ArrowDown": "\u{2193}",
        "Space": "Space", "Enter": "\u{21A9}", "Tab": "\u{21E5}",
        "Escape": "Esc", "Backspace": "\u{232B}", "Delete": "\u{2326}",
        "Home": "Home", "End": "End", "PageUp": "Page Up", "PageDown": "Page Down",
        "Backquote": "`", "Minus": "-", "Equal": "=", "BracketLeft": "[",
        "BracketRight": "]", "Backslash": "\\", "Semicolon": ";", "Quote": "'",
        "Comma": ",", "Period": ".", "Slash": "/",
    ]

    static func display(_ accelerator: String) -> String {
        guard !accelerator.isEmpty else { return "" }
        var mods = ""
        var key = ""
        for token in accelerator.split(separator: "+").map(String.init) {
            switch token.lowercased() {
            case "control", "ctrl": mods += "\u{2303}"
            case "alt", "option": mods += "\u{2325}"
            case "shift": mods += "\u{21E7}"
            case "super", "command", "cmd", "meta": mods += "\u{2318}"
            default:
                if let named = keys[token] {
                    key = named
                } else if token.hasPrefix("Key"), token.count == 4 {
                    key = String(token.dropFirst(3))
                } else if token.hasPrefix("Digit"), token.count == 6 {
                    key = String(token.dropFirst(5))
                } else {
                    key = token
                }
            }
        }
        return mods + key
    }
}

// MARK: - Preferences the desktop app may set

private enum PanePref {
    struct Bounds { let key: String; let min: Double; let max: Double }

    static let numbers: [String: Bounds] = [
        "opacity":         Bounds(key: PrefKey.opacity, min: 0.3, max: 1),
        "tintAlpha":       Bounds(key: PrefKey.tintAlpha, min: 0, max: 1),
        "fontSize":        Bounds(key: PrefKey.fontSize, min: 10, max: 48),
        "minFontSize":     Bounds(key: PrefKey.minFontSize, min: 8, max: 48),
        "cornerRadius":    Bounds(key: PrefKey.cornerRadius, min: 0, max: 40),
        "padding":         Bounds(key: PrefKey.padding, min: 6, max: 48),
        "lineSpacing":     Bounds(key: PrefKey.lineSpacing, min: 0, max: 1),
        "paraSpacing":     Bounds(key: PrefKey.paraSpacing, min: 0, max: 1.5),
        "scrollLines":     Bounds(key: PrefKey.scrollLines, min: 1, max: 12),
        "autoScrollSpeed": Bounds(key: PrefKey.autoScrollSpeed, min: 4, max: 160),
    ]

    static let choices: [String: (key: String, count: Int)] = [
        "background": (PrefKey.background, PaneBackground.allCases.count),
        "fontDesign": (PrefKey.fontDesign, FontDesign.allCases.count),
        "fontWeight": (PrefKey.fontWeight, FontWeightOption.allCases.count),
    ]

    static let flags: [String: String] = [
        "autoFit": PrefKey.autoFit,
        "hairline": PrefKey.hairline,
    ]

    /// Everything "Reset appearance" puts back. Removing a key lets the
    /// registered default show through.
    static let appearanceKeys: [String] = [
        PrefKey.background, PrefKey.opacity, PrefKey.tintColor, PrefKey.tintAlpha,
        PrefKey.textColor, PrefKey.headingColor, PrefKey.fontSize,
        PrefKey.minFontSize, PrefKey.autoFit, PrefKey.fontDesign,
        PrefKey.fontWeight, PrefKey.cornerRadius, PrefKey.padding,
        PrefKey.lineSpacing, PrefKey.paraSpacing, PrefKey.useShadow,
        PrefKey.hairline, PrefKey.palette, PrefKey.customPaletteID,
    ]
}

// MARK: - Delegate

private final class BridgeDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store = NotesStore()
    private var pane: PaneController!
    private var statusItem: NSStatusItem!
    private let encoder = JSONEncoder()
    private var emitScheduled = false
    private var editSeq = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        registerDefaults()
        store.migrateLegacyFileIfNeeded()
        pane = PaneController(store: store)
        store.onChange = { [weak self] in
            guard let self else { return }
            self.pane.layoutAndRender()
            self.scheduleEmit()
        }
        pane.onVisibilityChange = { [weak self] in self?.scheduleEmit() }
        pane.onAutoScrollChange = { [weak self] in self?.scheduleEmit() }
        pane.onFrameChange = { [weak self] in self?.scheduleEmit() }
        pane.onGrabbableChange = { [weak self] in self?.scheduleEmit() }
        pane.onScrollChange = { [weak self] in self?.scheduleEmit() }
        buildStatusItem()
        store.start()
        pane.applyFrame()
        if UserDefaults.standard.bool(forKey: PrefKey.paneVisible) {
            pane.show()
        } else {
            pane.layoutAndRender()
        }
        emitState()
        listen()
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.saveNow()
    }

    private func registerDefaults() {
        var defaults: [String: Any] = [
            PrefKey.notesPath: NotesStore.defaultPath,
            PrefKey.deckFolder: NotesStore.defaultFolder,
            PrefKey.paneVisible: true,
            PrefKey.panePosition: (PaneController.hasNotch
                                   ? PanePosition.underCamera
                                   : .bottom).rawValue,
            PrefKey.scrollLines: 3.0,
            PrefKey.autoScrollSpeed: 22.0,
        ]
        defaults.merge(Theme.factoryDefaults) { a, _ in a }
        UserDefaults.standard.register(defaults: defaults)
    }

    // MARK: Output

    private func write(_ object: Encodable) {
        guard let data = try? encoder.encode(AnyEncodable(object)),
              let text = String(data: data, encoding: .utf8) else { return }
        print(text)
        fflush(stdout)
    }

    private func sendError(_ message: String, title: String = "Something went wrong") {
        write(["type": "error", "title": title, "message": message] as [String: String])
    }

    private func sendNotice(_ message: String) {
        write(["type": "notice", "message": message] as [String: String])
    }

    /// Many things can change in one turn of the run loop (a command, the
    /// store's change callback, the pane re-laying out). Send one state.
    private func scheduleEmit() {
        guard !emitScheduled else { return }
        emitScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.emitScheduled = false
            self.emitState()
        }
    }

    private func emitState() {
        let theme = Theme.load()
        let d = UserDefaults.standard
        let prefs = BridgePrefs(
            background: theme.background.rawValue,
            glassAvailable: PaneBackground.glassAvailable,
            opacity: Double(theme.opacity),
            tintAlpha: Double(theme.tint.alphaComponent),
            fontSize: Double(theme.fontSize),
            minFontSize: Double(theme.minFontSize),
            autoFit: theme.autoFit,
            fontDesign: theme.design.rawValue,
            fontWeight: theme.weight.rawValue,
            cornerRadius: Double(theme.corner),
            padding: Double(theme.padding),
            lineSpacing: Double(theme.lineSpacing),
            paraSpacing: Double(theme.paraSpacing),
            hairline: theme.hairline,
            scrollLines: d.double(forKey: PrefKey.scrollLines),
            autoScrollSpeed: d.double(forKey: PrefKey.autoScrollSpeed))

        let state = BridgeState(
            type: "state",
            deck: store.currentDeckName,
            path: store.path,
            deckFolder: store.deckFolder,
            decks: store.availableDecks().map {
                BridgeDeck(name: (($0 as NSString).lastPathComponent as NSString)
                                .deletingPathExtension,
                           path: $0)
            },
            pages: store.pages.map { BridgePage(title: $0.title, body: $0.body) },
            index: store.index,
            paneVisible: pane.isVisible,
            panePosition: pane.position.rawValue,
            hasNotch: PaneController.hasNotch,
            paneAdjusting: pane.isGrabbable,
            canScroll: pane.canScroll,
            autoScrolling: pane.isAutoScrolling,
            panePalette: theme.paletteID,
            customPalettes: ThemeCustomPaletteStore.all().map {
                BridgePalette(id: $0.id, name: $0.name, color: $0.color)
            },
            prefs: prefs,
            shortcuts: ShortcutAction.allCases.map {
                BridgeShortcut(action: $0.rawValue, label: $0.label,
                               accelerator: $0.accelerator,
                               defaultAccelerator: $0.defaultAccelerator)
            },
            editSeq: editSeq)
        write(state)
    }

    // MARK: Input

    private func listen() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while let line = readLine() {
                DispatchQueue.main.async { self?.handle(line) }
            }
            // stdin closed: the desktop app is gone. Save and leave with it.
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    private func handle(_ line: String) {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let command = object["command"] as? String else { return }

        func int(_ key: String) -> Int? { (object[key] as? NSNumber)?.intValue }
        func string(_ key: String) -> String? { object[key] as? String }

        switch command {
        case "state":
            break

        // Pages
        case "select":
            if let index = int("index") { store.select(index) }
        case "next": store.goToNext()
        case "previous": store.goToPrevious()
        case "first": store.select(0)
        case "last": store.select(store.pages.count - 1)
        case "addPage": store.addPage(after: int("after") ?? store.index)
        case "duplicatePage": store.duplicatePage(at: int("index") ?? store.index)
        case "deletePage":
            let index = int("index") ?? store.index
            if store.pages.count > 1 { store.deletePage(at: index) }
        case "insertPage":
            store.insertPage(NotesStore.Page(title: string("title") ?? "", body: string("body") ?? ""),
                             at: int("index") ?? store.index + 1)
        case "movePage":
            if let from = int("from"), let to = int("to") { store.movePage(from: from, to: to) }
        case "updatePage":
            if let seq = int("seq") { editSeq = max(editSeq, seq) }
            // The path guards against an edit made in one deck landing in
            // another, if a deck switch overtakes a pending save.
            if let path = string("path"), path != store.path { break }
            if let index = int("index") {
                store.updatePage(at: index,
                                 title: string("title") ?? "",
                                 body: string("body") ?? "")
            }
        // Older messages, still accepted.
        case "setTitle":
            if let title = string("title") { store.setTitle(title, at: store.index) }
        case "setBody":
            if let body = string("body") { store.setBody(body, at: store.index) }

        // Decks
        case "switchDeck":
            if let path = string("path") {
                store.switchToDeck(path)
            } else if let name = string("name"),
                      let path = store.availableDecks().first(where: {
                          (($0 as NSString).lastPathComponent as NSString).deletingPathExtension == name
                      }) {
                store.switchToDeck(path)
            }
        case "newDeck":
            let name = NotesStore.sanitizedDeckName(string("name") ?? "")
            if !store.createDeck(named: name.isEmpty ? "Untitled" : name) {
                sendError("Could not create a notes file in \(store.deckFolder).",
                          title: "New deck failed")
            }
        case "renameDeck":
            let name = string("name") ?? ""
            if NotesStore.sanitizedDeckName(name).isEmpty {
                sendError("Enter a name for the deck.", title: "Rename failed")
            } else if !store.renameCurrentDeck(to: name) {
                sendError("Could not rename \u{201C}\(store.currentDeckName)\u{201D}. "
                          + "Check the file is not open elsewhere and the folder is writable.",
                          title: "Rename failed")
            }
        case "duplicateDeck":
            if !store.duplicateCurrentDeck() {
                sendError("Could not duplicate \u{201C}\(store.currentDeckName)\u{201D}.",
                          title: "Duplicate failed")
            }
        case "trashDeck":
            let name = store.currentDeckName
            if store.trashCurrentDeck() {
                sendNotice("Moved \u{201C}\(name)\u{201D} to the Trash.")
            } else {
                sendError("Could not move \u{201C}\(name)\u{201D} to the Trash.",
                          title: "Delete failed")
            }
        case "revealDeck":
            store.saveNow()
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: store.path)])
        case "revealFolder":
            NSWorkspace.shared.open(URL(fileURLWithPath: store.deckFolder, isDirectory: true))
        case "openDeckExternally":
            store.saveNow()
            if !NSWorkspace.shared.open(URL(fileURLWithPath: store.path)) {
                sendError("No app is set to open .\((store.path as NSString).pathExtension) files.",
                          title: "Could not open the file")
            }
        case "setDeckFolder":
            if let path = string("path") { store.useDeckFolder(path) }
        case "openFile":
            if let path = string("path") {
                if FileManager.default.fileExists(atPath: path) {
                    store.openFile(path)
                } else {
                    sendError("That file no longer exists.", title: "Could not open the file")
                }
            }
        case "importPptx":
            if let path = string("path") { importPowerPoint(URL(fileURLWithPath: path)) }
        case "choosePptx":
            choosePowerPoint()
        case "save":
            store.saveNow()

        // Pane
        case "togglePane": pane.toggle()
        case "showPane": pane.show()
        case "hidePane": pane.hide()
        case "scroll": if let direction = int("direction") { scroll(direction) }
        case "scrollTop": pane.scrollToEdge(bottom: false)
        case "scrollBottom": pane.scrollToEdge(bottom: true)
        case "toggleAutoScroll": pane.toggleAutoScroll()
        case "setPosition":
            if let raw = int("raw"), let position = PanePosition(rawValue: raw) {
                if !pane.isVisible { pane.show() }
                pane.setPosition(position)
            }
        case "resetPosition": pane.resetFrame()
        case "adjustPane": pane.beginAdjusting()
        case "endAdjust": pane.endAdjusting()

        // Appearance
        case "setPalette":
            if let raw = int("raw"), let palette = ThemePalette(rawValue: raw) {
                palette.apply()
                pane.layoutAndRender()
            }
        case "addCustomPalette":
            guard let name = string("name")?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, let color = string("color") else {
                sendError("Enter a name for the custom palette.", title: "Palette not added")
                break
            }
            let record = ThemeCustomPalette(id: UUID().uuidString, name: name, color: color)
            ThemeCustomPaletteStore.save(ThemeCustomPaletteStore.all() + [record])
            ThemeCustomPaletteStore.apply(record)
            pane.layoutAndRender()
        case "applyCustomPalette":
            if let id = string("id"),
               let palette = ThemeCustomPaletteStore.all().first(where: { $0.id == id }) {
                ThemeCustomPaletteStore.apply(palette)
                pane.layoutAndRender()
            }
        case "deleteCustomPalette":
            if let id = string("id") {
                ThemeCustomPaletteStore.save(ThemeCustomPaletteStore.all().filter { $0.id != id })
                if UserDefaults.standard.string(forKey: PrefKey.customPaletteID) == id {
                    ThemePalette.graphite.apply()
                }
                pane.layoutAndRender()
            }
        case "setPref":
            if let key = string("key") { setPref(key, object["value"]) }
        case "resetAppearance":
            let d = UserDefaults.standard
            for key in PanePref.appearanceKeys { d.removeObject(forKey: key) }
            pane.layoutAndRender()

        // Shortcuts
        case "shortcut":
            if let raw = string("action"), let action = ShortcutAction(rawValue: raw) {
                run(action)
            }
        case "setShortcut":
            if let raw = string("action"), let action = ShortcutAction(rawValue: raw) {
                action.store(string("accelerator") ?? "")
            }
        case "resetShortcut":
            if let raw = string("action"), let action = ShortcutAction(rawValue: raw) {
                action.store(nil)
            }
        case "resetShortcuts":
            ShortcutAction.allCases.forEach { $0.store(nil) }

        default:
            break
        }
        scheduleEmit()
    }

    private func setPref(_ name: String, _ value: Any?) {
        let d = UserDefaults.standard
        if let range = PanePref.numbers[name], let number = (value as? NSNumber)?.doubleValue {
            let clamped = min(max(number, range.min), range.max)
            d.set(clamped, forKey: range.key)
            // Keep the floor at or under the size it is a floor for.
            if name == "fontSize", d.double(forKey: PrefKey.minFontSize) > clamped {
                d.set(clamped, forKey: PrefKey.minFontSize)
            }
            if name == "minFontSize", d.double(forKey: PrefKey.fontSize) < clamped {
                d.set(clamped, forKey: PrefKey.fontSize)
            }
        } else if let choice = PanePref.choices[name], let raw = (value as? NSNumber)?.intValue,
                  (0..<choice.count).contains(raw) {
            d.set(raw, forKey: choice.key)
        } else if let key = PanePref.flags[name], let flag = value as? Bool {
            d.set(flag, forKey: key)
        } else {
            return
        }
        pane.layoutAndRender()
    }

    private func run(_ action: ShortcutAction) {
        switch action {
        case .next: store.goToNext()
        case .previous: store.goToPrevious()
        case .togglePane: pane.toggle()
        case .scrollDown: scroll(1)
        case .scrollUp: scroll(-1)
        case .toggleAutoScroll: pane.toggleAutoScroll()
        }
    }

    private func scroll(_ direction: Int) {
        if !pane.isVisible { pane.show() }
        pane.scrollBy(direction)
    }

    // MARK: PowerPoint

    private func choosePowerPoint() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let type = UTType(filenameExtension: "pptx") {
            panel.allowedContentTypes = [type]
        }
        panel.center()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importPowerPoint(url)
    }

    /// Unzipping and parsing can take a moment on a big deck, so it runs off
    /// the main thread and the pane stays responsive meanwhile.
    private func importPowerPoint(_ url: URL) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let slides = try PowerPointImport.read(url)
                DispatchQueue.main.async { self?.finishPowerPointImport(slides, from: url) }
            } catch {
                DispatchQueue.main.async {
                    self?.sendError(error.localizedDescription, title: "PowerPoint import failed")
                }
            }
        }
    }

    private func finishPowerPointImport(_ slides: [PowerPointImport.Slide], from url: URL) {
        let pages = PowerPointImport.pages(from: slides)
        let name = url.deletingPathExtension().lastPathComponent
        guard store.importDeck(named: name, pages: pages) else {
            sendError("The PowerPoint file did not contain any importable slides.",
                      title: "PowerPoint import failed")
            return
        }
        let withNotes = slides.filter {
            !$0.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.count
        let s = pages.count == 1 ? "" : "s"
        sendNotice(withNotes == pages.count
            ? "Imported \(pages.count) slide\(s). Page numbers match slide numbers."
            : "Imported \(pages.count) slide\(s), \(withNotes) with speaker notes. "
                + "Empty slides were kept so page numbers still match.")
        scheduleEmit()
    }

    // MARK: Menu bar item

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(named: "MenuBarIcon")
                ?? NSImage(systemSymbolName: "hand.point.up", accessibilityDescription: "speakeasy")
            button.image?.isTemplate = true
            button.toolTip = "speakeasy"
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    /// Built when opened rather than on every change, so it is always current
    /// and costs nothing while you type.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let header = NSMenuItem(title: "\(store.currentDeckName)  \u{00B7}  page \(store.index + 1) of \(store.pages.count)",
                                action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        menu.addItem(item(pane.isVisible ? "Hide Pane" : "Show Pane",
                          #selector(togglePane), .togglePane))
        menu.addItem(item("Next Page", #selector(nextPage), .next))
        menu.addItem(item("Previous Page", #selector(previousPage), .previous))
        if pane.canScroll || pane.isAutoScrolling {
            menu.addItem(.separator())
            menu.addItem(item("Scroll Down", #selector(scrollDown), .scrollDown))
            menu.addItem(item("Scroll Up", #selector(scrollUp), .scrollUp))
            menu.addItem(item(pane.isAutoScrolling ? "Stop Auto-Scroll" : "Auto-Scroll",
                              #selector(toggleAutoScroll), .toggleAutoScroll))
        }

        menu.addItem(.separator())
        let positions = NSMenu()
        for position in PanePosition.allCases {
            let entry = NSMenuItem(title: position.title, action: #selector(choosePosition(_:)),
                                   keyEquivalent: "")
            entry.target = self
            entry.tag = position.rawValue
            entry.state = pane.position == position ? .on : .off
            positions.addItem(entry)
        }
        let positionItem = NSMenuItem(title: "Pane Position", action: nil, keyEquivalent: "")
        positionItem.submenu = positions
        menu.addItem(positionItem)
        menu.addItem(plain("Move or Resize Pane\u{2026}", #selector(adjustPane)))
        menu.addItem(plain("Reset Pane Position", #selector(resetPosition)))

        menu.addItem(.separator())
        menu.addItem(plain("Open speakeasy", #selector(openMain)))
        let quit = plain("Quit speakeasy", #selector(quit))
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    private func plain(_ title: String, _ action: Selector) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
        entry.target = self
        return entry
    }

    private func item(_ title: String, _ action: Selector, _ shortcut: ShortcutAction) -> NSMenuItem {
        let keys = AcceleratorText.display(shortcut.accelerator)
        return plain(keys.isEmpty ? title : "\(title)   \(keys)", action)
    }

    @objc private func nextPage() { store.goToNext() }
    @objc private func previousPage() { store.goToPrevious() }
    @objc private func togglePane() { pane.toggle() }
    @objc private func scrollDown() { scroll(1) }
    @objc private func scrollUp() { scroll(-1) }
    @objc private func toggleAutoScroll() { pane.toggleAutoScroll() }
    @objc private func adjustPane() { pane.beginAdjusting() }
    @objc private func resetPosition() { pane.resetFrame() }
    @objc private func choosePosition(_ sender: NSMenuItem) {
        guard let position = PanePosition(rawValue: sender.tag) else { return }
        if !pane.isVisible { pane.show() }
        pane.setPosition(position)
    }
    @objc private func openMain() { write(["type": "openMain"] as [String: String]) }
    @objc private func quit() { NSApp.terminate(nil) }
}

/// Lets `write` take any Encodable, including plain dictionaries.
private struct AnyEncodable: Encodable {
    let value: Encodable
    init(_ value: Encodable) { self.value = value }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}

let application = NSApplication.shared
private let delegate = BridgeDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
