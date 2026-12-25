import Compression
import CryptoKit
import DeskCore
import Network
import UIKit
import WebKit

/// The Debian system behind the Terminal app. One copy runs at a time and outlives its window.
final class LinuxMachine {
    static let shared = LinuxMachine()
    enum Status: Equatable { case missing, installing(String, Double), off, starting(Bool), running, saving, failed(String) }
    private(set) var status = Status.off { didSet { if status != oldValue { onStatus?(status) } } }
    var onStatus: ((Status) -> Void)?, onOutput: (([UInt8]) -> Void)?
    private var page: ToolPage?, net: WispBridge?, disk: LinuxDisk?, stateFile: FileHandle?, size = (80, 25), installTask: Task<Void, Never>?, awake = true

    static let dir = Files.library.appendingPathComponent("Debian", isDirectory: true)
    private static func file(_ n: String) -> URL { dir.appendingPathComponent(n) }
    private static var state: URL { file("state.bin") }
    var hasState: Bool { Files.fm.fileExists(atPath: Self.state.path) }

    private init() {
        if !Files.fm.fileExists(atPath: Self.file("installed").path) { status = .missing }
        let c = NotificationCenter.default
        c.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { LinuxMachine.shared.sleep() } }
        c.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { LinuxMachine.shared.wake() } }
    }

    func recheck() { if status == .missing || status == .off { status = Files.fm.fileExists(atPath: Self.file("installed").path) ? .off : .missing } }

    // MARK: Install

    func install() {
        installTask?.cancel()
        installTask = Task {
            do {
                try? Files.fm.removeItem(at: Self.dir); try Files.fm.createDirectory(at: Self.dir, withIntermediateDirectories: true)
                // Debian can be downloaded again, so it stays out of iCloud backups.
                var d = Self.dir, v = URLResourceValues(); v.isExcludedFromBackup = true; try d.setResourceValues(v)
                let free = try Self.dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
                guard free > 4 << 30 else { throw LinuxProblem("Debian needs about 4 GB of free space.") }
                let total = Double(LinuxImage.parts.reduce(0) { $0 + $1.size }); var done = 0.0
                for p in LinuxImage.parts {
                    status = .installing("Downloading Debian", done / total)
                    let at = done
                    let f = try await Download.run(LinuxImage.base.appendingPathComponent(p.name)) { n in Task { @MainActor in if case .installing = self.status { self.status = .installing("Downloading Debian", (at + Double(n)) / total) } } }
                    done += Double(p.size)
                    if p.name.hasSuffix(".xz") { status = .installing("Unpacking", done / total) }
                    let to = Self.file(p.name.replacingOccurrences(of: ".xz", with: ""))
                    try await Task.detached { defer { try? FileManager.default.removeItem(at: f) }; try LinuxImage.place(f, p, at: to) }.value
                    try Task.checkCancellation()
                }
                try Data(LinuxImage.version.utf8).write(to: Self.file("installed"))
                status = .off; start()
            } catch is CancellationError { status = .missing } catch { status = (error as? URLError)?.code == .cancelled ? .missing : .failed("Debian couldn't be installed. \(error.localizedDescription)") }
        }
    }
    func cancelInstall() { installTask?.cancel(); status = .missing }
    func erase() { stopNow(); try? Files.fm.removeItem(at: Self.dir); status = .missing }

    // MARK: Running

    func start() {
        guard page == nil, Files.fm.fileExists(atPath: Self.file("installed").path) else { return }
        guard let d = LinuxDisk(Self.file("disk.img")) else { status = .failed("Debian's disk couldn't be opened."); return }
        let resume = hasState, p = ToolPage("linux.html"), n = WispBridge()
        disk = d; net = n; page = p; awake = true; status = .starting(resume)
        p.scheme.files = ["vmlinuz": Self.file("vmlinuz"), "initrd.img": Self.file("initrd.img"), "state": Self.state]
        p.scheme.native = { [weak self] name, q, body in
            switch name {
            case "disk": return await d.handle(q, body)
            case "net": if let body { n.receive(body); return Data() }; return await n.next()
            case "state": return self?.writeState(q, body ?? Data())
            default: return nil
            }
        }
        p.onMessage = { [weak self] t, m in
            guard let self, self.page === p else { return }
            switch t {
            case "term": if let s = m["data"] as? String, let b = Data(base64Encoded: s) { self.onOutput?([UInt8](b)) }
            case "started":
                // The disk moves on from here, so the saved memory no longer matches it.
                try? Files.fm.removeItem(at: Self.state); self.status = .running
            case "error": self.stopNow(); self.status = .failed(m["message"] as? String ?? "Debian stopped unexpectedly.")
            case "crashed": self.stopNow(); self.status = .failed("iOS stopped Debian to free memory. Your files are safe.")
            default: break
            }
        }
        // Web content only runs at full speed while it is part of a visible screen; the phone's own screen always is.
        let host: UIView = Desktop.shared.phone?.view ?? Desktop.shared.view
        p.web.isUserInteractionEnabled = false; p.web.alpha = 0.02; p.web.frame = CGRect(x: 0, y: 0, width: 2, height: 2); host.insertSubview(p.web, at: 0)
        p.call("start", ["state": resume, "diskSize": d.size, "cols": size.0, "rows": size.1] as [String: Any])
    }
    private func stopNow() {
        page?.onMessage = nil; page?.scheme.native = nil; page?.web.stopLoading(); page?.web.removeFromSuperview(); page = nil
        net?.close(); net = nil; disk = nil; try? stateFile?.close(); stateFile = nil
        if status != .missing { status = .off }
    }
    func send(_ b: [UInt8]) { if status == .running { page?.call("input", Data(b).base64EncodedString()) } }
    func resize(_ c: Int, _ r: Int) { guard c > 1, r > 1, (c, r) != size else { return }; size = (c, r); if status == .running { page?.call("resize", c, r) } }
    func run(_ cmd: String) async -> String { await withCheckedContinuation { k in page?.call("run", cmd) { k.resume(returning: $0 as? String ?? "") } } }

    /// Shuts Debian down properly.
    func turnOff() {
        guard status == .running, let p = page else { stopNow(); return }
        status = .saving; p.call("off") { [weak self] _ in if self?.page === p { self?.stopNow() } }
    }
    /// Keeps everything as it is, programs included, and frees the memory.
    func suspend(_ done: @escaping (Bool) -> Void = { _ in }) {
        guard status == .running, let p = page else { done(false); return }
        status = .saving
        p.call("save") { [weak self] r in
            guard let self, self.page === p else { return }
            if r is NSNumber { self.stopNow(); done(true) } else { self.status = .running; p.call("wake"); done(false) }
        }
    }
    /// iOS may end the app while it is in the background, so save first and carry on from memory if it doesn't.
    private func sleep() {
        guard status == .running, let p = page else { return }
        awake = false; status = .saving
        var task = UIBackgroundTaskIdentifier.invalid
        let end = { if task != .invalid { UIApplication.shared.endBackgroundTask(task); task = .invalid } }
        task = UIApplication.shared.beginBackgroundTask(expirationHandler: end)
        p.call("save") { [weak self] _ in end(); if let self, self.page === p, UIApplication.shared.applicationState != .background { self.wake() } }
    }
    private func wake() {
        guard !awake, let p = page, status == .saving else { return }
        awake = true
        p.call("wake") { [weak self] _ in guard let self, self.page === p else { return }; try? Files.fm.removeItem(at: Self.state); self.status = .running }
    }

    private func writeState(_ q: [String: String], _ b: Data) -> Data? {
        let part = Self.file("state.part")
        do {
            if let n = q["begin"].flatMap(UInt64.init) {
                try? stateFile?.close(); _ = Files.fm.createFile(atPath: part.path, contents: nil)
                stateFile = try FileHandle(forWritingTo: part); try stateFile?.truncate(atOffset: n)
            } else if let o = q["o"].flatMap(UInt64.init) { try stateFile?.seek(toOffset: o); try stateFile?.write(contentsOf: b) } else if q["end"] != nil {
                try stateFile?.close(); stateFile = nil; try? Files.fm.removeItem(at: Self.state); try Files.fm.moveItem(at: part, to: Self.state)
            }
            return Data()
        } catch { try? stateFile?.close(); stateFile = nil; try? Files.fm.removeItem(at: part); return nil }
    }
}

struct LinuxProblem: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

/// Where Debian comes from. Each piece is checked against its known hash before use.
nonisolated enum LinuxImage {
    struct Part: Sendable { let name: String, size: Int, sha256: String }
    static let version = "1"
    static let base = URL(string: "https://github.com/bharambetejas/desktop-phone/releases/download/debian-1/")!
    static let parts = [
        Part(name: "vmlinuz", size: 5_744_576, sha256: "bfb98052a61b83245ec6c3b7e083f1319dda2653e713c333f551a2b510ae1f20"),
        Part(name: "initrd.img", size: 6_702_676, sha256: "778d39366a0e1bab8fa89c41c491b4ff960fb1e21b1734a8c467e51f4aca00cd"),
        Part(name: "state.bin.xz", size: 14_963_668, sha256: "d68cc4c7b5f64ff3d70f363486501c752c9b2ecd1b867c5ba989ba2515c3a6fc"),
        Part(name: "disk.img.xz", size: 300_899_592, sha256: "8ca8e1814f335f21e89de29bb573e2d886671b1467089822fb0a03c13c063f61"),
    ]

    static func place(_ f: URL, _ p: Part, at to: URL) throws {
        let h = try FileHandle(forReadingFrom: f); var sum = SHA256()
        while let d = try h.read(upToCount: 4 << 20), !d.isEmpty { sum.update(data: d) }
        guard sum.finalize().map({ String(format: "%02x", $0) }).joined() == p.sha256 else { throw LinuxProblem("The download was damaged. Try again.") }
        guard p.name.hasSuffix(".xz") else { try h.close(); try FileManager.default.moveItem(at: f, to: to); return }
        try h.seek(toOffset: 0); try unpack(h, to: to); try h.close()
    }
    /// Expands .xz, leaving holes for empty stretches so they take no storage.
    static func unpack(_ h: FileHandle, to: URL) throws {
        _ = FileManager.default.createFile(atPath: to.path, contents: nil)
        let out = try FileHandle(forWritingTo: to), block = 1 << 16; var at: UInt64 = 0
        let zero = Data(count: block)
        let filter = try InputFilter(.decompress, using: .lzma) { n in try h.read(upToCount: max(n, 1 << 20)) }
        while let d = try filter.readData(ofLength: block), !d.isEmpty {
            if d != zero.prefix(d.count) { try out.seek(toOffset: at); try out.write(contentsOf: d) }
            at += UInt64(d.count)
        }
        try out.truncate(atOffset: at); try out.close()
    }
}

/// Debian's hard disk: reads and writes go straight to one file.
nonisolated final class LinuxDisk: @unchecked Sendable {
    let size: Int
    private let fd: Int32, queue = DispatchQueue(label: "debian.disk", qos: .userInitiated)
    init?(_ u: URL) {
        fd = open(u.path, O_RDWR); guard fd >= 0 else { return nil }
        size = Int(lseek(fd, 0, SEEK_END))
    }
    deinit { close(fd) }
    func handle(_ q: [String: String], _ body: Data?) async -> Data? {
        guard let o = q["o"].flatMap(Int.init), o >= 0 else { return nil }
        let n = body?.count ?? q["n"].flatMap(Int.init) ?? 0
        guard n > 0, n <= 32 << 20, o + n <= size else { return nil }
        return await withCheckedContinuation { k in
            queue.async { [self] in
                if let body { let w = body.withUnsafeBytes { pwrite(fd, $0.baseAddress, n, off_t(o)) }; k.resume(returning: w == n ? Data() : nil) } else {
                    var d = Data(count: n); let r = d.withUnsafeMutableBytes { pread(fd, $0.baseAddress, n, off_t(o)) }; k.resume(returning: r == n ? d : nil)
                }
            }
        }
    }
}

/// Opens the internet connections Debian asks for.
final class WispBridge {
    private final class Stream { let c: NWConnection; var sent: UInt32 = 0; init(_ c: NWConnection) { self.c = c } }
    private var streams: [UInt32: Stream] = [:], out: [Data] = [], bytes = 0, waiting: CheckedContinuation<Data?, Never>?, blocked: [() -> Void] = [], closed = false
    private static let window: UInt32 = 256
    init() { push(Wisp.proceed(0, packets: Self.window)) }

    /// The page asks repeatedly; answer once there is something to deliver.
    func next() async -> Data? {
        if closed { return nil }
        if !out.isEmpty { return take() }
        return await withCheckedContinuation { waiting?.resume(returning: Data()); waiting = $0 }
    }
    private func take() -> Data { let d = Wisp.pack(out); out = []; bytes = 0; let b = blocked; blocked = []; b.forEach { $0() }; return d }
    private func push(_ d: Data) { out.append(d); bytes += d.count; if let w = waiting { waiting = nil; w.resume(returning: take()) } }

    func receive(_ d: Data) {
        for f in Wisp.unpack(d) {
            switch Wisp.parse(f) {
            case .connect(let id, let host, let port): connect(id, host, port)
            case .data(let id, let b):
                guard let s = streams[id] else { continue }
                s.c.send(content: b, completion: .contentProcessed { [weak self] e in MainActor.assumeIsolated {
                    guard e == nil, let self, let s = self.streams[id] else { return }
                    s.sent += 1; if s.sent >= Self.window / 2 { s.sent = 0; self.push(Wisp.proceed(id, packets: Self.window)) }
                } })
            case .close(let id): streams.removeValue(forKey: id)?.c.cancel()
            case nil: break
            }
        }
    }
    private func connect(_ id: UInt32, _ host: String, _ port: UInt16) {
        guard let p = NWEndpoint.Port(rawValue: port) else { push(Wisp.close(id, reason: 0x41)); return }
        let t = NWProtocolTCP.Options(); t.connectionTimeout = 20; t.noDelay = true
        let c = NWConnection(host: .init(host), port: p, using: NWParameters(tls: nil, tcp: t)); streams[id] = Stream(c)
        c.stateUpdateHandler = { [weak self] s in MainActor.assumeIsolated {
            switch s {
            case .ready: self?.read(id)
            case .waiting, .failed: self?.finish(id, 0x44)
            default: break
            }
        } }
        c.start(queue: .main)
    }
    private func read(_ id: UInt32) {
        guard let s = streams[id] else { return }
        s.c.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { [weak self] d, _, over, e in MainActor.assumeIsolated {
            guard let self, self.streams[id] != nil else { return }
            if let d, !d.isEmpty { self.push(Wisp.data(id, d)) }
            if over || e != nil { self.finish(id, 2); return }
            // Wait for the emulator to catch up before reading more.
            if self.bytes > 1 << 20 { self.blocked.append { [weak self] in self?.read(id) } } else { self.read(id) }
        } }
    }
    private func finish(_ id: UInt32, _ why: UInt8) { guard let s = streams.removeValue(forKey: id) else { return }; s.c.stateUpdateHandler = nil; s.c.cancel(); push(Wisp.close(id, reason: why)) }
    func close() { closed = true; streams.values.forEach { $0.c.stateUpdateHandler = nil; $0.c.cancel() }; streams = [:]; blocked = []; waiting?.resume(returning: nil); waiting = nil }
}

/// Downloads to a file while reporting progress.
nonisolated final class Download: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Int64) -> Void
    private var done: CheckedContinuation<URL, Error>?, result: Result<URL, Error>?
    private init(_ p: @escaping @Sendable (Int64) -> Void) { progress = p }
    static func run(_ u: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        let d = Download(progress), c = URLSessionConfiguration.default; c.waitsForConnectivity = true
        let s = URLSession(configuration: c, delegate: d, delegateQueue: OperationQueue()), t = s.downloadTask(with: u)
        defer { s.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler { try await withCheckedThrowingContinuation { d.done = $0; t.resume() } } onCancel: { t.cancel() }
    }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData b: Int64, totalBytesWritten n: Int64, totalBytesExpectedToWrite e: Int64) { progress(n) }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo u: URL) {
        guard (t.response as? HTTPURLResponse)?.statusCode == 200 else { result = .failure(LinuxProblem("The download isn't available right now.")); return }
        let to = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        result = Result { try FileManager.default.moveItem(at: u, to: to); return to }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) { done?.resume(with: e.map { .failure($0) } ?? result ?? .failure(URLError(.unknown))); done = nil }
}

/// The Terminal app: a Debian shell on the phone itself.
final class LinuxApp: DeskApp {
    let surface = TermSurface()
    private let status = label("", size: 13, color: Theme.dim), headline = label("", size: 20, weight: .semibold), detail = label("", size: 14, color: Theme.dim, lines: 0), bar = UIProgressView(progressViewStyle: .default)
    private var action: DeskButton!, panel: UIView!, screen: UIView!, act: () -> Void = {}
    private var box: LinuxMachine { .shared }

    override init(frame: CGRect) {
        super.init(frame: frame)
        let tools = toolbar([status, spacer(), DeskButton("SSH", symbol: "network", help: "Connect to another computer") { Desktop.shared.launch("ssh") }, DeskButton("More", symbol: "ellipsis.circle") { [weak self] in self?.more() }])
        screen = stack(.vertical, [tools, surface], spacing: 0); pin(screen)
        action = DeskButton("Install Debian", symbol: "arrow.down.circle", kind: .filled) { [weak self] in self?.act() }
        let col = stack(.vertical, [headline, detail, bar, stack(.horizontal, [action, spacer()])], spacing: 14)
        panel = UIView(); panel.backgroundColor = Theme.window; col.translatesAutoresizingMaskIntoConstraints = false; panel.addSubview(col)
        NSLayoutConstraint.activate([col.centerXAnchor.constraint(equalTo: panel.centerXAnchor), col.centerYAnchor.constraint(equalTo: panel.centerYAnchor), col.widthAnchor.constraint(equalToConstant: 460)])
        pin(panel)
        surface.onSend = { [weak self] b in self?.box.send(b) }
        surface.onResize = { [weak self] c, r in self?.box.resize(c, r) }
        surface.onTitle = { [weak self] t in if !t.isEmpty { self?.setTitle(t) } }
        box.onOutput = { [weak self] b in self?.surface.term.feed(byteArray: b[...]) }
        box.onStatus = { [weak self] s in self?.show(s) }
        keyTarget = surface; show(box.status)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func opened(_ a: String?) {
        layoutIfNeeded(); let d = surface.term.terminalDimensions; box.resize(d.cols, d.rows)
        // Coming back to a running Debian: ask the shell to redraw.
        if box.status == .running { box.send([12]) } else if box.status == .off { box.start() }
    }
    override func closed() { box.onStatus = nil; box.onOutput = nil; box.suspend() }

    private func show(_ s: LinuxMachine.Status) {
        var h = "", d = "", b: (String, () -> Void)?, p: Double?
        switch s {
        case .missing:
            h = "Debian on your iPhone"
            d = "A real Debian Linux with apt, Python, C, Node.js and Git. It runs on the phone itself and works offline.\n\nIt's a one-time download of about \(LinuxImage.parts.reduce(0) { $0 + $1.size } / 1_000_000) MB and needs 4 GB free. It emulates a 32-bit PC, so it suits small programs; for heavy work, use SSH."
            b = ("Install Debian", { [weak self] in self?.box.install() })
        case .installing(let t, let f): h = t; d = "Keep DeskPhone open until this finishes."; p = f; b = ("Cancel", { [weak self] in self?.box.cancelInstall() })
        case .off: h = "Debian is off"; d = "Your files are kept."; b = ("Turn on", { [weak self] in self?.box.start() })
        case .starting(let resume): h = resume ? "Opening Debian" : "Starting Debian"; d = resume ? "This takes a few seconds." : "A full start takes about a minute."
        case .saving: h = "Saving Debian"; d = "Your programs will be where you left them."
        case .failed(let m): h = "Debian stopped"; d = m; b = Files.fm.fileExists(atPath: LinuxMachine.dir.appendingPathComponent("installed").path) ? ("Start again", { [weak self] in self?.box.start() }) : ("Try again", { [weak self] in self?.box.install() })
        case .running: break
        }
        panel.isHidden = s == .running; headline.text = h; detail.text = d; bar.isHidden = p == nil; bar.progress = Float(p ?? 0)
        action.isHidden = b == nil; act = b?.1 ?? {}; action.configuration?.title = b?.0; action.configuration?.image = nil
        status.text = s == .running ? "Debian 12 on this iPhone" : ""
    }
    private func more() {
        let on = box.status == .running
        desktop.view.showMenu([MenuItem("Install Claude Code", "sparkles", enabled: on) { [weak self] in self?.surface.insert("install-claude\n") }, MenuItem("Paste", "doc.on.clipboard", enabled: on) { [weak self] in self?.surface.paste() }, .divider,
                               MenuItem("Turn off Debian", "power", enabled: on) { [weak self] in self?.box.turnOff() },
                               MenuItem("Erase Debian", "trash", enabled: box.status != .missing, destructive: true) { [weak self] in
                                   self?.desktop.confirm("Erase Debian?", "Every file and program inside it is deleted. This can't be undone.", action: "Erase", destructive: true) { self?.box.erase() }
                               }], at: desktop.router.position)
    }
}
