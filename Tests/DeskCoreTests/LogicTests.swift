import Foundation
import Testing
@testable import DeskCore

@Test(arguments: [("1+2*3", 7.0), ("(1+2)*3", 9), ("-2^2", -4), ("2^-1", 0.5), ("2^3^2", 512), ("10%4", 2), ("sqrt(16)+pi-pi", 4), ("8÷2×3", 12), ("1.5e3", 1500), ("--3", 3)])
func calculates(_ s: String, _ v: Double) throws { #expect(abs(try Calculator.evaluate(s) - v) < 1e-9) }

@Test func calculatorErrors() {
    #expect(throws: Calculator.Failure.divideByZero) { try Calculator.evaluate("1/0") }
    for bad in ["", "1+", "(1", "1 2)", "foo(1)", "1..2", String(repeating: "(", count: 5000), String(repeating: "2^", count: 5000) + "2"] {
        #expect(throws: Calculator.Failure.self) { try Calculator.evaluate(bad) }
    }
    #expect(Calculator.format(0.1 + 0.2) == "0.3" && Calculator.format(-0.0) == "0")
}

@Test func addressBar() {
    #expect(AddressBar.resolve("apple.com")?.absoluteString == "https://apple.com")
    #expect(AddressBar.resolve("localhost:8080/a")?.absoluteString == "http://localhost:8080/a")
    #expect(AddressBar.resolve("192.168.1.4")?.absoluteString == "http://192.168.1.4")
    #expect(AddressBar.resolve("what is a.b & c")?.absoluteString == "https://duckduckgo.com/?q=what%20is%20a.b%20%26%20c")
    #expect(AddressBar.resolve("swift")?.host == "duckduckgo.com")
    #expect(AddressBar.resolve("  ") == nil)
}

@Test func staticFilesStayInsideRoot() throws {
    let fm = FileManager.default
    let top = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString), root = top.appendingPathComponent("site")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: top) }
    try Data("s".utf8).write(to: top.appendingPathComponent("secret"))
    try Data("i".utf8).write(to: root.appendingPathComponent("index.html"))
    try Data("b".utf8).write(to: root.appendingPathComponent("a b.txt"))
    try fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: top.appendingPathComponent("secret"))
    #expect(StaticFiles.resolve("/", root: root)?.lastPathComponent == "index.html")
    #expect(StaticFiles.resolve("/a%20b.txt?x=1", root: root)?.lastPathComponent == "a b.txt")
    for bad in ["/../secret", "/%2e%2e/secret", "/..%2fsecret", "/link", "/nope"] { #expect(StaticFiles.resolve(bad, root: root) == nil) }
}

@Test func byteRanges() {
    #expect(StaticFiles.range("bytes=0-9", size: 100) == 0..<10)
    #expect(StaticFiles.range("bytes=90-", size: 100) == 90..<100)
    #expect(StaticFiles.range("bytes=-5", size: 100) == 95..<100)
    #expect(StaticFiles.range("bytes=50-999", size: 100) == 50..<100)
    for bad in ["bytes=100-", "bytes=9-3", "x", "bytes=-0"] { #expect(StaticFiles.range(bad, size: 100) == nil) }
}

@Test func remoteHosts() {
    let h = RemoteHost.parse("me@box.local:2222", kind: .ssh)
    #expect(h?.host == "box.local" && h?.port == 2222 && h?.username == "me")
    #expect(RemoteHost.parse("[fe80::1]:23", kind: .ssh)?.host == "fe80::1")
    #expect(RemoteHost.parse("fe80::1", kind: .vnc)?.port == 5900)
    #expect(RemoteHost.parse("a:99999", kind: .ssh) == nil && RemoteHost.parse("", kind: .ssh) == nil)
}

@Test func terminalEncoding() {
    #expect(TerminalKeys.encode(KeyPress(.letter("c"), "c", .control)) == [3])
    #expect(TerminalKeys.encode(KeyPress(.up)) == Array("\u{1B}[A".utf8))
    #expect(TerminalKeys.encode(KeyPress(.up), applicationCursor: true) == Array("\u{1B}OA".utf8))
    #expect(TerminalKeys.encode(KeyPress(.right, "", .option)) == Array("\u{1B}[1;3C".utf8))
    #expect(TerminalKeys.encode(KeyPress(.function(5))) == Array("\u{1B}[15~".utf8))
    #expect(TerminalKeys.encode(KeyPress(.function(12))) == Array("\u{1B}[24~".utf8))
    #expect(TerminalKeys.encode(KeyPress(.letter("e"), "é")) == Array("é".utf8))
    #expect(TerminalKeys.encode(KeyPress(.letter("v"), "v", .command)) == nil)
}

@Test func keyTables() {
    #expect(KeyCode.letter("a").domCode == "KeyA" && KeyCode.digit(0).domCode == "Digit0" && KeyCode.function(1).domCode == "F1")
    #expect(KeyCode.letter("a").ps2Make == [0x1E] && KeyCode.up.ps2Break == [0xE0, 0xC8] && KeyCode.function(12).ps2Make == [0x58])
    for c in "abcXYZ0129 -=[]\\;'`,./_+{}|:\"~<>?!@#$%^&*()\n\t" { #expect(KeyCode.forCharacter(c)?.code.ps2Make != nil, "\(c)") }
    #expect(KeyCode.forCharacter("(")! == (.digit(9), true))
    #expect(KeyCode.forCharacter(")")! == (.digit(0), true))
    #expect(KeyCode.forCharacter("é") == nil)
}

@Test func shortcutsAreUnique() {
    for s in Shortcuts.table { #expect(Shortcuts.command(for: s.press) == s.command) }
}

@Test func vmValidation() {
    var c = VMConfig(name: "x")
    #expect(c.problem != nil)
    c.cdrom = "a.iso"; #expect(c.problem == nil && c.bootOrder == 0x213)
    c.network = .relay; c.relayURL = "http://x"; #expect(c.problem != nil)
    c.relayURL = "wss://x/"; #expect(c.problem == nil)
}

@Test func fileNames() {
    #expect(FileNames.unique("a.txt") { ["a.txt", "a 2.txt"].contains($0) } == "a 3.txt")
    #expect(!FileNames.isValid("a/b") && !FileNames.isValid("..") && FileNames.isValid(".env"))
}
