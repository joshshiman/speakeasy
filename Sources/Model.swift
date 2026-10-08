// Preferences, hotkeys, theme, and the notes document.
//
// The notes document is a list of pages. On disk it is plain markdown with
// pages separated by a line of three dashes and an optional "# " heading, but
// that is a storage format: the UI only ever deals in pages with a title and
// a body.

import AppKit
import Carbon.HIToolbox

// MARK: - Preferences keys

enum PrefKey {
    static let notesPath = "notesPath"
    static let deckFolder = "deckFolder"
    static let didMigrateDecks = "didMigrateDecks"
    static let paneVisible = "paneVisible"
    static let showQuickStart = "showQuickStart"
    static let inspectorCollapsed = "inspectorCollapsed"
    static let didPlaceMainWindow = "didPlaceMainWindow"

    // Pane frame
    static let panePosition = "panePosition"
    static let hasCustomFrame = "hasCustomFrame"
    static let frameX = "frameX"
    static let frameY = "frameY"
    static let frameW = "frameW"
    static let frameH = "frameH"

    // Appearance
    static let background = "paneBackground"
    static let opacity = "opacity"
    static let tintColor = "tintColor"
    static let textColor = "textColor"
    static let headingColor = "headingColor"
    static let fontSize = "fontSize"
    static let minFontSize = "minFontSize"
    static let autoFit = "autoFit"
    static let fontDesign = "fontDesign"
    static let fontWeight = "fontWeight"
    static let cornerRadius = "cornerRadius"
    static let padding = "padding"
    static let lineSpacing = "lineSpacing"
    static let paraSpacing = "paraSpacing"
    static let useShadow = "useShadow"
    static let hairline = "hairline"
    static let palette = "panePalette"
    static let customPalettes = "paneCustomPalettes"
    static let customPaletteID = "paneCustomPaletteID"
    /// Fill opacity override (0...1). Absent or negative means "use the
    /// palette's own alpha".
    static let tintAlpha = "tintAlpha"
    static let scrollLines = "scrollLines"
    static let autoScrollSpeed = "autoScrollSpeed"

    static func hotKeyCode(_ id: UInt32) -> String { "hk_\(id)_code" }
    static func hotKeyMods(_ id: UInt32) -> String { "hk_\(id)_mods" }
}

// MARK: - Hotkeys

enum HotKeyID: UInt32, CaseIterable {
    case next = 1
    case prev = 2
    case toggle = 3
    case scrollDown = 4
    case scrollUp = 5
    case autoScroll = 6

    var label: String {
        switch self {
        case .next:       return "Next page"
        case .prev:       return "Previous page"
        case .toggle:     return "Show or hide the pane"
        case .scrollDown: return "Scroll down in page"
        case .scrollUp:   return "Scroll up in page"
        case .autoScroll: return "Start or stop auto-scroll"
        }
    }

    var defaultHotKey: HotKey {
        let ctrlOpt = UInt32(controlKey | optionKey)
        switch self {
        case .next:       return HotKey(keyCode: 124, mods: ctrlOpt) // Right
        case .prev:       return HotKey(keyCode: 123, mods: ctrlOpt) // Left
        case .toggle:     return HotKey(keyCode: 4,   mods: ctrlOpt) // H
        case .scrollDown: return HotKey(keyCode: 125, mods: ctrlOpt) // Down
        case .scrollUp:   return HotKey(keyCode: 126, mods: ctrlOpt) // Up
        // Note: macOS may already use Ctrl-Opt-Space for "Select next source in
        // Input menu". If registration fails, that is why.
        case .autoScroll: return HotKey(keyCode: 49,  mods: ctrlOpt) // Space
        }
    }

    static func current(_ id: HotKeyID) -> HotKey {
        let d = UserDefaults.standard
        guard d.object(forKey: PrefKey.hotKeyCode(id.rawValue)) != nil else {
            return id.defaultHotKey
        }
        return HotKey(keyCode: UInt32(d.integer(forKey: PrefKey.hotKeyCode(id.rawValue))),
                      mods: UInt32(d.integer(forKey: PrefKey.hotKeyMods(id.rawValue))))
    }

    static func store(_ id: HotKeyID, _ hk: HotKey) {
        let d = UserDefaults.standard
        d.set(Int(hk.keyCode), forKey: PrefKey.hotKeyCode(id.rawValue))
        d.set(Int(hk.mods), forKey: PrefKey.hotKeyMods(id.rawValue))
    }
}

struct HotKey: Equatable {
    var keyCode: UInt32
    var mods: UInt32

    var displayString: String {
        var s = ""
        if mods & UInt32(controlKey) != 0 { s += "\u{2303}" }
        if mods & UInt32(optionKey)  != 0 { s += "\u{2325}" }
        if mods & UInt32(shiftKey)   != 0 { s += "\u{21E7}" }
        if mods & UInt32(cmdKey)     != 0 { s += "\u{2318}" }
        return s + KeyNames.name(for: keyCode)
    }
}

enum KeyNames {
    private static let table: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C",
        9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[",
        34: "I", 35: "P", 36: "Return", 37: "L", 38: "J", 39: "'", 40: "K",
        41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".",
        48: "Tab", 49: "Space", 50: "`", 51: "Delete", 53: "Esc",
        64: "F17", 79: "F18", 80: "F19", 90: "F20",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9",
        103: "F11", 105: "F13", 106: "F16", 107: "F14", 109: "F10", 111: "F12",
        113: "F15", 114: "Help", 115: "Home", 116: "Page Up", 117: "Fwd Del",
        118: "F4", 119: "End", 120: "F2", 121: "Page Down", 122: "F1",
        123: "\u{2190}", 124: "\u{2192}", 125: "\u{2193}", 126: "\u{2191}",
    ]

    static func name(for code: UInt32) -> String { table[code] ?? "Key \(code)" }

    /// Function keys are safe to use with no modifier.
    static func isStandaloneSafe(_ code: UInt32) -> Bool {
        let fKeys: Set<UInt32> = [96, 97, 98, 99, 100, 101, 103, 105, 106, 107,
                                  109, 111, 113, 118, 120, 122, 64, 79, 80, 90]
        return fKeys.contains(code)
    }

    static func carbonMods(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.option)  { m |= UInt32(optionKey) }
        if flags.contains(.shift)   { m |= UInt32(shiftKey) }
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        return m
    }
}

/// Top-level C-compatible callback. Must capture nothing.
private func speakEasyHotKeyHandler(_ callRef: EventHandlerCallRef?,
                                    _ event: EventRef?,
                                    _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    var hkID = EventHotKeyID()
    let status = GetEventParameter(event,
                                   EventParamName(kEventParamDirectObject),
                                   EventParamType(typeEventHotKeyID),
                                   nil,
                                   MemoryLayout<EventHotKeyID>.size,
                                   nil,
                                   &hkID)
    if status == noErr {
        HotKeyManager.shared.handlers[hkID.id]?()
    }
    return noErr
}

/// Carbon hotkeys, used specifically because RegisterEventHotKey needs no
/// Accessibility permission, unlike an NSEvent global monitor.
final class HotKeyManager {
    static let shared = HotKeyManager()

    var handlers: [UInt32: () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var installed = false

    private init() {}

    func install() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(),
                            speakEasyHotKeyHandler,
                            1, &spec, nil, nil)
    }

    @discardableResult
    func register(id: UInt32, hotKey: HotKey) -> Bool {
        if let old = refs[id] {
            UnregisterEventHotKey(old)
            refs[id] = nil
        }
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x53504B59), id: id) // 'SPKY'
        let status = RegisterEventHotKey(hotKey.keyCode, hotKey.mods, hkID,
                                        GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            refs[id] = ref
            return true
        }
        return false
    }
}

// MARK: - Fonts and background modes

enum FontDesign: Int, CaseIterable {
    case system = 0
    case rounded = 1
    case monospaced = 2
    case serif = 3

    var title: String {
        switch self {
        case .system:     return "System"
        case .rounded:    return "Rounded"
        case .monospaced: return "Monospaced"
        case .serif:      return "Serif"
        }
    }

    private var design: NSFontDescriptor.SystemDesign? {
        switch self {
        case .system:     return nil
        case .rounded:    return .rounded
        case .monospaced: return .monospaced
        case .serif:      return .serif
        }
    }

    func font(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard let d = design,
              let desc = base.fontDescriptor.withDesign(d),
              let f = NSFont(descriptor: desc, size: size) else { return base }
        return f
    }
}

enum FontWeightOption: Int, CaseIterable {
    case regular = 0
    case medium = 1
    case semibold = 2
    case bold = 3

    var title: String {
        switch self {
        case .regular:  return "Regular"
        case .medium:   return "Medium"
        case .semibold: return "Semibold"
        case .bold:     return "Bold"
        }
    }

    var value: NSFont.Weight {
        switch self {
        case .regular:  return .regular
        case .medium:   return .medium
        case .semibold: return .semibold
        case .bold:     return .bold
        }
    }
}

enum PanePosition: Int, CaseIterable {
    /// Directly under the camera, so you read notes while looking at the lens.
    case underCamera = 0
    case bottom = 1
    /// Wherever you dragged it. Set automatically when you move the pane.
    case custom = 2

    var title: String {
        switch self {
        case .underCamera: return "Under camera"
        case .bottom:      return "Bottom"
        case .custom:      return "Custom"
        }
    }
}

enum PaneBackground: Int, CaseIterable {
    /// A plain translucent fill, like a standard Mac panel. No blur, so what
    /// is behind the pane stays sharp and readable. This is the default.
    case tint = 0
    case blur = 1
    case glass = 2

    var title: String {
        switch self {
        case .tint:  return "See-through"
        case .blur:  return "Blur"
        case .glass: return "Liquid Glass"
        }
    }

    var detail: String {
        switch self {
        case .tint:  return "Translucent panel. Nothing behind it is blurred."
        case .blur:  return "Frosted. Softens whatever is behind the pane."
        case .glass: return "Refracts the desktop. Needs macOS 26."
        }
    }

    /// Liquid Glass needs macOS 26. Below that it quietly becomes Blur.
    var effective: PaneBackground {
        if self == .glass, !PaneBackground.glassAvailable { return .blur }
        return self
    }

    static var glassAvailable: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }
}

// MARK: - Color persistence

extension UserDefaults {
    func color(forKey key: String, fallback: NSColor) -> NSColor {
        guard let data = data(forKey: key),
              let c = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self,
                                                              from: data) else {
            return fallback
        }
        return c
    }

    func setColor(_ color: NSColor, forKey key: String) {
        if let data = try? NSKeyedArchiver.archivedData(withRootObject: color,
                                                        requiringSecureCoding: true) {
            set(data, forKey: key)
        }
    }
}

// MARK: - Contrast

/// WCAG 2.1 relative luminance and contrast ratio.
///
/// The pane is translucent on purpose, so the colour behind the text is not
/// known in advance. We therefore composite the fill over both white and black
/// and report whichever case is worse: if that passes, any backdrop passes.
enum Contrast {
    /// WCAG AA for body text.
    static let target: CGFloat = 4.5

    static func luminance(_ color: NSColor) -> CGFloat {
        guard let c = color.usingColorSpace(.sRGB) else { return 0 }
        func channel(_ v: CGFloat) -> CGFloat {
            v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(c.redComponent)
             + 0.7152 * channel(c.greenComponent)
             + 0.0722 * channel(c.blueComponent)
    }

    static func ratio(_ a: NSColor, _ b: NSColor) -> CGFloat {
        let la = luminance(a)
        let lb = luminance(b)
        let lighter = max(la, lb)
        let darker = min(la, lb)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// Source-over composite of a translucent colour onto an opaque one.
    static func composite(_ top: NSColor, over bottom: NSColor) -> NSColor {
        guard let t = top.usingColorSpace(.sRGB),
              let b = bottom.usingColorSpace(.sRGB) else { return top }
        let a = t.alphaComponent
        return NSColor(srgbRed: t.redComponent * a + b.redComponent * (1 - a),
                       green: t.greenComponent * a + b.greenComponent * (1 - a),
                       blue: t.blueComponent * a + b.blueComponent * (1 - a),
                       alpha: 1)
    }

    /// Worst-case ratio for `text` drawn on `fill`, across any backdrop.
    static func worstCase(text: NSColor, fill: NSColor) -> CGFloat {
        let backdrops = [NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                         NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)]
        return backdrops.map { backdrop -> CGFloat in
            let bg = composite(fill, over: backdrop)
            return ratio(composite(text, over: bg), bg)
        }.min() ?? 0
    }

    /// Nudge `text` toward white or black until it clears the target, or give
    /// up and return the best we found.
    static func improved(text: NSColor, fill: NSColor) -> NSColor {
        guard let base = text.usingColorSpace(.sRGB) else { return text }
        let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: base.alphaComponent)
        let black = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: base.alphaComponent)

        // Head toward whichever extreme is more promising.
        let towardWhite = worstCase(text: white, fill: fill)
            >= worstCase(text: black, fill: fill)
        let goal = towardWhite ? white : black

        var best = base
        var bestRatio = worstCase(text: base, fill: fill)
        var t: CGFloat = 0
        while t <= 1.0001 {
            guard let mix = base.blended(withFraction: t, of: goal)?
                .usingColorSpace(.sRGB) else { break }
            let candidate = NSColor(srgbRed: mix.redComponent,
                                    green: mix.greenComponent,
                                    blue: mix.blueComponent,
                                    alpha: base.alphaComponent)
            let r = worstCase(text: candidate, fill: fill)
            if r > bestRatio {
                bestRatio = r
                best = candidate
            }
            if r >= target { return candidate }
            t += 0.04
        }
        return best
    }

    static func describe(_ r: CGFloat) -> String {
        String(format: "%.1f:1", r)
    }

    static func passes(_ r: CGFloat) -> Bool { r >= target }
}

// MARK: - Theme

enum ThemePalette: Int, CaseIterable {
    case graphite
    case ocean
    case plum
    case forest

    var id: String {
        switch self {
        case .graphite: return "graphite"
        case .ocean: return "ocean"
        case .plum: return "plum"
        case .forest: return "forest"
        }
    }

    var tint: NSColor {
        switch self {
        case .graphite: return NSColor(srgbRed: 0.07, green: 0.08, blue: 0.10, alpha: 0.78)
        case .ocean: return NSColor(srgbRed: 0.04, green: 0.18, blue: 0.24, alpha: 0.80)
        case .plum: return NSColor(srgbRed: 0.18, green: 0.08, blue: 0.16, alpha: 0.80)
        case .forest: return NSColor(srgbRed: 0.05, green: 0.16, blue: 0.11, alpha: 0.80)
        }
    }

    /// Sets the fill colour only. Background mode, opacity and the fill
    /// opacity override are separate settings, and picking a colour should
    /// not quietly reset them.
    func apply() {
        UserDefaults.standard.set(rawValue, forKey: PrefKey.palette)
        UserDefaults.standard.setColor(tint, forKey: PrefKey.tintColor)
        UserDefaults.standard.setColor(NSColor.white, forKey: PrefKey.textColor)
        UserDefaults.standard.setColor(NSColor.white, forKey: PrefKey.headingColor)
        UserDefaults.standard.set("", forKey: PrefKey.customPaletteID)
    }
}

struct ThemeCustomPalette {
    let id: String
    let name: String
    let color: String
}

enum ThemeCustomPaletteStore {
    static func all() -> [ThemeCustomPalette] {
        let values = UserDefaults.standard.array(forKey: PrefKey.customPalettes) as? [[String: String]] ?? []
        return values.compactMap {
            guard let id = $0["id"], let name = $0["name"], let color = $0["color"] else { return nil }
            return ThemeCustomPalette(id: id, name: name, color: color)
        }
    }

    static func save(_ palettes: [ThemeCustomPalette]) {
        UserDefaults.standard.set(palettes.map {
            ["id": $0.id, "name": $0.name, "color": $0.color]
        }, forKey: PrefKey.customPalettes)
    }

    static func apply(_ palette: ThemeCustomPalette) {
        UserDefaults.standard.set(palette.id, forKey: PrefKey.customPaletteID)
        UserDefaults.standard.set(-1, forKey: PrefKey.palette)
        UserDefaults.standard.setColor(NSColor(hex: palette.color), forKey: PrefKey.tintColor)
        UserDefaults.standard.setColor(.white, forKey: PrefKey.textColor)
        UserDefaults.standard.setColor(.white, forKey: PrefKey.headingColor)
    }

    static func color(for id: String) -> NSColor? {
        guard let palette = all().first(where: { $0.id == id }) else { return nil }
        return NSColor(hex: palette.color)
    }
}

extension NSColor {
    convenience init(hex: String) {
        var value: UInt64 = 0
        let scanner = Scanner(string: hex.replacingOccurrences(of: "#", with: ""))
        if !scanner.scanHexInt64(&value) {
            self.init(srgbRed: 0.07, green: 0.08, blue: 0.10, alpha: 0.78)
            return
        }
        let red = CGFloat((value >> 16) & 0xFF) / 255
        let green = CGFloat((value >> 8) & 0xFF) / 255
        let blue = CGFloat(value & 0xFF) / 255
        self.init(srgbRed: red, green: green, blue: blue, alpha: 0.80)
    }
}

struct Theme {
    var background: PaneBackground = .glass
    var opacity: CGFloat = 0.94
    var tint = NSColor(srgbRed: 0.07, green: 0.08, blue: 0.10, alpha: 0.78)
    var text = NSColor(srgbRed: 0.94, green: 0.96, blue: 0.98, alpha: 1.0)
    var heading = NSColor(srgbRed: 0.63, green: 0.77, blue: 0.98, alpha: 1.0)
    var hairline = true
    var fontSize: CGFloat = 17
    var minFontSize: CGFloat = 11
    var autoFit = true
    var design: FontDesign = .system
    var weight: FontWeightOption = .medium
    var corner: CGFloat = 22
    var padding: CGFloat = 20
    /// Multipliers of the font size, so spacing scales with the text.
    var lineSpacing: CGFloat = 0.16
    var paraSpacing: CGFloat = 0.26
    var useShadow = true
    var palette: ThemePalette = .graphite

    var paletteID: String {
        let customID = UserDefaults.standard.string(forKey: PrefKey.customPaletteID) ?? ""
        if !customID.isEmpty, ThemeCustomPaletteStore.all().contains(where: { $0.id == customID }) {
            return customID
        }
        return palette.id
    }

    func bodyFont(size: CGFloat) -> NSFont {
        design.font(size: size, weight: weight.value)
    }

    func boldFont(size: CGFloat) -> NSFont {
        design.font(size: size, weight: weight == .bold ? .heavy : .semibold)
    }

    func headingFont(size: CGFloat) -> NSFont {
        design.font(size: size, weight: .bold)
    }

    static func load() -> Theme {
        let d = UserDefaults.standard
        var t = Theme()
        t.background = PaneBackground(rawValue: d.integer(forKey: PrefKey.background)) ?? .glass
        t.opacity = CGFloat(d.double(forKey: PrefKey.opacity))
        t.tint = d.color(forKey: PrefKey.tintColor, fallback: t.tint)
        if d.object(forKey: PrefKey.tintAlpha) != nil {
            let alpha = d.double(forKey: PrefKey.tintAlpha)
            if alpha >= 0 { t.tint = t.tint.withAlphaComponent(CGFloat(min(alpha, 1))) }
        }
        t.text = d.color(forKey: PrefKey.textColor, fallback: t.text)
        t.heading = d.color(forKey: PrefKey.headingColor, fallback: t.heading)
        t.fontSize = CGFloat(d.double(forKey: PrefKey.fontSize))
        t.minFontSize = CGFloat(d.double(forKey: PrefKey.minFontSize))
        t.autoFit = d.bool(forKey: PrefKey.autoFit)
        t.design = FontDesign(rawValue: d.integer(forKey: PrefKey.fontDesign)) ?? .system
        t.weight = FontWeightOption(rawValue: d.integer(forKey: PrefKey.fontWeight)) ?? .medium
        t.corner = CGFloat(d.double(forKey: PrefKey.cornerRadius))
        t.padding = CGFloat(d.double(forKey: PrefKey.padding))
        t.lineSpacing = CGFloat(d.double(forKey: PrefKey.lineSpacing))
        t.paraSpacing = CGFloat(d.double(forKey: PrefKey.paraSpacing))
        t.useShadow = d.bool(forKey: PrefKey.useShadow)
        t.hairline = d.bool(forKey: PrefKey.hairline)
        t.palette = ThemePalette(rawValue: d.integer(forKey: PrefKey.palette)) ?? .graphite
        return t
    }

    func save() {
        let d = UserDefaults.standard
        d.set(background.rawValue, forKey: PrefKey.background)
        d.set(Double(opacity), forKey: PrefKey.opacity)
        d.setColor(tint, forKey: PrefKey.tintColor)
        d.setColor(text, forKey: PrefKey.textColor)
        d.setColor(heading, forKey: PrefKey.headingColor)
        d.set(Double(fontSize), forKey: PrefKey.fontSize)
        d.set(Double(minFontSize), forKey: PrefKey.minFontSize)
        d.set(autoFit, forKey: PrefKey.autoFit)
        d.set(design.rawValue, forKey: PrefKey.fontDesign)
        d.set(weight.rawValue, forKey: PrefKey.fontWeight)
        d.set(Double(corner), forKey: PrefKey.cornerRadius)
        d.set(Double(padding), forKey: PrefKey.padding)
        d.set(Double(lineSpacing), forKey: PrefKey.lineSpacing)
        d.set(Double(paraSpacing), forKey: PrefKey.paraSpacing)
        d.set(useShadow, forKey: PrefKey.useShadow)
        d.set(hairline, forKey: PrefKey.hairline)
        d.set(palette.rawValue, forKey: PrefKey.palette)
    }

    static var factoryDefaults: [String: Any] {
        let t = Theme()
        var out: [String: Any] = [
            PrefKey.background: t.background.rawValue,
            PrefKey.opacity: Double(t.opacity),
            PrefKey.fontSize: Double(t.fontSize),
            PrefKey.minFontSize: Double(t.minFontSize),
            PrefKey.autoFit: t.autoFit,
            PrefKey.fontDesign: t.design.rawValue,
            PrefKey.fontWeight: t.weight.rawValue,
            PrefKey.cornerRadius: Double(t.corner),
            PrefKey.padding: Double(t.padding),
            PrefKey.lineSpacing: Double(t.lineSpacing),
            PrefKey.paraSpacing: Double(t.paraSpacing),
            PrefKey.useShadow: t.useShadow,
            PrefKey.hairline: t.hairline,
            PrefKey.palette: t.palette.rawValue,
        ]
        for (key, color) in [(PrefKey.tintColor, t.tint),
                             (PrefKey.textColor, t.text),
                             (PrefKey.headingColor, t.heading)] {
            if let data = try? NSKeyedArchiver.archivedData(withRootObject: color,
                                                            requiringSecureCoding: true) {
                out[key] = data
            }
        }
        return out
    }

    static var presets: [(name: String, theme: Theme)] {
        // Dark panel: the default. Translucent, unblurred, system-toned.
        let panel = Theme()

        // Light panel, for demos on pale interfaces.
        var light = Theme()
        light.tint = NSColor(srgbRed: 0.93, green: 0.93, blue: 0.95, alpha: 0.30)
        light.text = NSColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1)
        light.heading = NSColor(srgbRed: 0.00, green: 0.28, blue: 0.68, alpha: 1)
        light.useShadow = false

        // Barely there: almost no fill, leaning on the text shadow.
        var barely = Theme()
        barely.tint = NSColor(srgbRed: 0.10, green: 0.10, blue: 0.11, alpha: 0.10)
        barely.text = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        barely.heading = NSColor(srgbRed: 0.72, green: 0.88, blue: 1.0, alpha: 1)
        barely.weight = .semibold
        barely.useShadow = true

        // Nearly opaque, for when readability beats seeing through.
        var contrast = Theme()
        contrast.tint = NSColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 0.94)
        contrast.text = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        contrast.heading = NSColor(srgbRed: 1.0, green: 0.84, blue: 0.29, alpha: 1)
        contrast.useShadow = false
        contrast.corner = 12

        return [("Dark panel", panel), ("Light panel", light),
                ("Barely there", barely), ("High contrast", contrast)]
    }
}

// MARK: - Notes document

final class NotesStore {
    struct Page: Equatable {
        var title: String
        var body: String

        var displayTitle: String {
            if !title.isEmpty { return title }
            let firstLine = body.components(separatedBy: .newlines)
                .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
            let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? "Untitled page" : String(trimmed.prefix(48))
        }
    }

    private(set) var pages: [Page] = [Page(title: "", body: "")]
    private(set) var index = 0

    /// Bumped only when the file changed underneath us, so the editor knows to
    /// reload its fields without fighting the person typing.
    private(set) var externalRevision = 0

    /// Structure or selection changed: sidebar, pane and chrome should refresh.
    var onChange: (() -> Void)?

    private var lastStamp: Date?
    private var lastSize = -1
    private var watchTimer: Timer?
    private var saveTimer: Timer?

    var current: Page? { pages.indices.contains(index) ? pages[index] : nil }
    var upcoming: Page? { pages.indices.contains(index + 1) ? pages[index + 1] : nil }

    var path: String {
        get { UserDefaults.standard.string(forKey: PrefKey.notesPath) ?? NotesStore.defaultPath }
        set {
            saveNow()
            UserDefaults.standard.set(newValue, forKey: PrefKey.notesPath)
            lastStamp = nil
            lastSize = -1
            index = 0
            reloadFromDisk()
        }
    }

    static var defaultFolder: String {
        (NSHomeDirectory() as NSString).appendingPathComponent("Documents/SpeakEasy Notes")
    }

    static var defaultPath: String {
        (defaultFolder as NSString).appendingPathComponent("Notes.md")
    }

    // MARK: Decks (markdown files in a folder)

    static let deckExtensions: Set<String> = ["md", "markdown", "txt"]

    var deckFolder: String {
        get {
            UserDefaults.standard.string(forKey: PrefKey.deckFolder)
                ?? (path as NSString).deletingLastPathComponent
        }
        set { UserDefaults.standard.set(newValue, forKey: PrefKey.deckFolder) }
    }

    var currentDeckName: String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// Markdown files in the deck folder, plus the current file if it lives
    /// somewhere else, so the picker always shows what you have open.
    func availableDecks() -> [String] {
        let fm = FileManager.default
        var found: [String] = []
        if let names = try? fm.contentsOfDirectory(atPath: deckFolder) {
            for name in names where NotesStore.deckExtensions
                .contains((name as NSString).pathExtension.lowercased()) {
                found.append((deckFolder as NSString).appendingPathComponent(name))
            }
        }
        found.sort { a, b in
            (a as NSString).lastPathComponent.localizedStandardCompare(
                (b as NSString).lastPathComponent) == .orderedAscending
        }
        if !found.contains(path) { found.insert(path, at: 0) }
        return found
    }

    /// One-time tidy-up: the first version kept a single file directly in
    /// Documents. Move it into the decks folder so the picker has a home.
    func migrateLegacyFileIfNeeded() {
        let d = UserDefaults.standard
        // A dedicated flag, not a nil check on deckFolder: that key has a
        // registered default, so it is never nil.
        guard !d.bool(forKey: PrefKey.didMigrateDecks) else { return }
        d.set(true, forKey: PrefKey.didMigrateDecks)

        let fm = FileManager.default
        let legacy = (NSHomeDirectory() as NSString)
            .appendingPathComponent("Documents/speaker-notes.md")
        let folder = NotesStore.defaultFolder
        guard fm.fileExists(atPath: legacy), !fm.fileExists(atPath: folder) else { return }

        try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let destination = (folder as NSString).appendingPathComponent("Notes.md")
        if (try? fm.moveItem(atPath: legacy, toPath: destination)) != nil {
            d.set(destination, forKey: PrefKey.notesPath)
            d.set(folder, forKey: PrefKey.deckFolder)
        }
    }

    func switchToDeck(_ newPath: String) {
        guard newPath != path else { return }
        path = newPath
        lastStamp = nil
        lastSize = -1
        reloadFromDisk()
    }

    /// Unique path for `name` in the deck folder.
    private func freshPath(for name: String) -> String {
        let fm = FileManager.default
        let safe = name.replacingOccurrences(of: "/", with: "-")
        var candidate = (deckFolder as NSString)
            .appendingPathComponent(safe).appending(".md")
        var n = 2
        while fm.fileExists(atPath: candidate) {
            candidate = (deckFolder as NSString)
                .appendingPathComponent("\(safe) \(n)").appending(".md")
            n += 1
        }
        return candidate
    }

    @discardableResult
    func createDeck(named name: String) -> Bool {
        saveNow()
        let fm = FileManager.default
        try? fm.createDirectory(atPath: deckFolder, withIntermediateDirectories: true)
        let target = freshPath(for: name.isEmpty ? "Untitled" : name)
        guard (try? "# \(name)\n\n".write(toFile: target, atomically: true,
                                         encoding: .utf8)) != nil else { return false }
        path = target
        pages = NotesStore.parse((try? String(contentsOfFile: target, encoding: .utf8)) ?? "")
        index = 0
        onChange?()
        return true
    }

    /// A name that is safe to use as a file name: no path separators, no
    /// leading dot (which would hide the file), no surrounding whitespace.
    static func sanitizedDeckName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        while name.hasPrefix(".") { name.removeFirst() }
        return name.trimmingCharacters(in: .whitespaces)
    }

    /// Renames the current file in place, keeping its folder and extension.
    ///
    /// Renaming to the same name is a no-op rather than producing "Name 2",
    /// and a change of case only ("untitled" to "Untitled") goes through a
    /// temporary name, since the default Mac file system treats the two as
    /// the same file.
    @discardableResult
    func renameCurrentDeck(to rawName: String) -> Bool {
        let name = NotesStore.sanitizedDeckName(rawName)
        guard !name.isEmpty else { return false }
        guard name != currentDeckName else { return true }
        saveNow()

        let fm = FileManager.default
        let dir = (path as NSString).deletingLastPathComponent
        let currentExt = (path as NSString).pathExtension
        let ext = currentExt.isEmpty ? "md" : currentExt
        let caseOnly = name.lowercased() == currentDeckName.lowercased()

        var target = (dir as NSString).appendingPathComponent("\(name).\(ext)")
        if !caseOnly {
            var n = 2
            while fm.fileExists(atPath: target) {
                target = (dir as NSString).appendingPathComponent("\(name) \(n).\(ext)")
                n += 1
            }
        }

        do {
            if caseOnly {
                let temp = (dir as NSString).appendingPathComponent(
                    ".speakeasy-rename-\(UUID().uuidString).\(ext)")
                try fm.moveItem(atPath: path, toPath: temp)
                try fm.moveItem(atPath: temp, toPath: target)
            } else {
                try fm.moveItem(atPath: path, toPath: target)
            }
        } catch {
            NSLog("SpeakEasy: could not rename %@: %@", path, "\(error)")
            return false
        }
        // Set the key directly: the `path` setter would save and reload.
        UserDefaults.standard.set(target, forKey: PrefKey.notesPath)
        recordStamp()
        onChange?()
        return true
    }

    /// Moves the current file to the Trash and opens another deck from the
    /// folder, or a fresh one if that was the last.
    @discardableResult
    func trashCurrentDeck() -> Bool {
        // Drop any pending save: it would write the file straight back.
        saveTimer?.invalidate()
        saveTimer = nil

        let old = path
        let fm = FileManager.default
        if fm.fileExists(atPath: old) {
            do {
                try fm.trashItem(at: URL(fileURLWithPath: old), resultingItemURL: nil)
            } catch {
                NSLog("SpeakEasy: could not move %@ to the Trash: %@", old, "\(error)")
                return false
            }
        }

        let remaining = availableDecks().filter { $0 != old && fm.fileExists(atPath: $0) }
        let next = remaining.first ?? freshPath(for: "Notes")
        // Not through the `path` setter, which would save the deleted deck.
        UserDefaults.standard.set(next, forKey: PrefKey.notesPath)
        lastStamp = nil
        lastSize = -1
        index = 0
        ensureFileExists()
        reloadFromDisk()
        return true
    }

    /// Point the deck picker at another folder and open something in it.
    func useDeckFolder(_ folder: String) {
        saveNow()
        deckFolder = folder
        let decks = availableDecks().filter {
            ($0 as NSString).deletingLastPathComponent == folder
        }
        if let first = decks.first {
            switchToDeck(first)
        } else {
            createDeck(named: "Notes")
        }
    }

    /// Open a notes file from anywhere; its folder becomes the deck folder.
    func openFile(_ file: String) {
        saveNow()
        deckFolder = (file as NSString).deletingLastPathComponent
        switchToDeck(file)
        onChange?()
    }

    @discardableResult
    func duplicateCurrentDeck() -> Bool {
        saveNow()
        let fm = FileManager.default
        let target = freshPath(for: currentDeckName + " copy")
        guard (try? fm.copyItem(atPath: path, toPath: target)) != nil else { return false }
        path = target
        return true
    }

    // MARK: Lifecycle

    func start() {
        ensureFileExists()
        reloadFromDisk()
        watchTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            self?.checkForExternalChanges()
        }
        watchTimer?.tolerance = 0.4
    }

    func ensureFileExists() {
        let p = path
        guard !FileManager.default.fileExists(atPath: p) else { return }
        let dir = (p as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? NotesStore.starterNotes.write(toFile: p, atomically: true, encoding: .utf8)
    }

    private func checkForExternalChanges() {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let stamp = attrs?[.modificationDate] as? Date
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? -1
        guard stamp != lastStamp || size != lastSize else { return }
        // Do not stomp on edits that have not been flushed yet.
        guard saveTimer == nil else { return }
        externalRevision += 1
        reloadFromDisk()
    }

    private func recordStamp() {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        lastStamp = attrs?[.modificationDate] as? Date
        lastSize = (attrs?[.size] as? NSNumber)?.intValue ?? -1
    }

    func reloadFromDisk() {
        recordStamp()
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        pages = NotesStore.parse(text)
        if pages.isEmpty { pages = [Page(title: "", body: "")] }
        index = min(max(index, 0), pages.count - 1)
        onChange?()
    }

    // MARK: Saving

    private func scheduleSave() {
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
            self?.saveNow()
        }
    }

    func saveNow() {
        saveTimer?.invalidate()
        saveTimer = nil
        ensureFileExists()
        guard let data = serialize().data(using: .utf8) else { return }
        do {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            NSLog("SpeakEasy: could not save notes to %@: %@", path, "\(error)")
            return
        }
        // Record our own write so the watcher does not read it back as external.
        recordStamp()
    }

    func serialize() -> String {
        NotesStore.serialize(pages)
    }

    static func serialize(_ pages: [Page]) -> String {
        let chunks = pages.map { page -> String in
            var out = ""
            if !page.title.isEmpty { out += "# \(page.title)\n\n" }
            out += page.body
            return out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return chunks.joined(separator: "\n\n---\n\n") + "\n"
    }

    /// Write a ready-made set of pages into a new deck and switch to it.
    @discardableResult
    func importDeck(named name: String, pages newPages: [Page]) -> Bool {
        guard !newPages.isEmpty else { return false }
        saveNow()
        try? FileManager.default.createDirectory(atPath: deckFolder,
                                               withIntermediateDirectories: true)
        let target = freshPath(for: name)
        guard (try? NotesStore.serialize(newPages)
            .write(toFile: target, atomically: true, encoding: .utf8)) != nil else {
            return false
        }
        index = 0
        path = target
        pages = newPages
        onChange?()
        return true
    }

    static func parse(_ text: String) -> [Page] {
        var chunks: [[String]] = []
        var current: [String] = []
        for line in text.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t == "---" || t == "***" || t == "___" {
                chunks.append(current)
                current = []
            } else {
                current.append(line)
            }
        }
        chunks.append(current)

        return chunks.compactMap { lines -> Page? in
            var lines = lines
            while let f = lines.first, f.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.removeFirst()
            }
            while let l = lines.last, l.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.removeLast()
            }
            guard !lines.isEmpty else { return nil }

            var title = ""
            if let first = lines.first,
               first.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
                var t = first.trimmingCharacters(in: .whitespaces)
                while t.hasPrefix("#") { t.removeFirst() }
                title = t.trimmingCharacters(in: .whitespaces)
                lines.removeFirst()
                while let f = lines.first, f.trimmingCharacters(in: .whitespaces).isEmpty {
                    lines.removeFirst()
                }
            }
            return Page(title: title, body: lines.joined(separator: "\n"))
        }
    }

    // MARK: Navigation
    //
    // Clamped rather than wrapping, and silent: an alert beep mid-demo would be
    // audible to the audience even though the pane is not visible to them.

    func goToNext() {
        guard index < pages.count - 1 else { return }
        index += 1
        onChange?()
    }

    func goToPrevious() {
        guard index > 0 else { return }
        index -= 1
        onChange?()
    }

    func select(_ i: Int) {
        guard pages.indices.contains(i), i != index else { return }
        index = i
        onChange?()
    }

    // MARK: Editing

    func setTitle(_ title: String, at i: Int) {
        guard pages.indices.contains(i), pages[i].title != title else { return }
        pages[i].title = title
        scheduleSave()
        onChange?()
    }

    func setBody(_ body: String, at i: Int) {
        guard pages.indices.contains(i), pages[i].body != body else { return }
        pages[i].body = body
        scheduleSave()
        onChange?()
    }

    /// Title and body in one step: one save, one change notification. The
    /// desktop app sends both together so a half-applied edit is never echoed
    /// back to it.
    func updatePage(at i: Int, title: String, body: String) {
        guard pages.indices.contains(i),
              pages[i].title != title || pages[i].body != body else { return }
        pages[i].title = title
        pages[i].body = body
        scheduleSave()
        onChange?()
    }

    /// Put a page back, e.g. to undo a delete.
    func insertPage(_ page: Page, at i: Int) {
        let at = min(max(i, 0), pages.count)
        pages.insert(page, at: at)
        index = at
        scheduleSave()
        onChange?()
    }

    @discardableResult
    func duplicatePage(at i: Int) -> Int {
        guard pages.indices.contains(i) else { return index }
        let at = i + 1
        pages.insert(pages[i], at: at)
        index = at
        scheduleSave()
        onChange?()
        return at
    }

    @discardableResult
    func addPage(after i: Int) -> Int {
        let at = min(max(i + 1, 0), pages.count)
        pages.insert(Page(title: "", body: ""), at: at)
        index = at
        scheduleSave()
        onChange?()
        return at
    }

    func deletePage(at i: Int) {
        guard pages.indices.contains(i) else { return }
        pages.remove(at: i)
        if pages.isEmpty { pages = [Page(title: "", body: "")] }
        // Deleting a page above the current one keeps you on the same page;
        // deleting the current one lands on the page that took its place.
        if i < index { index -= 1 }
        index = min(max(index, 0), pages.count - 1)
        scheduleSave()
        onChange?()
    }

    func movePage(from: Int, to: Int) {
        guard pages.indices.contains(from) else { return }
        var target = min(max(to, 0), pages.count)
        let page = pages[from]
        let wasSelected = (from == index)
        pages.remove(at: from)
        if target > from { target -= 1 }
        pages.insert(page, at: target)
        if wasSelected { index = target }
        index = min(max(index, 0), pages.count - 1)
        scheduleSave()
        onChange?()
    }

    /// Written into a brand new notes file.
    static let starterNotes = """
    # Opening

    Thanks for the time. Set up the problem before touching the product.

    ---

    # Walkthrough

    - Start on the dashboard, not the settings page
    - If it is slow to load, say so before they ask
    - Numbers: 40% faster, three week rollout

    ---

    # Close

    Ask for the pilot. Two named users, four weeks.
    """
}

// MARK: - Rendering

enum Renderer {
    static func body(_ text: String, size: CGFloat, theme: Theme) -> NSAttributedString {
        let out = NSMutableAttributedString()

        let bodyFont = theme.bodyFont(size: size)
        let boldFont = theme.boldFont(size: size)
        let italicFont = NSFontManager.shared.convert(bodyFont, toHaveTrait: .italicFontMask)
        let monoFont = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)

        let para = NSMutableParagraphStyle()
        para.lineSpacing = size * theme.lineSpacing
        para.paragraphSpacing = size * theme.paraSpacing
        para.lineBreakMode = .byWordWrapping

        let bulletPara = NSMutableParagraphStyle()
        bulletPara.lineSpacing = para.lineSpacing
        bulletPara.paragraphSpacing = para.paragraphSpacing
        bulletPara.lineBreakMode = .byWordWrapping
        bulletPara.headIndent = size * 1.1

        var shared: [NSAttributedString.Key: Any] = [.foregroundColor: theme.text]
        if theme.useShadow { shared[.shadow] = shadow() }

        let lines = text.components(separatedBy: .newlines)
        for (i, raw) in lines.enumerated() {
            var line = raw
            var style = para
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                line = "\u{2022}  " + String(trimmed.dropFirst(2))
                style = bulletPara
            }

            let piece = inlineMarkdown(line, regular: bodyFont, bold: boldFont,
                                       italic: italicFont, mono: monoFont)
            var attrs = shared
            attrs[.paragraphStyle] = style
            piece.addAttributes(attrs, range: NSRange(location: 0, length: piece.length))
            out.append(piece)
            if i < lines.count - 1 {
                // The newline belongs to this paragraph, so it carries the same
                // font and spacing. Bare, it would fall back to 12pt Helvetica
                // and blank lines would come out a different height.
                var newlineAttrs = attrs
                newlineAttrs[.font] = bodyFont
                out.append(NSAttributedString(string: "\n", attributes: newlineAttrs))
            }
        }
        return out
    }

    /// Single-run string, used for the heading and the next-page peek.
    static func line(_ s: String, font: NSFont, color: NSColor,
                     shadow useShadow: Bool,
                     alignment: NSTextAlignment = .natural) -> NSAttributedString {
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if useShadow { attrs[.shadow] = shadow() }
        let para = NSMutableParagraphStyle()
        para.alignment = alignment
        para.lineBreakMode = .byTruncatingTail
        attrs[.paragraphStyle] = para
        return NSAttributedString(string: s, attributes: attrs)
    }

    static func shadow() -> NSShadow {
        let sh = NSShadow()
        sh.shadowColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.85)
        sh.shadowBlurRadius = 4
        sh.shadowOffset = NSSize(width: 0, height: -1)
        return sh
    }

    private static func inlineMarkdown(_ s: String, regular: NSFont, bold: NSFont,
                                        italic: NSFont, mono: NSFont) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        let fullRange = NSRange(location: 0, length: (s as NSString).length)
        let pattern = #"(\*\*|__)(.+?)\1|(\*|_)(.+?)\3|~~(.+?)~~|`.+?`"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            result.append(NSAttributedString(string: s, attributes: [.font: regular]))
            return result
        }

        let text = s as NSString
        var cursor = 0
        for match in regex.matches(in: s, range: fullRange) {
            if match.range.location > cursor {
                result.append(NSAttributedString(string: text.substring(with: NSRange(location: cursor, length: match.range.location - cursor)), attributes: [.font: regular]))
            }
            if match.range(at: 1).location != NSNotFound {
                result.append(NSAttributedString(string: text.substring(with: match.range(at: 2)), attributes: [.font: bold]))
            } else if match.range(at: 3).location != NSNotFound {
                result.append(NSAttributedString(string: text.substring(with: match.range(at: 4)), attributes: [.font: italic]))
            } else if match.range(at: 5).location != NSNotFound {
                result.append(NSAttributedString(string: text.substring(with: match.range(at: 5)),
                                                 attributes: [.font: regular,
                                                              .strikethroughStyle: NSUnderlineStyle.single.rawValue]))
            } else {
                // `code`: drop the backticks, set it in the monospaced face.
                let code = text.substring(with: match.range)
                result.append(NSAttributedString(string: String(code.dropFirst().dropLast()),
                                                 attributes: [.font: mono]))
            }
            cursor = match.range.location + match.range.length
        }
        if cursor < fullRange.length {
            result.append(NSAttributedString(string: text.substring(from: cursor), attributes: [.font: regular]))
        }
        return result
    }
}
