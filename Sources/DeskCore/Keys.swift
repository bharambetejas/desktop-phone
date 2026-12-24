import Foundation

public struct KeyModifiers: OptionSet, Codable, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let shift = KeyModifiers(rawValue: 1), control = KeyModifiers(rawValue: 2)
    public static let option = KeyModifiers(rawValue: 4), command = KeyModifiers(rawValue: 8)
}

/// A key identified by USB HID usage, which is what UIKit reports, plus the text it produced.
public struct KeyPress: Sendable, Equatable {
    public var code: KeyCode
    public var characters: String
    public var modifiers: KeyModifiers
    public init(_ code: KeyCode, _ characters: String = "", _ modifiers: KeyModifiers = []) {
        self.code = code; self.characters = characters; self.modifiers = modifiers
    }
    /// Text to insert, or nil when this is a shortcut or a non-printing key.
    public var text: String? {
        guard modifiers.isDisjoint(with: [.command, .control]), !characters.isEmpty, code.isPrinting else { return nil }
        return characters
    }
}

public struct KeyCode: RawRepresentable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    init(_ v: Int) { rawValue = v }

    public static let enter = KeyCode(0x28), escape = KeyCode(0x29), backspace = KeyCode(0x2A), tab = KeyCode(0x2B)
    public static let space = KeyCode(0x2C), delete = KeyCode(0x4C), home = KeyCode(0x4A), end = KeyCode(0x4D)
    public static let pageUp = KeyCode(0x4B), pageDown = KeyCode(0x4E), insert = KeyCode(0x49)
    public static let right = KeyCode(0x4F), left = KeyCode(0x50), down = KeyCode(0x51), up = KeyCode(0x52)
    public static let unknown = KeyCode(0)
    public static func letter(_ c: Character) -> KeyCode { KeyCode(0x04 + Int(c.asciiValue ?? 97) - 97) }
    public static func digit(_ n: Int) -> KeyCode { KeyCode(n == 0 ? 0x27 : 0x1D + n) }
    public static func function(_ n: Int) -> KeyCode { KeyCode(0x39 + n) }

    var isPrinting: Bool {
        (0x04...0x27).contains(rawValue) || (0x2C...0x38).contains(rawValue)
            || (0x54...0x57).contains(rawValue) || (0x59...0x64).contains(rawValue) || rawValue == 0
    }

    /// DOM `KeyboardEvent.code` name.
    public var domCode: String {
        let v = rawValue
        switch v {
        case 0x04...0x1D: return "Key" + String(UnicodeScalar(UInt8(65 + v - 4)))
        case 0x1E...0x26: return "Digit\(v - 0x1D)"
        case 0x27: return "Digit0"
        case 0x3A...0x45: return "F\(v - 0x39)"
        default: return Self.names[v]?.0 ?? ""
        }
    }

    /// DOM `KeyboardEvent.key` for non-printing keys.
    public var domKey: String? {
        if (0x3A...0x45).contains(rawValue) { return domCode }
        return Self.names[rawValue]?.1
    }

    private static let names: [Int: (String, String?)] = [
        0x28: ("Enter", "Enter"), 0x29: ("Escape", "Escape"), 0x2A: ("Backspace", "Backspace"), 0x2B: ("Tab", "Tab"),
        0x2C: ("Space", nil), 0x2D: ("Minus", nil), 0x2E: ("Equal", nil), 0x2F: ("BracketLeft", nil),
        0x30: ("BracketRight", nil), 0x31: ("Backslash", nil), 0x33: ("Semicolon", nil), 0x34: ("Quote", nil),
        0x35: ("Backquote", nil), 0x36: ("Comma", nil), 0x37: ("Period", nil), 0x38: ("Slash", nil),
        0x39: ("CapsLock", "CapsLock"), 0x49: ("Insert", "Insert"), 0x4A: ("Home", "Home"), 0x4B: ("PageUp", "PageUp"),
        0x4C: ("Delete", "Delete"), 0x4D: ("End", "End"), 0x4E: ("PageDown", "PageDown"), 0x4F: ("ArrowRight", "ArrowRight"),
        0x50: ("ArrowLeft", "ArrowLeft"), 0x51: ("ArrowDown", "ArrowDown"), 0x52: ("ArrowUp", "ArrowUp"),
        0xE0: ("ControlLeft", "Control"), 0xE1: ("ShiftLeft", "Shift"), 0xE2: ("AltLeft", "Alt"), 0xE3: ("MetaLeft", "Meta"),
        0xE4: ("ControlRight", "Control"), 0xE5: ("ShiftRight", "Shift"), 0xE6: ("AltRight", "Alt"), 0xE7: ("MetaRight", "Meta"),
    ]

    /// PS/2 set-1 make code used by the PC emulator (extended keys carry an 0xE0 prefix).
    public var ps2Make: [UInt8]? {
        let v = rawValue
        if (0x04...0x1D).contains(v) {
            let t: [UInt8] = [0x1E, 0x30, 0x2E, 0x20, 0x12, 0x21, 0x22, 0x23, 0x17, 0x24, 0x25, 0x26, 0x32,
                              0x31, 0x18, 0x19, 0x10, 0x13, 0x1F, 0x14, 0x16, 0x2F, 0x11, 0x2D, 0x15, 0x2C]
            return [t[v - 4]]
        }
        if (0x1E...0x27).contains(v) { return [UInt8(v - 0x1E + 2)] }
        if (0x3A...0x43).contains(v) { return [UInt8(v - 0x3A + 0x3B)] }
        return Self.ps2[v]
    }
    public var ps2Break: [UInt8]? { ps2Make.map { $0.dropLast() + [$0.last! | 0x80] } }

    private static let ps2: [Int: [UInt8]] = [
        0x28: [0x1C], 0x29: [0x01], 0x2A: [0x0E], 0x2B: [0x0F], 0x2C: [0x39], 0x2D: [0x0C], 0x2E: [0x0D], 0x2F: [0x1A],
        0x30: [0x1B], 0x31: [0x2B], 0x33: [0x27], 0x34: [0x28], 0x35: [0x29], 0x36: [0x33], 0x37: [0x34], 0x38: [0x35],
        0x39: [0x3A], 0x44: [0x57], 0x45: [0x58], 0x49: [0xE0, 0x52], 0x4A: [0xE0, 0x47], 0x4B: [0xE0, 0x49],
        0x4C: [0xE0, 0x53], 0x4D: [0xE0, 0x4F], 0x4E: [0xE0, 0x51], 0x4F: [0xE0, 0x4D], 0x50: [0xE0, 0x4B],
        0x51: [0xE0, 0x50], 0x52: [0xE0, 0x48], 0xE0: [0x1D], 0xE1: [0x2A], 0xE2: [0x38], 0xE3: [0xE0, 0x5B],
        0xE4: [0xE0, 0x1D], 0xE5: [0x36], 0xE6: [0xE0, 0x38], 0xE7: [0xE0, 0x5C],
    ]

    /// US-layout key for text typed on the phone's on-screen keyboard.
    public static func forCharacter(_ c: Character) -> (code: KeyCode, shift: Bool)? {
        if let a = c.asciiValue {
            if (97...122).contains(a) { return (KeyCode(Int(a) - 93), false) }
            if (65...90).contains(a) { return (KeyCode(Int(a) - 61), true) }
            if (48...57).contains(a) { return (.digit(Int(a) - 48), false) }
        }
        if c == "\n" { return (.enter, false) }
        if c == "\t" { return (.tab, false) }
        if let i = ")!@#$%^&*(".firstIndex(of: c) { return (.digit(")!@#$%^&*(".distance(from: ")!@#$%^&*(".startIndex, to: i)), true) }
        let codes = [0x2C, 0x2D, 0x2E, 0x2F, 0x30, 0x31, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38]
        for (set, shift) in [(Array(" -=[]\\;'`,./"), false), (Array("\u{0}_+{}|:\"~<>?"), true)] {
            if let i = set.firstIndex(of: c) { return (KeyCode(codes[i]), shift) }
        }
        return nil
    }
}

/// Encodes keys as the byte sequences an xterm-compatible shell expects.
public enum TerminalKeys {
    public static func encode(_ k: KeyPress, applicationCursor: Bool = false) -> [UInt8]? {
        let mod = 1 + (k.modifiers.contains(.shift) ? 1 : 0) + (k.modifiers.contains(.option) ? 2 : 0) + (k.modifiers.contains(.control) ? 4 : 0)
        func csi(_ s: String) -> [UInt8] { Array("\u{1B}[\(s)".utf8) }
        func letter(_ c: String) -> [UInt8] {
            if mod > 1 { return csi("1;\(mod)\(c)") }
            return applicationCursor ? Array("\u{1B}O\(c)".utf8) : csi(c)
        }
        func tilde(_ n: Int) -> [UInt8] { csi(mod > 1 ? "\(n);\(mod)~" : "\(n)~") }
        if k.modifiers.contains(.command) { return nil }
        switch k.code {
        case .enter: return [13]
        case .escape: return [27]
        case .backspace: return k.modifiers.contains(.option) ? [27, 127] : [127]
        case .tab: return k.modifiers.contains(.shift) ? csi("Z") : [9]
        case .up: return letter("A")
        case .down: return letter("B")
        case .right: return letter("C")
        case .left: return letter("D")
        case .home: return letter("H")
        case .end: return letter("F")
        case .insert: return tilde(2)
        case .delete: return tilde(3)
        case .pageUp: return tilde(5)
        case .pageDown: return tilde(6)
        default: break
        }
        if (0x3A...0x45).contains(k.code.rawValue) {
            let n = k.code.rawValue - 0x39
            if n <= 4 { return Array("\u{1B}O\(["P", "Q", "R", "S"][n - 1])".utf8) }
            return tilde([15, 17, 18, 19, 20, 21, 23, 24][n - 5])
        }
        if k.modifiers.contains(.control) {
            if (0x04...0x1D).contains(k.code.rawValue) { return [UInt8(k.code.rawValue - 3)] }
            switch k.code.domCode {
            case "Space", "Digit2": return [0]
            case "BracketLeft": return [27]
            case "Backslash": return [28]
            case "BracketRight": return [29]
            case "Slash", "Minus": return [31]
            default: return nil
            }
        }
        guard !k.characters.isEmpty, k.code.isPrinting else { return nil }
        return (k.modifiers.contains(.option) && k.characters.utf8.count == 1 ? [27] : []) + Array(k.characters.utf8)
    }
}
