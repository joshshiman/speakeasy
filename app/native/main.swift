import AppKit
import Foundation
import UniformTypeIdentifiers

private struct BridgePage: Codable {
    let title: String
    let body: String
}

private struct BridgeState: Codable {
    let deck: String
    let path: String
    let deckFolder: String
    let pages: [BridgePage]
    let index: Int
    let paneVisible: Bool
    let panePosition: String
    let canScroll: Bool
    let autoScrolling: Bool
    let availableDecks: [String]
    let panePalette: String
    let lastError: String?
}

private final class BridgeDelegate: NSObject, NSApplicationDelegate {
    private let store = NotesStore()
    private var pane: PaneController!
    private var statusItem: NSStatusItem!
    private let encoder = JSONEncoder()
    private var lastError: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        registerDefaults()
        store.migrateLegacyFileIfNeeded()
        pane = PaneController(store: store)
        store.onChange = { [weak self] in
            guard let self else { return }
            self.pane.layoutAndRender()
            self.rebuildStatusMenu()
            self.emitState()
        }
        pane.onVisibilityChange = { [weak self] in
            self?.rebuildStatusMenu()
            self?.emitState()
        }
        pane.onAutoScrollChange = { [weak self] in
            self?.rebuildStatusMenu()
            self?.emitState()
        }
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

    private func scroll(_ direction: Int) {
        if !pane.isVisible { pane.show() }
        pane.scrollBy(direction)
    }

    private func choosePowerPoint() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let type = UTType(filenameExtension: "pptx") {
            panel.allowedContentTypes = [type]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let slides = try PowerPointImport.read(url)
            let pages = PowerPointImport.pages(from: slides)
            let name = url.deletingPathExtension().lastPathComponent
            guard store.importDeck(named: name, pages: pages) else {
                throw PowerPointImport.Failure.noSlides
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(named: "MenuBarIcon")
                ?? NSImage(systemSymbolName: "hand.point.up", accessibilityDescription: "speakeasy")
            button.image?.isTemplate = true
            button.toolTip = "speakeasy"
        }
        rebuildStatusMenu()
    }

    private func rebuildStatusMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()
        let header = NSMenuItem(title: "speakeasy", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        menu.addItem(hinted(pane.isVisible ? "Hide pane" : "Show pane", #selector(togglePane), HotKeyID.current(.toggle)))
        menu.addItem(hinted("Next page", #selector(nextPage), HotKeyID.current(.next)))
        menu.addItem(hinted("Previous page", #selector(previousPage), HotKeyID.current(.prev)))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Open speakeasy", action: #selector(openMain), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Quit speakeasy", action: #selector(quit), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    private func hinted(_ title: String, _ action: Selector, _ hotKey: HotKey) -> NSMenuItem {
        let item = NSMenuItem(title: "\(title)   \(hotKey.displayString)", action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func listen() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while let line = readLine() {
                DispatchQueue.main.async { self?.handle(line) }
            }
        }
    }

    private func handle(_ line: String) {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let command = object["command"] as? String else { return }
        lastError = nil
        switch command {
        case "state": break
        case "select": if let index = object["index"] as? Int { store.select(index) }
        case "switchDeck":
            if let name = object["name"] as? String,
               let path = store.availableDecks().first(where: {
                   (($0 as NSString).lastPathComponent as NSString).deletingPathExtension == name
               }) {
                store.switchToDeck(path)
            }
        case "next": store.goToNext()
        case "previous": store.goToPrevious()
        case "addPage": store.addPage(after: store.index)
        case "deletePage": if store.pages.count > 1 { store.deletePage(at: store.index) }
        case "setTitle": if let title = object["title"] as? String { store.setTitle(title, at: store.index) }
        case "setBody": if let body = object["body"] as? String { store.setBody(body, at: store.index) }
        case "togglePane": pane.toggle()
        case "showPane": pane.show()
        case "hidePane": pane.hide()
        case "scroll": if let direction = object["direction"] as? Int { scroll(direction) }
        case "toggleAutoScroll": pane.toggleAutoScroll()
        case "setPosition": if let raw = object["raw"] as? Int, let position = PanePosition(rawValue: raw) { pane.setPosition(position) }
        case "setPalette":
            if let raw = object["raw"] as? Int, let palette = ThemePalette(rawValue: raw) {
                palette.apply()
                pane.layoutAndRender()
            }
        case "newDeck": if let name = object["name"] as? String { store.createDeck(named: name) }
        case "choosePptx": choosePowerPoint()
        case "importPptx":
            guard let path = object["path"] as? String else {
                lastError = "No PowerPoint file was selected."
                break
            }
            do {
                let slides = try PowerPointImport.read(URL(fileURLWithPath: path))
                let pages = slides.map {
                    NotesStore.Page(title: $0.title.isEmpty ? "Slide \($0.number)" : $0.title,
                                    body: $0.notes)
                }
                let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                if !store.importDeck(named: name, pages: pages) {
                    lastError = "The PowerPoint file did not contain any importable slides."
                }
            } catch {
                lastError = error.localizedDescription
            }
        case "renameDeck": if let name = object["name"] as? String { store.renameCurrentDeck(to: name) }
        case "duplicateDeck": store.duplicateCurrentDeck()
        case "save": store.saveNow()
        default: break
        }
        emitState()
    }

    private func emitState() {
        let state = BridgeState(
            deck: store.currentDeckName,
            path: store.path,
            deckFolder: store.deckFolder,
            pages: store.pages.map { BridgePage(title: $0.title, body: $0.body) },
            index: store.index,
            paneVisible: pane.isVisible,
            panePosition: pane.position.title,
            canScroll: pane.canScroll,
            autoScrolling: pane.isAutoScrolling,
            availableDecks: store.availableDecks().map {
                (($0 as NSString).lastPathComponent as NSString).deletingPathExtension
            },
            panePalette: Theme.load().palette.id,
            lastError: lastError
        )
        guard let data = try? encoder.encode(state), let text = String(data: data, encoding: .utf8) else { return }
        print(text)
        fflush(stdout)
    }

    @objc private func nextPage() { store.goToNext() }
    @objc private func previousPage() { store.goToPrevious() }
    @objc private func togglePane() { pane.toggle() }
    @objc private func scrollDown() { scroll(1) }
    @objc private func scrollUp() { scroll(-1) }
    @objc private func toggleAutoScroll() { pane.toggleAutoScroll() }
    @objc private func openMain() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/speakeasy.app"))
    }
    @objc private func quit() { NSApp.terminate(nil) }
}

let application = NSApplication.shared
private let delegate = BridgeDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
