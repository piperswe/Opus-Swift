import Foundation
import XCTest
@testable import Opus

final class BandwidthTransitionTests: XCTestCase {
    func testTransitionFilter() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "bandwidth-transition",withExtension: "txt",subdirectory: "Fixtures"))
        let expected = try String(contentsOf: url,encoding: .utf8).split(separator: "\n")
        var filter = SILKBandwidthTransition(), seed: UInt32 = 42
        XCTAssertEqual(expected.count,450)
        for (frame,line) in expected.enumerated() {
            if frame == 0 || frame == 365 { filter.direction = 1 }
            if frame == 260 || frame == 415 { filter.direction = -2 }
            let pcm = (0..<(frame.isMultiple(of: 2) ? 320 : 160)).map { _ in
                seed = 1664525 &* seed &+ 1013904223
                return Int(Int16(truncatingIfNeeded: seed >> 16))
            }
            let hash = filter.filter(pcm).reduce(UInt32(2166136261)) {
                ($0 ^ UInt32(UInt16(truncatingIfNeeded: $1))) &* 16777619
            }
            XCTAssertEqual("\(filter.position) \(filter.memory[0]) \(filter.memory[1]) \(hash)",String(line),"frame \(frame)")
        }
    }
}
