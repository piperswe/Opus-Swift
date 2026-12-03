#if FixedPoint
import Foundation
import XCTest
@testable import Opus

final class FixedPulseSearchTests: XCTestCase {
    func testPulsesAndSplitAngles() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-pvq", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        let sizes = [2,3,4,6,8,12,16,24,32,48,96,176]
        var seed: UInt32 = 42
        func bin(shift: Int) -> Float {
            seed = seed &* 1664525 &+ 1013904223
            return Float((Int(seed >> 17)-16384) >> shift)/16384
        }
        for frame in 0..<1024 {
            var left = [Float](), right = [Float]()
            let size = sizes[frame%12]
            var shift = 0
            while 1 << (2*shift) < size { shift += 1 }
            for _ in 0..<size {
                let x = bin(shift: shift+frame/12%9), y = bin(shift: shift+frame/6%9)
                let l: Float = frame%17 == 0 ? 0 : x
                left.append(l)
                right.append(frame%11 == 0 ? -l : y)
            }
            let split = CELTFixedMath.partitionAngle(left,right,stereo: false)
            let stereo = CELTFixedMath.partitionAngle(left,right,stereo: true)
            let counts = CELTFixedMath.pulseSearch(left,pulses: 1+frame*13%127)
            let hash = counts.reduce(UInt32(2166136261)) { ($0 ^ UInt32(truncatingIfNeeded: $1)) &* 16777619 }
            XCTAssertEqual("\(split) \(stereo) \(hash)", String(rows[frame]), "frame \(frame)")
        }
        XCTAssertEqual(rows.count, 1024)
    }
}
#endif
