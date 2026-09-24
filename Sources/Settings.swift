// Settings window (hotkeys and the notes file) and the first-run quick start.
//
// Appearance lives in the main window's inspector, next to a live preview, so
// this window is deliberately small: only the things you set once.

import AppKit

// MARK: - Hotkey recorder

final class HotKeyField: NSView {
    var onCapture: ((HotKey) -> Void)?

    private let label = NSTextField(labelWithString: "")
    private var recording = false
    private(set) var hotKey: HotKey?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        label.alignment = .center
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.isSelectable = false
        addSubview(label)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 150, height: 24) }

    override func layout() {
        super.layout()
        let h = label.intrinsicContentSize.height
        label.frame = NSRect(x: 4, y: (bounds.height - h) / 2,
                             width: bounds.width - 8, height: h)
    }

    func setHotKey(_ hk: HotKey?) {
        hotKey = hk
        refresh()
    }

    private func refresh() {
        if recording {
            label.stringValue = "Press keys\u{2026}"
            label.textColor = .secondaryLabelColor
            layer?.borderColor = JaraStyle.Color.green.cgColor
            layer?.backgroundColor = JaraStyle.Color.greenWash.cgColor
        } else {
            label.stringValue = hotKey?.displayString ?? "Click to set"
            label.textColor = hotKey == nil ? .secondaryLabelColor : .labelColor
            layer?.borderColor = JaraStyle.Color.borderStrong.cgColor
            layer?.backgroundColor = JaraStyle.Color.surface.cgColor
        }
        needsLayout = true
    }

    override func mouseDown(with event: NSEvent) {
        recording = true
        window?.makeFirstResponder(self)
        refresh()
    }

    override func resignFirstResponder() -> Bool {
        if recording {
            recording = false
            refresh()
        }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return false }
        handle(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording else {
            super.keyDown(with: event)
            return
        }
        handle(event)
    }

    private func handle(_ event: NSEvent) {
        let code = UInt32(event.keyCode)
        if code == 53 { // Esc cancels
            recording = false
            refresh()
            return
        }
        let mods = KeyNames.carbonMods(from: event.modifierFlags)
        guard mods != 0 || KeyNames.isStandaloneSafe(code) else {
            NSSound.beep()
            return
        }
        recording = false
        let hk = HotKey(keyCode: code, mods: mods)
        hotKey = hk
        refresh()
        onCapture?(hk)
    }
}

// MARK: - Settings window

final class SettingsController: NSWindowController {
    private let store: NotesStore
    private let pathLabel = NSTextField(labelWithString: "")
    private let quickStartCheck = NSButton()
    private var fields: [HotKeyID: HotKeyField] = [:]

    init(store: NotesStore) {
        self.store = store
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
                         styleMask: [.titled, .closable],
                         backing: .buffered,
                         defer: false)
        w.title = "SpeakEasy Settings"
        w.backgroundColor = JaraStyle.Color.canvas
        w.sharingType = .none
        super.init(window: w)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func buildUI() {
        guard let window else { return }

        // Hotkeys
        var rows: [[NSView]] = []
        for id in HotKeyID.allCases {
            let field = HotKeyField(frame: NSRect(x: 0, y: 0, width: 150, height: 24))
            field.setHotKey(HotKeyID.current(id))
            field.onCapture = { [weak self] hk in
                HotKeyID.store(id, hk)
                if !HotKeyManager.shared.register(id: id.rawValue, hotKey: hk) {
                    self?.warnConflict(hk)
                }
            }
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 150).isActive = true
            field.heightAnchor.constraint(equalToConstant: 24).isActive = true
            fields[id] = field
            rows.append([UI.label(id.label), field])
        }
        rows.append(UI.spacerRow(button("Restore Defaults", #selector(resetHotKeys))))

        // Notes folder. Individual files are picked from the deck popup in the
        // main window's toolbar, so this is only about where they live.
        pathLabel.stringValue = store.deckFolder
        pathLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        pathLabel.textColor = JaraStyle.Color.mutedInk
        pathLabel.lineBreakMode = .byTruncatingHead
        pathLabel.translatesAutoresizingMaskIntoConstraints = false
        pathLabel.widthAnchor.constraint(equalToConstant: 440).isActive = true

        let fileButtons = NSStackView(views: [
            button("Choose Folder\u{2026}", #selector(chooseFolder)),
            button("Reveal in Finder", #selector(revealInFinder)),
        ])
        fileButtons.spacing = 8

        quickStartCheck.setButtonType(.switch)
        quickStartCheck.title = "Show the quick start on launch"
        quickStartCheck.font = JaraStyle.Font.body
        quickStartCheck.target = self
        quickStartCheck.action = #selector(toggleQuickStart)
        quickStartCheck.state = UserDefaults.standard.bool(forKey: PrefKey.showQuickStart)
            ? .on : .off

        let stack = NSStackView(views: [
            UI.sectionHeader("Global Hotkeys"),
            UI.caption("These work from any app, including while you are presenting. "
                       + "Click a field and press a combination. Esc cancels.", width: 460),
            UI.form(rows),
            separator(),
            UI.sectionHeader("Notes Folder"),
            UI.caption("Markdown files in this folder show up in the deck popup in "
                       + "the main window's toolbar.", width: 460),
            pathLabel,
            fileButtons,
            separator(),
            UI.sectionHeader("General"),
            quickStartCheck,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        JaraStyle.panel(root)
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: 520),
        ])
        window.contentView = root
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        JaraStyle.button(button, role: .secondary)
        button.controlSize = .small
        return button
    }

    private func separator() -> NSView {
        let b = NSBox()
        b.boxType = .separator
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: 460).isActive = true
        return b
    }

    // MARK: Actions

    @objc private func resetHotKeys() {
        for id in HotKeyID.allCases {
            let hk = id.defaultHotKey
            HotKeyID.store(id, hk)
            HotKeyManager.shared.register(id: id.rawValue, hotKey: hk)
            fields[id]?.setHotKey(hk)
        }
    }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "Choose the folder that holds your notes files."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.saveNow()
        store.deckFolder = url.path
        pathLabel.stringValue = url.path
        let inFolder = store.availableDecks().filter {
            ($0 as NSString).deletingLastPathComponent == url.path
        }
        if let first = inFolder.first {
            store.switchToDeck(first)
        } else {
            store.createDeck(named: "Notes")
        }
    }

    @objc private func revealInFinder() {
        store.ensureFileExists()
        NSWorkspace.shared.selectFile(store.path, inFileViewerRootedAtPath: "")
    }

    @objc private func toggleQuickStart() {
        UserDefaults.standard.set(quickStartCheck.state == .on, forKey: PrefKey.showQuickStart)
    }

    private func warnConflict(_ hk: HotKey) {
        let a = NSAlert()
        a.messageText = "\(hk.displayString) is already taken"
        a.informativeText = "Another app or a system shortcut has claimed that "
            + "combination. Pick a different one."
        a.alertStyle = .warning
        a.runModal()
    }

    func present() {
        pathLabel.stringValue = store.deckFolder
        quickStartCheck.state = UserDefaults.standard.bool(forKey: PrefKey.showQuickStart)
            ? .on : .off
        for id in HotKeyID.allCases {
            fields[id]?.setHotKey(HotKeyID.current(id))
        }
        NSApp.activate(ignoringOtherApps: true)
        if let w = window {
            if w.frame.origin == .zero { w.center() }
            w.makeKeyAndOrderFront(nil)
        }
    }
}

// MARK: - Quick start

/// Replaces the old "welcome deck". It explains the app without taking over
/// the pane or writing anything into your notes.
enum QuickStart {
    static func show(over window: NSWindow?, force: Bool = false) {
        if !force, !UserDefaults.standard.bool(forKey: PrefKey.showQuickStart) { return }

        let alert = NSAlert()
        alert.messageText = "Your notes, invisible to the people watching"
        alert.informativeText = """
        The pane at the bottom of your screen is excluded from screen capture, \
        so Zoom, Teams, Meet and screenshots do not see it. You can click \
        straight through it.

        \(HotKeyID.current(.next).displayString)  next page
        \(HotKeyID.current(.prev).displayString)  previous page
        \(HotKeyID.current(.toggle).displayString)  hide or show the pane
        \(HotKeyID.current(.scrollDown).displayString) / \
        \(HotKeyID.current(.scrollUp).displayString)  scroll inside a long page

        While SpeakEasy is the front app you can drag the pane to move it and \
        drag its top-right corner to resize. Switch to any other app and it \
        goes back to being click-through.

        Worth doing once: start a screen share and check the shared view on \
        another device. You should see your screen with no pane on it.
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Start Writing")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Show this on launch"
        alert.suppressionButton?.state =
            UserDefaults.standard.bool(forKey: PrefKey.showQuickStart) ? .on : .off

        let apply = {
            // The suppression button here means "keep showing", not "suppress".
            let keep = alert.suppressionButton?.state == .on
            UserDefaults.standard.set(keep, forKey: PrefKey.showQuickStart)
        }

        if let window {
            alert.beginSheetModal(for: window) { _ in apply() }
        } else {
            alert.runModal()
            apply()
        }
    }
}
