import AppKit
import Carbon.HIToolbox

/// A key plus modifiers, e.g. ⌘L or ⌃⌥Space.
///
/// `key` is a layout-aware name: the character the key types with no
/// modifiers ("l", "1", "/"), or a name for special keys ("space", "left",
/// "f5"). Storing the character rather than the hardware key code means ⌘A
/// stays ⌘A on AZERTY, QWERTZ, etc.
struct KeyCombo: Codable, Hashable, Sendable {
    var key: String
    var command = false
    var option = false
    var control = false
    var shift = false

    init(_ key: String, command: Bool = false, option: Bool = false, control: Bool = false, shift: Bool = false) {
        self.key = key
        self.command = command
        self.option = option
        self.control = control
        self.shift = shift
    }

    /// Builds a combo from a key-down event, or nil for bare modifier presses.
    init?(event: NSEvent) {
        guard let key = Self.keyName(for: event) else { return nil }
        let flags = event.modifierFlags
        self.init(key,
                  command: flags.contains(.command),
                  option: flags.contains(.option),
                  control: flags.contains(.control),
                  shift: flags.contains(.shift))
    }

    var hasModifiers: Bool { command || option || control }

    /// Display string in macOS menu style: ⌃⌥⇧⌘K.
    var displayString: String {
        var s = ""
        if control { s += "⌃" }
        if option { s += "⌥" }
        if shift { s += "⇧" }
        if command { s += "⌘" }
        return s + Self.symbol(for: key)
    }

    // MARK: Key names

    /// Special keys by hardware key code. Everything else uses its character.
    private static let specialKeys: [Int: String] = [
        kVK_Space: "space", kVK_Return: "return", kVK_ANSI_KeypadEnter: "enter", kVK_Tab: "tab",
        kVK_Delete: "delete", kVK_ForwardDelete: "forwarddelete", kVK_Escape: "escape",
        kVK_LeftArrow: "left", kVK_RightArrow: "right", kVK_UpArrow: "up", kVK_DownArrow: "down",
        kVK_Home: "home", kVK_End: "end", kVK_PageUp: "pageup", kVK_PageDown: "pagedown",
        kVK_F1: "f1", kVK_F2: "f2", kVK_F3: "f3", kVK_F4: "f4", kVK_F5: "f5", kVK_F6: "f6",
        kVK_F7: "f7", kVK_F8: "f8", kVK_F9: "f9", kVK_F10: "f10", kVK_F11: "f11", kVK_F12: "f12",
        kVK_F13: "f13", kVK_F14: "f14", kVK_F15: "f15", kVK_F16: "f16", kVK_F17: "f17",
        kVK_F18: "f18", kVK_F19: "f19",
    ]

    private static let modifierKeyCodes: Set<Int> = [
        kVK_Command, kVK_RightCommand, kVK_Shift, kVK_RightShift, kVK_Option, kVK_RightOption,
        kVK_Control, kVK_RightControl, kVK_CapsLock, kVK_Function,
    ]

    static func keyName(for event: NSEvent) -> String? {
        let code = Int(event.keyCode)
        if let name = specialKeys[code] { return name }
        if modifierKeyCodes.contains(code) { return nil }
        // The character this key types with no modifiers in the current layout.
        guard let chars = event.characters(byApplyingModifiers: []), !chars.isEmpty else { return nil }
        return chars.lowercased()
    }

    private static func symbol(for key: String) -> String {
        switch key {
        case "space": "Space"
        case "return": "↩"
        case "enter": "⌤"
        case "tab": "⇥"
        case "delete": "⌫"
        case "forwarddelete": "⌦"
        case "escape": "⎋"
        case "left": "←"
        case "right": "→"
        case "up": "↑"
        case "down": "↓"
        case "home": "↖"
        case "end": "↘"
        case "pageup": "⇞"
        case "pagedown": "⇟"
        default: key.uppercased()
        }
    }

    // MARK: Carbon (global hot keys)

    /// Carbon modifier mask for `RegisterEventHotKey`.
    var carbonModifiers: UInt32 {
        var m: UInt32 = 0
        if command { m |= UInt32(cmdKey) }
        if option { m |= UInt32(optionKey) }
        if control { m |= UInt32(controlKey) }
        if shift { m |= UInt32(shiftKey) }
        return m
    }

    /// Hardware key code for this key in the current keyboard layout.
    var carbonKeyCode: UInt32? {
        if let code = Self.specialKeys.first(where: { $0.value == key })?.key { return UInt32(code) }
        return Self.keyCodeForCharacter()[key].map(UInt32.init)
    }

    /// Maps each character of the current layout to its key code by asking
    /// the layout what every key types.
    private static func keyCodeForCharacter() -> [String: Int] {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layoutPointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return [:] }
        let layoutData = Unmanaged<CFData>.fromOpaque(layoutPointer).takeUnretainedValue() as Data
        var map: [String: Int] = [:]
        layoutData.withUnsafeBytes { raw in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            for code in 0..<128 {
                var deadKeyState: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var length = 0
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                                            UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                            &deadKeyState, chars.count, &length, &chars)
                guard status == noErr, length > 0 else { continue }
                let string = String(utf16CodeUnits: chars, count: length).lowercased()
                if map[string] == nil { map[string] = code }
            }
        }
        return map
    }
}
