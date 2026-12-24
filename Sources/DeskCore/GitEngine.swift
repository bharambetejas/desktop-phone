import Foundation
import JavaScriptCore

public struct GitFailure: Error, LocalizedError { public let message: String; public var errorDescription: String? { message } }

/// Runs isomorphic-git in JavaScriptCore with native file and network access, limited to one repository folder.
public final class GitEngine: @unchecked Sendable {
    public struct Change: Codable, Sendable, Equatable { public var path: String, state: String, staged: Bool, partial: Bool }
    public struct Commit: Codable, Sendable, Equatable { public var oid: String, message: String, author: String, time: Double }
    public struct Remote: Codable, Sendable, Equatable { public var remote: String, url: String }

    private let queue = DispatchQueue(label: "git", qos: .userInitiated)
    private let script: URL, root: URL
    private var context: JSContext?
    /// Called on a background queue with a phase name, amount done and total (0 when unknown).
    public var onProgress: (@Sendable (String, Double, Double) -> Void)?

    public init(script: URL, repository: URL) { self.script = script; root = repository.standardizedFileURL.resolvingSymlinksInPath() }

    public nonisolated(nonsending) func run<T: Decodable & Sendable>(_ op: String, _ args: [String: Any] = [:], as: T.Type = T.self) async throws -> T {
        var a = args; a["dir"] = root.path
        let json = String(decoding: try JSONSerialization.data(withJSONObject: a), as: UTF8.self)
        let out: String = try await withCheckedThrowingContinuation { c in
            queue.async { [self] in
                do {
                    let ctx = try load()
                    let ok: @convention(block) (String) -> Void = { c.resume(returning: $0) }
                    let no: @convention(block) (String) -> Void = { c.resume(throwing: GitFailure(message: Self.explain($0))) }
                    ctx.objectForKeyedSubscript("deskgit").call(withArguments: [op, json, JSValue(object: ok, in: ctx)!, JSValue(object: no, in: ctx)!])
                } catch { c.resume(throwing: error) }
            }
        }
        return try JSONDecoder().decode(T.self, from: Data(out.utf8))
    }
    /// For operations whose result does not matter.
    public nonisolated(nonsending) func perform(_ op: String, _ args: [String: Any] = [:]) async throws { _ = try await run(op, args, as: Ignored.self) }
    private struct Ignored: Decodable, Sendable { init(from d: Decoder) throws {} }

    private static func explain(_ m: String) -> String {
        if m.contains("401") || m.contains("403") { return "The server refused access. Check the access token and that it can use this repository." }
        if m.contains("404") { return "Repository not found. If it is private, add an access token." }
        if m.contains("not a simple fast-forward") || m.contains("PushRejected") { return "The remote has newer commits. Pull first, then push again." }
        return m
    }

    private func load() throws -> JSContext {
        if let context { return context }
        guard let ctx = JSContext() else { throw GitFailure(message: "The Git engine could not start.") }
        ctx.exceptionHandler = { c, e in c?.exception = e }
        let fs: @convention(block) (String, JSValue, JSValue, JSValue) -> Any = { [unowned self, unowned ctx] op, a, b, c in
            do { return ["value": try file(op, a, b, c, ctx) as Any] } catch let e as FSError { return ["code": e.code, "message": e.path] } catch { return ["code": "EIO", "message": error.localizedDescription] }
        }
        let http: @convention(block) (String, String, [String: String], JSValue, JSValue, JSValue) -> Void = { [unowned self, unowned ctx] url, method, headers, body, ok, no in
            request(url, method, headers, Self.data(body, ctx), ok, no, ctx)
        }
        let timer: @convention(block) (JSValue, Double) -> Void = { [queue] f, ms in
            let box = Box(f); queue.asyncAfter(deadline: .now() + ms / 1000) { box.v.call(withArguments: []) }
        }
        let progress: @convention(block) (String, Double, Double) -> Void = { [unowned self] p, n, t in onProgress?(p, n, t) }
        for (k, v) in [("__fs", fs as Any), ("__http", http), ("__timer", timer), ("__progress", progress)] { ctx.setObject(v, forKeyedSubscript: k as NSString) }
        ctx.evaluateScript(try String(contentsOf: script, encoding: .utf8), withSourceURL: script)
        if let e = ctx.exception { throw GitFailure(message: "The Git engine failed to load: \(e)") }
        context = ctx
        return ctx
    }
    private struct Box: @unchecked Sendable { let v: JSValue; init(_ v: JSValue) { self.v = v } }

    // MARK: Files

    private struct FSError: Error { let code: String, path: String }

    /// Refuses paths outside the repository, including through a symlinked parent folder.
    private func safe(_ p: String) throws -> String {
        let u = URL(fileURLWithPath: p).standardizedFileURL
        let parent = u.path == root.path ? root.path : u.deletingLastPathComponent().resolvingSymlinksInPath().path
        guard u.path == root.path || ((u.path.hasPrefix(root.path + "/")) && (parent == root.path || parent.hasPrefix(root.path + "/"))) else { throw FSError(code: "EACCES", path: p) }
        return u.path
    }
    private func check(_ r: Int32, _ p: String) throws {
        guard r != 0 else { return }
        let names: [Int32: String] = [ENOENT: "ENOENT", EEXIST: "EEXIST", ENOTDIR: "ENOTDIR", EISDIR: "EISDIR", ENOTEMPTY: "ENOTEMPTY", EACCES: "EACCES", EPERM: "EPERM", ENOSPC: "ENOSPC"]
        throw FSError(code: names[errno] ?? "EIO", path: p)
    }

    private func file(_ op: String, _ a: JSValue, _ b: JSValue, _ c: JSValue, _ ctx: JSContext) throws -> Any? {
        if op == "symlink" { let p = try safe(b.toString()); try check(Darwin.symlink(a.toString(), p), p); return nil }
        let p = try safe(a.toString())
        switch op {
        case "readFile":
            var st = Darwin.stat(); try check(stat(p, &st), p)
            if st.st_mode & S_IFMT == S_IFDIR { throw FSError(code: "EISDIR", path: p) }
            // Never follow a link out of the repository.
            let real = URL(fileURLWithPath: p).resolvingSymlinksInPath().path
            guard real.hasPrefix(root.path + "/") else { throw FSError(code: "EACCES", path: p) }
            return Self.typedArray(try Data(contentsOf: URL(fileURLWithPath: p)), ctx)
        case "writeFile":
            var st = Darwin.stat()
            if lstat(p, &st) == 0, st.st_mode & S_IFMT == S_IFLNK { try check(Darwin.unlink(p), p) }
            let fd = Darwin.open(p, O_WRONLY | O_CREAT | O_TRUNC, 0o644); try check(fd < 0 ? -1 : 0, p); defer { Darwin.close(fd) }
            try FileHandle(fileDescriptor: fd).write(contentsOf: Self.data(b, ctx))
            if c.toInt32() & 0o111 != 0 { _ = fchmod(fd, 0o755) }
            return nil
        case "unlink": try check(Darwin.unlink(p), p); return nil
        case "mkdir": try check(Darwin.mkdir(p, 0o755), p); return nil
        case "rmdir": try check(Darwin.rmdir(p), p); return nil
        case "chmod": try check(Darwin.chmod(p, mode_t(b.toInt32() & 0o777)), p); return nil
        case "readdir":
            var st = Darwin.stat(); try check(stat(p, &st), p)
            guard st.st_mode & S_IFMT == S_IFDIR else { throw FSError(code: "ENOTDIR", path: p) }
            return try FileManager.default.contentsOfDirectory(atPath: p)
        case "readlink": return try FileManager.default.destinationOfSymbolicLink(atPath: p)
        case "stat", "lstat":
            var st = Darwin.stat(); try check(op == "stat" ? stat(p, &st) : lstat(p, &st), p)
            let kind = st.st_mode & S_IFMT
            return ["type": kind == S_IFDIR ? "dir" : kind == S_IFLNK ? "symlink" : "file", "mode": Int(st.st_mode), "size": Int(st.st_size), "ino": Double(st.st_ino),
                    "mtimeMs": Double(st.st_mtimespec.tv_sec) * 1000 + Double(st.st_mtimespec.tv_nsec / 1_000_000)] as [String: Any]
        default: throw FSError(code: "ENOSYS", path: op)
        }
    }

    // MARK: Network

    private func request(_ url: String, _ method: String, _ headers: [String: String], _ body: Data, _ ok: JSValue, _ no: JSValue, _ ctx: JSContext) {
        let yes = Box(ok), fail = Box(no)
        guard let u = URL(string: url), u.scheme == "https" || (u.scheme == "http" && headers["Authorization"] == nil) else {
            no.call(withArguments: ["Only https:// addresses can be used with an access token."]); return
        }
        var r = URLRequest(url: u, timeoutInterval: 60); r.httpMethod = method; r.allHTTPHeaderFields = headers
        if !body.isEmpty { r.httpBody = body }
        URLSession.shared.dataTask(with: r) { [weak self] d, resp, err in
            guard let self else { return }
            self.queue.async {
                guard let h = resp as? HTTPURLResponse, let ctx = self.context else { fail.v.call(withArguments: [err?.localizedDescription ?? "No response"]); return }
                var head: [String: String] = [:]
                for (k, v) in h.allHeaderFields { head["\(k)".lowercased()] = "\(v)" }
                yes.v.call(withArguments: [["url": h.url?.absoluteString ?? url, "status": h.statusCode, "headers": head, "body": Self.typedArray(d ?? Data(), ctx)] as [String: Any]])
            }
        }.resume()
    }

    // MARK: Binary bridging

    static func typedArray(_ d: Data, _ ctx: JSContext) -> JSValue {
        let n = d.count, p = UnsafeMutableRawPointer.allocate(byteCount: max(n, 1), alignment: 8)
        d.copyBytes(to: UnsafeMutableRawBufferPointer(start: p, count: n))
        let o = JSObjectMakeTypedArrayWithBytesNoCopy(ctx.jsGlobalContextRef, kJSTypedArrayTypeUint8Array, p, n, { b, _ in b?.deallocate() }, nil, nil)
        return JSValue(jsValueRef: o, in: ctx)
    }
    static func data(_ v: JSValue, _ ctx: JSContext) -> Data {
        let c = ctx.jsGlobalContextRef
        guard v.isObject, let o = JSValueToObject(c, v.jsValueRef, nil), let p = JSObjectGetTypedArrayBytesPtr(c, o, nil) else { return Data() }
        return Data(bytes: p + JSObjectGetTypedArrayByteOffset(c, o, nil), count: JSObjectGetTypedArrayLength(c, o, nil))
    }
}
