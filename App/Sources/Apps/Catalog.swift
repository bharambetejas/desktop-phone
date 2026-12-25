import DeskCore
import UIKit

enum AppCatalog {
    static let all: [AppInfo] = [
        AppInfo(id: "files", name: "Files", symbol: "folder.fill", color: 0x2F7DE1, group: .everyday) { FilesApp() },
        AppInfo(id: "browser", name: "Browser", symbol: "globe", color: 0x1C8C7C, group: .everyday, size: .init(width: 1040, height: 660)) { BrowserApp() },
        AppInfo(id: "notes", name: "Notes", symbol: "note.text", color: 0xC98A12, group: .everyday, size: .init(width: 760, height: 520), single: true) { NotesApp() },
        AppInfo(id: "viewer", name: "Viewer", symbol: "photo.fill", color: 0xB4528A, group: .everyday) { ViewerApp() },
        AppInfo(id: "calculator", name: "Calculator", symbol: "plus.forwardslash.minus", color: 0x5D6675, group: .everyday, size: .init(width: 330, height: 470)) { CalculatorApp() },
        AppInfo(id: "settings", name: "Settings", symbol: "gearshape.fill", color: 0x6B7280, group: .everyday, size: .init(width: 700, height: 560), single: true) { SettingsApp() },
        AppInfo(id: "editor", name: "Code", symbol: "chevron.left.forwardslash.chevron.right", color: 0x7A5AC8, group: .development, size: .init(width: 1000, height: 640)) { EditorApp() },
        AppInfo(id: "terminal", name: "Terminal", symbol: "terminal.fill", color: 0x30353E, group: .development, size: .init(width: 900, height: 560), single: true) { LinuxApp() },
        AppInfo(id: "ssh", name: "SSH", symbol: "network", color: 0x4A5568, group: .development, size: .init(width: 820, height: 520)) { TerminalApp() },
        AppInfo(id: "git", name: "Git", symbol: "arrow.triangle.branch", color: 0xD0532F, group: .development, size: .init(width: 900, height: 600)) { GitApp() },
        AppInfo(id: "runner", name: "Runner", symbol: "play.fill", color: 0x2E8B45, group: .development, size: .init(width: 860, height: 560)) { RunnerApp() },
        AppInfo(id: "server", name: "Web Preview", symbol: "network", color: 0x1F7FA8, group: .development, size: .init(width: 960, height: 620)) { ServerApp() },
        AppInfo(id: "api", name: "API Client", symbol: "arrow.up.arrow.down", color: 0xA04A9C, group: .development, size: .init(width: 900, height: 600)) { APIApp() },
        AppInfo(id: "sftp", name: "Remote Files", symbol: "externaldrive.connected.to.line.below.fill", color: 0x3D6FA5, group: .development) { SFTPApp() },
        AppInfo(id: "vm", name: "Virtual Machines", symbol: "desktopcomputer", color: 0x4B5FBF, group: .machines, size: .init(width: 860, height: 640), restorable: false) { VMApp() },
        AppInfo(id: "vnc", name: "Remote Desktop", symbol: "display", color: 0x2A8F9E, group: .machines, size: .init(width: 1040, height: 660), restorable: false) { VNCApp() },
    ]
    static func info(_ id: String) -> AppInfo? { all.first { $0.id == id } }
    static func app(for u: URL) -> String {
        if Files.isFolder(u) { return "files" }
        switch Files.symbol(u) {
        case "photo", "film", "music.note", "doc.richtext": return "viewer"
        case "opticaldisc": return "vm"
        default: return "editor"
        }
    }
}
