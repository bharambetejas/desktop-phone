import Foundation
import Testing
@testable import DeskCore

@Suite struct RDPTests {
    private func request(_ version: [UInt8] = [0x0D, 0x3E], cookie: Int = 11) -> Data {
        let t = RDCleanPath.tlv
        return Data(t(0x30, t(0xA0, t(2, version)) + t(0xA2, t(0x0C, Array("10.0.0.2:3389".utf8))) + t(0xA3, t(0x0C, Array("x".utf8))) + t(0xA6, t(4, Array(repeating: 7, count: cookie)))))
    }
    @Test func parsesRequests() {
        #expect(RDCleanPath.request(request()) == .init(destination: "10.0.0.2:3389", x224: Data(repeating: 7, count: 11)))
        #expect(RDCleanPath.request(request(cookie: 300))?.x224.count == 300)
        #expect(RDCleanPath.request(request([1])) == nil)
    }
    @Test func rejectsEveryTruncation() {
        let r = request(cookie: 200)
        for n in 0..<r.count { #expect(RDCleanPath.request(r.prefix(n)) == nil) }
    }
    @Test func encodesReplies() {
        #expect(Array(RDCleanPath.failure(code: 103)) == [0x30, 15, 0xA0, 4, 2, 2, 0x0D, 0x3E, 0xA1, 7, 0x30, 5, 0xA0, 3, 2, 1, 103])
        let r = Array(RDCleanPath.response(address: "h", x224: Data([9]), certificates: [Data(repeating: 1, count: 200)]))
        #expect(Array(r.prefix(3)) == [0x30, 0x81, UInt8(r.count - 3)])
    }
    @Test func readsNegotiation() {
        let head: [UInt8] = [3, 0, 0, 19, 14, 0xD0, 0, 0, 0, 0, 0]
        #expect(X224.length(head) == 19 && X224.length([1, 2, 3, 4]) == nil && X224.length([3, 0]) == nil)
        #expect(X224.reply(head + [2, 0, 8, 0, 1, 0, 0, 0]) == .tls)
        #expect(X224.reply(head + [2, 0, 8, 0, 0, 0, 0, 0]) == .plain)
        #expect(X224.reply(head + [3, 0, 8, 0, 5, 0, 0, 0]) == .refused(5))
        #expect(X224.reply(head) == .plain)
    }
}
