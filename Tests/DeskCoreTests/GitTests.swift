import Foundation
import Testing
@testable import DeskCore

private let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../App/Resources/Web/git.js").standardizedFileURL
private let built = FileManager.default.fileExists(atPath: script.path)
private let online = ProcessInfo.processInfo.environment["DESK_ONLINE_TESTS"] != nil

private func git(_ dir: URL, _ args: String...) throws -> String {
    let p = Process(), o = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = ["-C", dir.path] + args; p.standardOutput = o; p.standardError = o
    try p.run(); let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}
private func folder() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("desk-git-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u
}
private let me = ["name": "Desk", "email": "desk@example.com"]

@Test(.enabled(if: built, "Run npm run build in Web first")) func commitsAreReadableByGit() async throws {
    let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
    let e = GitEngine(script: script, repository: dir)
    try await e.perform("init")
    let none = try await e.run("log", as: [GitEngine.Commit].self); #expect(none.isEmpty)
    try "héllo\n".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
    try Data([0, 255, 1, 254]).write(to: dir.appendingPathComponent("sub/b.bin"))
    var s = try await e.run("status", as: [GitEngine.Change].self)
    #expect(s.map(\.path).sorted() == ["a.txt", "sub/b.bin"] && s.allSatisfy { $0.state == "added" && !$0.staged })
    try await e.perform("stage", ["paths": [["path": "a.txt"], ["path": "sub/b.bin"]]])
    s = try await e.run("status"); #expect(s.allSatisfy { $0.staged })
    try await e.perform("commit", me.merging(["message": "First"]) { a, _ in a })
    #expect(try git(dir, "log", "--format=%an %s") == "Desk First")
    let check = try git(dir, "fsck", "--strict"); #expect(!check.contains("error"), "\(check)")
    #expect(try git(dir, "status", "--porcelain") == "")

    try "changed\n".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    try FileManager.default.removeItem(at: dir.appendingPathComponent("sub/b.bin"))
    s = try await e.run("status")
    #expect(Set(s.map(\.state)) == ["modified", "deleted"])
    #expect(try await e.run("original", ["path": "a.txt"], as: String.self) == "héllo\n")
    try await e.perform("discard", ["paths": [["path": "a.txt"], ["path": "sub/b.bin"]]])
    #expect(try git(dir, "status", "--porcelain") == "")
    try await e.perform("createBranch", ["ref": "dev"])
    #expect(try git(dir, "branch", "--show-current") == "dev")
    let branches = try await e.run("branches", as: [String].self); #expect(branches.sorted() == ["dev", "main"])
}

@Test(.enabled(if: built)) func gitCannotLeaveTheRepository() async throws {
    let dir = try folder(), outside = try folder(); defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: outside) }
    try "secret".write(to: outside.appendingPathComponent("s"), atomically: true, encoding: .utf8)
    let e = GitEngine(script: script, repository: dir)
    try await e.perform("init")
    try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("out"), withDestinationURL: outside)
    await #expect(throws: GitFailure.self) { try await e.perform("stage", ["paths": [["path": "out/s"]]]) }
    await #expect(throws: GitFailure.self) { try await e.perform("stage", ["paths": [["path": "../\(outside.lastPathComponent)/s"]]]) }
}

@Test(.enabled(if: built && online, "Set DESK_ONLINE_TESTS=1")) func clonesFromGitHub() async throws {
    let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
    let e = GitEngine(script: script, repository: dir)
    try await e.perform("clone", ["url": "https://github.com/octocat/Hello-World.git"])
    #expect(try git(dir, "status", "--porcelain") == "")
    let subject = try git(dir, "log", "-1", "--format=%s"); #expect(subject.contains("Merge pull request"))
    await #expect(throws: GitFailure.self) { try await e.perform("push", ["token": "bad"]) }
}
