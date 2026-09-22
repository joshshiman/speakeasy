// SpeakEasy - speaker notes that screen-sharing tools cannot see.
//
// Model.swift     preferences, hotkeys, theme, the notes document
// Pane.swift      the click-through pane over your slides
// Editor.swift    the main window: pages, editor, appearance inspector
// Settings.swift  hotkeys, notes file, quick start
//
// Build: ./build.sh

import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = NotesStore()
    private var pane: PaneController!
    private var main: MainWindowController!
    private var settings: SettingsController!
    private var statusItem: NSStatusItem!

    // MARK: Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        registerDefaults()
        // Earlier versions kept one file loose in Documents; give it a folder.
        store.migrateLegacyFileIfNeeded()

        pane = PaneController(store: store)
        main = MainWindowController(store: store, pane: pane)
        settings = SettingsController(store: store)

        store.onChange = { [weak self] in
            self?.pane.layoutAndRender()
            self?.main.refresh()
            self?.rebuildStatusMenu()
        }
        pane.onVisibilityChange = { [weak self] in
            self?.main.refresh()
            self?.rebuildStatusMenu()
        }
        pane.onFrameChange = { [weak self] in
            self?.main.reloadLayoutControls()
        }
        pane.onAutoScrollChange = { [weak self] in
            self?.rebuildStatusMenu()
        }

        buildMainMenu()
        buildStatusItem()
        registerHotKeys()

        store.start()
        pane.applyFrame()

        if UserDefaults.standard.bool(forKey: PrefKey.paneVisible) {
            pane.show()
        } else {
            pane.layoutAndRender()
        }

        main.present()
        QuickStart.show(over: main.window)
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.saveNow()
    }

    /// Clicking the Dock icon reopens the main window.
    func applicationShouldHandleReopen(_ sender: NSApplication,
                                      hasVisibleWindows: Bool) -> Bool {
        main.present()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private func registerDefaults() {
        var defaults: [String: Any] = [
            PrefKey.notesPath: NotesStore.defaultPath,
            PrefKey.deckFolder: NotesStore.defaultFolder,
            PrefKey.paneVisible: true,
            PrefKey.showQuickStart: true,
            PrefKey.inspectorCollapsed: false,
            PrefKey.hasCustomFrame: false,
            PrefKey.scrollLines: 3.0,
            PrefKey.autoScrollSpeed: 22.0,
            // Under the camera on a Mac that has a notch, bottom otherwise.
            PrefKey.panePosition: (PaneController.hasNotch
                                   ? PanePosition.underCamera
                                   : PanePosition.bottom).rawValue,
        ]
        defaults.merge(Theme.factoryDefaults) { a, _ in a }
        UserDefaults.standard.register(defaults: defaults)
    }

    // MARK: Hotkeys

    private func registerHotKeys() {
        let mgr = HotKeyManager.shared
        mgr.install()
        mgr.handlers[HotKeyID.next.rawValue] = { [weak self] in self?.nextPage() }
        mgr.handlers[HotKeyID.prev.rawValue] = { [weak self] in self?.previousPage() }
        mgr.handlers[HotKeyID.toggle.rawValue] = { [weak self] in self?.togglePane() }
        mgr.handlers[HotKeyID.scrollDown.rawValue] = { [weak self] in self?.scrollDown() }
        mgr.handlers[HotKeyID.scrollUp.rawValue] = { [weak self] in self?.scrollUp() }
        mgr.handlers[HotKeyID.autoScroll.rawValue] = { [weak self] in self?.toggleAutoScroll() }

        var failed: [HotKeyID] = []
        for id in HotKeyID.allCases {
            if !mgr.register(id: id.rawValue, hotKey: HotKeyID.current(id)) {
                failed.append(id)
            }
        }
        if !failed.isEmpty { warnAboutTakenHotKeys(failed) }
    }

    /// Something else on the system already owns these. Ctrl-Opt-Space in
    /// particular is macOS's default "select next input source", so say so
    /// rather than leaving a hotkey that silently does nothing.
    private func warnAboutTakenHotKeys(_ ids: [HotKeyID]) {
        let list = ids.map { "\(HotKeyID.current($0).displayString)  \($0.label)" }
            .joined(separator: "\n")
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = ids.count == 1
                ? "One hotkey could not be registered"
                : "\(ids.count) hotkeys could not be registered"
            alert.informativeText = """
            \(list)

            Another app or a macOS shortcut already owns these. Ctrl-Opt-Space \
            is macOS's default for "Select next source in Input menu" \
            (System Settings, Keyboard, Keyboard Shortcuts, Input Sources).

            Free it there, or pick a different combination in Settings.
            """
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Open Settings")
            alert.addButton(withTitle: "Later")
            if alert.runModal() == .alertFirstButtonReturn {
                self.openSettings()
            }
        }
    }

    // MARK: Main menu
    //
    // A .regular app needs a main menu, or the editor has no Cmd-C/V/Z and
    // there is no Cmd-Q. Built by hand since there is no nib.

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu(title: "SpeakEasy")
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "About SpeakEasy",
                        action: Selector(("orderFrontStandardAboutPanel:")),
                        keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(item("Settings\u{2026}", #selector(openSettings), key: ","))
        appMenu.addItem(item("Quick Start\u{2026}", #selector(openQuickStart)))
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide SpeakEasy",
                        action: Selector(("hide:")), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit SpeakEasy",
                        action: Selector(("terminate:")), keyEquivalent: "q")

        // String selectors so these retarget to whatever has focus.
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editItem.submenu = editMenu
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: Selector(("cut:")), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: Selector(("copy:")), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: Selector(("paste:")), keyEquivalent: "v")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Select All",
                         action: Selector(("selectAll:")), keyEquivalent: "a")

        let pagesItem = NSMenuItem()
        mainMenu.addItem(pagesItem)
        let pagesMenu = NSMenu(title: "Pages")
        pagesItem.submenu = pagesMenu
        pagesMenu.addItem(item("New Page", #selector(newPage), key: "n"))
        pagesMenu.addItem(item("Delete Page", #selector(deletePage),
                               key: keyChar(NSBackspaceCharacter)))
        pagesMenu.addItem(.separator())
        pagesMenu.addItem(item("Next Page", #selector(nextPage), key: "]"))
        pagesMenu.addItem(item("Previous Page", #selector(previousPage), key: "["))
        pagesMenu.addItem(.separator())
        pagesMenu.addItem(item("Import from PowerPoint\u{2026}",
                               #selector(importPowerPoint)))
        pagesMenu.addItem(.separator())
        pagesMenu.addItem(item("Save Now", #selector(saveNow), key: "s"))
        pagesMenu.addItem(item("Open Notes File in External Editor",
                               #selector(openExternally)))

        let paneItem = NSMenuItem()
        mainMenu.addItem(paneItem)
        let paneMenu = NSMenu(title: "Pane")
        paneItem.submenu = paneMenu
        paneMenu.addItem(item("Show / Hide Pane", #selector(togglePane), key: "\\"))
        let down = item("Scroll Down In Page", #selector(scrollDown),
                        key: keyChar(NSDownArrowFunctionKey))
        down.keyEquivalentModifierMask = [.command]
        paneMenu.addItem(down)
        let up = item("Scroll Up In Page", #selector(scrollUp),
                      key: keyChar(NSUpArrowFunctionKey))
        up.keyEquivalentModifierMask = [.command]
        paneMenu.addItem(up)
        paneMenu.addItem(item("Auto-Scroll", #selector(toggleAutoScroll), key: " "))
        paneMenu.addItem(.separator())
        paneMenu.addItem(item("Move Under Camera", #selector(paneUnderCamera)))
        paneMenu.addItem(item("Move To Bottom", #selector(paneBottom)))
        paneMenu.addItem(item("Reset Pane Position", #selector(resetPane)))

        let windowItem = NSMenuItem()
        mainMenu.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowItem.submenu = windowMenu
        windowMenu.addItem(withTitle: "Minimize",
                           action: Selector(("performMiniaturize:")), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close",
                           action: Selector(("performClose:")), keyEquivalent: "w")

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: action, keyEquivalent: key)
        mi.target = self
        return mi
    }

    /// UnicodeScalar has no Int initialiser; the AppKit key constants are Int.
    private func keyChar(_ character: Int) -> String {
        guard let scalar = UnicodeScalar(UInt32(character)) else { return "" }
        return String(Character(scalar))
    }

    // MARK: Status item

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            // Bundled artwork if present, otherwise an SF Symbol. Delete the
            // MenuBarIcon PNGs from Resources to force the crisper symbol.
            let image = NSImage(named: "MenuBarIcon")
                ?? NSImage(systemSymbolName: "hand.point.up",
                           accessibilityDescription: "SpeakEasy")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "SpeakEasy"
        }
        rebuildStatusMenu()
    }

    private func rebuildStatusMenu() {
        let menu = NSMenu()
        let pages = store.pages

        let status = NSMenuItem(title: "Page \(store.index + 1) of \(pages.count)",
                                action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        menu.addItem(hinted(pane.isVisible ? "Hide Pane" : "Show Pane",
                            #selector(togglePane), HotKeyID.current(.toggle)))
        menu.addItem(hinted("Next Page", #selector(nextPage), HotKeyID.current(.next)))
        menu.addItem(hinted("Previous Page", #selector(previousPage),
                            HotKeyID.current(.prev)))
        if pane.canScroll {
            menu.addItem(hinted("Scroll Down", #selector(scrollDown),
                                HotKeyID.current(.scrollDown)))
            menu.addItem(hinted("Scroll Up", #selector(scrollUp),
                                HotKeyID.current(.scrollUp)))
            menu.addItem(hinted(pane.isAutoScrolling ? "Stop Auto-Scroll" : "Auto-Scroll",
                                #selector(toggleAutoScroll),
                                HotKeyID.current(.autoScroll)))
        }

        if pages.count > 1 {
            let jump = NSMenu()
            for (i, page) in pages.enumerated() {
                let mi = NSMenuItem(title: "\(i + 1).  \(page.displayTitle)",
                                    action: #selector(jumpToPage(_:)), keyEquivalent: "")
                mi.target = self
                mi.tag = i
                mi.state = (i == store.index) ? .on : .off
                jump.addItem(mi)
            }
            let jumpItem = NSMenuItem(title: "Go to Page", action: nil, keyEquivalent: "")
            jumpItem.submenu = jump
            menu.addItem(jumpItem)
        }

        menu.addItem(.separator())
        menu.addItem(item("Edit Notes\u{2026}", #selector(openMainWindow)))
        menu.addItem(item("Settings\u{2026}", #selector(openSettings)))
        menu.addItem(.separator())
        menu.addItem(item("Quit SpeakEasy", #selector(quit)))

        statusItem.menu = menu
    }

    private func hinted(_ title: String, _ action: Selector, _ hk: HotKey) -> NSMenuItem {
        item("\(title)   \(hk.displayString)", action)
    }

    // MARK: Actions

    @objc private func nextPage() { store.goToNext() }
    @objc private func previousPage() { store.goToPrevious() }

    @objc private func jumpToPage(_ sender: NSMenuItem) {
        store.select(sender.tag)
    }

    @objc private func togglePane() { pane.toggle() }

    @objc private func scrollDown() {
        if !pane.isVisible { pane.show() }
        pane.scrollBy(1)
        rebuildStatusMenu()
    }

    @objc private func scrollUp() {
        if !pane.isVisible { pane.show() }
        pane.scrollBy(-1)
        rebuildStatusMenu()
    }

    @objc private func toggleAutoScroll() {
        pane.toggleAutoScroll()
        rebuildStatusMenu()
    }

    @objc private func resetPane() {
        pane.resetFrame()
        main.reloadLayoutControls()
    }

    @objc private func paneUnderCamera() {
        if !pane.isVisible { pane.show() }
        pane.setPosition(.underCamera)
        main.reloadLayoutControls()
    }

    @objc private func paneBottom() {
        if !pane.isVisible { pane.show() }
        pane.setPosition(.bottom)
        main.reloadLayoutControls()
    }

    @objc private func newPage() {
        store.addPage(after: store.index)
        main.present()
    }

    @objc private func deletePage() {
        guard store.pages.count > 1 else { return }
        store.deletePage(at: store.index)
    }

    @objc private func saveNow() { store.saveNow() }

    @objc private func importPowerPoint() {
        main.present()
        main.importPowerPoint()
    }

    @objc private func openExternally() {
        store.saveNow()
        store.ensureFileExists()
        NSWorkspace.shared.open(URL(fileURLWithPath: store.path))
    }

    @objc private func openMainWindow() { main.present() }
    @objc private func openSettings() { settings.present() }

    @objc private func openQuickStart() {
        main.present()
        QuickStart.show(over: main.window, force: true)
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

// MARK: - Entry point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// .regular gives a Dock icon and a main menu. The pane itself never takes
// focus, so this does not change how it behaves during a demo.
app.setActivationPolicy(.regular)
app.run()
