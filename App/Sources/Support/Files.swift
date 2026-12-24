import DeskCore
import UIKit
import UniformTypeIdentifiers

/// The desktop's home folder. It is the app's Documents folder, so it also appears in the iOS Files app.
enum Files {
    static let fm = FileManager.default
    #if targetEnvironment(macCatalyst)
    // The Mac preview is not sandboxed, so keep it out of the developer's real Documents and Library.
    private static let base: URL = {
        let u = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DESKPHONE_HOME"] ?? NSTemporaryDirectory() + "DeskPhonePreview", isDirectory: true)
        try? FileManager.default.createDirectory(at: u.appendingPathComponent("Home"), withIntermediateDirectories: true)
        return u.resolvingSymlinksInPath()
    }()
    static let home = base.appendingPathComponent("Home", isDirectory: true)
    static let library = base
    #else
    static let home = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath()
    static let library = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    #endif
    static let trash = library.appendingPathComponent("Trash", isDirectory: true)
    static let changed = Notification.Name("DeskFilesChanged")
    static var projects: URL { home.appendingPathComponent("Projects", isDirectory: true) }
    static var downloads: URL { home.appendingPathComponent("Downloads", isDirectory: true) }
    static var notes: URL { home.appendingPathComponent("Notes", isDirectory: true) }
    static var machines: URL { home.appendingPathComponent("Virtual Machines", isDirectory: true) }

    static func prepare() { for d in [projects, downloads, notes, machines, trash] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) } }
    static func touch() { NotificationCenter.default.post(name: changed, object: nil) }

    static func relative(_ u: URL) -> String {
        let p = u.resolvingSymlinksInPath().path, h = home.path
        return p == h ? "" : p.hasPrefix(h + "/") ? String(p.dropFirst(h.count + 1)) : p
    }
    static func url(_ rel: String) -> URL { rel.hasPrefix("/") ? URL(fileURLWithPath: rel) : rel.isEmpty ? home : home.appendingPathComponent(rel) }
    static func isFolder(_ u: URL) -> Bool { (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false }
    static func size(_ u: URL) -> Int { (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }

    static func list(_ u: URL, hidden: Bool = false) -> [URL] {
        // iOS reports children under /private/var even when asked about /var; keep the spelling the caller used so paths compare equal.
        ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey], options: hidden ? [] : .skipsHiddenFiles)) ?? [])
            .map { u.appendingPathComponent($0.lastPathComponent, isDirectory: $0.hasDirectoryPath) }
            .sorted { a, b in let x = isFolder(a), y = isFolder(b); return x != y ? x : a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending }
    }
    static func search(_ q: String, in root: URL = home, limit: Int) -> [URL] {
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [URL] = [], seen = 0
        for case let u as URL in e {
            seen += 1; if seen > 20000 || out.count >= limit { break }
            if u.lastPathComponent == "node_modules" { e.skipDescendants(); continue }
            if u.lastPathComponent.localizedCaseInsensitiveContains(q) { out.append(u.path.hasPrefix("/private/") && !root.path.hasPrefix("/private/") ? URL(fileURLWithPath: String(u.path.dropFirst(8)), isDirectory: u.hasDirectoryPath) : u) }
        }
        return out
    }
    static func free(_ name: String, in dir: URL) -> URL { dir.appendingPathComponent(FileNames.unique(name) { fm.fileExists(atPath: dir.appendingPathComponent($0).path) }) }

    @discardableResult static func importFile(_ u: URL, to dir: URL = downloads) throws -> URL {
        let scoped = u.startAccessingSecurityScopedResource(); defer { if scoped { u.stopAccessingSecurityScopedResource() } }
        let to = free(u.lastPathComponent, in: dir); try fm.copyItem(at: u, to: to); touch(); return to
    }
    static func moveToTrash(_ u: URL) throws { try fm.moveItem(at: u, to: free(u.lastPathComponent, in: trash)); touch() }

    static func symbol(_ u: URL) -> String {
        if isFolder(u) { return "folder.fill" }
        switch u.pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "svg": return "photo"
        case "mp4", "mov", "m4v": return "film"
        case "mp3", "m4a", "wav", "aac": return "music.note"
        case "pdf": return "doc.richtext"
        case "iso", "img", "bin", "qcow2": return "opticaldisc"
        case "zip", "gz", "tar": return "doc.zipper"
        case "md", "txt", "rtf": return "doc.text"
        case let e where code.contains(e): return "chevron.left.forwardslash.chevron.right"
        default: return "doc"
        }
    }
    static let code: Set<String> = ["swift", "js", "mjs", "cjs", "ts", "tsx", "jsx", "py", "html", "htm", "css", "scss", "json", "c", "h", "cpp", "hpp", "cc", "rs", "go", "java", "kt", "rb", "sh", "yml", "yaml", "toml", "xml", "vue", "sql"]

    /// Shows the iOS document picker on the phone, since it cannot run on the external display.
    static func pick(_ types: [UTType] = [.item], multiple: Bool = true, _ done: @escaping ([URL]) -> Void) {
        guard let host = Desktop.shared.phone else { return }
        let p = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false); p.allowsMultipleSelection = multiple
        let d = PickerDelegate(done); p.delegate = d; objc_setAssociatedObject(p, &PickerDelegate.key, d, .OBJC_ASSOCIATION_RETAIN)
        host.present(p, animated: true); Desktop.shared.toast("Choose a file on your phone", symbol: "iphone")
    }
    static func share(_ urls: [URL]) {
        guard let host = Desktop.shared.phone else { return }
        let a = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        a.popoverPresentationController?.sourceView = host.view
        host.present(a, animated: true); Desktop.shared.toast("Continue on your phone", symbol: "iphone")
    }
}
private final class PickerDelegate: NSObject, UIDocumentPickerDelegate {
    static var key = 0
    let done: ([URL]) -> Void
    init(_ d: @escaping ([URL]) -> Void) { done = d }
    func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt u: [URL]) { done(u) }
}

/// Passwords and keys. Readable only while this device is unlocked, never synced or backed up elsewhere.
enum Secrets {
    #if targetEnvironment(macCatalyst)
    // The unsigned Mac preview has no keychain access; nothing it stores outlives the process.
    private static var memory: [String: Data] = [:]
    static func get(_ k: String) -> Data? { memory[k] }
    @discardableResult static func set(_ k: String, _ v: Data?) -> Bool { memory[k] = v; return true }
    #else
    private static func query(_ k: String) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "DeskPhone", kSecAttrAccount: k] }
    static func get(_ k: String) -> Data? {
        var q = query(k); q[kSecReturnData] = true; var r: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess ? r as? Data : nil
    }
    @discardableResult static func set(_ k: String, _ v: Data?) -> Bool {
        SecItemDelete(query(k) as CFDictionary)
        guard let v else { return true }
        var q = query(k); q[kSecValueData] = v; q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
    #endif
    static func string(_ k: String) -> String? { get(k).map { String(decoding: $0, as: UTF8.self) } }
    static func set(_ k: String, _ v: String) { set(k, v.isEmpty ? nil : Data(v.utf8)) }
}

/// Small Codable lists such as saved hosts and machines.
struct Store<T: Codable> {
    let key: String
    func load() -> [T] { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([T].self, from: $0) } ?? [] }
    func save(_ v: [T]) { UserDefaults.standard.set(try? JSONEncoder().encode(v), forKey: key) }
}
