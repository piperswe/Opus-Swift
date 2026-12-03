#if FixedPoint
import XCTest
@testable import Opus

final class FixedWidthTests: XCTestCase {
    func testStereoWidthSmoothingAndCopiedState() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-width", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count, 720)
        var width = StereoWidth(), seed: UInt32 = 42
        func noise() -> Int {
            seed = 1664525 &* seed &+ 1013904223
            return Int(Int16(truncatingIfNeeded: seed >> 16))
        }
        for row in rows {
            let fields = row.split(separator: " ").compactMap { Int($0) }
            let rate = fields[0], frame = fields[1], count = fields[2]
            if frame == 0 { width = StereoWidth() }
            var pcm = [Float]()
            for _ in 0..<count {
                let left = noise(), right = noise()
                pcm.append(frame%9 == 0 ? 0 : Float(left)/32768)
                pcm.append(frame%9 == 0 ? 0 : Float(frame%9 == 1 ? left : right >> (frame%8))/32768)
            }
            width = width.words.withUnsafeBufferPointer { StereoWidth(restoring: $0.baseAddress!) }
            let value = width.measure(pcm, frameRate: rate/count)
            XCTAssertEqual([Int(value*32768)]+width.words.map(Int.init), Array(fields.dropFirst(3)), String(row))
        }
    }
}
#endif
