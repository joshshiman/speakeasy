import AppKit
import Carbon.HIToolbox
import Foundation
import SpeakEasyProtocol

// The process entry point.
//
// `speakeasy-native` is the whole native half of SpeakEasy: it owns the notes
// document on disk and the floating pane, and it answers the Tauri shell one
// JSON object at a time on stdin (PROTOCOL.md). It never renders the editor —
// that is the web view's job — and the web view never touches AppKit.
//
// One thread per direction:
//
//  * stdin is read on a plain thread, because a blocking read there costs
//    nothing and a run loop source would have to be re-armed forever;
//  * everything that decides anything runs on the main thread, because
//    AppKit does;
//  * stdout is written only from the main thread, so two responses can never
//    interleave inside one line.

// MARK: - Output

/// One JSON object per line, flushed. Nothing here retries: if the shell has
/// closed the pipe there is no one left to answer.
final class Output {
    private let handle = FileHandle.standardOutput
    private let encoder = JSONEncoder()

    init() {
        encoder.outputFormatting = []
    }

    func send<T: Encodable>(_ value: T) {
        guard let data = try? encoder.encode(value) else {
            FileHandle.standardError.write(Data("speakeasy-native: could not encode output\n".utf8))
            return
        }
        var line = data
        line.append(0x0A)
        do {
            try handle.write(contentsOf: line)
        } catch {
            // The shell is gone; nothing useful is left to do but leave.
            exit(0)
        }
    }
}

// MARK: - Hotkeys

/// Carbon hotkeys, deliberately: `RegisterEventHotKey` needs no Accessibility
/// permission, unlike an `NSEvent` global monitor, so the pane's own shortcuts
/// work on a fresh machine with nothing granted.
final class HotKeys {
    static let shared = HotKeys()

    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var installed = false

    private init() {}

    func install() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(GetApplicationEventTarget(), speakEasyHotKeyHandler,
                            1, &spec, nil, nil)
    }

    func register(id: UInt32, keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) {
        handlers[id] = handler
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x53504B59), id: id) // 'SPKY'
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            FileHandle.standardError.write(Data("speakeasy-native: hotkey \(id) unavailable\n".utf8))
            return
        }
        refs[id] = ref
    }

    fileprivate func fire(_ id: UInt32) {
        handlers[id]?()
    }
}

/// Top-level C callback: it must capture nothing, so it reaches the singleton.
private func speakEasyHotKeyHandler(_ callRef: EventHandlerCallRef?,
                                    _ event: EventRef?,
                                    _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    var identifier = EventHotKeyID()
    let status = GetEventParameter(event,
                                   EventParamName(kEventParamDirectObject),
                                   EventParamType(typeEventHotKeyID),
                                   nil,
                                   MemoryLayout<EventHotKeyID>.size,
                                   nil,
                                   &identifier)
    if status == noErr {
        HotKeys.shared.fire(identifier.id)
    }
    return noErr
}

// MARK: - Reading stdin

/// Whole lines only. A line that is not a `BridgeRequest` is reported on stderr
/// and dropped: the protocol has no way to answer a message whose id could not
/// be read, and inventing one would break the correlation rule.
func startReadingRequests(_ receive: @escaping (BridgeRequest) -> Void) {
    let thread = Thread {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let data = trimmed.data(using: .utf8) else { continue }
            guard let request = try? JSONDecoder().decode(BridgeRequest.self, from: data) else {
                let preview = trimmed.prefix(120)
                FileHandle.standardError.write(
                    Data("speakeasy-native: unreadable request: \(preview)\n".utf8)
                )
                continue
            }
            DispatchQueue.main.async { receive(request) }
        }
        // stdin closed: the shell is shutting down or died.
        DispatchQueue.main.async {
            FileHandle.standardError.write(Data("speakeasy-native: stdin closed\n".utf8))
            exit(0)
        }
    }
    thread.name = "speakeasy.stdin"
    thread.start()
}

// MARK: - Main

let application = NSApplication.shared
application.setActivationPolicy(.accessory)

let documents = FileManager.default
    .urls(for: .documentDirectory, in: .userDomainMask).first
    .map { $0.appendingPathComponent("SpeakEasy Notes", isDirectory: true) }
    ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("SpeakEasy Notes")

let output = Output()
let helper = Helper(stateDirectory: documents)
helper.emit = { event in output.send(event) }

startReadingRequests { request in
    let response = helper.handle(request)
    output.send(response)
    if request.command == .quit {
        exit(0)
    }
}

HotKeys.shared.install()
HotKeys.shared.register(id: 1, keyCode: UInt32(kVK_ANSI_P),
                        modifiers: UInt32(cmdKey | shiftKey)) {
    let visible = helper.snapshot.pane.visible
    _ = helper.handle(BridgeRequest(id: 0, command: .showPane,
                                    args: .object(["visible": .bool(!visible)])))
}
HotKeys.shared.register(id: 2, keyCode: UInt32(kVK_RightArrow),
                        modifiers: UInt32(cmdKey | shiftKey)) {
    _ = helper.handle(BridgeRequest(id: 0, command: .advance,
                                    args: .object(["delta": .number(1)])))
}
HotKeys.shared.register(id: 3, keyCode: UInt32(kVK_LeftArrow),
                        modifiers: UInt32(cmdKey | shiftKey)) {
    _ = helper.handle(BridgeRequest(id: 0, command: .advance,
                                    args: .object(["delta": .number(-1)])))
}

application.run()
