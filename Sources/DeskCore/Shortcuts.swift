import Foundation

public enum DesktopCommand: Equatable, Sendable {
    case launcher, switcherNext, switcherPrevious, closeWindow, minimize, toggleMaximize, showDesktop
    case snap(ResizeEdge), nextSpace, previousSpace, newSpace, openFiles, openTerminal
}

/// iOS keeps Cmd-Tab, Cmd-Space and Cmd-H for itself, so desktop shortcuts use Option and Control.
public enum Shortcuts {
    public static let table: [(keys: String, press: KeyPress, command: DesktopCommand)] = [
        ("⌥ Space", KeyPress(.space, "", .option), .launcher),
        ("⌥ Tab", KeyPress(.tab, "", .option), .switcherNext),
        ("⌥⇧ Tab", KeyPress(.tab, "", [.option, .shift]), .switcherPrevious),
        ("⌥ F4", KeyPress(.function(4), "", .option), .closeWindow),
        ("⌃⌥ W", KeyPress(.letter("w"), "", [.control, .option]), .closeWindow),
        ("⌃⌥ M", KeyPress(.letter("m"), "", [.control, .option]), .minimize),
        ("⌃⌥ Return", KeyPress(.enter, "", [.control, .option]), .toggleMaximize),
        ("⌃⌥ D", KeyPress(.letter("d"), "", [.control, .option]), .showDesktop),
        ("⌃⌥ ←", KeyPress(.left, "", [.control, .option]), .snap(.left)),
        ("⌃⌥ →", KeyPress(.right, "", [.control, .option]), .snap(.right)),
        ("⌃⌥ ↑", KeyPress(.up, "", [.control, .option]), .snap(.top)),
        ("⌃⌥ ↓", KeyPress(.down, "", [.control, .option]), .snap(.bottom)),
        ("⌃⌥ N", KeyPress(.letter("n"), "", [.control, .option]), .newSpace),
        ("⌃⌥ ]", KeyPress(KeyCode(rawValue: 0x30), "", [.control, .option]), .nextSpace),
        ("⌃⌥ [", KeyPress(KeyCode(rawValue: 0x2F), "", [.control, .option]), .previousSpace),
        ("⌃⌥ E", KeyPress(.letter("e"), "", [.control, .option]), .openFiles),
        ("⌃⌥ T", KeyPress(.letter("t"), "", [.control, .option]), .openTerminal),
    ]
    public static func command(for k: KeyPress) -> DesktopCommand? {
        table.first { $0.press.code == k.code && $0.press.modifiers == k.modifiers }?.command
    }
}
