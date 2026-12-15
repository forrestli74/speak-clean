import AppKit

/// Distinguishes individual physical modifier keys (including Left vs. Right
/// and `Fn`) as well as side-agnostic modifiers parsed from legacy config
/// strings (such as `"option+space"` or `"cmd+shift+d"`).
enum ModifierKey: String, CaseIterable, Hashable, Sendable {
    case fn = "fn"
    case leftControl = "left_ctrl"
    case rightControl = "right_ctrl"
    case control = "ctrl"
    case leftOption = "left_option"
    case rightOption = "right_option"
    case option = "option"
    case leftShift = "left_shift"
    case rightShift = "right_shift"
    case shift = "shift"
    case leftCommand = "left_cmd"
    case rightCommand = "right_cmd"
    case command = "cmd"

    /// Canonical sort order for display and storage (matches `Fn` → `Ctrl` → `Option` → `Shift` → `Cmd`).
    var sortOrder: Int {
        switch self {
        case .fn:           return 0
        case .leftControl:  return 1
        case .rightControl: return 2
        case .control:      return 3
        case .leftOption:   return 4
        case .rightOption:  return 5
        case .option:       return 6
        case .leftShift:    return 7
        case .rightShift:   return 8
        case .shift:        return 9
        case .leftCommand:  return 10
        case .rightCommand: return 11
        case .command:      return 12
        }
    }

    /// Human-readable label shown inside a keycap pill.
    var displayName: String {
        switch self {
        case .fn:           return "Fn"
        case .leftControl:  return "Left Ctrl"
        case .rightControl: return "Right Ctrl"
        case .control:      return "Ctrl"
        case .leftOption:   return "Left Option"
        case .rightOption:  return "Right Option"
        case .option:       return "Option"
        case .leftShift:    return "Left Shift"
        case .rightShift:   return "Right Shift"
        case .shift:        return "Shift"
        case .leftCommand:  return "Left Cmd"
        case .rightCommand: return "Right Cmd"
        case .command:      return "Cmd"
        }
    }

    /// The side-agnostic modifier family (`Fn`, `Ctrl`, `Option`, `Shift`, `Cmd`).
    enum Family: Hashable, Sendable {
        case fn, control, option, shift, command
    }

    var family: Family {
        switch self {
        case .fn:                                   return .fn
        case .leftControl, .rightControl, .control: return .control
        case .leftOption, .rightOption, .option:    return .option
        case .leftShift, .rightShift, .shift:       return .shift
        case .leftCommand, .rightCommand, .command: return .command
        }
    }

    /// Equivalent `NSEvent.ModifierFlags` bit for this modifier family.
    var modifierFlag: NSEvent.ModifierFlags {
        switch family {
        case .fn:      return .function
        case .control: return .control
        case .option:  return .option
        case .shift:   return .shift
        case .command: return .command
        }
    }

    /// Whether this modifier specifies Left or Right rather than matching either side.
    var isSideSpecific: Bool {
        switch self {
        case .leftControl, .rightControl,
             .leftOption, .rightOption,
             .leftShift, .rightShift,
             .leftCommand, .rightCommand:
            return true
        case .fn, .control, .option, .shift, .command:
            return false
        }
    }

    /// Virtual key code for physical modifier keys on macOS.
    var keyCode: UInt16? {
        switch self {
        case .fn:           return 63
        case .leftControl:  return 59
        case .rightControl: return 62
        case .leftOption:   return 58
        case .rightOption:  return 61
        case .leftShift:    return 56
        case .rightShift:   return 60
        case .leftCommand:  return 55
        case .rightCommand: return 54
        case .control, .option, .shift, .command:
            return nil
        }
    }

    /// Device-dependent modifier flag bitmask from `IOKit/hidsystem/IOLLEvent.h`.
    var deviceFlagMask: UInt? {
        switch self {
        case .leftControl:  return 0x00000001 // NX_DEVICELCTLKEYMASK
        case .leftShift:    return 0x00000002 // NX_DEVICELSHIFTKEYMASK
        case .rightShift:   return 0x00000004 // NX_DEVICERSHIFTKEYMASK
        case .leftCommand:  return 0x00000008 // NX_DEVICELCMDKEYMASK
        case .rightCommand: return 0x00000010 // NX_DEVICERCMDKEYMASK
        case .leftOption:   return 0x00000020 // NX_DEVICELALTKEYMASK
        case .rightOption:  return 0x00000040 // NX_DEVICERALTKEYMASK
        case .rightControl: return 0x00002000 // NX_DEVICERCTLKEYMASK
        default:            return nil
        }
    }

    /// Map a physical modifier `keyCode` to its `ModifierKey`.
    static func from(keyCode: UInt16) -> ModifierKey? {
        switch keyCode {
        case 63: return .fn
        case 59: return .leftControl
        case 62: return .rightControl
        case 58: return .leftOption
        case 61: return .rightOption
        case 56: return .leftShift
        case 60: return .rightShift
        case 55: return .leftCommand
        case 54: return .rightCommand
        default: return nil
        }
    }

    /// Extract the exact set of currently held physical modifiers from an
    /// `NSEvent.ModifierFlags` bitmask (using `NX_DEVICE*` left/right masks).
    /// When `ignoreImplicitFn` is `true` (used for function/navigation keys
    /// where macOS sets `.function` automatically), `.fn` is omitted.
    static func activeModifiers(
        from flags: NSEvent.ModifierFlags,
        ignoreImplicitFn: Bool = false
    ) -> Set<ModifierKey> {
        var result = Set<ModifierKey>()
        let raw = flags.rawValue

        if !ignoreImplicitFn && flags.contains(.function) {
            result.insert(.fn)
        }

        // Control
        if flags.contains(.control) {
            let l = (raw & (ModifierKey.leftControl.deviceFlagMask!)) != 0
            let r = (raw & (ModifierKey.rightControl.deviceFlagMask!)) != 0
            if l { result.insert(.leftControl) }
            if r { result.insert(.rightControl) }
            if !l && !r { result.insert(.control) }
        }

        // Option
        if flags.contains(.option) {
            let l = (raw & (ModifierKey.leftOption.deviceFlagMask!)) != 0
            let r = (raw & (ModifierKey.rightOption.deviceFlagMask!)) != 0
            if l { result.insert(.leftOption) }
            if r { result.insert(.rightOption) }
            if !l && !r { result.insert(.option) }
        }

        // Shift
        if flags.contains(.shift) {
            let l = (raw & (ModifierKey.leftShift.deviceFlagMask!)) != 0
            let r = (raw & (ModifierKey.rightShift.deviceFlagMask!)) != 0
            if l { result.insert(.leftShift) }
            if r { result.insert(.rightShift) }
            if !l && !r { result.insert(.shift) }
        }

        // Command
        if flags.contains(.command) {
            let l = (raw & (ModifierKey.leftCommand.deviceFlagMask!)) != 0
            let r = (raw & (ModifierKey.rightCommand.deviceFlagMask!)) != 0
            if l { result.insert(.leftCommand) }
            if r { result.insert(.rightCommand) }
            if !l && !r { result.insert(.command) }
        }

        return result
    }

    /// Parse a single modifier token (case-insensitive).
    static func parse(_ token: String) -> ModifierKey? {
        switch token.lowercased() {
        case "fn", "globe":                                 return .fn
        case "left_ctrl", "left_control", "lctrl":          return .leftControl
        case "right_ctrl", "right_control", "rctrl":        return .rightControl
        case "ctrl", "control":                             return .control
        case "left_option", "left_opt", "left_alt", "lopt": return .leftOption
        case "right_option", "right_opt", "right_alt", "ropt": return .rightOption
        case "option", "opt", "alt":                        return .option
        case "left_shift", "lshift":                        return .leftShift
        case "right_shift", "rshift":                       return .rightShift
        case "shift":                                       return .shift
        case "left_cmd", "left_command", "lcmd":            return .leftCommand
        case "right_cmd", "right_command", "rcmd":          return .rightCommand
        case "cmd", "command":                              return .command
        default:                                            return nil
        }
    }
}

/// Optional non-modifier trigger component of a `Shortcut`.
enum ShortcutKey: Equatable, Hashable, Sendable {
    /// macOS virtual key code (e.g., `49` for Space, `2` for D, `96` for F5).
    case key(UInt16)
    /// Extra mouse button (`buttonNumber >= 2`; 2 = Middle Click, 3 = Mouse 4, ...).
    case mouseButton(Int)

    /// Human-readable keycap label.
    var displayName: String {
        switch self {
        case .key(let code):
            return KeyCatalog.displayName(for: code)
        case .mouseButton(let button):
            return button == 2 ? "Middle Click" : "Mouse \(button + 1)"
        }
    }

    /// Canonical storage token (e.g. `"space"`, `"d"`, `"f5"`, `"mouse3"`).
    var storageToken: String {
        switch self {
        case .key(let code):
            return KeyCatalog.storageName(for: code)
        case .mouseButton(let button):
            return "mouse\(button + 1)"
        }
    }

    /// Whether this key is allowed as a standalone shortcut without modifiers
    /// (Function keys `F1–F20` and extra mouse buttons).
    var isAllowedStandalone: Bool {
        switch self {
        case .key(let code):
            return KeyCatalog.functionKeyCodes.contains(code)
        case .mouseButton(let button):
            return button >= 2
        }
    }

    /// Keys for which macOS automatically sets `NSEvent.ModifierFlags.function`.
    var setsImplicitFnFlag: Bool {
        switch self {
        case .key(let code):
            return KeyCatalog.implicitFnKeyCodes.contains(code)
        case .mouseButton:
            return false
        }
    }
}

/// A user-configurable global shortcut:
/// - Modifier-only single key or chord: `[Fn]`, `[Left Cmd]`, `[Fn, Left Option]`
/// - Modifier(s) + keyboard key: `[Left Option, Space]`, `[Option, Space]`, `[Left Cmd, Shift, D]`
/// - Standalone function key: `[F5]`
/// - Optional modifier(s) + extra mouse button: `[Middle Click]`, `[Mouse 4]`
struct Shortcut: Equatable, Hashable, Sendable {
    let modifiers: [ModifierKey]
    let key: ShortcutKey?

    init(modifiers: [ModifierKey], key: ShortcutKey? = nil) {
        self.modifiers = Array(Set(modifiers)).sorted { $0.sortOrder < $1.sortOrder }
        self.key = key
    }

    static let `default` = Shortcut(modifiers: [.option], key: .key(49))

    /// True for modifier-only shortcuts like `Fn`, `Left Cmd`, or `Fn + Left Option`.
    var isModifierOnly: Bool {
        key == nil && !modifiers.isEmpty
    }

    /// Individual keycap labels rendered in the Settings UI.
    var keycapLabels: [String] {
        var labels = modifiers.map(\.displayName)
        if let key {
            labels.append(key.displayName)
        }
        return labels
    }

    /// Canonical string persisted to UserDefaults (e.g. `"fn"`, `"left_cmd"`, `"option+space"`).
    var storageString: String {
        var tokens = modifiers.map(\.rawValue)
        if let key {
            tokens.append(key.storageToken)
        }
        return tokens.joined(separator: "+")
    }

    /// Combined `NSEvent.ModifierFlags` (side-agnostic) for legacy callers/tests.
    var modifierFlags: NSEvent.ModifierFlags {
        modifiers.reduce(into: NSEvent.ModifierFlags()) { $0.insert($1.modifierFlag) }
    }

    /// Check whether a set of currently held physical modifiers matches this
    /// shortcut's `modifiers` requirement exactly (respecting Left/Right when
    /// configured as side-specific, or accepting either side for side-agnostic
    /// legacy modifiers like `.option`).
    func matches(heldModifiers: Set<ModifierKey>) -> Bool {
        // Must have the exact same count of modifiers so extra modifiers don't accidentally match.
        guard heldModifiers.count == modifiers.count else { return false }
        var remaining = heldModifiers
        // Match side-specific modifiers first, then side-agnostic ones.
        let ordered = modifiers.sorted { ($0.isSideSpecific ? 0 : 1) < ($1.isSideSpecific ? 0 : 1) }
        for required in ordered {
            if required.isSideSpecific || required == .fn {
                guard remaining.remove(required) != nil else { return false }
            } else {
                guard let match = remaining.first(where: { $0.family == required.family }) else {
                    return false
                }
                remaining.remove(match)
            }
        }
        return remaining.isEmpty
    }

    /// Check whether `heldModifiers` is a non-empty subset of the modifiers that
    /// could satisfy this shortcut (used while releasing a multi-modifier chord
    /// like `Fn + Left Option` one key at a time).
    func isSubset(heldModifiers: Set<ModifierKey>) -> Bool {
        guard !heldModifiers.isEmpty, heldModifiers.count <= modifiers.count else { return false }
        var available = modifiers
        for held in heldModifiers {
            if let idx = available.firstIndex(of: held) {
                available.remove(at: idx)
            } else if let idx = available.firstIndex(where: { !$0.isSideSpecific && $0.family == held.family }) {
                available.remove(at: idx)
            } else {
                return false
            }
        }
        return true
    }

    /// Check whether two shortcuts conflict (either identical, or one uses a
    /// side-agnostic modifier that overlaps the other's left/right modifier on the same key).
    func conflicts(with other: Shortcut) -> Bool {
        guard key == other.key, modifiers.count == other.modifiers.count else { return false }
        // Compare pairwise after sorting by family; two shortcuts conflict if every modifier
        // matches either identically or via a side-agnostic family wildcard.
        let a = modifiers.sorted { $0.sortOrder < $1.sortOrder }
        let b = other.modifiers.sorted { $0.sortOrder < $1.sortOrder }
        for (m1, m2) in zip(a, b) {
            if m1 == m2 { continue }
            if m1.family == m2.family && (!m1.isSideSpecific || !m2.isSideSpecific) { continue }
            return false
        }
        return true
    }

    /// Parse a stored shortcut string (e.g. `"option+space"`, `"fn"`,
    /// `"fn+left_option"`, `"left_cmd+shift+d"`, `"f5"`, `"mouse4"`).
    /// Returns `nil` if empty, contains unknown tokens, or is an invalid
    /// bare non-function key (e.g. `"space"`).
    static func parse(_ string: String) -> Shortcut? {
        let parts = string.lowercased()
            .split(separator: "+")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        // Reject trailing/leading/double `+` like `"option+"` or `"+space"`.
        let trimmed = string.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("+") || trimmed.hasSuffix("+") || trimmed.contains("++") {
            return nil
        }

        var parsedModifiers: [ModifierKey] = []
        var parsedKey: ShortcutKey?

        for (index, token) in parts.enumerated() {
            let isLast = index == parts.count - 1
            if let mod = ModifierKey.parse(token) {
                parsedModifiers.append(mod)
            } else if isLast, let key = KeyCatalog.parseKey(token) {
                parsedKey = key
            } else {
                return nil
            }
        }

        let shortcut = Shortcut(modifiers: parsedModifiers, key: parsedKey)
        // Must have at least one modifier or a standalone-allowed key (F-key / mouse button).
        if shortcut.modifiers.isEmpty {
            guard let key = shortcut.key, key.isAllowedStandalone else { return nil }
        }
        return shortcut
    }
}

// MARK: - Validation

enum ShortcutValidationError: Equatable, Sendable {
    case alphanumericOnly
    case reservedForSystem
    case alreadyInUse

    var message: String {
        switch self {
        case .alphanumericOnly:
            return "Shortcut cannot only contain alphanumeric characters"
        case .reservedForSystem:
            return "This shortcut is reserved for system use"
        case .alreadyInUse:
            return "This shortcut is already in use"
        }
    }
}

extension Shortcut {
    /// Validate a newly recorded shortcut against:
    /// 1. Plain key / alphanumeric-only rule (must include a modifier, or be F1–F20 / mouse button)
    /// 2. Reserved macOS system & standard editing shortcuts (e.g. `Cmd+S`, `Cmd+C`, `Cmd+V`, `Cmd+Q`, `Cmd+Space`)
    /// 3. Duplicate / conflicting shortcut already in `existing`
    func validate(against existing: [Shortcut]) -> ShortcutValidationError? {
        if modifiers.isEmpty {
            guard let key, key.isAllowedStandalone else {
                return .alphanumericOnly
            }
        }

        if Self.isReservedBySystem(self) {
            return .reservedForSystem
        }

        if existing.contains(where: { $0.conflicts(with: self) }) {
            return .alreadyInUse
        }

        return nil
    }

    /// Common macOS system & standard app shortcuts that shouldn't be hijacked
    /// as a global dictation trigger (matches both Left and Right modifiers).
    private static func isReservedBySystem(_ shortcut: Shortcut) -> Bool {
        guard case .key(let keyCode) = shortcut.key else { return false }
        let families = Set(shortcut.modifiers.map(\.family))

        // Single Command + common macOS editing / window / system keys
        if families == [.command] {
            let cmdReserved: Set<UInt16> = [
                0,  // A (Select All)
                8,  // C (Copy)
                9,  // V (Paste — also used by speak-clean to paste!)
                7,  // X (Cut)
                6,  // Z (Undo)
                1,  // S (Save)
                12, // Q (Quit)
                13, // W (Close Window)
                4,  // H (Hide)
                46, // M (Minimize)
                45, // N (New)
                31, // O (Open)
                35, // P (Print)
                3,  // F (Find)
                17, // T (New Tab)
                15, // R (Reload)
                48, // Tab (App Switcher)
                49, // Space (Spotlight)
                50, // ` (Cycle Windows)
                43, // , (Settings)
                53, // Esc
            ]
            if cmdReserved.contains(keyCode) { return true }
        }

        // Command + Shift + system keys (Screenshots, Redo, Logout)
        if families == [.command, .shift] {
            let cmdShiftReserved: Set<UInt16> = [
                20, // 3 (Screenshot)
                21, // 4 (Selection Screenshot)
                23, // 5 (Screenshot Toolbar)
                12, // Q (Log Out)
                6,  // Z (Redo)
            ]
            if cmdShiftReserved.contains(keyCode) { return true }
        }

        // Command + Option + Esc (Force Quit) / H (Hide Others)
        if families == [.command, .option] && (keyCode == 53 || keyCode == 4) {
            return true
        }

        // Command + Control + Q (Lock Screen)
        if families == [.command, .control] && keyCode == 12 {
            return true
        }

        // Control + Space (Input Source Switch)
        if families == [.control] && keyCode == 49 {
            return true
        }

        return false
    }
}

// MARK: - Key Catalog

enum KeyCatalog {
    struct Entry: Sendable {
        let keyCode: UInt16
        let storage: String
        let display: String
        let aliases: [String]
    }

    static let entries: [Entry] = [
        // Special keys
        Entry(keyCode: 49, storage: "space", display: "Space", aliases: []),
        Entry(keyCode: 36, storage: "return", display: "Return", aliases: ["enter"]),
        Entry(keyCode: 48, storage: "tab", display: "Tab", aliases: []),
        Entry(keyCode: 53, storage: "escape", display: "Esc", aliases: ["esc"]),
        Entry(keyCode: 51, storage: "delete", display: "Delete", aliases: ["backspace"]),
        Entry(keyCode: 117, storage: "forward_delete", display: "Fwd Del", aliases: ["fwddelete"]),
        Entry(keyCode: 123, storage: "left", display: "←", aliases: ["leftarrow"]),
        Entry(keyCode: 124, storage: "right", display: "→", aliases: ["rightarrow"]),
        Entry(keyCode: 125, storage: "down", display: "↓", aliases: ["downarrow"]),
        Entry(keyCode: 126, storage: "up", display: "↑", aliases: ["uparrow"]),
        Entry(keyCode: 115, storage: "home", display: "Home", aliases: []),
        Entry(keyCode: 119, storage: "end", display: "End", aliases: []),
        Entry(keyCode: 116, storage: "page_up", display: "Page Up", aliases: ["pageup"]),
        Entry(keyCode: 121, storage: "page_down", display: "Page Down", aliases: ["pagedown"]),

        // Letters
        Entry(keyCode: 0, storage: "a", display: "A", aliases: []),
        Entry(keyCode: 11, storage: "b", display: "B", aliases: []),
        Entry(keyCode: 8, storage: "c", display: "C", aliases: []),
        Entry(keyCode: 2, storage: "d", display: "D", aliases: []),
        Entry(keyCode: 14, storage: "e", display: "E", aliases: []),
        Entry(keyCode: 3, storage: "f", display: "F", aliases: []),
        Entry(keyCode: 5, storage: "g", display: "G", aliases: []),
        Entry(keyCode: 4, storage: "h", display: "H", aliases: []),
        Entry(keyCode: 34, storage: "i", display: "I", aliases: []),
        Entry(keyCode: 38, storage: "j", display: "J", aliases: []),
        Entry(keyCode: 40, storage: "k", display: "K", aliases: []),
        Entry(keyCode: 37, storage: "l", display: "L", aliases: []),
        Entry(keyCode: 46, storage: "m", display: "M", aliases: []),
        Entry(keyCode: 45, storage: "n", display: "N", aliases: []),
        Entry(keyCode: 31, storage: "o", display: "O", aliases: []),
        Entry(keyCode: 35, storage: "p", display: "P", aliases: []),
        Entry(keyCode: 12, storage: "q", display: "Q", aliases: []),
        Entry(keyCode: 15, storage: "r", display: "R", aliases: []),
        Entry(keyCode: 1, storage: "s", display: "S", aliases: []),
        Entry(keyCode: 17, storage: "t", display: "T", aliases: []),
        Entry(keyCode: 32, storage: "u", display: "U", aliases: []),
        Entry(keyCode: 9, storage: "v", display: "V", aliases: []),
        Entry(keyCode: 13, storage: "w", display: "W", aliases: []),
        Entry(keyCode: 7, storage: "x", display: "X", aliases: []),
        Entry(keyCode: 16, storage: "y", display: "Y", aliases: []),
        Entry(keyCode: 6, storage: "z", display: "Z", aliases: []),

        // Digits
        Entry(keyCode: 29, storage: "0", display: "0", aliases: []),
        Entry(keyCode: 18, storage: "1", display: "1", aliases: []),
        Entry(keyCode: 19, storage: "2", display: "2", aliases: []),
        Entry(keyCode: 20, storage: "3", display: "3", aliases: []),
        Entry(keyCode: 21, storage: "4", display: "4", aliases: []),
        Entry(keyCode: 23, storage: "5", display: "5", aliases: []),
        Entry(keyCode: 22, storage: "6", display: "6", aliases: []),
        Entry(keyCode: 26, storage: "7", display: "7", aliases: []),
        Entry(keyCode: 28, storage: "8", display: "8", aliases: []),
        Entry(keyCode: 25, storage: "9", display: "9", aliases: []),

        // Punctuation
        Entry(keyCode: 27, storage: "minus", display: "-", aliases: ["-"]),
        Entry(keyCode: 24, storage: "equal", display: "=", aliases: ["="]),
        Entry(keyCode: 33, storage: "left_bracket", display: "[", aliases: ["["]),
        Entry(keyCode: 30, storage: "right_bracket", display: "]", aliases: ["]"]),
        Entry(keyCode: 42, storage: "backslash", display: "\\", aliases: ["\\"]),
        Entry(keyCode: 41, storage: "semicolon", display: ";", aliases: [";"]),
        Entry(keyCode: 39, storage: "quote", display: "'", aliases: ["'"]),
        Entry(keyCode: 43, storage: "comma", display: ",", aliases: [","]),
        Entry(keyCode: 47, storage: "period", display: ".", aliases: ["."]),
        Entry(keyCode: 44, storage: "slash", display: "/", aliases: ["/"]),
        Entry(keyCode: 50, storage: "grave", display: "`", aliases: ["`", "backtick"]),

        // Function keys
        Entry(keyCode: 122, storage: "f1", display: "F1", aliases: []),
        Entry(keyCode: 120, storage: "f2", display: "F2", aliases: []),
        Entry(keyCode: 99, storage: "f3", display: "F3", aliases: []),
        Entry(keyCode: 118, storage: "f4", display: "F4", aliases: []),
        Entry(keyCode: 96, storage: "f5", display: "F5", aliases: []),
        Entry(keyCode: 97, storage: "f6", display: "F6", aliases: []),
        Entry(keyCode: 98, storage: "f7", display: "F7", aliases: []),
        Entry(keyCode: 100, storage: "f8", display: "F8", aliases: []),
        Entry(keyCode: 101, storage: "f9", display: "F9", aliases: []),
        Entry(keyCode: 109, storage: "f10", display: "F10", aliases: []),
        Entry(keyCode: 103, storage: "f11", display: "F11", aliases: []),
        Entry(keyCode: 111, storage: "f12", display: "F12", aliases: []),
        Entry(keyCode: 105, storage: "f13", display: "F13", aliases: []),
        Entry(keyCode: 107, storage: "f14", display: "F14", aliases: []),
        Entry(keyCode: 113, storage: "f15", display: "F15", aliases: []),
        Entry(keyCode: 106, storage: "f16", display: "F16", aliases: []),
        Entry(keyCode: 64, storage: "f17", display: "F17", aliases: []),
        Entry(keyCode: 79, storage: "f18", display: "F18", aliases: []),
        Entry(keyCode: 80, storage: "f19", display: "F19", aliases: []),
        Entry(keyCode: 90, storage: "f20", display: "F20", aliases: []),
    ]

    static let functionKeyCodes: Set<UInt16> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109,
        103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
    ]

    /// Keys where macOS sets `.function` implicitly even without holding `Fn`.
    static let implicitFnKeyCodes: Set<UInt16> = functionKeyCodes.union([
        115, 116, 117, 119, 121, 123, 124, 125, 126,
    ])

    private static let byKeyCode: [UInt16: Entry] = {
        Dictionary(uniqueKeysWithValues: entries.map { ($0.keyCode, $0) })
    }()

    private static let byToken: [String: UInt16] = {
        var map: [String: UInt16] = [:]
        for entry in entries {
            map[entry.storage] = entry.keyCode
            for alias in entry.aliases {
                map[alias] = entry.keyCode
            }
        }
        return map
    }()

    static func displayName(for keyCode: UInt16) -> String {
        byKeyCode[keyCode]?.display ?? "Key \(keyCode)"
    }

    static func storageName(for keyCode: UInt16) -> String {
        byKeyCode[keyCode]?.storage ?? "key\(keyCode)"
    }

    static func parseKey(_ token: String) -> ShortcutKey? {
        let lower = token.lowercased()
        if let code = byToken[lower] {
            return .key(code)
        }
        if lower == "middle_click" || lower == "mouse3" {
            return .mouseButton(2)
        }
        if lower.hasPrefix("mouse"), let num = Int(lower.dropFirst(5)), num >= 3 {
            return .mouseButton(num - 1)
        }
        if lower.hasPrefix("key"), let code = UInt16(lower.dropFirst(3)) {
            return .key(code)
        }
        return nil
    }
}

// MARK: - Runtime Hotkey Matcher

/// Pure, unit-testable state machine that matches live keyboard & mouse events
/// against a list of configured `Shortcut`s.
///
/// - **Combo shortcuts** (`Modifier(s) + Key`, standalone `F1–F20`) fire on
///   non-repeat `keyDown` when active modifiers match exactly.
/// - **Extra mouse shortcuts** (`Middle Click`, `Mouse 4`, …) fire on
///   `otherMouseDown` when active modifiers match exactly.
/// - **Modifier-only shortcuts** (`Fn`, `Left Cmd`, `Fn + Left Option`) fire
///   on clean tap release: the target modifier(s) must be pressed and then
///   fully released without pressing any non-modifier key or extra modifier.
///   Staggered release of multi-modifier chords (`Fn` then `Left Option`) is
///   handled via subset tracking so releasing keys slightly apart still triggers.
struct ShortcutMatcher: Sendable {
    let shortcuts: [Shortcut]

    private var armedModifierShortcut: Shortcut?
    private var modifierGestureTainted = false

    init(shortcuts: [Shortcut]) {
        self.shortcuts = shortcuts
    }

    /// Process a `.keyDown` event. Returns `true` if a shortcut triggered.
    mutating func handleKeyDown(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        isRepeat: Bool
    ) -> Bool {
        // Any non-modifier keypress taints an in-progress modifier-only tap
        // (so `Left Cmd + C` never fires a `Left Cmd` shortcut).
        if armedModifierShortcut != nil || !ModifierKey.activeModifiers(from: modifierFlags).isEmpty {
            armedModifierShortcut = nil
            modifierGestureTainted = true
        }

        guard !isRepeat else { return false }

        let key = ShortcutKey.key(keyCode)
        for shortcut in shortcuts where shortcut.key == key {
            let ignoreFn = key.setsImplicitFnFlag && !shortcut.modifiers.contains(.fn)
            let held = ModifierKey.activeModifiers(from: modifierFlags, ignoreImplicitFn: ignoreFn)
            if shortcut.matches(heldModifiers: held) {
                return true
            }
        }
        return false
    }

    /// Process a `.flagsChanged` event. Returns `true` if a modifier-only
    /// shortcut completed a clean tap-release.
    mutating func handleFlagsChanged(modifierFlags: NSEvent.ModifierFlags) -> Bool {
        let held = ModifierKey.activeModifiers(from: modifierFlags)

        if held.isEmpty {
            let shouldFire = (armedModifierShortcut != nil) && !modifierGestureTainted
            armedModifierShortcut = nil
            modifierGestureTainted = false
            return shouldFire
        }

        guard !modifierGestureTainted else { return false }

        // Check if the current held set matches any configured modifier-only shortcut.
        if let exact = shortcuts.first(where: { $0.isModifierOnly && $0.matches(heldModifiers: held) }) {
            // Upgrade armed shortcut if we haven't armed one yet, or if the user added
            // another modifier to reach a larger configured chord (e.g. `Fn` → `Fn + Left Option`).
            if armedModifierShortcut == nil || held.count >= armedModifierShortcut!.modifiers.count {
                armedModifierShortcut = exact
            }
            return false
        }

        if let armed = armedModifierShortcut {
            // If the user is simply releasing keys of an already-armed multi-modifier chord
            // one at a time, stay armed until all modifiers are released.
            if armed.isSubset(heldModifiers: held) {
                return false
            }
            // Otherwise an extra unrelated modifier was pressed — disarm & taint.
            armedModifierShortcut = nil
            modifierGestureTainted = true
            return false
        }

        // Not armed yet: stay untainted only if `held` is a prefix/subset of at least
        // one configured modifier-only shortcut (e.g. holding `Fn` on the way to `Fn + Left Option`).
        let couldLeadToModifierShortcut = shortcuts.contains {
            $0.isModifierOnly && $0.isSubset(heldModifiers: held)
        }
        if !couldLeadToModifierShortcut {
            modifierGestureTainted = true
        }

        return false
    }

    /// Process an `.otherMouseDown` event (middle/side mouse buttons).
    /// Returns `true` if a mouse-button shortcut triggered.
    mutating func handleOtherMouseDown(
        buttonNumber: Int,
        modifierFlags: NSEvent.ModifierFlags
    ) -> Bool {
        guard buttonNumber >= 2 else { return false }

        if armedModifierShortcut != nil || !ModifierKey.activeModifiers(from: modifierFlags).isEmpty {
            armedModifierShortcut = nil
            modifierGestureTainted = true
        }

        let key = ShortcutKey.mouseButton(buttonNumber)
        let held = ModifierKey.activeModifiers(from: modifierFlags)
        return shortcuts.contains { $0.key == key && $0.matches(heldModifiers: held) }
    }

    /// Disarm any pending modifier-only tap (e.g., if the user clicks a mouse
    /// button while holding `Left Cmd`, like Cmd+Click to open a link).
    mutating func handlePrimaryOrSecondaryMouseDown(modifierFlags: NSEvent.ModifierFlags) {
        if armedModifierShortcut != nil || !ModifierKey.activeModifiers(from: modifierFlags).isEmpty {
            armedModifierShortcut = nil
            modifierGestureTainted = true
        }
    }

    /// Clear transient state (called when pausing/resuming hotkey monitors).
    mutating func reset() {
        armedModifierShortcut = nil
        modifierGestureTainted = false
    }
}
