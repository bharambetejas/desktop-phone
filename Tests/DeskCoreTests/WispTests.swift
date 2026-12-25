import Foundation
import Testing
@testable import DeskCore

@Suite struct WispTests {
    @Test func framesRoundTrip() {
        #expect(Wisp.parse(Data([1, 7, 0, 0, 0, 1, 0xBB, 0x01]) + Data("1.2.3.4".utf8)) == .connect(stream: 7, host: "1.2.3.4", port: 443))
        #expect(Wisp.parse(Wisp.data(258, Data([9, 8]))) == .data(stream: 258, Data([9, 8])))
        #expect(Wisp.parse(Wisp.close(3, reason: 2)) == .close(stream: 3))
        #expect(Wisp.parse(Data([1, 7, 0, 0, 0, 2, 0, 1, 65])) == nil)
        #expect(Wisp.parse(Data([2, 0])) == nil)
        #expect(Wisp.proceed(1, packets: 256) == Data([3, 1, 0, 0, 0, 0, 1, 0, 0]))
    }
    @Test func packing() {
        let f = [Data([1]), Data(), Data(repeating: 5, count: 300)]
        #expect(Wisp.unpack(Wisp.pack(f)) == f)
        #expect(Wisp.unpack(Data([5, 0, 0, 0, 1])) == [])
    }
}
