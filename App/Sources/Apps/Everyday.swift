import AVKit
import DeskCore
import PDFKit
import UIKit
import WebKit

// MARK: Files

final class FilesApp: DeskApp {
    private var folder = Files.home, back: [URL] = [], forward: [URL] = []
    private let list = ListView(empty: "This folder is empty"), places = ListView(), search = DeskField("Search this folder"), path = label("", size: 13, color: Theme.dim), footer = label("", size: 12, color: Theme.faint)
    private var showHidden = false
    private static var clipboard: (urls: [URL], cut: Bool) = ([], false)

    override init(frame: CGRect) {
        super.init(frame: frame)
        path.lineBreakMode = .byTruncatingHead
        search.width(190)
        let bar = toolbar([DeskButton(symbol: "chevron.left", help: "Back") { [weak self] in self?.history(-1) }, DeskButton(symbol: "chevron.right", help: "Forward") { [weak self] in self?.history(1) },
                           DeskButton(symbol: "arrow.up", help: "Up one folder") { [weak self] in self?.up() }, path, spacer(), search,
                           DeskButton(symbol: "folder.badge.plus", help: "New folder") { [weak self] in self?.newFolder() },
                           DeskButton(symbol: "square.and.arrow.down", help: "Import from iPhone") { [weak self] in self?.importFiles() }])
        places.singleClickOpens = true; places.width(170); places.backgroundColor = Theme.panel
        places.rows = [("Home", "house", Files.home), ("Projects", "hammer", Files.projects), ("Downloads", "arrow.down.circle", Files.downloads), ("Notes", "note.text", Files.notes), ("Virtual Machines", "desktopcomputer", Files.machines), ("Trash", "trash", Files.trash)]
            .map { ListRow(id: $0.2.path, title: $0.0, symbol: $0.1, tint: Theme.accent) }
        places.onOpen = { [weak self] r in self?.go(URL(fileURLWithPath: r.id)) }
        let foot = stack(.horizontal, [footer], insets: .init(top: 4, left: 12, bottom: 5, right: 12))
        pin(stack(.vertical, [bar, stack(.horizontal, [places, list], spacing: 0), foot], spacing: 0))
        list.onOpen = { [weak self] r in self?.open(URL(fileURLWithPath: r.id)) }
        list.onMenu = { [weak self] _ in self?.menu() ?? [] }
        list.onKey = { [weak self] k in self?.listKey(k) ?? false }
        list.onSelect = { [weak self] _ in self?.updateFooter() }
        search.onChange = { [weak self] _ in self?.reload() }
        keyTarget = list
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: Files.changed, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func opened(_ a: String?) { go(a.map(Files.url) ?? Files.home, record: false) }

    private var inTrash: Bool { folder.path.hasPrefix(Files.trash.path) }
    private func go(_ u: URL, record: Bool = true) {
        if record { back.append(folder); forward = [] }
        folder = Files.isFolder(u) ? u : Files.home; search.text = ""
        reload(); setTitle(folder == Files.home ? "Home" : folder.lastPathComponent); setArgument(Files.relative(folder))
    }
    private func history(_ d: Int) {
        if d < 0, let u = back.popLast() { forward.append(folder); go(u, record: false) } else if d > 0, let u = forward.popLast() { back.append(folder); go(u, record: false) }
    }
    private func up() { if folder != Files.home, folder != Files.trash { go(folder.deletingLastPathComponent()) } }

    @objc private func reload() {
        let q = search.text, items = q.isEmpty ? Files.list(folder, hidden: showHidden) : Files.search(q, in: folder, limit: 200)
        let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .short; df.doesRelativeDateFormatting = true
        list.empty.text = q.isEmpty ? "This folder is empty" : "No files match “\(q)”"
        list.rows = items.map { u in
            let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey]), dir = v?.isDirectory == true
            let size = dir ? "" : ByteCountFormatter.string(fromByteCount: Int64(v?.fileSize ?? 0), countStyle: .file)
            return ListRow(id: u.path, title: u.lastPathComponent, symbol: Files.symbol(u), detail: size, trailing: v?.contentModificationDate.map(df.string) ?? "", tint: dir ? Theme.accent : Theme.dim)
        }
        path.text = inTrash ? "Trash" : "Home" + (Files.relative(folder).isEmpty ? "" : " / " + Files.relative(folder).replacingOccurrences(of: "/", with: " / "))
        updateFooter()
    }
    private func updateFooter() {
        let free = (try? Files.home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
        let n = list.selected.count
        footer.text = (n > 0 ? "\(n) of \(list.rows.count) selected" : "\(list.rows.count) item\(list.rows.count == 1 ? "" : "s")") + ", \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free"
    }
    private var selected: [URL] { list.selected.map { URL(fileURLWithPath: $0.id) } }
    private func open(_ u: URL) { Files.isFolder(u) ? go(u) : desktop.open(u) }

    private func newFolder() {
        desktop.prompt("New folder", value: "New folder", action: "Create") { [weak self] n in
            guard let self else { return }
            guard FileNames.isValid(n) else { self.desktop.alert("That name can't be used", "Names can't be empty or contain a slash."); return }
            attempt("Couldn't create the folder") { try Files.fm.createDirectory(at: Files.free(n, in: self.folder), withIntermediateDirectories: false); Files.touch() }
        }
    }
    private func newFile() {
        desktop.prompt("New file", value: "untitled.txt", action: "Create") { [weak self] n in
            guard let self, FileNames.isValid(n) else { return }
            attempt("Couldn't create the file") { let u = Files.free(n, in: self.folder); try Data().write(to: u); Files.touch(); self.desktop.open(u) }
        }
    }
    private func rename(_ u: URL) {
        desktop.prompt("Rename", value: u.lastPathComponent, action: "Rename") { [weak self] n in
            guard n != u.lastPathComponent else { return }
            let to = u.deletingLastPathComponent().appendingPathComponent(n)
            guard FileNames.isValid(n), !Files.fm.fileExists(atPath: to.path) || n.lowercased() == u.lastPathComponent.lowercased() else { self?.desktop.alert("Couldn't rename", "That name is already used or isn't allowed."); return }
            attempt("Couldn't rename") { try Files.fm.moveItem(at: u, to: to); Files.touch() }
        }
    }
    private func trash(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if inTrash {
            desktop.confirm("Delete \(urls.count == 1 ? "“\(urls[0].lastPathComponent)”" : "\(urls.count) items") permanently?", "This can't be undone.", action: "Delete", destructive: true) {
                attempt("Couldn't delete") { for u in urls { try Files.fm.removeItem(at: u) }; Files.touch() }
            }
        } else { attempt("Couldn't move to Trash") { for u in urls { try Files.moveToTrash(u) }; Desktop.shared.toast("Moved to Trash", symbol: "trash") } }
    }
    private func importFiles() {
        let to = folder
        Files.pick { urls in attempt("Couldn't import") { for u in urls { try Files.importFile(u, to: to) }; Desktop.shared.toast("Imported \(urls.count) item\(urls.count == 1 ? "" : "s")") } }
    }
    private func paste() {
        let c = Self.clipboard, to = folder
        attempt("Couldn't paste") {
            for u in c.urls {
                // A folder can't go inside itself.
                if to.path == u.path || to.path.hasPrefix(u.path + "/") { throw CocoaError(.fileWriteInvalidFileName) }
                if c.cut, u.deletingLastPathComponent().path == to.path { continue }
                let dest = Files.free(u.lastPathComponent, in: to)
                if c.cut { try Files.fm.moveItem(at: u, to: dest) } else { try await Task.detached { try FileManager.default.copyItem(at: u, to: dest) }.value }
            }
            if c.cut { Self.clipboard = ([], false) }
            Files.touch()
        }
    }
    private func menu() -> [MenuItem] {
        let s = selected
        if s.isEmpty {
            return [MenuItem("New folder", "folder.badge.plus") { [weak self] in self?.newFolder() }, MenuItem("New file", "doc.badge.plus") { [weak self] in self?.newFile() },
                    MenuItem("Paste", "doc.on.clipboard", enabled: !Self.clipboard.urls.isEmpty) { [weak self] in self?.paste() }, .divider,
                    MenuItem("Show hidden files", checked: showHidden) { [weak self] in self?.showHidden.toggle(); self?.reload() }]
                + (inTrash ? [MenuItem("Empty Trash", "trash.slash", destructive: true) { [weak self] in self?.trash(Files.list(Files.trash, hidden: true)) }] : [])
        }
        var m: [MenuItem] = []
        if s.count == 1 {
            let u = s[0]
            m.append(MenuItem("Open", "arrow.up.forward.square") { [weak self] in self?.open(u) })
            if Files.isFolder(u) {
                m += [MenuItem("Open in Code", "chevron.left.forwardslash.chevron.right") { [weak self] in self?.desktop.open(u, with: "editor") }, MenuItem("Open in Git", "arrow.triangle.branch") { [weak self] in self?.desktop.open(u, with: "git") },
                      MenuItem("Preview as website", "network") { [weak self] in self?.desktop.open(u, with: "server") }]
            } else { m.append(MenuItem("Edit in Code", "pencil") { [weak self] in self?.desktop.open(u, with: "editor") }) }
            m.append(MenuItem("Rename", "character.cursor.ibeam") { [weak self] in self?.rename(u) })
        }
        m += [.divider, MenuItem("Cut", "scissors") { Self.clipboard = (s, true) }, MenuItem("Copy", "doc.on.doc") { Self.clipboard = (s, false) },
              MenuItem("Share from iPhone", "square.and.arrow.up") { Files.share(s) }, .divider,
              MenuItem(inTrash ? "Delete permanently" : "Move to Trash", "trash", destructive: true) { [weak self] in self?.trash(s) }]
        if inTrash { m.append(MenuItem("Put in Home", "arrow.uturn.backward") { attempt("Couldn't restore") { for u in s { try Files.fm.moveItem(at: u, to: Files.free(u.lastPathComponent, in: Files.home)) }; Files.touch() } }) }
        return m
    }
    private func listKey(_ k: KeyPress) -> Bool {
        let cmd = !k.modifiers.isDisjoint(with: [.command, .control]), s = selected
        switch k.code {
        case .backspace, .delete: if s.isEmpty && !cmd { up() } else { trash(s) }
        case .function(2): if let u = s.first { rename(u) }
        case .letter("c") where cmd: Self.clipboard = (s, false)
        case .letter("x") where cmd: Self.clipboard = (s, true)
        case .letter("v") where cmd: paste()
        case .letter("a") where cmd: list.setSelection(Set(list.rows.map(\.id)))
        case .letter("f") where cmd: focus(search)
        case .up where cmd: up()
        default: return false
        }
        return true
    }
}

// MARK: Browser

final class BrowserApp: DeskApp, WKNavigationDelegate, WKDownloadDelegate {
    private final class Tab { let surface: WebSurface; var title = "New tab"; var watch: [NSKeyValueObservation] = []; init(_ s: WebSurface) { surface = s } }
    private var tabs: [Tab] = [], current = 0
    private let strip = UIStackView(), address = DeskField("Search or enter an address"), holder = UIView(), progress = UIView()
    private var progressWidth: NSLayoutConstraint!, starButton: DeskButton!, shield: DeskButton!, blockedWindow: URL?, downloads: [ObjectIdentifier: URL] = [:]
    private struct Mark: Codable, Equatable { var title: String, url: String }
    private static let marks = Store<Mark>(key: "bookmarks"), visits = Store<Mark>(key: "history")

    override init(frame: CGRect) {
        super.init(frame: frame)
        strip.spacing = 4; strip.distribution = .fillProportionally
        let tabRow = stack(.horizontal, [strip, DeskButton(symbol: "plus", help: "New tab (⌘T)") { [weak self] in self?.newTab() }, spacer()], spacing: 4, align: .center, insets: .init(top: 4, left: 8, bottom: 0, right: 8))
        tabRow.backgroundColor = Theme.panel; tabRow.height(36)
        starButton = DeskButton(symbol: "star", help: "Bookmark") { [weak self] in self?.toggleMark() }
        shield = DeskButton(symbol: "shield.lefthalf.filled", help: "Ad blocker") { [weak self] in self?.shieldMenu() }
        let bar = toolbar([DeskButton(symbol: "chevron.left", help: "Back") { [weak self] in self?.web?.goBack() }, DeskButton(symbol: "chevron.right", help: "Forward") { [weak self] in self?.web?.goForward() },
                           DeskButton(symbol: "arrow.clockwise", help: "Reload") { [weak self] in self?.web?.reload() }, address, shield, starButton, DeskButton(symbol: "ellipsis", help: "More") { [weak self] in self?.more() }])
        progress.backgroundColor = Theme.accent; progress.height(2)
        let line = UIView(); line.height(2); line.backgroundColor = Theme.panel; progress.translatesAutoresizingMaskIntoConstraints = false; line.addSubview(progress)
        progressWidth = progress.widthAnchor.constraint(equalToConstant: 0); progressWidth.isActive = true; progress.leadingAnchor.constraint(equalTo: line.leadingAnchor).isActive = true
        pin(stack(.vertical, [tabRow, bar, line, holder], spacing: 0))
        address.onSubmit = { [weak self] s in self?.go(s) }
        address.onKey = { [weak self] k in guard k.code == .escape, let self else { return false }; self.address.text = self.web?.url?.absoluteString ?? ""; if let s = self.tab?.surface { self.focus(s) }; return true }
        keyTarget = address
    }
    required init?(coder: NSCoder) { fatalError() }
    private var tab: Tab? { tabs.indices.contains(current) ? tabs[current] : nil }
    private var web: WKWebView? { tab?.surface.web }

    override func opened(_ a: String?) { newTab(a); Task { await AdBlock.shared.prepare() } }
    override func appearanceChanged() { sync() }
    override func closed() { tabs.forEach { $0.surface.web.stopLoading(); $0.surface.web.loadHTMLString("", baseURL: nil) }; tabs = [] }

    private func newTab(_ target: String? = nil) {
        let c = WKWebViewConfiguration(); c.defaultWebpagePreferences.preferredContentMode = .desktop
        let s = WebSurface(configuration: c), t = Tab(s), w = s.web
        w.navigationDelegate = self; w.allowsBackForwardNavigationGestures = false
        if #available(iOS 16.4, *) { w.isInspectable = true }
        s.allowsWindow = { [weak self] a in
            guard let self, let u = a.request.url, ["http", "https"].contains(u.scheme), AdBlock.shared.active(on: w.url?.host) else { return true }
            if PopUps.allowed(from: w.url?.host, to: u.host, followedLink: a.navigationType == .linkActivated) { return true }
            self.blockedWindow = u; self.desktop.toast("Blocked a pop-up. The shield button can open it.", symbol: "shield.lefthalf.filled"); return false
        }
        s.onNewWindow = { [weak self] u in if ["http", "https"].contains(u.scheme) { self?.newTab(u.absoluteString) } }
        s.extraMenu = { [weak self] link, img, text in
            var m: [MenuItem] = []
            if let link { m += [MenuItem("Open in new tab", "plus.square.on.square") { self?.newTab(link.absoluteString) }, MenuItem("Copy link", "link") { UIPasteboard.general.string = link.absoluteString }] }
            if let img { m.append(MenuItem("Save image", "square.and.arrow.down") { self?.save(img) }) }
            if !text.isEmpty { m.append(MenuItem("Search for “\(text.prefix(24))”", "magnifyingglass") { self?.newTab(String(text.prefix(300))) }) }
            if m.isEmpty { m = [MenuItem("Back", "chevron.left", enabled: w.canGoBack) { w.goBack() }, MenuItem("Reload", "arrow.clockwise") { w.reload() }] }
            return m
        }
        t.watch = [w.observe(\.title) { [weak self, weak t] w, _ in MainActor.assumeIsolated { t?.title = w.title.flatMap { $0.isEmpty ? nil : $0 } ?? w.url?.host ?? "New tab"; self?.sync() } },
                   w.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.sync() } },
                   w.observe(\.estimatedProgress) { [weak self] _, _ in MainActor.assumeIsolated { self?.showProgress() } }]
        tabs.append(t); current = tabs.count - 1
        if let target { go(target) } else { w.loadHTMLString(startPage(), baseURL: nil); address.text = ""; focus(address) }
        sync()
    }
    private func startPage() -> String {
        let esc = { (s: String) in s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\"", with: "&quot;") }
        let m = Self.marks.load().map { "<a href=\"\(esc($0.url))\">\(esc($0.title))</a>" }.joined()
        return "<!doctype html><meta name=color-scheme content='\(isDark ? "dark" : "light")'><title>New tab</title><style>body{font:16px -apple-system;margin:9vh auto;max-width:640px;padding:0 24px}h1{font-size:20px}a{display:block;padding:9px 12px;border-radius:8px;text-decoration:none;color:inherit}a:hover{background:#8883}p{color:#888}</style><h1>Bookmarks</h1>" + (m.isEmpty ? "<p>Pages you star will show up here.</p>" : m)
    }
    private func go(_ s: String) {
        guard let u = AddressBar.resolve(s, search: Settings.engines[min(Settings.shared.search, Settings.engines.count - 1)].1), let t = tab else { return }
        t.surface.web.load(URLRequest(url: u)); focus(t.surface)
    }
    private func select(_ i: Int) { guard tabs.indices.contains(i) else { return }; current = i; if let s = tab?.surface { focus(s) }; sync() }
    private func closeTab(_ i: Int) {
        guard tabs.indices.contains(i) else { return }
        tabs[i].surface.web.stopLoading(); tabs.remove(at: i)
        if tabs.isEmpty { desktop.close(windowID); return }
        if current >= i, current > 0 { current -= 1 }
        select(current)
    }
    private func sync() {
        guard let t = tab else { return }
        if t.surface.superview !== holder { holder.subviews.forEach { $0.removeFromSuperview() }; holder.pin(t.surface) }
        strip.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, x) in tabs.enumerated() {
            let b = DeskButton(x.title) { [weak self] in self?.select(i) }; b.isActive = i == current; b.widthAnchor.constraint(lessThanOrEqualToConstant: 170).isActive = true
            b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            strip.addArrangedSubview(stack(.horizontal, [b, DeskButton(symbol: "xmark", help: "Close tab") { [weak self] in self?.closeTab(i) }], spacing: 0))
        }
        let u = t.surface.web.url?.absoluteString ?? ""
        if keyTarget !== address { address.text = u == "about:blank" ? "" : u }
        starButton.configuration?.image = UIImage(systemName: Self.marks.load().contains { $0.url == u } ? "star.fill" : "star")
        shield.configuration?.image = UIImage(systemName: AdBlock.shared.active(on: t.surface.web.url?.host) ? "shield.lefthalf.filled" : "shield.slash")
        setTitle(t.title); if u.hasPrefix("http") { setArgument(u) }
        showProgress()
    }
    private func showProgress() { let p = web?.estimatedProgress ?? 1; progressWidth.constant = p >= 1 ? 0 : bounds.width * p }
    private func toggleMark() {
        guard let u = web?.url?.absoluteString, u.hasPrefix("http") else { return }
        var m = Self.marks.load()
        if m.contains(where: { $0.url == u }) { m.removeAll { $0.url == u } } else { m.append(Mark(title: tab?.title ?? u, url: u)) }
        Self.marks.save(m); sync()
    }
    private func shieldMenu() {
        var m: [MenuItem] = []
        if !Settings.shared.adBlock { m.append(MenuItem("Turn on ad blocker", "shield") { Settings.shared.adBlock = true; Task { await AdBlock.shared.prepare() } }) } else {
            if let h = web?.url?.host { let on = AdBlock.shared.active(on: h); m.append(MenuItem("Block ads on \(h)", checked: on) { [weak self] in AdBlock.shared.set(!on, for: h); self?.web?.reload(); self?.sync() }) }
            if let u = blockedWindow { m.append(MenuItem("Open blocked pop-up from \(u.host ?? "")", "macwindow") { [weak self] in self?.blockedWindow = nil; self?.newTab(u.absoluteString) }) }
            m.append(MenuItem("Update ad list", "arrow.clockwise") { Task { let ok = await AdBlock.shared.update(); Desktop.shared.toast(ok ? "Ad list updated" : "Couldn't update the ad list", symbol: ok ? "checkmark.circle" : "exclamationmark.triangle") } })
        }
        desktop.view.showMenu(m, at: desktop.router.position)
    }
    private func more() {
        let p = desktop.router.position, h = Self.visits.load().suffix(12).reversed()
        desktop.view.showMenu([MenuItem("New window", "macwindow.badge.plus") { [weak self] in self?.desktop.launch("browser") }, MenuItem("Zoom in", "plus.magnifyingglass") { [weak self] in self?.zoom(1.1) }, MenuItem("Zoom out", "minus.magnifyingglass") { [weak self] in self?.zoom(1 / 1.1) },
                               MenuItem("Clear history and website data", "trash", destructive: true) { [weak self] in self?.clear() }, .divider]
            + h.map { v in MenuItem(v.title, "clock") { [weak self] in self?.go(v.url) } }, at: p)
    }
    private func clear() {
        desktop.confirm("Clear browsing data?", "This removes history and signs you out of websites.", action: "Clear", destructive: true) {
            Self.visits.save([]); WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { Desktop.shared.toast("Browsing data cleared") }
        }
    }
    private func zoom(_ f: CGFloat) { if let w = web { w.pageZoom = min(max(w.pageZoom * f, 0.4), 3) } }
    private func save(_ u: URL) {
        guard ["http", "https"].contains(u.scheme) else { return }
        attempt("Couldn't save the image") {
            let (f, r) = try await URLSession.shared.download(from: u)
            try Files.fm.moveItem(at: f, to: Files.free(r.suggestedFilename ?? "image", in: Files.downloads)); Files.touch(); Desktop.shared.toast("Saved to Downloads")
        }
    }

    override func preempt(_ k: KeyPress) -> Bool {
        guard k.modifiers.contains(.command) || k.modifiers.contains(.control) else { return false }
        switch k.code {
        case .letter("t"): newTab()
        case .letter("w"): closeTab(current)
        case .letter("l"): address.selectAll(); focus(address)
        case .letter("r"): web?.reload()
        case .letter("d"): toggleMark()
        case .tab: select((current + (k.modifiers.contains(.shift) ? tabs.count - 1 : 1)) % max(tabs.count, 1))
        case KeyCode(rawValue: 0x2E): zoom(1.1)
        case KeyCode(rawValue: 0x2D): zoom(1 / 1.1)
        case KeyCode(rawValue: 0x2F): web?.goBack()
        case KeyCode(rawValue: 0x30): web?.goForward()
        default: return false
        }
        return true
    }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        guard let u = w.url?.absoluteString, u.hasPrefix("http") else { return }
        var h = Self.visits.load(); h.removeAll { $0.url == u }; h.append(Mark(title: w.title ?? u, url: u)); Self.visits.save(Array(h.suffix(300)))
    }
    private func failed(_ w: WKWebView, _ e: Error) {
        let n = e as NSError; if n.code == NSURLErrorCancelled || n.code == 102 { return }
        let t = e.localizedDescription.replacingOccurrences(of: "<", with: "&lt;")
        w.loadHTMLString("<!doctype html><meta name=color-scheme content='light dark'><title>Page didn't load</title><style>body{font:16px -apple-system;margin:16vh auto;max-width:460px}h1{font-size:20px}</style><h1>This page didn't load</h1><p>\(t)</p><p>Check the address and your connection, then reload.</p>", baseURL: n.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
    }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { failed(w, e) }
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let s = a.request.url?.scheme?.lowercased() ?? ""
        if a.targetFrame?.isMainFrame == true { AdBlock.shared.apply(to: w, host: a.request.url?.host) }
        decisionHandler(a.shouldPerformDownload ? .download : ["http", "https", "about", "blob", "data"].contains(s) ? .allow : .cancel)
    }
    func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) { decisionHandler(r.canShowMIMEType ? .allow : .download) }
    func webView(_ w: WKWebView, navigationAction: WKNavigationAction, didBecome d: WKDownload) { d.delegate = self }
    func webView(_ w: WKWebView, navigationResponse: WKNavigationResponse, didBecome d: WKDownload) { d.delegate = self }
    func download(_ d: WKDownload, decideDestinationUsing r: URLResponse, suggestedFilename n: String, completionHandler: @escaping @MainActor (URL?) -> Void) {
        let u = Files.free((n as NSString).lastPathComponent, in: Files.downloads); downloads[ObjectIdentifier(d)] = u
        desktop.toast("Downloading \(n)", symbol: "arrow.down.circle"); completionHandler(u)
    }
    func downloadDidFinish(_ d: WKDownload) { if let u = downloads.removeValue(forKey: ObjectIdentifier(d)) { Files.touch(); desktop.toast("\(u.lastPathComponent) is in Downloads") } }
    func download(_ d: WKDownload, didFailWithError e: Error, resumeData: Data?) { downloads[ObjectIdentifier(d)] = nil; desktop.toast("Download failed: \(e.localizedDescription)", symbol: "exclamationmark.triangle") }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { w.reload() }
}

// MARK: Notes

final class NotesApp: DeskApp, UITextViewDelegate {
    private let list = ListView(empty: "No notes yet", rowHeight: 48), text = textArea(mono: false), search = DeskField("Search notes")
    private var file: URL?, timer: Timer?
    override init(frame: CGRect) {
        super.init(frame: frame)
        text.delegate = self; text.backgroundColor = Theme.window; text.textContainerInset = .init(top: 18, left: 18, bottom: 18, right: 18)
        let side = stack(.vertical, [toolbar([search, DeskButton(symbol: "square.and.pencil", help: "New note") { [weak self] in self?.create() }]), list], spacing: 0); side.width(240); side.backgroundColor = Theme.panel
        pin(stack(.horizontal, [side, text], spacing: 0))
        list.onSelect = { [weak self] r in self?.show(URL(fileURLWithPath: r.id)) }
        list.onMenu = { [weak self] r in r.map { r in [MenuItem("Move to Trash", "trash", destructive: true) { self?.remove(URL(fileURLWithPath: r.id)) }] } ?? [] }
        search.onChange = { [weak self] _ in self?.reload() }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func opened(_ a: String?) { reload(); if let f = list.rows.first { list.setSelection([f.id]); show(URL(fileURLWithPath: f.id)) } else { create() } }
    override func closed() { save() }
    private func reload() {
        let date = { (u: URL) in (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }, f = DateFormatter(); f.dateStyle = .medium
        let q = search.text.lowercased()
        list.rows = Files.list(Files.notes).filter { ["txt", "md"].contains($0.pathExtension) }.sorted { date($0) > date($1) }.compactMap { u in
            let t = (try? String(contentsOf: u, encoding: .utf8)) ?? ""
            guard q.isEmpty || t.lowercased().contains(q) else { return nil }
            return ListRow(id: u.path, title: t.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Empty note", symbol: "note.text", detail: f.string(from: date(u)))
        }
        if let file { list.setSelection([file.path]) }
    }
    private func show(_ u: URL) { guard u != file else { return }; save(); file = u; text.text = (try? String(contentsOf: u, encoding: .utf8)) ?? ""; text.contentOffset = .zero; list.setSelection([u.path]) }
    private func create() {
        save(); let u = Files.free("Note.txt", in: Files.notes)
        attempt("Couldn't create the note") { try Data().write(to: u); self.file = nil; self.reload(); self.show(u); self.focus(TextViewDriver.driver(for: self.text)) }
    }
    private func remove(_ u: URL) { attempt("Couldn't move to Trash") { if u == self.file { self.save(); self.file = nil; self.text.text = "" }; try Files.moveToTrash(u); self.reload() } }
    private func save() {
        timer?.invalidate(); timer = nil
        guard let file, Files.fm.fileExists(atPath: file.path), (try? String(contentsOf: file, encoding: .utf8)) != text.text else { return }
        do { try text.text.write(to: file, atomically: true, encoding: .utf8) } catch { desktop.alert("Couldn't save the note", error.localizedDescription) }
    }
    func textViewDidChange(_ t: UITextView) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.save(); self?.reload() } }
    }
    override func shortcut(_ k: KeyPress) -> Bool { if k.code == .letter("n"), !k.modifiers.isDisjoint(with: [.command, .control]) { create(); return true }; return false }
}

// MARK: Viewer

final class ViewerApp: DeskApp, KeyTarget {
    private let holder = UIView(), scroll = UIScrollView(), image = UIImageView(), name = label("", size: 13, color: Theme.dim)
    private var pdf: PDFView?, player: AVPlayer?, layerView: PlayerView?, url: URL?, playButton: DeskButton!, scrub = UISlider(), observer: Any?, zoom: CGFloat = 1
    override init(frame: CGRect) {
        super.init(frame: frame)
        playButton = DeskButton(symbol: "pause.fill", help: "Play or pause") { [weak self] in self?.toggle() }; playButton.isHidden = true; scrub.isHidden = true; scrub.width(260)
        scrub.addAction(UIAction { [weak self] _ in guard let self, let d = self.player?.currentItem?.duration.seconds, d.isFinite else { return }; self.player?.seek(to: CMTime(seconds: Double(self.scrub.value) * d, preferredTimescale: 600)) }, for: .valueChanged)
        let bar = toolbar([DeskButton(symbol: "folder", help: "Open") { [weak self] in self?.choose() }, DeskButton(symbol: "chevron.left", help: "Previous") { [weak self] in self?.step(-1) }, DeskButton(symbol: "chevron.right", help: "Next") { [weak self] in self?.step(1) }, name, spacer(), playButton, scrub,
                           DeskButton(symbol: "minus.magnifyingglass", help: "Zoom out") { [weak self] in self?.magnify(1 / 1.25) }, DeskButton(symbol: "plus.magnifyingglass", help: "Zoom in") { [weak self] in self?.magnify(1.25) }])
        scroll.addSubview(image); image.contentMode = .scaleAspectFit; holder.backgroundColor = Theme.field; holder.clipsToBounds = true
        pin(stack(.vertical, [bar, holder], spacing: 0)); keyTarget = self
    }
    required init?(coder: NSCoder) { fatalError() }
    override func opened(_ a: String?) { if let a { show(Files.url(a)) } else { choose() } }
    override func closed() { stop() }
    private func choose() { FileChooser.show("Open a file", kinds: ["photo", "film", "music.note", "doc.richtext"]) { [weak self] u in self?.show(u) } }
    private func stop() { if let o = observer { player?.removeTimeObserver(o) }; observer = nil; player?.pause(); player = nil; layerView = nil; pdf = nil }
    private func show(_ u: URL) {
        stop(); url = u; zoom = 1; name.text = u.lastPathComponent; setTitle(u.lastPathComponent); setArgument(Files.relative(u))
        holder.subviews.forEach { $0.removeFromSuperview() }
        let kind = Files.symbol(u); playButton.isHidden = true; scrub.isHidden = true
        if kind == "doc.richtext", let d = PDFDocument(url: u) {
            let v = PDFView(); v.document = d; v.autoScales = true; v.backgroundColor = Theme.field; pdf = v; holder.pin(v)
        } else if kind == "film" || kind == "music.note" {
            let p = AVPlayer(url: u), v = PlayerView(); v.playerLayer.player = p; player = p; layerView = v; holder.pin(v); playButton.isHidden = false; scrub.isHidden = false
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            observer = p.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] t in MainActor.assumeIsolated {
                guard let self, let d = self.player?.currentItem?.duration.seconds, d.isFinite, d > 0 else { return }
                if !self.scrub.isHighlighted { self.scrub.value = Float(t.seconds / d) }; self.syncPlay()
            } }
            p.play(); syncPlay()
        } else if let i = UIImage(contentsOfFile: u.path) { image.image = i; holder.pin(scroll); setNeedsLayout() } else { holder.pin(center(label("This file can't be displayed here.", color: Theme.dim))) }
    }
    private func center(_ l: UILabel) -> UIView { l.textAlignment = .center; return l }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard image.image != nil, scroll.superview != nil else { return }
        holder.layoutIfNeeded()
        let s = CGSize(width: scroll.bounds.width * zoom, height: scroll.bounds.height * zoom); image.frame = CGRect(origin: .zero, size: s); scroll.contentSize = s
    }
    private func magnify(_ f: CGFloat) { if let p = pdf { p.scaleFactor *= f } else { zoom = min(max(zoom * f, 1), 10); setNeedsLayout(); layoutIfNeeded() } }
    private func toggle() { guard let p = player else { return }; if p.rate == 0 { if let i = p.currentItem, i.currentTime() >= i.duration { p.seek(to: .zero) }; p.play() } else { p.pause() }; syncPlay() }
    private func syncPlay() { playButton.configuration?.image = UIImage(systemName: player?.rate == 0 ? "play.fill" : "pause.fill") }
    private func step(_ d: Int) {
        guard let url else { return }
        let all = Files.list(url.deletingLastPathComponent()).filter { ["photo", "film", "music.note", "doc.richtext"].contains(Files.symbol($0)) }
        guard let i = all.firstIndex(where: { $0.lastPathComponent == url.lastPathComponent }), all.count > 1 else { return }
        show(all[(i + d + all.count) % all.count])
    }
    func insert(_ s: String) { if s == " " { toggle() } }
    func key(_ k: KeyPress) -> Bool {
        switch k.code {
        case .left: step(-1)
        case .right: step(1)
        case .pageDown, .down: pdf?.goToNextPage(nil)
        case .pageUp, .up: pdf?.goToPreviousPage(nil)
        default: return false
        }
        return true
    }
    private final class PlayerView: UIView { override class var layerClass: AnyClass { AVPlayerLayer.self }; var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer } }
}

/// In-desktop file picker.
enum FileChooser {
    static func show(_ title: String, kinds: Set<String>? = nil, folders: Bool = false, start: URL = Files.home, _ done: @escaping (URL) -> Void) {
        var dir = start
        let list = ListView(empty: folders ? "No folders here" : "Nothing to open here"), path = label("", size: 12, color: Theme.dim); list.height(300)
        func load() {
            path.text = "Home" + (Files.relative(dir).isEmpty ? "" : " / " + Files.relative(dir).replacingOccurrences(of: "/", with: " / "))
            let items = Files.list(dir).filter { Files.isFolder($0) || (!folders && (kinds?.contains(Files.symbol($0)) ?? true)) }
            list.rows = (dir.path == Files.home.path ? [] : [ListRow(id: "..", title: "Up one folder", symbol: "arrow.up")]) + items.map { ListRow(id: $0.path, title: $0.lastPathComponent, symbol: Files.symbol($0), tint: Files.isFolder($0) ? Theme.accent : Theme.dim) }
        }
        var dialog: DialogView!
        list.onOpen = { r in
            if r.id == ".." { dir = dir.deletingLastPathComponent(); load(); return }
            let u = URL(fileURLWithPath: r.id)
            if Files.isFolder(u) { dir = u; load() } else { dialog.dismiss(); done(u) }
        }
        load()
        dialog = DialogView(title: title, message: "", content: stack(.vertical, [path, list]), focus: list, buttons: [("Cancel", .plain, {}), (folders ? "Choose this folder" : "Open", .filled, {
            if folders { done(list.selected.first { $0.id != ".." }.map { URL(fileURLWithPath: $0.id) } ?? dir) } else if let r = list.selected.first { done(URL(fileURLWithPath: r.id)) }
        })])
        dialog.preferredWidth = 520
        dialog.validate = { folders || (list.selected.first.map { $0.id != ".." && !Files.isFolder(URL(fileURLWithPath: $0.id)) } ?? false) ? nil : "Choose a file." }
        Desktop.shared.view.showDialog(dialog)
    }
}

// MARK: Calculator

final class CalculatorApp: DeskApp, KeyTarget {
    private let entry = label("0", size: 34, weight: .light), result = label("", size: 16, color: Theme.dim)
    private var text = "" { didSet { entry.text = text.isEmpty ? "0" : text; preview() } }
    override init(frame: CGRect) {
        super.init(frame: frame)
        for l in [entry, result] { l.textAlignment = .right; l.adjustsFontSizeToFitWidth = true; l.minimumScaleFactor = 0.4; l.lineBreakMode = .byTruncatingHead }
        entry.height(48); result.height(22)
        let keys = [["C", "(", ")", "÷"], ["7", "8", "9", "×"], ["4", "5", "6", "−"], ["1", "2", "3", "+"], ["0", ".", "^", "="]]
        let rows = keys.map { r -> UIView in
            let s = stack(.horizontal, r.map { t in let b = DeskButton(t, kind: t == "=" ? .filled : .plain) { [weak self] in self?.press(t) }; b.configuration?.titleTextAttributesTransformer = .init { var a = $0; a.font = .systemFont(ofSize: 20); return a }; return b }, spacing: 6); s.distribution = .fillEqually; return s
        }
        let grid = stack(.vertical, rows, spacing: 6); grid.distribution = .fillEqually
        pin(stack(.vertical, [entry, result, grid], spacing: 6, insets: .init(top: 14, left: 14, bottom: 14, right: 14))); keyTarget = self
    }
    required init?(coder: NSCoder) { fatalError() }
    private func preview() { result.text = (try? Calculator.evaluate(text)).map { "= " + Calculator.format($0) } ?? "" }
    private func press(_ t: String) {
        switch t {
        case "C": text = ""
        case "=": do { text = Calculator.format(try Calculator.evaluate(text)); result.text = "" } catch Calculator.Failure.divideByZero { result.text = "Can't divide by zero" } catch Calculator.Failure.syntax(let m) { result.text = m } catch {}
        default: text += t
        }
    }
    func insert(_ s: String) { if s == "=" { press("=") } else { text += s.filter { $0.isNumber || $0.isLetter || "+-*/%^().".contains($0) } } }
    func key(_ k: KeyPress) -> Bool {
        let cmd = !k.modifiers.isDisjoint(with: [.command, .control])
        switch k.code {
        case .enter: press("=")
        case .escape: text = ""
        case .backspace: text = String(text.dropLast())
        case .letter("c") where cmd: UIPasteboard.general.string = entry.text
        case .letter("v") where cmd: insert(UIPasteboard.general.string ?? "")
        default: return false
        }
        return true
    }
}

// MARK: Settings

final class SettingsApp: DeskApp {
    override init(frame: CGRect) { super.init(frame: frame); build() }
    required init?(coder: NSCoder) { fatalError() }
    override func appearanceChanged() { build() }
    private func toggle(_ on: Bool, _ f: @escaping (Bool) -> Void) -> UIView { let s = UISwitch(); s.isOn = on; s.addAction(UIAction { a in f((a.sender as! UISwitch).isOn) }, for: .valueChanged); return stack(.horizontal, [s, spacer()]) }
    private func choice(_ o: [String], _ i: Int, _ f: @escaping (Int) -> Void) -> UIView { let s = UISegmentedControl(items: o); s.selectedSegmentIndex = i; s.addAction(UIAction { a in f((a.sender as! UISegmentedControl).selectedSegmentIndex) }, for: .valueChanged); return s }
    private var page = UIScrollView()
    private func build() {
        let keep = page.contentOffset; subviews.forEach { $0.removeFromSuperview() }
        let s = Settings.shared, speed = UISlider(); speed.minimumValue = 0.4; speed.maximumValue = 3; speed.value = Float(s.pointerSpeed)
        // Saves when the drag ends; rebuilding this page mid-drag would drop the slider.
        speed.addAction(UIAction { a in UserDefaults.standard.set(Double((a.sender as! UISlider).value), forKey: "speed") }, for: .valueChanged)
        func head(_ t: String) -> UIView { label(t, size: 16, weight: .semibold) }
        let scales = [0.75, 1, 1.25, 1.5]
        let shortcuts = Shortcuts.table.map { x -> UIView in labeled(x.keys, label(Self.name(x.command), size: 13)) }
        let views: [UIView] = [head("Appearance"), labeled("Dark mode", toggle(s.dark) { s.dark = $0 }), labeled("Accent color", choice(Theme.accents.map(\.0), s.accent) { s.accent = $0 }), labeled("Wallpaper", choice(WallpaperView.palettes.map(\.0), s.wallpaper) { s.wallpaper = $0 }),
                               labeled("Display scale", choice(scales.map { "\(Int($0 * 100))%" }, scales.firstIndex(of: s.scale) ?? 1) { s.scale = scales[$0] }), labeled("Picture", choice(["Automatic", "Sharpest", "Smoothest"], s.quality) { s.quality = $0 }),
                               labeled("Display log", stack(.horizontal, [DeskButton("Copy") { UIPasteboard.general.string = DisplayLog.text; Desktop.shared.toast("Display log copied") }, spacer()])), labeled("24-hour clock", toggle(s.clock24) { s.clock24 = $0 }),
                               head("Pointer"), labeled("Speed", speed), labeled("Natural scrolling", toggle(s.naturalScroll) { s.naturalScroll = $0 }),
                               head("General"), labeled("Reopen windows", toggle(s.restoreSession) { s.restoreSession = $0 }), labeled("Search engine", choice(Settings.engines.map(\.0), s.search) { s.search = $0 }), labeled("Block ads in browser", toggle(s.adBlock) { s.adBlock = $0; Task { await AdBlock.shared.prepare() } }),
                               labeled("SSH key", stack(.horizontal, [DeskButton("Copy public key") { SSHIdentity.copyPublic() }, DeskButton("Import key") { SSHIdentity.importKey() }, spacer()])),
                               head("Keyboard shortcuts")] + shortcuts
        let col = stack(.vertical, views, spacing: 14, insets: .init(top: 22, left: 26, bottom: 26, right: 26))
        for h in views where h is UILabel { col.setCustomSpacing(12, after: h) }
        page = UIScrollView(); pin(page); page.addSubview(col); col.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([col.leadingAnchor.constraint(equalTo: page.contentLayoutGuide.leadingAnchor), col.trailingAnchor.constraint(equalTo: page.contentLayoutGuide.trailingAnchor), col.topAnchor.constraint(equalTo: page.contentLayoutGuide.topAnchor), col.bottomAnchor.constraint(equalTo: page.contentLayoutGuide.bottomAnchor), col.widthAnchor.constraint(equalTo: page.frameLayoutGuide.widthAnchor)])
        layoutIfNeeded(); page.contentOffset = keep
    }
    static func name(_ c: DesktopCommand) -> String {
        switch c {
        case .launcher: return "All apps and search"
        case .switcherNext: return "Next window"
        case .switcherPrevious: return "Previous window"
        case .closeWindow: return "Close window"
        case .minimize: return "Minimize window"
        case .toggleMaximize: return "Maximize or restore"
        case .showDesktop: return "Show desktop"
        case .snap(let e): return "Snap " + (e == .left ? "left" : e == .right ? "right" : e == .top ? "up" : "down")
        case .nextSpace: return "Next desktop"
        case .previousSpace: return "Previous desktop"
        case .newSpace: return "New desktop"
        case .openFiles: return "Open Files"
        case .openTerminal: return "Open Terminal"
        }
    }
}
