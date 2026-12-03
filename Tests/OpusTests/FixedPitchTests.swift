#if FixedPoint
import Foundation
import XCTest
@testable import Opus

final class FixedPitchTests: XCTestCase {
    func testPitchAnalysisAgainstReference() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-pitch", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        var seed: UInt32 = 42
        for frame in 0..<384 {
            let n = [120,240,480,960,256,192][frame%6]
            let input = (0..<(1+frame/6%2)).map { _ in
                (0..<(1024+n)).map { i -> Float in
                    seed = 1664525 &* seed &+ 1013904223
                    var noise = (Int(seed >> 16)-32768) >> (frame/2%9)
                    if frame%7 < 3 { noise >>= 8 }
                    let wave = (i%(17+frame%240))*29-2000
                    return frame%13 == 0 ? 0 : Float(noise+wave)
                }
            }
            let down = CELTFixedPitch.downsample(input[...])
            let pitch = CELTFixedPitch.search(down,origin: 512,length: n/2,range: (1024-45)/2)
            let (period,gain) = CELTFixedPitch.periodAndGain(down,count: n,previousPeriod: 15+frame*31%980,
                                                           previousGain: frame%8*3072)
            let hash = down.reduce(UInt32(2166136261)) { ($0 ^ UInt32(UInt16(truncatingIfNeeded: $1))) &* 16777619 }
            XCTAssertEqual("\(hash) \(pitch) \(period) \(gain)", String(rows[frame]), "frame \(frame)")
        }
        XCTAssertEqual(rows.count, 384)
    }
}
#endif
